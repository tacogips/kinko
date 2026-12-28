package folder

import "core:mem"

import "../fault"
import "../storage"

destroy_hold :: proc(h: ^Host, hold: ^Hold) {
	if hold.armed do h.deps.exit.disarm(h.deps.exit.ctx)
	destroy_record(&hold.record, hold.allocator)
	delete(hold.mountpoint, hold.allocator)
	hold^ = {}
}

open_folder :: proc(h: ^Host, name: string, hold: ^Hold) -> fault.Error {
	return classify(open_impl(h, name, hold, context.allocator))
}

@(private)
open_impl :: proc(h: ^Host, name: string, hold: ^Hold, a: mem.Allocator) -> fault.Error {
	err := require_name("unlock", name, a)
	if err.kind != .None do return err
	// Purge holds this lock from its final mount check through storage deletion.
	mutation: storage.Lock
	err = storage.acquire_mutation_lock(h.env.sys, h.rt.opts.data_dir, &mutation, a)
	if err.kind != .None do return fault.wrap(err, "vault mutation in progress", a)
	defer storage.release_lock(&mutation)
	state: Loaded
	defer destroy_loaded(&state)
	err = load(h, &state, a)
	if err.kind != .None do return err
	index, e := lookup(h, &state, name, a)
	if e.kind != .None do return e
	r := &state.records.items[index]
	t := target(h, r, "")
	lifecycle: storage.Lock
	err = acquire_lifecycle(&t, &lifecycle, a)
	if err.kind != .None do return lifecycle_error(err, a)
	defer storage.release_lock(&lifecycle)
	exists, check_err := storage_exists(t.sys, t.data_dir, r, a)
	if check_err.kind != .None do return check_err
	if !exists do return missing_storage(t.data_dir, r, a)

	opened := Hold{allocator = a}
	published := false
	defer if !published do destroy_hold(h, &opened)
	opened.mountpoint, err = mountpoint(r, a)
	if err.kind != .None do return err
	t.mountpoint = opened.mountpoint
	status, status_err := h.deps.backend.status(h.deps.backend.ctx, &t, a)
	if status_err.kind != .None do return status_err
	if status.mounted do return message(a, "folder already mounted: ", r.name)
	opened.record, err = clone_record(r, a)
	if err.kind != .None do return err
	password: [44]byte
	defer wipe(password[:])
	err = derive_secret(&state.dek, r, &password, h.backing)
	if err.kind != .None do return move_error(err, a)
	opened.mountpoint_identity, err = prepare_mountpoint(&t, a)
	if err.kind != .None do return err
	opened.created = opened.mountpoint_identity.kind == .Directory
	defer if !published && opened.created do cleanup_mountpoint(&t, opened.mountpoint_identity, a)
	err = h.deps.exit.arm(h.deps.exit.ctx)
	if err.kind != .None do return err
	opened.armed = true
	err = h.deps.backend.mount(h.deps.backend.ctx, &t, string(password[:]), a)
	if err.kind != .None {
		now, status_check := h.deps.backend.status(h.deps.backend.ctx, &t, a)
		if status_check.kind == .None && now.mounted {
			unmount_err := h.deps.backend.unmount(h.deps.backend.ctx, &t, a)
			fault.destroy(&unmount_err)
		}
		fault.destroy(&status_check)
		return err
	}
	hold^ = opened
	published = true
	return {}
}

@(private)
cleanup_mountpoint :: proc(t: ^Target, identity: storage.Stat, a: mem.Allocator) {
	err := storage.remove_empty_dir(t.sys, t.mountpoint, identity, a)
	fault.destroy(&err)
}

@(private)
soft_unmount :: proc(h: ^Host, t: ^Target, a: mem.Allocator) -> (bool, fault.Error) {
	backend := &h.deps.backend
	status, err := backend.status(backend.ctx, t, a)
	if err.kind != .None || !status.mounted do return false, err
	e := backend.unmount(backend.ctx, t, a)
	if e.kind != .None {
		return true, wrap_parts(e, a, "folder unmount failed for ", t.record.name, "; close files in the folder and retry folder lock")
	}
	return true, {}
}

close_folder :: proc(h: ^Host, hold: ^Hold) -> (was_mounted: bool, err: fault.Error) {
	mounted, e := close_impl(h, hold, context.allocator)
	return mounted, classify(e)
}

@(private)
close_impl :: proc(h: ^Host, hold: ^Hold, a: mem.Allocator) -> (bool, fault.Error) {
	t := target(h, &hold.record, hold.mountpoint)
	lifecycle: storage.Lock
	err := acquire_lifecycle(&t, &lifecycle, a)
	for _ in 0..<50 {
		if err.kind != .Lock_Conflict do break
		fault.destroy(&err)
		t.sys.pause(t.sys.data, 100_000_000)
		err = acquire_lifecycle(&t, &lifecycle, a)
	}
	if err.kind != .None do return false, lifecycle_error(err, a)
	defer storage.release_lock(&lifecycle)
	mounted, e := soft_unmount(h, &t, a)
	if e.kind != .None do return mounted, e
	if hold.created {
		cleanup_mountpoint(&t, hold.mountpoint_identity, a)
		hold.created = false
		hold.mountpoint_identity = {}
	}
	return mounted, {}
}

unlock :: proc(h: ^Host, name: string) -> fault.Error {
	hold: Hold
	defer destroy_hold(h, &hold)
	err := open_folder(h, name, &hold)
	if err.kind != .None do return err
	a := context.allocator
	write_line(&h.rt.stdout, a, "folder unlocked: ", hold.record.name, "\npath: ", hold.mountpoint, "\n", quiet = true)
	write_line(&h.rt.stdout, a, "holding folder unlock; send interrupt or terminate to lock: ", hold.record.name, "\n", quiet = true)
	h.deps.exit.wait(h.deps.exit.ctx)
	mounted, e := close_folder(h, &hold)
	if e.kind != .None do return e
	prefix := "folder locked: " if mounted else "folder already locked: "
	write_line(&h.rt.stdout, a, prefix, hold.record.name, "\n", quiet = true)
	return {}
}
