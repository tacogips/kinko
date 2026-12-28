package folders

import "core:mem"
import "core:strings"
import "core:sync"

import "../../../src/fault"
import "../../../src/folder"

Failure :: enum { Ensure, Mount, Mount_After_Attach, Unmount, Status }
Fake_Folders :: struct {
	mounted: map[string]bool,
	ensures, mounts, unmounts, statuses: int,
	mutex: sync.Mutex,
	fail: bit_set[Failure],
	hook: proc(ctx: rawptr, op: string),
	hook_ctx: rawptr,
	allocator: mem.Allocator,
}

fake_backend :: proc(f: ^Fake_Folders) -> folder.Backend {
	if f.allocator.procedure == nil do f.allocator = context.allocator
	return {f, ensure, mount, unmount, status}
}

destroy :: proc(f: ^Fake_Folders) {
	for path in f.mounted do delete(path, f.allocator)
	delete(f.mounted)
	f^ = {}
}

set_mounted :: proc(f: ^Fake_Folders, path: string, mounted: bool) -> fault.Error {
	sync.mutex_lock(&f.mutex)
	defer sync.mutex_unlock(&f.mutex)
	return set_locked(f, path, mounted)
}

is_mounted :: proc(f: ^Fake_Folders, path: string) -> bool {
	sync.mutex_lock(&f.mutex)
	defer sync.mutex_unlock(&f.mutex)
	return f.mounted[path]
}

@(private)
set_locked :: proc(f: ^Fake_Folders, path: string, mounted: bool) -> fault.Error {
	if path in f.mounted {
		f.mounted[path] = mounted
		return {}
	}
	if !mounted do return {}
	if f.mounted == nil {
		items, err := make(map[string]bool, 1, f.allocator)
		if err != nil do return fault.out_of_memory()
		f.mounted = items
	}
	key, err := strings.clone(path, f.allocator)
	if err != nil do return fault.out_of_memory()
	if _, me := map_insert(&f.mounted, key, mounted); me != nil {
		delete(key, f.allocator)
		return fault.out_of_memory()
	}
	return {}
}

@(private)
ensure :: proc(ctx: rawptr, _: ^folder.Target, password: string, _: mem.Allocator) -> fault.Error {
	f := (^Fake_Folders)(ctx)
	if f.hook != nil do f.hook(f.hook_ctx, "ensure")
	sync.mutex_lock(&f.mutex)
	defer sync.mutex_unlock(&f.mutex)
	f.ensures += 1
	if len(password) != 44 || password[43] != '\n' do return fault.fixed(1, "fixture received invalid image secret shape")
	if .Ensure in f.fail do return fault.fixed(1, "image creation failed")
	return {}
}

@(private)
mount :: proc(ctx: rawptr, t: ^folder.Target, password: string, _: mem.Allocator) -> fault.Error {
	f := (^Fake_Folders)(ctx)
	if f.hook != nil do f.hook(f.hook_ctx, "mount")
	sync.mutex_lock(&f.mutex)
	defer sync.mutex_unlock(&f.mutex)
	f.mounts += 1
	if len(password) != 44 || password[43] != '\n' do return fault.fixed(1, "fixture received invalid image secret shape")
	if .Mount in f.fail do return fault.fixed(1, "attach failed")
	err := set_locked(f, t.mountpoint, true)
	if err.kind != .None do return err
	if .Mount_After_Attach in f.fail do return fault.fixed(1, "attach failed after mounting")
	return {}
}

@(private)
unmount :: proc(ctx: rawptr, t: ^folder.Target, _: mem.Allocator) -> fault.Error {
	f := (^Fake_Folders)(ctx)
	if f.hook != nil do f.hook(f.hook_ctx, "unmount")
	sync.mutex_lock(&f.mutex)
	defer sync.mutex_unlock(&f.mutex)
	f.unmounts += 1
	if .Unmount in f.fail do return fault.fixed(1, "device busy")
	return set_locked(f, t.mountpoint, false)
}

@(private)
status :: proc(ctx: rawptr, t: ^folder.Target, _: mem.Allocator) -> (folder.Mount_Status, fault.Error) {
	f := (^Fake_Folders)(ctx)
	if f.hook != nil do f.hook(f.hook_ctx, "status")
	sync.mutex_lock(&f.mutex)
	defer sync.mutex_unlock(&f.mutex)
	f.statuses += 1
	if .Status in f.fail do return {}, fault.fixed(1, "status failed")
	mounted := f.mounted[t.mountpoint]
	return {mounted, "mounted" if mounted else "not mounted"}, {}
}

Exit_Script :: struct {
	release: sync.Sema,
	armed: bool,
	ready: ^sync.Sema,
}

scripted_exit :: proc(s: ^Exit_Script) -> folder.Owner_Exit {
	return {
		s,
		proc(ctx: rawptr) -> fault.Error { (^Exit_Script)(ctx).armed = true; return {} },
		proc(ctx: rawptr) {
			script := (^Exit_Script)(ctx)
			if script.ready != nil do sync.sema_post(script.ready)
			sync.sema_wait(&script.release)
		},
		proc(ctx: rawptr) { (^Exit_Script)(ctx).armed = false },
	}
}
