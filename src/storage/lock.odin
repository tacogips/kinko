package storage

import "core:mem"
import "core:strconv"
import "core:strings"
import "../fault"
import "../gostd"

LOCK_RETRIES :: 200
Lock_Phase :: enum u8 { Try, Write, Read, Intent, Recheck, Remove, Recreate, Write_Taken, Drop, Hold, Failed }
Lock_Metadata :: struct { pid: i64, hostname, created_at: string }
Lock :: struct { path: string, handle: Handle, held: bool, allocator: mem.Allocator }
Lock_Attempt :: struct {
	path, intent_path: string,
	own, stale: Lock_Metadata,
	payload: []byte,
	handle: Handle,
	phase, after_drop: Lock_Phase,
	retries, max_retries: int,
	blocked_by_intent: bool,
	err: Error,
	allocator: mem.Allocator,
}

@(private)
lock_payload :: proc(out: ^gostd.Json_Out, info: Lock_Metadata) {
	buf: [22]byte
	pid, _ := strconv.write_int(buf[:], info.pid, 10)
	gostd.json_append_raw(out, "{\n  \"pid\": ")
	gostd.json_append_raw(out, pid)
	gostd.json_append_raw(out, ",\n  \"hostname\": ")
	gostd.json_append_string(out, info.hostname)
	gostd.json_append_raw(out, ",\n  \"created_at\": ")
	gostd.json_append_string(out, info.created_at)
	gostd.json_append_raw(out, "\n}\n")
}

begin_lock_attempt :: proc(sys: ^System, path: string, attempt: ^Lock_Attempt, max_retries: int, allocator: mem.Allocator) -> Error {
	a := allocator
	next := Lock_Attempt{allocator = a, max_retries = max_retries}
	ok := false
	defer { if !ok { destroy_lock_attempt(&next) } }
	name, err := sys.hostname(sys.data, a)
	if err.kind != .None do return fault.wrap(err, "resolve hostname for lock metadata", a)
	next.own.hostname = name
	next.own.pid = sys.process_id(sys.data)
	buf: [40]byte
	var_time := gostd.format_rfc3339(sys.now_unix_ns(sys.data), true, buf[:])
	text, te := strings.clone(var_time, a)
	if te != nil do return fault.out_of_memory()
	next.own.created_at = text
	intent, ie := strings.concatenate({path, ".takeover"}, a)
	if ie != nil do return fault.out_of_memory()
	next.intent_path = intent
	owned_path, pe := strings.clone(path, a)
	if pe != nil do return fault.out_of_memory()
	next.path = owned_path
	out: gostd.Json_Out
	lock_payload(&out, next.own)
	payload, be := make([]byte, out.used, a)
	if be != nil do return fault.out_of_memory()
	next.payload = payload
	out = {buffer = payload}
	lock_payload(&out, next.own)
	attempt^ = next
	ok = true
	return {}
}

@(private)
drop_metadata :: proc(info: ^Lock_Metadata, a: mem.Allocator) {
	delete(info.hostname, a)
	delete(info.created_at, a)
	info^ = {}
}

// Destroying an active attempt closes its descriptor and leaves the files, as process exit does.
destroy_lock_attempt :: proc(attempt: ^Lock_Attempt) {
	if attempt.handle != NO_HANDLE do _ = native_close(attempt.handle)
	a := attempt.allocator
	delete(attempt.path, a)
	delete(attempt.intent_path, a)
	delete(attempt.payload, a)
	drop_metadata(&attempt.own, a)
	drop_metadata(&attempt.stale, a)
	fault.destroy(&attempt.err)
	attempt^ = {}
}

@(private)
conflict :: proc(path: string, a: mem.Allocator) -> Error {
	return message_error({"lock exists at ", path, "; if no kinko process is active, inspect the lock file and remove it manually"}, .Lock_Conflict, a)
}

@(private)
read_lock_metadata :: proc(sys: ^System, path: string, a: mem.Allocator) -> (Lock_Metadata, Error) {
	b, err := read_file(sys, path, a)
	if err.kind == .Not_Exist do return {}, err
	if err.kind != .None do return {}, wrap_path(err, "read lock metadata", path, a)
	defer delete(b, a)
	doc: gostd.Json_Document
	defer gostd.json_destroy(&doc)
	parse_err := gostd.json_parse(&doc, b, a)
	defer gostd.json_error_destroy(&parse_err)
	if parse_err.kind == .Out_Of_Memory do return {}, fault.out_of_memory()
	if parse_err.kind != .None || doc.root.kind != .Object do return {}, conflict(path, a)
	meta: Lock_Metadata
	for m in doc.root.members {
		if m.value.kind == .Null do continue
		if strings.equal_fold(m.name, "pid") {
			n: int
			pid, ok := strconv.parse_i64_of_base(m.value.raw, 10, &n)
			if m.value.kind != .Number || !ok || n != len(m.value.raw) do return {}, conflict(path, a)
			meta.pid = pid
		} else if strings.equal_fold(m.name, "hostname") {
			if m.value.kind != .String do return {}, conflict(path, a)
			meta.hostname = m.value.text
		} else if strings.equal_fold(m.name, "created_at") {
			if m.value.kind != .String do return {}, conflict(path, a)
			meta.created_at = m.value.text
		}
	}
	if meta.pid <= 0 || meta.hostname == "" || meta.created_at == "" {
		return {}, conflict(path, a)
	}
	host, he := strings.clone(meta.hostname, a)
	if he != nil do return {}, fault.out_of_memory()
	created, ce := strings.clone(meta.created_at, a)
	if ce != nil {
		delete(host, a)
		return {}, fault.out_of_memory()
	}
	return {meta.pid, host, created}, {}
}

@(private)
retry_lock :: proc(op: ^Lock_Attempt, after_drop, blocked: bool) {
	op.blocked_by_intent = blocked
	next := Lock_Phase.Try
	if op.retries >= op.max_retries {
		op.err = conflict(op.intent_path if blocked else op.path, op.allocator)
		next = .Failed
	} else {
		op.retries += 1
	}
	if after_drop {
		op.phase, op.after_drop = .Drop, next
	} else {
		op.phase = next
	}
}

@(private)
discard_lock_file :: proc(sys: ^System, path: string, handle: Handle, a: mem.Allocator) {
	if handle != NO_HANDLE {
		file := File{handle = handle, path = path}
		err := file_close(sys, &file, a)
		fault.destroy(&err)
	}
	err := remove_file(sys, path, a)
	fault.destroy(&err)
}

lock_step :: proc(sys: ^System, op: ^Lock_Attempt) {
	a := op.allocator
	switch phase := op.phase; phase {
	case .Try, .Recreate:
		file, err := open_file(sys, op.path, .Lock, a)
		if err.kind == .None {
			op.handle = file.handle
			op.phase = .Write if phase == .Try else .Write_Taken
		} else if err.kind == .Exist {
			fault.destroy(&err)
			if phase == .Try {
				op.phase = .Read
			} else {
				retry_lock(op, true, false)
			}
		} else if phase == .Try {
			op.err, op.phase = err, .Failed
		} else {
			op.err, op.phase, op.after_drop = err, .Drop, .Failed
		}
	case .Write, .Write_Taken:
		file := File{handle = op.handle, path = op.path}
		err := file_write(sys, &file, op.payload, a)
		if err.kind != .None {
			err = fault.wrap(err, "write lock metadata", a)
		} else {
			err = fault.wrap(file_sync(sys, &file, a), "sync lock metadata", a)
		}
		next := Lock_Phase.Hold
		if err.kind != .None {
			discard_lock_file(sys, op.path, op.handle, a)
			op.handle = NO_HANDLE
			op.err, next = err, .Failed
		}
		if phase == .Write {
			op.phase = next
		} else {
			op.phase, op.after_drop = .Drop, next
		}
	case .Read, .Recheck:
		meta, err := read_lock_metadata(sys, op.path, a)
		defer drop_metadata(&meta, a)
		if err.kind == .Not_Exist {
			fault.destroy(&err)
			retry_lock(op, phase == .Recheck, false)
		} else if err.kind != .None {
			op.err = err
			if phase == .Read {
				op.phase = .Failed
			} else {
				op.phase, op.after_drop = .Drop, .Failed
			}
		} else if phase == .Read {
			if meta.hostname != op.own.hostname || sys.process_state(sys.data, meta.pid) != .Gone {
				op.err, op.phase = conflict(op.path, a), .Failed
			} else {
				drop_metadata(&op.stale, a)
				op.stale, meta = meta, {}
				op.phase = .Intent
			}
		} else if meta == op.stale {
			op.phase = .Remove
		} else {
			retry_lock(op, true, false)
		}
	case .Intent:
		file, err := open_file(sys, op.intent_path, .Intent, a)
		if err.kind == .None {
			err = file_close(sys, &file, a)
			if err.kind == .None {
				op.phase = .Recheck
			} else {
				op.err, op.phase, op.after_drop = err, .Drop, .Failed
			}
		} else if err.kind == .Exist {
			fault.destroy(&err)
			retry_lock(op, false, true)
		} else {
			op.err, op.phase = wrap_path(err, "create takeover intent", op.intent_path, a), .Failed
		}
	case .Remove:
		err := remove_file(sys, op.path, a)
		if err.kind == .None || err.kind == .Not_Exist {
			fault.destroy(&err)
			op.phase = .Recreate
		} else {
			op.err, op.phase, op.after_drop = wrap_path(err, "remove stale lock", op.path, a), .Drop, .Failed
		}
	case .Drop:
		discard_lock_file(sys, op.intent_path, NO_HANDLE, a)
		op.phase = op.after_drop
	case .Hold, .Failed:
	}
}

acquire_lock :: proc(sys: ^System, path: string, lock: ^Lock, allocator: mem.Allocator) -> Error {
	op: Lock_Attempt
	err := begin_lock_attempt(sys, path, &op, LOCK_RETRIES, allocator)
	if err.kind != .None do return err
	defer destroy_lock_attempt(&op)
	for op.phase != .Hold && op.phase != .Failed {
		old := op.retries
		lock_step(sys, &op)
		if op.retries != old && op.phase == .Try do sys.pause(sys.data, 10_000_000)
		// Drop must remove the intent before the retry waits.
		if op.phase == .Drop && op.after_drop == .Try {
			lock_step(sys, &op)
			sys.pause(sys.data, 10_000_000)
		}
	}
	if op.phase == .Failed {
		result := op.err
		op.err = {}
		return result
	}
	lock^ = {op.path, op.handle, true, allocator}
	op.path, op.handle = "", NO_HANDLE
	return {}
}

acquire_mutation_lock :: proc(sys: ^System, data_dir: string, lock: ^Lock, allocator: mem.Allocator) -> Error {
	path, ae := vault_path(data_dir, MUTATION_LOCK, allocator)
	if ae != nil do return fault.out_of_memory()
	defer delete(path, allocator)
	return acquire_lock(sys, path, lock, allocator)
}

release_lock :: proc(lock: ^Lock) {
	if lock.held do discard_lock_file(nil, lock.path, lock.handle, lock.allocator)
	delete(lock.path, lock.allocator)
	lock^ = {}
}
