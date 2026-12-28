#+test
package parity_folder

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"

import "../../../src/admin"
import "../../../src/app"
import "../../../src/fault"
import "../../../src/folder"
import "../../../src/gostd"
import "../../../src/storage"
import "../../../src/vault"
import "../../fixture"
import "../../fixture/folders"

Purge_Race :: struct {
	w: ^folders.Workspace,
	script: ^fixture.Script,
	t: ^testing.T,
	hold: folder.Hold,
	during_confirmation, attempted: bool,
	checks: int,
}

attach_during_confirmation :: proc(data: rawptr) {
	r := (^Purge_Race)(data)
	r.attempted = true
	ok(r.t, folder.open_folder(&r.w.host, NAME, &r.hold))
}

purge_mount_guard :: proc(data: rawptr, sys: ^storage.System, dir: string, cfg: ^vault.Config, a: mem.Allocator) -> fault.Error {
	r := (^Purge_Race)(data)
	r.checks += 1
	if r.checks == 1 && r.during_confirmation {
		// The first chunk contains only the password. The next read follows the initial guard.
		r.script.fired = false
		r.script.hook, r.script.hook_ctx = attach_during_confirmation, r
	}
	records, err := folder.load_records(cfg, a)
	if err.kind != .None do return err
	defer folder.destroy_records(&records)
	return folder.ensure_none_mounted(&r.w.host.deps, sys, dir, &records, r.w.host.backing, a)
}

attach_during_purge :: proc(data: rawptr, op: string) {
	r := (^Purge_Race)(data)
	// The mount guard has returned and the session is still available until the store deletes its key.
	if !testing.expect_value(r.t, op, "delete") do return
	r.attempted = true
	testing.expect_value(r.t, r.checks, 2)
	expect_error(r.t, folder.open_folder(&r.w.host, NAME, &r.hold), "vault mutation in progress", 12)
}

@(test)
explosion_blocks_attachment_after_its_final_guard :: proc(t: ^testing.T) {
	purge_race(t, false, false)
}

@(test)
purge_refuses_attachment_completed_during_confirmation :: proc(t: ^testing.T) {
	for reinit in ([?]bool{false, true}) do purge_race(t, true, reinit)
}

purge_race :: proc(t: ^testing.T, during_confirmation, reinit: bool) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !add(t, &w) do return
	out := strings.builder_make(A())
	defer strings.builder_destroy(&out)
	err_out := strings.builder_make(A())
	defer strings.builder_destroy(&err_out)
	w.rt.stdout.stream, w.rt.stderr.stream = strings.to_stream(&out), strings.to_stream(&err_out)
	vars := [?]string{fmt.tprintf("HOME=%s", w.root), fmt.tprintf("USERPROFILE=%s", w.root),
		fmt.tprintf("TMPDIR=%s", w.root), fmt.tprintf("TMP=%s", w.root)}
	w.rt.env.vars = vars[:]
	clean, ae := gostd.clean_path(w.rt.opts.data_dir, A())
	if !testing.expect(t, ae == nil) do return
	defer delete(clean, A())
	token := admin.explosion_token(clean)
	script := fixture.Script{
		bytes = fmt.tprintf("%s\ny\n%s\n", folders.PASSWORD, string(token[:])),
		chunk = len(folders.PASSWORD) + 1,
	}
	fixture.script_input(&script, &w.rt.stdin)
	defer app.destroy_input(&w.rt.stdin)
	r := Purge_Race{w = &w, script = &script, t = t, during_confirmation = during_confirmation}
	defer folder.destroy_hold(&w.host, &r.hold)
	host := admin.Host{&w.rt, &w.env, {&r, purge_mount_guard}, A()}
	if during_confirmation {
		run := admin.init if reinit else admin.explosion
		expect_error(t, run(&host), "refusing explosion: folder is mounted: private", 1)
		check_records(t, &w, 1)
		exists(t, w.storage_dir, true)
		if testing.expect(t, folders.is_mounted(&w.backend, w.point)) {
			_, err := folder.close_folder(&w.host, &r.hold)
			ok(t, err)
		}
	} else {
		w.store.hook, w.store.hook_ctx = attach_during_purge, &r
		ok(t, admin.explosion(&host))
		exists(t, w.storage_dir, false)
		testing.expect_value(t, w.backend.mounts, 0)
	}
	testing.expect(t, r.attempted)
	testing.expect_value(t, r.checks, 2)
}

@(test)
owner_wait_has_released_both_attachment_locks :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !add(t, &w) do return
	r := Purge_Race{w = &w, t = t}
	w.host.deps.exit = {&r, proc(_: rawptr) -> fault.Error { return {} }, proc(data: rawptr) {
		r := (^Purge_Race)(data)
		r.attempted = true
		mutation, lifecycle: storage.Lock
		defer storage.release_lock(&mutation)
		defer storage.release_lock(&lifecycle)
		if !ok(r.t, storage.acquire_mutation_lock(&r.w.sys, r.w.rt.opts.data_dir, &mutation, A())) do return
		ok(r.t, storage.acquire_lock(&r.w.sys, r.w.lifecycle, &lifecycle, A()))
	}, proc(_: rawptr) {}}
	ok(t, folder.unlock(&w.host, NAME))
	testing.expect(t, r.attempted)
}
