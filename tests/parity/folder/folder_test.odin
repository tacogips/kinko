#+test
package parity_folder

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"

import "../../../src/fault"
import "../../../src/folder"
import "../../../src/session"
import "../../../src/storage"
import "../../fixture/folders"

@(test)
folder_status_omits_blank_backend_detail :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !setup(t, &w) || !ok(t, folder.add(&w.host, NAME)) do return
	out := strings.builder_make(A())
	defer strings.builder_destroy(&out)
	w.rt.stdout.stream = strings.to_stream(&out)
	w.host.deps.backend.status = proc(_: rawptr, _: ^folder.Target, _: mem.Allocator) -> (folder.Mount_Status, fault.Error) {
		return {detail = " \t "}, {}
	}
	if !ok(t, folder.status(&w.host, NAME)) do return
	testing.expect_value(t, strings.to_string(out), "private\tlocked\n")
}

@(test)
TestFolderAddRegistersEncryptedConfigAndGitignore :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !setup(t, &w) do return
	out := strings.builder_make(A())
	defer strings.builder_destroy(&out)
	w.rt.stdout.stream = strings.to_stream(&out)
	if !ok(t, folder.add(&w.host, NAME)) do return
	testing.expect_value(t, strings.to_string(out), "folder added: private\n")
	testing.expect_value(t, w.backend.ensures, 1)
	records, e := folders.read_records(&w, A())
	defer folder.destroy_records(&records)
	if !ok(t, e) || !testing.expect_value(t, len(records.items), 1) do return
	r := records.items[0]
	testing.expect_value(t, r.name, NAME)
	testing.expect_value(t, r.path, w.rt.opts.path)
	testing.expect_value(t, r.profile, "default")
	testing.expect_value(t, r.backend, folder.BACKEND_NAME)
	testing.expect_value(t, r.folder_id, string(w.id[:]))
	data, err := storage.read_file(nil, w.config, A())
	defer delete(data, A())
	if ok(t, err) do testing.expect(t, !strings.contains(string(data), "folders.v1") && !strings.contains(string(data), w.rt.opts.path))
	read(t, w.ignore, "private/\n")
	meta, ae := storage.join_path(w.storage_dir, "meta.json", A())
	if !testing.expect(t, ae == nil) do return
	defer delete(meta, A())
	expected: [512]byte
	want := fmt.bprintf(expected[:], "{{\n  \"format_version\": 1,\n  \"backend\": \"%s\",\n  \"folder_id\": \"%s\",\n  \"created_at\": \"2026-01-01T00:00:00.75Z\",\n  \"updated_at\": \"2026-01-01T00:00:00.75Z\"\n}}\n", r.backend, r.folder_id)
	read(t, meta, want)
	mode(t, meta, transmute(os.Permissions)u32(0o600))
	mode(t, w.storage_dir, transmute(os.Permissions)u32(0o700))
}

@(test)
TestFolderAddDoesNotPersistRecordWhenGitignoreUpdateFails :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !setup(t, &w) || !ok(t, storage.make_dir(nil, w.ignore, A())) do return
	expect_error(t, folder.add(&w.host, NAME), "read .gitignore")
	testing.expect_value(t, w.backend.ensures, 0)
	check_records(t, &w, 0)
	exists(t, w.storage_dir, false)
}

@(test)
TestFolderAddRestoresGitignoreWhenConfigSaveFails :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !setup(t, &w) || !ok(t, storage.write_private(nil, w.ignore, bytes("old pattern"), A())) do return
	when ODIN_OS != .Windows do testing.expect(t, os.chmod(w.ignore, transmute(os.Permissions)u32(0o640)) == nil)
	w.fake_sys.fault = save_hook
	err := folder.add(&w.host, NAME)
	testing.expect(t, strings.contains(err.text, "write encrypted folder config"))
	expect_error(t, err, "manual cleanup needed")
	read(t, w.ignore, "old pattern\nprivate/\n")
	mode(t, w.ignore, transmute(os.Permissions)u32(0o640))
	check_records(t, &w, 0)
	exists(t, w.storage_dir, false)
}

@(test)
TestFolderAddPreservesExistingGitignoreMode :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !setup(t, &w) || !ok(t, storage.write_private(nil, w.ignore, bytes("x"), A())) do return
	when ODIN_OS != .Windows do testing.expect(t, os.chmod(w.ignore, transmute(os.Permissions)u32(0o644)) == nil)
	if !ok(t, folder.add(&w.host, NAME)) do return
	read(t, w.ignore, "x\nprivate/\n")
	mode(t, w.ignore, transmute(os.Permissions)u32(0o644))
}

@(test)
TestFolderAddRemovesNewGitignoreWhenConfigSaveFails :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !setup(t, &w) do return
	w.fake_sys.fault = save_hook
	err := folder.add(&w.host, NAME)
	testing.expect(t, strings.contains(err.text, "write encrypted folder config"))
	expect_error(t, err, "manual cleanup needed")
	read(t, w.ignore, "private/\n")
	exists(t, w.storage_dir, false)
	check_records(t, &w, 0)
}

@(test)
TestFolderAddPreservesPreexistingStorageWhenRegistrationFails :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !setup(t, &w) || !ok(t, folder.ensure_storage(&w.sys, w.rt.opts.data_dir, &w.record, A())) do return
	stored, ae := storage.join_path(w.storage_dir, "keep", A())
	if !testing.expect(t, ae == nil) do return
	defer delete(stored, A())
	if !ok(t, storage.write_private(nil, stored, bytes("existing data"), A())) do return
	w.fake_sys.fault = save_hook
	expect_error(t, folder.add(&w.host, NAME), "write encrypted folder config")
	read(t, stored, "existing data")
	check_records(t, &w, 0)
}

@(test)
TestFolderAddRejectsSymlinkedStorageDirectory :: proc(t: ^testing.T) {
	storage_link_case(t, .Registration)
}

@(test)
TestFolderAddRejectsSymlinkedStorageRoot :: proc(t: ^testing.T) {
	root_link_case(t, false)
}

@(test)
TestCleanupFolderStorageDoesNotFollowSymlinkedStorageRoot :: proc(t: ^testing.T) {
	root_link_case(t, true)
}

@(test)
TestFolderStorageMetadataRejectsSymlinkedStorageDirectory :: proc(t: ^testing.T) {
	storage_link_case(t, .Metadata)
}

@(test)
TestFolderAddRejectsSymlinkedGitignoreWithoutWritingTarget :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !setup(t, &w) do return
	other, ae := storage.join_path(w.root, "elsewhere", A())
	if !testing.expect(t, ae == nil) do return
	defer delete(other, A())
	if !ok(t, storage.write_private(nil, other, bytes("unrelated\n"), A())) || !symlink(t, other, w.ignore) do return
	expect_error(t, folder.add(&w.host, NAME), ".gitignore must not be a symlink")
	read(t, other, "unrelated\n")
	check_records(t, &w, 0)
	exists(t, w.storage_dir, false)
}

@(test)
TestFolderGitignoreEscapesPatternNames :: proc(t: ^testing.T) {
	for entry in ([?][2]string{{"x*y", "x\\*y/"}, {"a?b", "a\\?b/"}, {"[box]", "\\[box\\]/"},
		{"#p", "\\#p/"}, {"!p", "\\!p/"}, {"a!b#[q]", "a!b#\\[q\\]/"}}) {
		w: folders.Workspace
		defer folders.teardown(&w)
		if !setup(t, &w) do return
		g: folder.Gitignore
		defer folder.close_ignore(&w.sys, &g, A())
		if !ok(t, folder.ignore_folder(&w.sys, w.rt.opts.path, entry[0], &g, A())) do return
		line: [64]byte
		read(t, w.ignore, fmt.bprintf(line[:], "%s\n", entry[1]))
		folder.close_ignore(&w.sys, &g, A())
		ok(t, folder.ignore_folder(&w.sys, w.rt.opts.path, entry[0], &g, A()))
		testing.expect(t, !g.changed)
	}
}

@(test)
TestFolderGitignoreDoesNotTreatCommentsOrNegationsAsIgnored :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !setup(t, &w) || !ok(t, storage.write_private(nil, w.ignore, bytes("# private/\n!private/\n"), A())) do return
	g: folder.Gitignore
	defer folder.close_ignore(&w.sys, &g, A())
	ok(t, folder.ignore_folder(&w.sys, w.rt.opts.path, NAME, &g, A()))
	testing.expect(t, g.changed)
	read(t, w.ignore, "# private/\n!private/\nprivate/\n")
}

@(test)
TestFolderBackendCommandRedactsSecretStdinFromErrors :: proc(t: ^testing.T) {
	when ODIN_OS == .Darwin || ODIN_OS == .Linux {
		out, err := folder.run_command("/bin/sh", {"-c", "cat >&2; exit 1"}, "supersecret\n", A(), A())
		defer delete(out, A())
		expect_exact_error(t, err, "/bin/sh failed: exit status 1: [redacted]")
	} else {
		skip_case("requires a POSIX shell")
	}
}

@(test)
TestFolderRejectsUnsafeNames :: proc(t: ^testing.T) {
	for name in ([?]string{"", ".", "..", "-x", "/absolute", "a/b", "a\\b", " padded", "a\x7fb", "a\u0085b", "x\u00a0"}) {
		expect_error(t, folder.check_name(name, A()), "folder")
	}
	ok(t, folder.check_name("with space", A()))
	ok(t, folder.check_name("x\u200b", A()))
}

@(test)
TestFolderUnlockPathStatusAndLockUseBackend :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !add(t, &w) do return
	out := strings.builder_make(A())
	defer strings.builder_destroy(&out)
	w.rt.stdout.stream = strings.to_stream(&out)
	expect_error(t, folder.path(&w.host, NAME), "not mounted", 11)
	h: folder.Hold
	defer folder.destroy_hold(&w.host, &h)
	if !ok(t, folder.open_folder(&w.host, NAME, &h)) do return
	ok(t, folder.path(&w.host, NAME))
	ok(t, folder.status(&w.host, NAME))
	ok(t, folder.lock(&w.host, NAME))
	buffer: [4096]byte
	want := fmt.bprintf(buffer[:], "%s\nprivate\tmounted\tmounted\nfolder locked: private\n", w.point)
	testing.expect_value(t, strings.to_string(out), want)
	testing.expect_value(t, w.backend.unmounts, 1)
	closed, err := folder.close_folder(&w.host, &h)
	ok(t, err)
	testing.expect(t, !closed)
}

@(test)
TestFolderUnlockSoftUnmountsOnOwnerExitByDefault :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !add(t, &w) do return
	out := strings.builder_make(A())
	defer strings.builder_destroy(&out)
	w.rt.stdout.stream = strings.to_stream(&out)
	sync.sema_post(&w.exit.release)
	ok(t, folder.unlock(&w.host, NAME))
	testing.expect_value(t, w.backend.mounts, 1)
	testing.expect_value(t, w.backend.unmounts, 1)
	testing.expect(t, strings.contains(strings.to_string(out), "holding folder unlock"))
	testing.expect(t, strings.contains(strings.to_string(out), "folder locked: private\n"))
	exists(t, w.point, false)
}

@(test)
TestFolderUnlockDoesNotEnsureBackendStorage :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !add(t, &w) do return
	w.backend.fail = {.Ensure}
	sync.sema_post(&w.exit.release)
	ok(t, folder.unlock(&w.host, NAME))
	testing.expect_value(t, w.backend.ensures, 1)
	testing.expect_value(t, w.backend.mounts, 1)
	testing.expect_value(t, w.backend.unmounts, 1)
}

@(test)
TestFolderUnlockPreservesPreexistingEmptyMountpoint :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !add(t, &w) || !ok(t, storage.make_dir(nil, w.point, A())) do return
	sync.sema_post(&w.exit.release)
	ok(t, folder.unlock(&w.host, NAME))
	exists(t, w.point, true)
}

@(test)
TestFolderLockPreservesMountpointDirectory :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !add(t, &w) || !ok(t, storage.make_dir(nil, w.point, A())) ||
		!ok(t, folders.set_mounted(&w.backend, w.point, true)) { return }
	ok(t, folder.lock(&w.host, NAME))
	exists(t, w.point, true)
	testing.expect_value(t, w.backend.unmounts, 1)
}

@(test)
TestFolderLockReportsUnmountGuidance :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !add(t, &w) || !ok(t, folders.set_mounted(&w.backend, w.point, true)) do return
	w.backend.fail = {.Unmount}
	expect_error(t, folder.lock(&w.host, NAME), "folder unmount failed for private; close files in the folder and retry folder lock: device busy", 13)
}

@(test)
TestFolderUnlockRejectsSymlinkedStorageBeforeBackendAccess :: proc(t: ^testing.T) {
	storage_link_case(t, .Unlock)
}

@(test)
TestFolderUnlockRequiresUnlockedSession :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !add(t, &w) || !ok(t, session.lock(&w.env, w.rt.opts.data_dir, nil)) do return
	h: folder.Hold
	defer folder.destroy_hold(&w.host, &h)
	expect_error(t, folder.open_folder(&w.host, NAME, &h), "locked", 13)
	testing.expect_value(t, w.backend.mounts, 0)
}

@(test)
TestFolderLockRequiresUnlockedSessionBeforeUnmount :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !add(t, &w) || !ok(t, folders.set_mounted(&w.backend, w.point, true)) ||
	   !ok(t, session.lock(&w.env, w.rt.opts.data_dir, nil)) { return }
	expect_error(t, folder.lock(&w.host, NAME), "locked", 13)
	testing.expect_value(t, w.backend.unmounts, 0)
}

@(test)
TestFolderUnlockKeepsMountAfterKinkoLockUntilOwnerExit :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !add(t, &w) do return
	h: folder.Hold
	defer folder.destroy_hold(&w.host, &h)
	if !ok(t, folder.open_folder(&w.host, NAME, &h)) ||
	   !ok(t, session.lock(&w.env, w.rt.opts.data_dir, nil)) { return }
	testing.expect(t, folders.is_mounted(&w.backend, w.point))
	testing.expect_value(t, w.backend.unmounts, 0)
	mounted, err := folder.close_folder(&w.host, &h)
	ok(t, err)
	testing.expect(t, mounted)
	testing.expect_value(t, w.backend.unmounts, 1)
}

@(test)
TestFolderUnlockRejectsNonEmptyMountpoint :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !add(t, &w) || !ok(t, storage.make_dir(nil, w.point, A())) do return
	file, ae := storage.join_path(w.point, "ordinary-file", A())
	if !testing.expect(t, ae == nil) do return
	defer delete(file, A())
	if !ok(t, storage.write_private(nil, file, bytes("preserve"), A())) do return
	h: folder.Hold
	defer folder.destroy_hold(&w.host, &h)
	expect_error(t, folder.open_folder(&w.host, NAME, &h), "folder mountpoint is not empty", 11)
	testing.expect_value(t, w.backend.mounts, 0)
	read(t, file, "preserve")
}

@(test)
folder_child_reports_output_limit_and_early_stdin_close :: proc(t: ^testing.T) {
	when ODIN_OS == .Darwin || ODIN_OS == .Linux {
		output, err := folder.run_command("/usr/bin/yes", {}, "", A(), A())
		defer delete(output, A())
		expect_exact_error(t, err, "/usr/bin/yes failed: output too large")
		large_input, ae := make([]byte, 256 << 10, A())
		if !testing.expect(t, ae == nil) do return
		defer delete(large_input, A())
		out, early := folder.run_command("/bin/sh", {"-c", "exec 0<&-; exit 7"}, string(large_input), A(), A())
		defer delete(out, A())
		expect_exact_error(t, early, "/bin/sh failed: exit status 7")
	}
}
