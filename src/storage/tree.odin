package storage

import "core:crypto"
import "core:mem"
import "core:slice"
import "core:strings"
import "../fault"
import "../gostd"

File_Kind :: enum u8 { Other, Regular, Directory, Symlink }
Stat :: struct { kind: File_Kind, size, mtime_seconds: i64, device, inode: u64 }
File :: struct { handle: Handle, path: string } // path borrows

@(private)
Open_Mode :: enum { Read, Replace, Intent, Lock, Append_New, Append, Write, Directory, Read_Regular }
gostd_dir :: gostd.dir_path

@(private)
query_stat :: proc(sys: ^System, path: string, follow: bool, a: mem.Allocator) -> (Stat, Error) {
	step := Step.Stat if follow else Step.Lstat
	op := "stat" if follow else "lstat"
	code := inject(sys, step, path)
	info: Stat
	if code == 0 do info, code = native_stat(path, follow, a)
	return info, path_error(code, op, path, a)
}

lstat :: proc(sys: ^System, path: string, allocator: mem.Allocator) -> (Stat, Error) {
	return query_stat(sys, path, false, allocator)
}

stat :: proc(sys: ^System, path: string, allocator: mem.Allocator) -> (Stat, Error) {
	return query_stat(sys, path, true, allocator)
}

make_dir :: proc(sys: ^System, path: string, allocator: mem.Allocator) -> Error {
	code := inject(sys, .Make_Dir, path)
	if code == 0 do code = native_mkdir(path, allocator)
	return path_error(code, "mkdir", path, allocator)
}

make_dirs :: proc(sys: ^System, path: string, allocator: mem.Allocator) -> Error {
	info, err := stat(sys, path, allocator)
	if err.kind == .None {
		if info.kind == .Directory do return {}
		return path_error(NOT_DIRECTORY, "mkdir", path, allocator)
	}
	if err.kind == .Out_Of_Memory do return err
	fault.destroy(&err)

	parent, ae := gostd.dir_path(path, allocator)
	if ae != nil do return fault.out_of_memory()
	defer delete(parent, allocator)
	if parent != path && parent != "." {
		err = make_dirs(sys, parent, allocator)
		if err.kind != .None do return err
	}
	err = make_dir(sys, path, allocator)
	if err.kind != .None && err.kind != .Out_Of_Memory {
		// Another process may have created the directory in the meantime.
		current, retry := lstat(sys, path, allocator)
		if retry.kind == .None && current.kind == .Directory do fault.destroy(&err)
		if retry.kind == .Out_Of_Memory {
			fault.destroy(&err)
			return retry
		}
		fault.destroy(&retry)
	}
	return err
}

@(private)
append_name :: proc(names: ^[dynamic]string, name: string, a: mem.Allocator) -> Os_Code {
	owned, ae := strings.clone(name, a)
	if ae != nil do return OOM
	if _, append_err := append(names, owned); append_err != nil {
		delete(owned, a)
		return OOM
	}
	return 0
}

destroy_names :: proc(names: []string, a: mem.Allocator) {
	for name in names do delete(name, a)
	delete(names, a)
}

list_dir :: proc(sys: ^System, path: string, allocator: mem.Allocator) -> ([]string, Error) {
	// safety: a dynamic array with no capacity allocates nothing until it grows.
	names := make([dynamic]string, allocator)
	defer delete(names)
	code := inject(sys, .List_Dir, path)
	if code == 0 do code = native_list(path, &names, allocator)
	if code == 0 {
		list, ae := slice.clone(names[:], allocator)
		if ae == nil {
			slice.sort(list)
			return list, {}
		}
		code = OOM
	}
	for name in names do delete(name, allocator)
	return nil, path_error(code, "open", path, allocator)
}

remove_tree :: proc(sys: ^System, path: string, allocator: mem.Allocator) -> Error {
	if path == "" do return {}
	end := len(path)
	for end > 0 && path[end-1] == '/' do end -= 1
	start := strings.last_index_byte(path[:end], '/')+1
	base := path[start:end]
	if base == "." || base == ".." || end == 0 {
		return path_error(INVALID_PATH, "RemoveAll", path, allocator)
	}
	return native_remove_tree(sys, path[:end], allocator)
}

contains :: proc(sys: ^System, dir, path: string, allocator: mem.Allocator) -> (bool, Error) {
	info, err := stat(sys, dir, allocator)
	if err.kind != .None do return false, err
	return native_contains(sys, info, path, allocator)
}

@(private)
open_file :: proc(sys: ^System, path: string, mode: Open_Mode, a: mem.Allocator) -> (File, Error) {
	step := Step.Open
	switch mode {
	case .Read, .Read_Regular, .Append:
	case .Directory: step = .Open_Dir
	case .Replace, .Intent, .Lock, .Append_New, .Write: step = .Create
	}
	code := inject(sys, step, path)
	handle: Handle
	if code == 0 do handle, code = native_open(path, mode, a)
	if code != 0 do return {}, path_error(code, "open", path, a)
	return {handle, path}, {}
}

create_new :: proc(sys: ^System, path: string, file: ^File, allocator: mem.Allocator) -> Error {
	f, err := open_file(sys, path, .Append_New, allocator)
	if err.kind == .None do file^ = f
	return err
}

open_append :: proc(sys: ^System, path: string, file: ^File, allocator: mem.Allocator) -> Error {
	f, err := open_file(sys, path, .Append, allocator)
	if err.kind == .None do file^ = f
	return err
}

// The caller must confirm the open handle's kind with file_stat before reading.
open_regular :: proc(sys: ^System, path: string, file: ^File, allocator: mem.Allocator) -> Error {
	f, err := open_file(sys, path, .Read_Regular, allocator)
	if err.kind == .None do file^ = f
	return err
}

READ_CHUNK :: 1024 * 1024
Read_End :: enum u8 { Exact, Short, Grown }

// On Exact, the caller owns the buffer and must wipe it before releasing it.
file_read_sized :: proc(sys: ^System, file: ^File, size: int, allocator: mem.Allocator) -> (data: []byte, end: Read_End, err: Error) {
	assert(size >= 0)
	buffer, ae := make([]byte, size, allocator)
	if ae != nil do return nil, .Exact, fault.out_of_memory()
	published := false
	defer if !published {
		if size > 0 do crypto.zero_explicit(raw_data(buffer), size)
		delete(buffer, allocator)
	}

	probe: [1]byte
	defer crypto.zero_explicit(&probe, size_of(probe))
	offset := 0
	for {
		dst := probe[:]
		if offset < size do dst = buffer[offset:offset + min(size - offset, READ_CHUNK)]
		code := inject(sys, .Read, file.path)
		n: int
		if code == 0 do n, code = native_read(file.handle, dst)
		if code != 0 do return nil, .Exact, path_error(code, "read", file.path, allocator)
		if offset == size {
			if n != 0 do return nil, .Grown, {}
			break
		}
		if n == 0 do return nil, .Short, {}
		offset += n
	}
	published = true
	return buffer, .Exact, {}
}

@(private)
read_contents :: proc(sys: ^System, file: ^File, a: mem.Allocator) -> ([]byte, Error) {
	code := inject(sys, .Read, file.path)
	if code != 0 do return nil, path_error(code, "read", file.path, a)
	// safety: a dynamic array with no capacity allocates nothing until it grows.
	content := make([dynamic]byte, a)
	defer delete(content)
	buf: [32768]byte
	for {
		n, ec := native_read(file.handle, buf[:])
		if ec != 0 do return nil, path_error(ec, "read", file.path, a)
		if n == 0 do break
		if _, ae := append(&content, ..buf[:n]); ae != nil do return nil, fault.out_of_memory()
	}
	result, ae := slice.clone(content[:], a)
	if ae != nil do return nil, fault.out_of_memory()
	return result, {}
}

file_read :: proc(sys: ^System, file: ^File, allocator: mem.Allocator) -> ([]byte, Error) {
	if code := native_rewind(file.handle); code != 0 do return nil, path_error(code, "read", file.path, allocator)
	return read_contents(sys, file, allocator)
}

file_stat :: proc(sys: ^System, file: ^File, allocator: mem.Allocator) -> (Stat, Error) {
	code := inject(sys, .Stat, file.path)
	info: Stat
	if code == 0 do info, code = native_fstat(file.handle)
	return info, path_error(code, "stat", file.path, allocator)
}

file_write :: proc(sys: ^System, file: ^File, bytes: []byte, allocator: mem.Allocator) -> Error {
	code := inject(sys, .Write, file.path)
	for offset := 0; code == 0 && offset < len(bytes); {
		n, ec := native_write(file.handle, bytes[offset:])
		code = ec
		if n == 0 && code == 0 do code = IO_ERROR
		offset += n
	}
	return path_error(code, "write", file.path, allocator)
}

file_truncate :: proc(sys: ^System, file: ^File, size: i64, allocator: mem.Allocator) -> Error {
	code := inject(sys, .Truncate, file.path)
	if code == 0 do code = native_truncate(file.handle, size)
	return path_error(code, "truncate", file.path, allocator)
}

@(private)
sync_handle :: proc(sys: ^System, file: ^File, step: Step, a: mem.Allocator) -> Error {
	code := inject(sys, step, file.path)
	if code == 0 {
		custom := sys != nil && sys.flush != nil
		code = sys.flush(sys.data, file.handle) if custom else native_sync(file.handle)
	}
	return path_error(code, "sync", file.path, a)
}

file_sync :: proc(sys: ^System, file: ^File, allocator: mem.Allocator) -> Error {
	return sync_handle(sys, file, .Sync_File, allocator)
}

file_close :: proc(sys: ^System, file: ^File, allocator: mem.Allocator) -> Error {
	if file.handle == NO_HANDLE do return {}
	code := inject(sys, .Close, file.path)
	// Consume the descriptor even when a test injects a reported close failure.
	actual := native_close(file.handle)
	file.handle = NO_HANDLE
	return path_error(code if code != 0 else actual, "close", file.path, allocator)
}

@(private)
merge_close :: proc(sys: ^System, file: ^File, err: Error, a: mem.Allocator) -> Error {
	close_err := file_close(sys, file, a)
	if err.kind == .None do return close_err
	fault.destroy(&close_err)
	return err
}

read_file :: proc(sys: ^System, path: string, allocator: mem.Allocator) -> ([]byte, Error) {
	file, err := open_file(sys, path, .Read, allocator)
	if err.kind != .None do return nil, err
	data, read_err := read_contents(sys, &file, allocator)
	err = merge_close(sys, &file, read_err, allocator)
	if err.kind != .None {
		delete(data, allocator)
		return nil, err
	}
	return data, {}
}

// The caller owns the returned envelope bytes. Links are resolved by open.
read_envelope :: proc(sys: ^System, path: string, allocator: mem.Allocator) -> ([]byte, Error) {
	file, err := open_file(sys, path, .Read, allocator)
	if err.kind != .None do return nil, err
	info, stat_err := file_stat(sys, &file, allocator)
	sized := stat_err.kind == .None && info.kind == .Regular && info.size >= 0 && info.size <= i64(max(int))
	fault.destroy(&stat_err)

	data: []byte
	if sized {
		end: Read_End
		data, end, err = file_read_sized(sys, &file, int(info.size), allocator)
		if err.kind == .None && end != .Exact do data, err = file_read(sys, &file, allocator)
	} else {
		data, err = read_contents(sys, &file, allocator)
	}
	err = merge_close(sys, &file, err, allocator)
	if err.kind != .None {
		delete(data, allocator)
		return nil, err
	}
	return data, {}
}

write_private :: proc(sys: ^System, path: string, data: []byte, allocator: mem.Allocator) -> Error {
	file, err := open_file(sys, path, .Write, allocator)
	if err.kind != .None do return err
	err = file_write(sys, &file, data, allocator)
	return merge_close(sys, &file, err, allocator)
}

remove_file :: proc(sys: ^System, path: string, allocator: mem.Allocator) -> Error {
	code := inject(sys, .Remove, path)
	if code == 0 do code = native_remove(path, allocator)
	return path_error(code, "remove", path, allocator)
}

// expected is the identity of the directory recorded when it was created.
// A missing identity or a changed entry is a refusal, even for an empty directory.
remove_empty_dir :: proc(sys: ^System, path: string, expected: Stat, allocator: mem.Allocator) -> Error {
	leaf := path[strings.last_index_byte(path, '/')+1:]
	if leaf == "" || leaf == "." || leaf == ".." || expected.kind != .Directory || expected.inode == 0 {
		return path_error(INVALID_PATH, "rmdir", path, allocator)
	}
	code := inject(sys, .Remove, path)
	if code == 0 do code = native_remove_empty_dir(path, expected, allocator)
	return path_error(code, "rmdir", path, allocator)
}
