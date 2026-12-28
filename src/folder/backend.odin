package folder

import "core:mem"
import "core:slice"
import "core:strings"

import "../fault"
import "../gostd"
import "../process"
import "../secret"
import "../storage"

Mount_Status :: struct { mounted: bool, detail: string }
Target :: struct {
	sys: ^storage.System,
	data_dir: string,
	record: ^Record,
	mountpoint: string,
	backing: mem.Allocator,
}
Backend :: struct {
	ctx: rawptr,
	ensure: proc(ctx: rawptr, t: ^Target, secret: string, allocator: mem.Allocator) -> fault.Error,
	mount: proc(ctx: rawptr, t: ^Target, secret: string, allocator: mem.Allocator) -> fault.Error,
	unmount: proc(ctx: rawptr, t: ^Target, allocator: mem.Allocator) -> fault.Error,
	status: proc(ctx: rawptr, t: ^Target, allocator: mem.Allocator) -> (Mount_Status, fault.Error),
}
Owner_Exit :: struct {
	ctx: rawptr,
	arm: proc(ctx: rawptr) -> fault.Error,
	wait, disarm: proc(ctx: rawptr),
}
Deps :: struct { backend: Backend, exit: Owner_Exit }

os_deps :: proc() -> Deps { return {platform_backend(), platform_exit()} }

BACKEND_ENV :: [?]string{"LANG=C"}

@(private)
redact_once :: proc(out: ^gostd.Json_Out, input, token: string) {
	remaining := input
	if token != "" {
		for {
			offset := strings.index(remaining, token)
			if offset < 0 do break
			gostd.json_append_raw(out, remaining[:offset])
			gostd.json_append_raw(out, "[redacted]")
			remaining = remaining[offset+len(token):]
		}
	}
	gostd.json_append_raw(out, remaining)
}

// The returned text owns an allocation even if there was no match.
redact :: proc(output, secret: string, allocator: mem.Allocator) -> (string, mem.Allocator_Error) {
	out: gostd.Json_Out
	redact_once(&out, output, secret)
	first, fe := make([]byte, out.used, allocator)
	if fe != nil do return "", fe
	out = {buffer = first}
	redact_once(&out, output, secret)
	short := gostd.trim_space(secret)
	if short == "" || short == secret || strings.index(string(first), short) < 0 do return string(first), nil
	defer { wipe(first); delete(first, allocator) }
	out = {}
	redact_once(&out, string(first), short)
	second, se := make([]byte, out.used, allocator)
	if se != nil do return "", se
	out = {buffer = second}
	redact_once(&out, string(first), short)
	return string(second), nil
}

run_command :: proc(path: string, args: []string, stdin: string, backing, allocator: mem.Allocator) -> ([]byte, fault.Error) {
	arena: secret.Arena
	secret.arena_init(&arena, backing)
	defer secret.arena_destroy(&arena)
	a := secret.arena_allocator(&arena)
	argv, ae := make([]string, len(args)+1, a)
	if ae != nil do return nil, fault.out_of_memory()
	argv[0] = path
	copy(argv[1:], args)
	env := BACKEND_ENV
	req := process.Request{path = path, argv = argv, env = env[:], stdout_limit = 16 << 20}
	if stdin != "" do req.stdin = transmute([]byte)stdin
	result := process.run_captured(nil, req, a, a)
	switch result.failure {
	case .Too_Large: return nil, message(allocator, path, " failed: output too large")
	case .Io, .Timeout: return nil, message(allocator, path, " failed: cannot read its output")
	case .Start, .None:
	}
	if result.failure == .Start || result.code != 0 {
		status, se := redact(result.text, stdin, a)
		if se != nil do return nil, fault.out_of_memory()
		detail, de := redact(string(result.stderr), stdin, a)
		if de != nil do return nil, fault.out_of_memory()
		sep := ": " if detail != "" else ""
		return nil, message(allocator, path, " failed: ", status, sep, detail)
	}
	output, oe := redact(string(result.stdout), stdin, a)
	if oe != nil do return nil, fault.out_of_memory()
	copy_out, ce := slice.clone(transmute([]byte)output, allocator)
	if ce != nil do return nil, fault.out_of_memory()
	return copy_out, {}
}

ensure_none_mounted :: proc(deps: ^Deps, sys: ^storage.System, data_dir: string, records: ^Records, backing, allocator: mem.Allocator) -> fault.Error {
	for &r in records.items {
		point, err := mountpoint(&r, allocator)
		if err.kind != .None do return err
		defer delete(point, allocator)
		t := Target{sys, data_dir, &r, point, backing}
		state, e := deps.backend.status(deps.backend.ctx, &t, allocator)
		if e.kind != .None do return wrap_parts(e, allocator, "check folder mount status for ", r.name)
		if state.mounted do return message(allocator, "refusing explosion: folder is mounted: ", r.name)
	}
	return {}
}
