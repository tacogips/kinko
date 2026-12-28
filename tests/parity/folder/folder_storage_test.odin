#+test
package parity_folder

import "core:testing"

import "../../../src/folder"
import "../../../src/gostd"
import "../../../src/storage"
import "../../fixture/folders"

Storage_Link :: enum { Registration, Metadata, Unlock }

storage_link_case :: proc(t: ^testing.T, which: Storage_Link) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !setup(t, &w) do return
	if which == .Unlock && !ok(t, folder.add(&w.host, NAME)) do return
	if which == .Unlock && !ok(t, storage.remove_tree(nil, w.storage_dir, A())) do return
	root, ae := storage.join_path(w.rt.opts.data_dir, folder.FOLDER_ROOT, A())
	if !testing.expect(t, ae == nil) do return
	defer delete(root, A())
	if !ok(t, storage.make_dirs(nil, root, A())) || !symlink(t, w.rt.opts.path, w.storage_dir) do return
	switch which {
	case .Registration:
		expect_error(t, folder.add(&w.host, NAME), "folder storage path must not be a symlink")
		check_records(t, &w, 0)
	case .Metadata:
		expect_error(t, folder.write_metadata(&w.sys, w.rt.opts.data_dir, &w.record, A()), "folder storage path must not be a symlink")
	case .Unlock:
		h: folder.Hold
		defer folder.destroy_hold(&w.host, &h)
		expect_error(t, folder.open_folder(&w.host, NAME, &h), "folder storage path must not be a symlink")
		testing.expect_value(t, w.backend.statuses, 0)
		testing.expect_value(t, w.backend.mounts, 0)
	}
}

root_link_case :: proc(t: ^testing.T, removal: bool) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !setup(t, &w) do return
	root, ae := storage.join_path(w.rt.opts.data_dir, folder.FOLDER_ROOT, A())
	if !testing.expect(t, ae == nil) do return
	defer delete(root, A())
	child, ce := storage.join_path(w.rt.opts.path, w.record.folder_id, A())
	if !testing.expect(t, ce == nil) do return
	defer delete(child, A())
	if !ok(t, storage.make_dir(nil, child, A())) || !symlink(t, w.rt.opts.path, root) do return
	if removal {
		expect_error(t, folder.remove_storage(&w.sys, w.rt.opts.data_dir, &w.record, A()), "folder storage root must not be a symlink")
	} else {
		expect_error(t, folder.add(&w.host, NAME), "folder storage root must not be a symlink")
	}
	exists(t, child, true)
}

@(test)
TestFolderStorageRejectsInvalidFolderIDBeforeCreatingRoot :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !setup(t, &w) do return
	record := w.record
	record.folder_id = "../escape"
	present, e := folder.storage_exists(&w.sys, w.rt.opts.data_dir, &record, A())
	testing.expect(t, !present)
	expect_error(t, e, "folder storage id must")
	expect_error(t, folder.ensure_storage(&w.sys, w.rt.opts.data_dir, &record, A()), "folder storage id must")
	root, ae := storage.join_path(w.rt.opts.data_dir, folder.FOLDER_ROOT, A())
	if !testing.expect(t, ae == nil) do return
	defer delete(root, A())
	exists(t, root, false)
}

@(test)
TestFolderUnlockRejectsInvalidStorageIDBeforeBackendAccess :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !setup(t, &w) do return
	buf: [4096]byte
	out := gostd.Json_Out{buffer = buf[:]}
	gostd.json_append_raw(&out, `{"folders":[{"name":"private","profile":"default","path":`)
	gostd.json_append_string(&out, w.rt.opts.path)
	gostd.json_append_raw(&out, `,"folder_id":".."}]}`)
	set_config(t, &w, string(buf[:out.used]))
	h: folder.Hold
	defer folder.destroy_hold(&w.host, &h)
	expect_error(t, folder.open_folder(&w.host, NAME, &h), "folder storage id must", 12)
	testing.expect_value(t, w.backend.mounts, 0)
	testing.expect_value(t, w.backend.statuses, 0)
}

@(test)
TestFolderUnlockRejectsMissingStorageBeforeBackendAccess :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !add(t, &w) || !ok(t, storage.remove_tree(nil, w.storage_dir, A())) do return
	h: folder.Hold
	defer folder.destroy_hold(&w.host, &h)
	expect_error(t, folder.open_folder(&w.host, NAME, &h), "folder storage path does not exist", 13)
	testing.expect_value(t, w.backend.mounts, 0)
	testing.expect_value(t, w.backend.statuses, 0)
}

@(test)
TestFolderStorageMetadataRejectsSymlinkedMetadataFile :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !setup(t, &w) || !ok(t, folder.ensure_storage(&w.sys, w.rt.opts.data_dir, &w.record, A())) do return
	meta, ae := storage.join_path(w.storage_dir, "meta.json", A())
	if !testing.expect(t, ae == nil) do return
	defer delete(meta, A())
	if !ok(t, storage.write_private(nil, w.ignore, bytes("untouched"), A())) || !symlink(t, w.ignore, meta) do return
	expect_error(t, folder.write_metadata(&w.sys, w.rt.opts.data_dir, &w.record, A()), "folder storage metadata must not be a symlink")
	read(t, w.ignore, "untouched")
}
