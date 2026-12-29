#+test
package parity_folder

import "core:os"
import "core:testing"

import "../../../src/folder"
import "../../../src/storage"
import "../../fixture/folders"

Replacement :: enum { File, Symlink, Directory }
Replacement_Time :: enum { After_Detach, At_Remove, During_Attach }

Mountpoint_Edit :: struct {
	w: ^folders.Workspace,
	t: ^testing.T,
	old: string,
	kind: Replacement,
	changed: bool,
}

replace_mountpoint :: proc(edit: ^Mountpoint_Edit) -> bool {
	w, t := edit.w, edit.t
	// Keep the old directory linked so its inode cannot be reused by the replacement.
	if !testing.expect(t, os.rename(w.point, edit.old) == nil) do return false
	switch edit.kind {
	case .File: edit.changed = ok(t, storage.write_private(nil, w.point, bytes("foreign file\n"), A()))
	case .Symlink: edit.changed = symlink(t, edit.old, w.point)
	case .Directory: edit.changed = ok(t, storage.make_dir(nil, w.point, A()))
	}
	return edit.changed
}

replace_while_mounting :: proc(data: rawptr, op: string) {
	if op == "mount" do replace_mountpoint((^Mountpoint_Edit)(data))
}

replace_at_remove :: proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
	edit := (^Mountpoint_Edit)(data)
	if step == .Remove && path == edit.w.point && !replace_mountpoint(edit) do return 5
	return 0
}

@(test)
mountpoint_cleanup_preserves_replacements :: proc(t: ^testing.T) {
	for timing in Replacement_Time {
		for kind in Replacement do replacement_case(t, timing, kind)
	}
}

replacement_case :: proc(t: ^testing.T, timing: Replacement_Time, kind: Replacement) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !add(t, &w) do return
	old, ae := storage.join_path(w.root, "old-mountpoint", A())
	if !testing.expect(t, ae == nil) do return
	defer delete(old, A())
	edit := Mountpoint_Edit{w = &w, t = t, old = old, kind = kind}
	hold: folder.Hold
	defer folder.destroy_hold(&w.host, &hold)
	if timing == .During_Attach {
		w.backend.hook, w.backend.hook_ctx = replace_while_mounting, &edit
		w.backend.fail = {.Mount_After_Attach}
		expect_error(t, folder.open_folder(&w.host, NAME, &hold), "attach failed after mounting", 13)
	} else {
		if !ok(t, folder.open_folder(&w.host, NAME, &hold)) || !ok(t, folder.lock(&w.host, NAME)) do return
		if timing == .After_Detach {
			replace_mountpoint(&edit)
		} else {
			w.fake_sys.fault, w.fake_sys.fault_data = replace_at_remove, &edit
		}
		mounted, err := folder.close_folder(&w.host, &hold)
		ok(t, err)
		testing.expect(t, !mounted)
	}
	if !testing.expect(t, edit.changed) do return
	testing.expect(t, !folders.is_mounted(&w.backend, w.point))
	info, err := storage.lstat(nil, w.point, A())
	if !ok(t, err) do return
	switch kind {
	case .File: read(t, w.point, "foreign file\n")
	case .Symlink: testing.expect_value(t, info.kind, .Symlink)
	case .Directory: testing.expect_value(t, info.kind, .Directory)
	}
	exists(t, old, true)
}

@(test)
failed_attachment_preserves_preexisting_mountpoint :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !add(t, &w) || !ok(t, storage.make_dir(nil, w.point, A())) do return
	w.backend.fail = {.Mount_After_Attach}
	hold: folder.Hold
	defer folder.destroy_hold(&w.host, &hold)
	expect_error(t, folder.open_folder(&w.host, NAME, &hold), "attach failed after mounting", 13)
	testing.expect(t, !folders.is_mounted(&w.backend, w.point))
	exists(t, w.point, true)
}

@(test)
held_mountpoint_with_new_contents_survives_cleanup :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !add(t, &w) do return
	hold: folder.Hold
	defer folder.destroy_hold(&w.host, &hold)
	if !ok(t, folder.open_folder(&w.host, NAME, &hold)) || !ok(t, folder.lock(&w.host, NAME)) do return
	file, ae := storage.join_path(w.point, "foreign.txt", A())
	if !testing.expect(t, ae == nil) do return
	defer delete(file, A())
	if !ok(t, storage.write_private(nil, file, bytes("new contents\n"), A())) do return
	_, err := folder.close_folder(&w.host, &hold)
	ok(t, err)
	read(t, file, "new contents\n")
}

@(test)
close_after_failed_detach_keeps_mountpoint :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !add(t, &w) do return
	hold: folder.Hold
	defer folder.destroy_hold(&w.host, &hold)
	if !ok(t, folder.open_folder(&w.host, NAME, &hold)) do return
	testing.expect(t, hold.created)

	w.backend.fail = {.Unmount}
	mounted, err := folder.close_folder(&w.host, &hold)
	expect_error(t, err, "folder unmount failed for private; close files in the folder and retry folder lock: device busy", 13)
	testing.expect(t, mounted && folders.is_mounted(&w.backend, w.point))
	exists(t, w.point, true)

	w.backend.fail = {}
	detached, retry := folder.close_folder(&w.host, &hold)
	if !ok(t, retry) do return
	testing.expect(t, detached && !folders.is_mounted(&w.backend, w.point))
	exists(t, w.point, false)
}

Mountpoint_Stat_Fault :: struct {
	point: string,
	created, failed: bool,
}

fail_mountpoint_identity :: proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
	f := (^Mountpoint_Stat_Fault)(data)
	if path != f.point do return 0
	if step == .Make_Dir do f.created = true
	if step == .Lstat && f.created && !f.failed {
		f.failed = true
		return 5
	}
	return 0
}

@(test)
mountpoint_without_identity_is_kept :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !add(t, &w) do return
	exists(t, w.point, false)
	f := Mountpoint_Stat_Fault{point = w.point}
	w.fake_sys.fault, w.fake_sys.fault_data = fail_mountpoint_identity, &f
	hold: folder.Hold
	defer folder.destroy_hold(&w.host, &hold)
	expect_error(t, folder.open_folder(&w.host, NAME, &hold), "stat created folder mountpoint", 11)
	testing.expect(t, f.created && f.failed)
	testing.expect_value(t, w.backend.mounts, 0)
	testing.expect(t, !hold.created && !hold.armed)
	info, err := storage.lstat(nil, w.point, A())
	if ok(t, err) do testing.expect_value(t, info.kind, .Directory)
}
