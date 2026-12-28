package process

import "core:crypto"
import "core:mem"
import "core:strings"

import "../fault"
import "../gostd"

Env_Pair :: struct { key, value: string }

// An owned child, consumed exactly once by wait_child.
Child :: struct { handle: uintptr }
Child_Status :: struct { code: int, text: string }
Exit :: struct { code, signal: int, core: bool }

// All input is borrowed for the duration of the call. argv includes argv[0].
Request :: struct {
	path: string,
	argv, env: []string,
	stdin: []byte, // nil uses the null device
	timeout_ns: i64, // zero disables the deadline
	stdout_limit: int,
}
Failure :: enum u8 { None, Start, Timeout, Too_Large, Io }
Result :: struct {
	stdout, stderr: []byte, // owned by the caller's secret allocator
	stderr_truncated: bool,
	failure: Failure,
	code: int,
	text: string, // static or owned by the caller's message allocator
}
Runner :: struct {
	data: rawptr,
	run: proc(data: rawptr, r: Request, secret, allocator: mem.Allocator) -> Result,
}
RUNNER :: Runner{nil, run_captured}

@(private)
has_nul :: proc(s: string) -> bool { return strings.index_byte(s, 0) >= 0 }

@(private)
wipe :: proc(bytes: []byte) {
	if len(bytes) > 0 do crypto.zero_explicit(raw_data(bytes), len(bytes))
}

@(private)
validate_start :: proc(path: string, argv, env: []string, allocator: mem.Allocator) -> fault.Error {
	bad_argument := has_nul(path)
	for arg in argv do bad_argument |= has_nul(arg)
	if bad_argument do return start_error(path, "invalid argument", allocator)
	for entry in env {
		if has_nul(entry) do return fault.fixed(1, "exec: environment variable contains NUL", .Invalid)
	}
	return {}
}

@(private)
start_error :: proc(path, detail: string, allocator: mem.Allocator) -> fault.Error {
	msg, err := strings.concatenate({"fork/exec ", path, ": ", detail}, allocator)
	if err != nil do return fault.out_of_memory()
	return {kind = .Other, code = 1, text = msg, allocator = allocator}
}

@(private)
lookup_error :: proc(name, detail: string, allocator: mem.Allocator, kind := fault.Kind.Not_Found) -> fault.Error {
	quoted, err := gostd.quote(name, allocator)
	if err != nil do return fault.out_of_memory()
	defer delete(quoted, allocator)
	text, alloc_err := strings.concatenate({"exec: ", quoted, ": ", detail}, allocator)
	if alloc_err != nil do return fault.out_of_memory()
	return {kind = kind, code = 1, text = text, allocator = allocator}
}

@(private)
system_text :: proc(prefix: string, code: i32, allocator: mem.Allocator) -> (string, mem.Allocator_Error) {
	buffer: [1024]byte
	return strings.concatenate({prefix, gostd.errno_text(code, buffer[:])}, allocator)
}

@(private)
system_fault :: proc(prefix: string, code: i32, allocator: mem.Allocator) -> fault.Error {
	text, err := system_text(prefix, code, allocator)
	if err != nil do return fault.out_of_memory()
	return {kind = .Other, code = 1, text = text, allocator = allocator}
}
