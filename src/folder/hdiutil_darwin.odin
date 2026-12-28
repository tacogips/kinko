package folder

import "core:mem"

import "../fault"
import "../secret"
import "../storage"

BACKEND_NAME :: "hdiutil"
HDIUTIL_PATH :: "/usr/bin/hdiutil"

@(private)
platform_backend :: proc() -> Backend {
	return {ensure = hdiutil_ensure, mount = hdiutil_mount, unmount = hdiutil_unmount, status = hdiutil_status}
}

@(private)
image_path :: proc(t: ^Target, a: mem.Allocator) -> (string, fault.Error) {
	dir, e := storage_dir(t.data_dir, t.record, a)
	if e.kind != .None do return "", e
	defer delete(dir, a)
	path, ae := storage.join_path(dir, "macos.sparsebundle", a)
	if ae != nil do return "", fault.out_of_memory()
	return path, {}
}

@(private)
hdiutil_run :: proc(t: ^Target, stdin: string, a: mem.Allocator, args: ..string) -> fault.Error {
	out, e := run_command(HDIUTIL_PATH, args, stdin, t.backing, t.backing)
	wipe(out)
	delete(out, t.backing)
	return move_error(e, a)
}

@(private)
hdiutil_ensure :: proc(_: rawptr, t: ^Target, stdin: string, a: mem.Allocator) -> fault.Error {
	e := ensure_storage(t.sys, t.data_dir, t.record, a)
	if e.kind != .None do return e
	path, err := image_path(t, a)
	if err.kind != .None do return err
	defer delete(path, a)
	exists, image_err := check_dir(t.sys, path, "folder image path", a)
	if exists || image_err.kind != .None do return image_err
	return hdiutil_run(t, stdin, a, "create", "-type", "SPARSEBUNDLE", "-fs", "APFS", "-size", "1g",
		"-volname", t.record.name, "-encryption", "AES-256", "-stdinpass", path)
}

@(private)
hdiutil_mount :: proc(_: rawptr, t: ^Target, stdin: string, a: mem.Allocator) -> fault.Error {
	exists, e := storage_exists(t.sys, t.data_dir, t.record, a)
	if e.kind != .None do return e
	if !exists do return missing_storage(t.data_dir, t.record, a)
	path, err := image_path(t, a)
	if err.kind != .None do return err
	defer delete(path, a)
	exists, e = check_dir(t.sys, path, "folder image path", a)
	if e.kind != .None do return e
	if !exists do return message(a, "folder image path does not exist: ", path)
	return hdiutil_run(t, stdin, a, "attach", path, "-stdinpass", "-mountpoint", t.mountpoint, "-nobrowse")
}

@(private)
hdiutil_unmount :: proc(_: rawptr, t: ^Target, a: mem.Allocator) -> fault.Error {
	return hdiutil_run(t, "", a, "detach", t.mountpoint)
}

@(private)
hdiutil_status :: proc(_: rawptr, t: ^Target, a: mem.Allocator) -> (Mount_Status, fault.Error) {
	arena: secret.Arena
	secret.arena_init(&arena, t.backing)
	defer secret.arena_destroy(&arena)
	scratch := secret.arena_allocator(&arena)
	bytes, e := run_command(HDIUTIL_PATH, {"info", "-plist"}, "", t.backing, scratch)
	if e.kind != .None do return {}, move_error(e, a)
	mounted, err := listed_mount(t.sys, bytes, t.mountpoint, scratch)
	if err.kind != .None do return {}, move_error(err, a)
	return {mounted, "mounted" if mounted else "not mounted"}, {}
}
