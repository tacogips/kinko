#+test
package parity_folder

import "core:testing"

import "../../../src/fault"
import "../../../src/folder"
import "../../../src/storage"
import "../../fixture/folders"

@(test)
gitignore_line_endings_modes_and_existing_entries :: proc(t: ^testing.T) {
	for pair in ([?][2]string{
		{"", "private/\n"}, {"old", "old\nprivate/\n"}, {"old\n", "old\nprivate/\n"},
		{"  /private/\r\n", "  /private/\r\n"}, {"/private\n", "/private\n"},
		{"private", "private"}, {"\ufeffprivate/\n", "\ufeffprivate/\nprivate/\n"},
	}) {
		w: folders.Workspace
		defer folders.teardown(&w)
		if !setup(t, &w) || !ok(t, storage.write_private(nil, w.ignore, bytes(pair[0]), A())) do return
		if pair[0] == pair[1] do make_read_only(t, w.ignore)
		g: folder.Gitignore
		defer folder.close_ignore(&w.sys, &g, A())
		if !ok(t, folder.ignore_folder(&w.sys, w.rt.opts.path, NAME, &g, A())) do return
		testing.expect_value(t, g.changed, pair[0] != pair[1])
		read(t, w.ignore, pair[1])
	}
}

append_foreign :: proc(path, data: string) -> fault.Error {
	f: storage.File
	err := storage.open_append(nil, path, &f, A())
	if err.kind != .None do return err
	err = storage.file_write(nil, &f, bytes(data), A())
	close_err := storage.file_close(nil, &f, A())
	if err.kind == .None do return close_err
	fault.destroy(&close_err)
	return err
}

Race :: struct { w: ^folders.Workspace, when_: storage.Step, text: string, seen: int }
race_append :: proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
	x := (^Race)(data)
	if step == x.when_ && path == x.w.ignore {
		x.seen += 1
		if step == .Open && x.seen == 1 do return 0
		x.w.fake_sys.fault = nil
		err := append_foreign(path, x.text)
		defer fault.destroy(&err)
		if err.kind != .None do return 5
	}
	return 0
}

@(test)
gitignore_reads_after_open_and_retries_racing_append :: proc(t: ^testing.T) {
	for step in ([?]storage.Step{.Open, .Write}) {
		w: folders.Workspace
		defer folders.teardown(&w)
		if !setup(t, &w) || !ok(t, storage.write_private(nil, w.ignore, bytes("prior\n"), A())) do return
		inject := Race{w = &w, when_ = step, text = "foreign"}
		w.fake_sys.fault, w.fake_sys.fault_data = race_append, &inject
		g: folder.Gitignore
		defer folder.close_ignore(&w.sys, &g, A())
		if !ok(t, folder.ignore_folder(&w.sys, w.rt.opts.path, NAME, &g, A())) do return
		if step == .Open {
			read(t, w.ignore, "prior\nforeign\nprivate/\n")
		} else {
			read(t, w.ignore, "prior\nforeignprivate/\nprivate/\n")
			expect_error(t, folder.undo_ignore(&w.sys, &g, A()), "manual cleanup needed")
			read(t, w.ignore, "prior\nforeignprivate/\nprivate/\n")
		}
	}
}

@(test)
gitignore_undo_keeps_foreign_appends_and_replacements :: proc(t: ^testing.T) {
	for replace in ([?]bool{false, true}) {
		w: folders.Workspace
		defer folders.teardown(&w)
		if !setup(t, &w) do return
		g: folder.Gitignore
		defer folder.close_ignore(&w.sys, &g, A())
		if !ok(t, folder.ignore_folder(&w.sys, w.rt.opts.path, NAME, &g, A())) do return
		if replace {
			_, e := storage.replace_file(&w.sys, w.ignore, bytes("foreign\n"), A())
			if !ok(t, e) do return
		} else if !ok(t, append_foreign(w.ignore, "foreign\n")) {
			return
		}
		expect_error(t, folder.undo_ignore(&w.sys, &g, A()), "file changed concurrently")
		read(t, w.ignore, "foreign\n" if replace else "private/\nforeign\n")
	}
}

@(test)
gitignore_undo_avoids_destructive_operations_after_inspection :: proc(t: ^testing.T) {
	for step in ([?]storage.Step{.Truncate, .Remove}) {
		w: folders.Workspace
		defer folders.teardown(&w)
		if !setup(t, &w) do return
		base := "prior\n" if step == .Truncate else ""
		if base != "" && !ok(t, storage.write_private(nil, w.ignore, bytes(base), A())) do return
		g: folder.Gitignore
		defer folder.close_ignore(&w.sys, &g, A())
		if !ok(t, folder.ignore_folder(&w.sys, w.rt.opts.path, NAME, &g, A())) do return
		inject := Race{w = &w, when_ = step, text = "foreign\n"}
		w.fake_sys.fault, w.fake_sys.fault_data = race_append, &inject
		expect_error(t, folder.undo_ignore(&w.sys, &g, A()), "manual cleanup needed")
		testing.expect_value(t, inject.seen, 0)
		read(t, w.ignore, "prior\nprivate/\n" if base != "" else "private/\n")
	}
}

@(test)
gitignore_preserves_zero_and_partial_writes_without_destructive_rollback :: proc(t: ^testing.T) {
	when ODIN_OS == .Darwin || ODIN_OS == .Linux {
		for limit in ([?]string{"0", "3"}) {
			for file in ([?]string{"existing", "new"}) do owner_case(t, {"partial", limit, file})
		}
	}
}

deny_ignore_append :: proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
	attempt := (^Race)(data)
	if step == .Open && path == attempt.w.ignore {
		attempt.seen += 1
		// Let the initial read succeed and deny opening the same file for writing.
		if attempt.seen == 2 do return 13
	}
	return 0
}

@(test)
gitignore_read_only_file_without_entry_reports_write_error :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !setup(t, &w) || !ok(t, storage.write_private(nil, w.ignore, bytes("other/\n"), A())) do return
	make_read_only(t, w.ignore)
	attempt := Race{w = &w}
	w.fake_sys.fault, w.fake_sys.fault_data = deny_ignore_append, &attempt
	g: folder.Gitignore
	defer folder.close_ignore(&w.sys, &g, A())
	expect_error(t, folder.ignore_folder(&w.sys, w.rt.opts.path, NAME, &g, A()), "write .gitignore")
	testing.expect(t, !g.changed)
	read(t, w.ignore, "other/\n")
}
