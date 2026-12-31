package storage

import "core:crypto"
import "core:mem"
import "core:strings"
import "core:time"
import "../fault"
import "../gostd"

Error :: fault.Error
Os_Code :: distinct i32
Step :: enum u8 {
	Open, Read, Stat, Lstat, List_Dir, Make_Dir, Create, Chmod, Write,
	Truncate, Sync_File, Close, Rename, Open_Dir, Sync_Dir, Remove,
}
Process_State :: enum u8 { Unknown, Running, Gone }
System :: struct {
	data: rawptr,
	random: proc(data: rawptr, dst: []byte) -> bool,
	now_unix_ns: proc(data: rawptr) -> i64,
	pause: proc(data: rawptr, ns: i64),
	process_id: proc(data: rawptr) -> i64,
	process_state: proc(data: rawptr, pid: i64) -> Process_State,
	hostname: proc(data: rawptr, allocator: mem.Allocator) -> (string, Error),
	fault: proc(data: rawptr, step: Step, path: string) -> Os_Code,
	// nil forces the file or directory to the disk. Only fixtures replace it.
	flush: proc(data: rawptr, h: Handle) -> Os_Code,
}

system :: proc() -> System {
	return {
		random = proc(_: rawptr, dst: []byte) -> bool {
			crypto.rand_bytes(dst)
			return true
		},
		now_unix_ns = proc(_: rawptr) -> i64 {
			return time.to_unix_nanoseconds(time.now())
		},
		pause = proc(_: rawptr, ns: i64) { time.sleep(time.Duration(ns)) },
		process_id = native_pid,
		process_state = native_process_state,
		hostname = native_hostname,
	}
}

@(private)
OOM :: Os_Code(-2147483648)

@(private)
inject :: proc(sys: ^System, step: Step, path: string) -> Os_Code {
	if sys != nil && sys.fault != nil do return sys.fault(sys.data, step, path)
	return 0
}

@(private)
path_error :: proc(code: Os_Code, op, path: string, a: mem.Allocator) -> Error {
	if code == 0 do return {}
	if code == OOM do return fault.out_of_memory()
	kind := fault.Kind.Path_Failed
	if is_absent(code) do kind = .Not_Exist
	if is_exist(code) do kind = .Exist
	buf: [1024]byte
	reason := gostd.errno_text(i32(code), buf[:])
	if code == INVALID_PATH do reason = "invalid argument"
	message, ae := strings.concatenate({op, " ", path, ": ", reason}, a)
	if ae != nil do return fault.out_of_memory()
	return {kind = kind, code = 1, text = message, allocator = a}
}

@(private)
message_error :: proc(parts: []string, kind: fault.Kind, a: mem.Allocator) -> Error {
	message, ae := strings.concatenate(parts, a)
	if ae != nil do return fault.out_of_memory()
	return {kind = kind, code = 1, text = message, allocator = a}
}

@(private)
wrap_path :: proc(err: Error, prefix, path: string, a: mem.Allocator) -> Error {
	label, ae := strings.concatenate({prefix, " ", path}, a)
	if ae != nil {
		e := err
		fault.destroy(&e)
		return fault.out_of_memory()
	}
	defer delete(label, a)
	return fault.wrap(err, label, a)
}

PATH_SEPARATOR :: "/"

join_path :: proc(dir, name: string, a: mem.Allocator) -> (path: string, err: mem.Allocator_Error) {
	if dir == "" do return gostd.clean_path(name, a)
	joined := strings.concatenate({dir, PATH_SEPARATOR, name}, a) or_return
	defer delete(joined, a)
	return gostd.clean_path(joined, a)
}
