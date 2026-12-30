package storage

import "core:mem"
import "core:strconv"
import "core:strings"
import "../fault"
import "../gostd"

Replace_Outcome :: enum u8 { Not_Replaced, Replaced_Unsynced, Replaced }
Replace_Phase :: enum u8 { Create, Chmod, Write, Sync_File, Close, Staged, Rename, Open_Dir, Sync_Dir, Done, Failed }

// File, staged and the directory descriptor belong to the operation until it is
// destroyed. The request strings and data borrow from the caller.
Replace_Op :: struct {
	dir, prefix, suffix, target: string,
	data: []byte,
	staged: string,
	file, directory: File,
	phase: Replace_Phase,
	outcome: Replace_Outcome,
	err: Error,
	allocator: mem.Allocator,
	written, write_limit: int,
}

@(private)
temp_file :: proc(sys: ^System, op: ^Replace_Op) -> (File, Error) {
	a := op.allocator
	for _ in 0..<10000 {
		random: [4]byte
		if !sys.random(sys.data, random[:]) do return {}, fault.fixed(1, "read random bytes", .Invalid)
		value := u32(random[0]) | u32(random[1]) << 8 | u32(random[2]) << 16 | u32(random[3]) << 24
		buf: [20]byte
		digits, _ := strconv.write_uint(buf[:], u64(value), 10)
		name, ae := strings.concatenate({op.prefix, digits, op.suffix}, a)
		if ae != nil do return {}, fault.out_of_memory()
		path, join_err := join_path(op.dir, name, a)
		delete(name, a)
		if join_err != nil do return {}, fault.out_of_memory()
		file, err := open_file(sys, path, .Replace, a)
		if err.kind == .None {
			op.staged = path
			return file, {}
		}
		delete(path, a)
		if err.kind != .Exist do return {}, err
		fault.destroy(&err)
	}
	name, ae := strings.concatenate({op.prefix, "*", op.suffix}, a)
	if ae != nil do return {}, fault.out_of_memory()
	defer delete(name, a)
	path, join_err := join_path(op.dir, name, a)
	if join_err != nil do return {}, fault.out_of_memory()
	defer delete(path, a)
	return {}, path_error(EXISTS_CODE, "createtemp", path, a)
}

@(private)
replace_cleanup :: proc(sys: ^System, op: ^Replace_Op) {
	for file in ([2]^File{&op.file, &op.directory}) {
		err := file_close(sys, file, op.allocator)
		fault.destroy(&err)
	}
	if op.outcome == .Not_Replaced && op.staged != "" {
		err := remove_file(sys, op.staged, op.allocator)
		fault.destroy(&err)
	}
}

// Abandon drops open handles and owned strings without removing the staged file.
abandon_replace :: proc(op: ^Replace_Op) {
	for file in ([2]^File{&op.file, &op.directory}) {
		if file.handle != NO_HANDLE do _ = native_close(file.handle)
	}
	delete(op.staged, op.allocator)
	fault.destroy(&op.err)
	op^ = {}
}

replace_step :: proc(sys: ^System, op: ^Replace_Op) {
	a := op.allocator
	err: Error
	switch op.phase {
	case .Create:
		op.file, err = temp_file(sys, op)
		op.phase = .Chmod
	case .Chmod:
		code := inject(sys, .Chmod, op.staged)
		if code == 0 do code = native_chmod(op.file.handle)
		err = path_error(code, "chmod", op.staged, a)
		op.phase = .Write
	case .Write:
		end := len(op.data)
		if op.write_limit > 0 do end = op.written + min(op.write_limit, end - op.written)
		err = file_write(sys, &op.file, op.data[op.written:end], a)
		if err.kind == .None {
			op.written = end
			if end == len(op.data) do op.phase = .Sync_File
		}
	case .Sync_File:
		err = file_sync(sys, &op.file, a)
		op.phase = .Close
	case .Close:
		err = file_close(sys, &op.file, a)
		op.phase = .Staged
	case .Staged, .Done, .Failed:
	case .Rename:
		code := inject(sys, .Rename, op.target)
		if code == 0 do code = native_rename(op.staged, op.target, a)
		if code != 0 {
			paths, ae := strings.concatenate({op.staged, " ", op.target}, a)
			if ae != nil {
				err = fault.out_of_memory()
			} else {
				err = path_error(code, "rename", paths, a)
				delete(paths, a)
			}
		} else {
			op.outcome, op.phase = .Replaced_Unsynced, .Open_Dir
		}
	case .Open_Dir:
		op.directory, err = open_file(sys, op.dir, .Directory, a)
		op.phase = .Sync_Dir
	case .Sync_Dir:
		sync_err := sync_handle(sys, &op.directory, .Sync_Dir, a)
		err = merge_close(sys, &op.directory, sync_err, a)
		if err.kind == .None do op.outcome, op.phase = .Replaced, .Done
	}
	if err.kind != .None {
		op.err, op.phase = err, .Failed
		replace_cleanup(sys, op)
	}
}

stage_file :: proc(sys: ^System, dir, prefix, suffix: string, data: []byte, allocator: mem.Allocator) -> (string, Error) {
	if strings.contains(prefix, PATH_SEPARATOR) || strings.contains(suffix, PATH_SEPARATOR) {
		return "", fault.fixed(1, "createtemp: pattern contains path separator", .Invalid)
	}
	op := Replace_Op{dir = dir, prefix = prefix, suffix = suffix, data = data, allocator = allocator}
	for op.phase != .Staged && op.phase != .Failed do replace_step(sys, &op)
	if op.err.kind != .None {
		err := op.err
		delete(op.staged, allocator)
		return "", err
	}
	return op.staged, {}
}

commit_file :: proc(sys: ^System, staged, path: string, allocator: mem.Allocator) -> (Replace_Outcome, Error) {
	dir, ae := gostd.dir_path(path, allocator)
	if ae != nil {
		err := remove_file(sys, staged, allocator)
		fault.destroy(&err)
		return .Not_Replaced, fault.out_of_memory()
	}
	defer delete(dir, allocator)
	op := Replace_Op{dir = dir, staged = staged, target = path, allocator = allocator, phase = .Rename}
	for op.phase != .Done && op.phase != .Failed do replace_step(sys, &op)
	return op.outcome, op.err
}

// Renames in order, then syncs dir once. All targets are in dir.
commit_files :: proc(sys: ^System, dir: string, staged, targets: []string, outcomes: []Replace_Outcome, allocator: mem.Allocator) -> Error {
	assert(len(staged) == len(targets) && len(targets) == len(outcomes))
	for &outcome in outcomes do outcome = .Not_Replaced
	for target, i in targets {
		rename := Replace_Op{staged = staged[i], target = target, allocator = allocator, phase = .Rename}
		replace_step(sys, &rename)
		outcomes[i] = rename.outcome
		if rename.err.kind != .None do return rename.err
	}
	op := Replace_Op{dir = dir, allocator = allocator, phase = .Open_Dir, outcome = .Replaced_Unsynced}
	for op.phase == .Open_Dir || op.phase == .Sync_Dir do replace_step(sys, &op)
	if op.err.kind != .None do return op.err
	for &outcome in outcomes do outcome = .Replaced
	return {}
}

replace_file :: proc(sys: ^System, path: string, data: []byte, allocator: mem.Allocator) -> (Replace_Outcome, Error) {
	dir, ae := gostd.dir_path(path, allocator)
	if ae != nil do return .Not_Replaced, fault.out_of_memory()
	defer delete(dir, allocator)
	if strings.contains_rune(path, 0) do return .Not_Replaced, path_error(INVALID_PATH, "open", path, allocator)
	end := len(path)
	for end > 0 && path[end-1] == '/' do end -= 1
	base := path[strings.last_index_byte(path[:end], '/')+1:end]
	prefix, pe := strings.concatenate({base, "."}, allocator)
	if pe != nil do return .Not_Replaced, fault.out_of_memory()
	defer delete(prefix, allocator)
	staged, err := stage_file(sys, dir, prefix, ".tmp", data, allocator)
	if err.kind != .None do return .Not_Replaced, err
	defer delete(staged, allocator)
	return commit_file(sys, staged, path, allocator)
}
