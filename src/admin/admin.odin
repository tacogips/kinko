package admin

import "core:mem"

import "../app"
import "../fault"
import "../session"
import "../storage"
import "../vault"

Mount_Guard :: struct {
	data: rawptr,
	check: proc(data: rawptr, sys: ^storage.System, data_dir: string, config: ^vault.Config, allocator: mem.Allocator) -> fault.Error,
}

// A handler borrows the runtime, session services and mount guard for the call.
Host :: struct {
	rt: ^app.Runtime,
	env: ^session.Env,
	mounts: Mount_Guard,
	backing: mem.Allocator,
}

@(private)
quiet :: proc(out: ^app.Output, text: string) {
	app.write_quiet(out, transmute([]byte)text)
}

@(private)
diagnostic :: proc(code: int, message: string, source: fault.Error) -> fault.Error {
	err := source
	defer fault.destroy(&err)
	kind := err.kind if err.kind != .None else fault.Kind.Other
	return fault.fail(code, message, err.text, kind)
}

@(private)
require_mount_guard :: proc(h: ^Host) -> fault.Error {
	if h.mounts.check == nil do return fault.fixed(13, "Folder mount status is unavailable.")
	return {}
}
