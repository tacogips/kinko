package folder

import "core:mem"

import "../fault"
import "../gostd"
import "../storage"

lock :: proc(h: ^Host, name: string) -> fault.Error {
	return classify(lock_impl(h, name, context.allocator))
}

@(private)
lock_impl :: proc(h: ^Host, name: string, a: mem.Allocator) -> fault.Error {
	err := require_name("lock", name, a)
	if err.kind != .None do return err
	state: Loaded
	defer destroy_loaded(&state)
	err = load(h, &state, a)
	if err.kind != .None do return err
	index, find_err := lookup(h, &state, name, a)
	if find_err.kind != .None do return find_err
	r := &state.records.items[index]
	point, e := mountpoint(r, a)
	if e.kind != .None do return e
	defer delete(point, a)
	t := target(h, r, point)
	lifecycle: storage.Lock
	err = acquire_lifecycle(&t, &lifecycle, a)
	if err.kind != .None do return lifecycle_error(err, a)
	defer storage.release_lock(&lifecycle)
	_, err = soft_unmount(h, &t, a)
	if err.kind != .None do return err
	write_line(&h.rt.stdout, a, "folder locked: ", r.name, "\n")
	return {}
}

@(private)
mount_state :: proc(h: ^Host, r: ^Record, a: mem.Allocator) -> (Mount_Status, fault.Error) {
	point, err := mountpoint(r, a)
	if err.kind != .None do return {}, err
	defer delete(point, a)
	t := target(h, r, point)
	return h.deps.backend.status(h.deps.backend.ctx, &t, a)
}

@(private)
print_status :: proc(h: ^Host, r: ^Record, a: mem.Allocator) -> fault.Error {
	mount, err := mount_state(h, r, a)
	if err.kind != .None do return err
	state := "mounted" if mount.mounted else "locked"
	if gostd.trim_space(mount.detail) != "" {
		write_line(&h.rt.stdout, a, r.name, "\t", state, "\t", mount.detail, "\n")
	} else {
		write_line(&h.rt.stdout, a, r.name, "\t", state, "\n")
	}
	return {}
}

status :: proc(h: ^Host, name: string) -> fault.Error {
	return classify(status_impl(h, name, context.allocator))
}

@(private)
status_impl :: proc(h: ^Host, name: string, a: mem.Allocator) -> fault.Error {
	state: Loaded
	defer destroy_loaded(&state)
	err := load(h, &state, a)
	if err.kind != .None do return err
	if name != "" {
		err = check_name(name, a)
		if err.kind != .None do return err
		index, find_err := lookup(h, &state, name, a)
		if find_err.kind != .None do return find_err
		return print_status(h, &state.records.items[index], a)
	}
	clean, ae := gostd.clean_path(h.rt.opts.path, a)
	if ae != nil do return fault.out_of_memory()
	defer delete(clean, a)
	any_matched := false
	for &r in state.records.items {
		match, e := scope_matches(&r, h.rt.opts.profile, clean, a)
		if e.kind != .None do return e
		if !match do continue
		any_matched = true
		err = print_status(h, &r, a)
		if err.kind != .None do return err
	}
	if !any_matched do write_line(&h.rt.stdout, a, "no folders configured\n")
	return {}
}

path :: proc(h: ^Host, name: string) -> fault.Error {
	return classify(path_impl(h, name, context.allocator))
}

@(private)
path_impl :: proc(h: ^Host, name: string, a: mem.Allocator) -> fault.Error {
	err := require_name("path", name, a)
	if err.kind != .None do return err
	state: Loaded
	defer destroy_loaded(&state)
	err = load(h, &state, a)
	if err.kind != .None do return err
	index, e := lookup(h, &state, name, a)
	if e.kind != .None do return e
	r := &state.records.items[index]
	point, point_err := mountpoint(r, a)
	if point_err.kind != .None do return point_err
	defer delete(point, a)
	t := target(h, r, point)
	status, status_err := h.deps.backend.status(h.deps.backend.ctx, &t, a)
	if status_err.kind != .None do return status_err
	if !status.mounted do return message(a, "folder is not mounted: ", name)
	write_line(&h.rt.stdout, a, point, "\n")
	return {}
}
