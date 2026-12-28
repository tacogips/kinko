#+test
package parity_folder

import "core:crypto"
import "core:strings"
import "core:testing"

import "../../../src/app"
import archive "../../../src/archive"
import "../../../src/fault"
import "../../../src/folder"
import "../../../src/storage"
import "../../../src/vault"
import "../../fixture"
import "../../fixture/folders"

@(test)
archived_folder_record_survives_without_image_storage :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !add(t, &w) do return
	dest, ae := storage.join_path(w.root, "backup", A())
	if !testing.expect(t, ae == nil) do return
	defer delete(dest, A())
	out := strings.builder_make(A())
	defer strings.builder_destroy(&out)
	rt := app.Runtime{opts = w.rt.opts, stdout = {stream = strings.to_stream(&out)}}
	script := fixture.Script{bytes = folders.PASSWORD + "\n"}
	fixture.script_input(&script, &rt.stdin)
	h := archive.Host{rt = &rt, sys = &w.sys, backing = A()}
	if !ok(t, archive.backup(&h, {destination = dest, password = {stdin = true, fd = -1}})) do return
	path := strings.trim_suffix(strings.trim_prefix(strings.to_string(out), "backup written: "), "\n")
	data, e := storage.read_file(nil, path, A())
	if !ok(t, e) do return
	defer delete(data, A())
	z, err := archive.read_zip(data, folders.PASSWORD, A())
	defer archive.destroy_zip(&z)
	if !ok(t, err) do return
	for entry in z.entries {
		testing.expect(t, !strings.has_prefix(entry.name, "kinko-backup/folders/"))
	}

	copy_dir, ce := storage.join_path(w.root, "restored", A())
	if !testing.expect(t, ce == nil) do return
	defer delete(copy_dir, A())
	cfg_path, cp := storage.join_path(w.root, "restored.toml", A())
	if !testing.expect(t, cp == nil) do return
	defer delete(cfg_path, A())
	rt.opts.data_dir, rt.opts.config_path = copy_dir, cfg_path
	rt.stdout = {}
	script = {bytes = folders.PASSWORD + "\n"}
	fixture.script_input(&script, &rt.stdin)
	if !ok(t, archive.restore(&h, {archive = path, password = {stdin = true, fd = -1}})) do return
	meta, me := vault.load_meta(&w.sys, copy_dir, A())
	defer vault.destroy_meta(&meta)
	if !ok(t, me) do return
	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	if !ok(t, vault.unwrap_dek(&meta, folders.PASSWORD, &dek, A())) do return
	cfg, cfg_err := vault.load_config(&w.sys, copy_dir, &dek, A())
	defer vault.destroy_config(&cfg)
	if !ok(t, cfg_err) do return
	records, re := folder.load_records(&cfg, A())
	defer folder.destroy_records(&records)
	if !ok(t, re) || !testing.expect_value(t, len(records.items), 1) do return
	r := &records.items[0]
	testing.expect_value(t, r.name, folders.NAME)
	testing.expect_value(t, r.path, w.rt.opts.path)
	testing.expect_value(t, r.folder_id, string(w.id[:]))
	exists_, se := folder.storage_exists(&w.sys, copy_dir, r, A())
	if ok(t, se) do testing.expect(t, !exists_)
}

@(test)
mount_guard_checks_other_scopes_and_propagates_backend_failure :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !setup(t, &w) || !ok(t, folder.add(&w.host, NAME)) do return
	w.rt.opts.profile = "different-profile"
	if !ok(t, folder.add(&w.host, "elsewhere")) do return
	records, err := folders.read_records(&w, A())
	defer folder.destroy_records(&records)
	if !ok(t, err) || !testing.expect_value(t, len(records.items), 2) do return
	back := &w.host.deps
	ok(t, folder.ensure_none_mounted(back, &w.sys, w.rt.opts.data_dir, &records, A(), A()))
	if !ok(t, folders.set_mounted(&w.backend, w.point, true)) do return
	expect_error(t, folder.ensure_none_mounted(back, &w.sys, w.rt.opts.data_dir, &records, A(), A()), "refusing explosion: folder is mounted: private")
	w.backend.fail = {.Status}
	expect_error(t, folder.ensure_none_mounted(back, &w.sys, w.rt.opts.data_dir, &records, A(), A()), "check folder mount status for private: status failed")
}

unsynced :: proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
	seen := (^bool)(data)
	if step == .Rename && strings.has_suffix(path, storage.CONFIG_FILE) do seen^ = true
	if step == .Sync_Dir && seen^ do return 5
	return 0
}

@(test)
retains_storage_after_config_replaced_but_unsynced :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !setup(t, &w) do return
	replaced := false
	w.fake_sys.fault, w.fake_sys.fault_data = unsynced, &replaced
	expect_error(t, folder.add(&w.host, NAME), "write encrypted folder config", 13)
	w.fake_sys.fault = nil
	check_records(t, &w, 1)
	exists(t, w.storage_dir, true)
	read(t, w.ignore, "private/\n")
	replaced = false
	w.fake_sys.fault = unsynced
	expect_error(t, folder.remove(&w.host, {name = NAME, yes = true}), "write encrypted folder config", 13)
	w.fake_sys.fault = nil
	check_records(t, &w, 0)
	exists(t, w.storage_dir, true)
}

@(test)
failed_mount_that_attached_gets_detached :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !add(t, &w) do return
	w.backend.fail = {.Mount_After_Attach}
	h: folder.Hold
	defer folder.destroy_hold(&w.host, &h)
	expect_error(t, folder.open_folder(&w.host, NAME, &h), "attach failed after mounting", 13)
	testing.expect(t, !folders.is_mounted(&w.backend, w.point))
	testing.expect(t, !w.exit.armed)
	testing.expect_value(t, w.backend.unmounts, 1)
	exists(t, w.point, false)
}

@(test)
owner_timeout_keeps_mount_and_reports_contention :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !add(t, &w) do return
	h: folder.Hold
	defer folder.destroy_hold(&w.host, &h)
	if !ok(t, folder.open_folder(&w.host, NAME, &h)) do return
	lock: storage.Lock
	defer storage.release_lock(&lock)
	if !ok(t, storage.acquire_lock(&w.sys, w.lifecycle, &lock, A())) do return
	_, e := folder.close_folder(&w.host, &h)
	expect_error(t, e, "folder lifecycle in progress", 12)
	testing.expect_value(t, w.fake_sys.pauses, 50)
	testing.expect(t, folders.is_mounted(&w.backend, w.point))
	exists(t, w.point, true)
}

@(test)
folder_add_refuses_invalid_utf8 :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !setup(t, &w) do return
	expect_error(t, folder.add(&w.host, "bad\xffname"), "invalid folder name", 11)
	check_records(t, &w, 0)
}

@(test)
whole_plist_and_entity_validation :: proc(t: ^testing.T) {
	expect_mount(t, "/fixture-volumes/a&b", "<key>mount-point</key><string>/fixture-volumes/a&amp;b</string>", true)
	expect_mount(t, "/fixture-volumes/ab", "<key>mount-point</key><string>/fixture-volumes/a&#x62;</string>", true)
	expect_mount(t, "/fixture-volumes/a", "<key>mount-point</key><integer>1</integer><string>/fixture-volumes/a</string>", false)
	for entity in ([?]string{"&foo;", "&nbsp;"}) {
		payload, ae := strings.concatenate({PLIST_HEAD, "<key>mount-point</key><string>/fixture-volumes/a</string><key>other</key><string>", entity, "</string>", PLIST_TAIL}, A())
		if !testing.expect(t, ae == nil) do return
		defer delete(payload, A())
		_, err := folder.listed_mount(nil, bytes(payload), "/fixture-volumes/a", A())
		expect_error(t, err, "parse hdiutil plist")
	}
}

create_mountpoint_race :: proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
	w := (^folders.Workspace)(data)
	if step == .Make_Dir && path == w.point {
		err := storage.make_dir(nil, path, A())
		defer fault.destroy(&err)
		if err.kind != .None do return 5
	}
	return 0
}

@(test)
owner_preserves_mountpoint_created_by_another_process :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !add(t, &w) do return
	w.fake_sys.fault, w.fake_sys.fault_data = create_mountpoint_race, &w
	h: folder.Hold
	defer folder.destroy_hold(&w.host, &h)
	if !ok(t, folder.open_folder(&w.host, NAME, &h)) do return
	testing.expect(t, !h.created)
	_, e := folder.close_folder(&w.host, &h)
	ok(t, e)
	exists(t, w.point, true)
}
