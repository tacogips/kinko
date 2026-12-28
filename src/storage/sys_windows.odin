package storage

import "core:mem"
import "core:strings"
import win "core:sys/windows"
import "../fault"
import "../gostd"

Handle :: struct { value: win.HANDLE, append_mode: bool }
NO_HANDLE :: Handle{}
INVALID_PATH :: Os_Code(-1)
NOT_DIRECTORY :: Os_Code(267)
IO_ERROR :: Os_Code(29)
EXISTS_CODE :: Os_Code(win.ERROR_FILE_EXISTS)

@(private)
SHARE_HELD :: win.FILE_SHARE_READ | win.FILE_SHARE_WRITE
@(private)
SHARE_ALL :: SHARE_HELD | win.FILE_SHARE_DELETE

foreign import kernel32 "system:kernel32.lib"

@(private)
foreign kernel32 {
	GetComputerNameExW :: proc "system" (kind: win.DWORD, name: win.LPWSTR, size: ^win.DWORD) -> win.BOOL ---
}

@(private)
is_absent :: proc(code: Os_Code) -> bool {
	return code == Os_Code(win.ERROR_FILE_NOT_FOUND) || code == Os_Code(win.ERROR_PATH_NOT_FOUND) || code == 53
}

@(private)
is_exist :: proc(code: Os_Code) -> bool {
	return code == EXISTS_CODE || code == Os_Code(win.ERROR_ALREADY_EXISTS)
}

@(private)
win_error :: proc() -> Os_Code { return Os_Code(win.GetLastError()) }

@(private)
wide_path :: proc(path: string, a: mem.Allocator) -> ([]u16, Os_Code) {
	if strings.contains_rune(path, 0) || len(path) > int(max(i32)) do return nil, INVALID_PATH
	length: i32
	if len(path) > 0 {
		length = win.MultiByteToWideChar(win.CP_UTF8, 0, raw_data(path), i32(len(path)), nil, 0)
		if length == 0 do return nil, win_error()
	}
	text, ae := make([]u16, int(length)+1, a)
	if ae != nil do return nil, OOM
	if length > 0 && win.MultiByteToWideChar(win.CP_UTF8, 0, raw_data(path), i32(len(path)), raw_data(text), length) == 0 {
		code := win_error()
		delete(text, a)
		return nil, code
	}
	return text, 0
}

@(private)
native_pid :: proc(_: rawptr) -> i64 { return i64(win.GetCurrentProcessId()) }

@(private)
native_process_state :: proc(_: rawptr, _: i64) -> Process_State { return .Unknown }

@(private)
native_hostname :: proc(_: rawptr, a: mem.Allocator) -> (string, Error) {
	name: [256]u16
	size := win.DWORD(len(name))
	if !GetComputerNameExW(5, raw_data(name[:]), &size) {
		return "", path_error(win_error(), "GetComputerNameEx", "", a)
	}
	host, ae := win.utf16_to_utf8(name[:size], a)
	if ae != nil do return "", fault.out_of_memory()
	return host, {}
}

@(private)
win_open :: proc(path: string, access, share, disposition, flags: win.DWORD, a: mem.Allocator) -> (Handle, Os_Code) {
	text, code := wide_path(path, a)
	if code != 0 do return {}, code
	defer delete(text, a)
	h := win.CreateFileW(win.LPCWSTR(raw_data(text)), access, share, nil, disposition, flags, nil)
	if h == win.INVALID_HANDLE_VALUE do return {}, win_error()
	return Handle{value = h}, 0
}

@(private)
native_open :: proc(path: string, mode: Open_Mode, a: mem.Allocator) -> (Handle, Os_Code) {
	access, share, disposition, flags := win.GENERIC_READ, SHARE_ALL, win.OPEN_EXISTING, win.FILE_ATTRIBUTE_NORMAL
	switch mode {
	case .Read: flags = win.FILE_FLAG_BACKUP_SEMANTICS
	case .Replace, .Intent, .Lock:
		access, disposition, flags = win.GENERIC_WRITE, win.CREATE_NEW, win.FILE_FLAG_OPEN_REPARSE_POINT
		if mode == .Lock do share = SHARE_HELD
	case .Append_New, .Append:
		access = win.GENERIC_READ | win.GENERIC_WRITE
		flags = win.FILE_FLAG_OPEN_REPARSE_POINT
		if mode == .Append_New do disposition = win.CREATE_NEW
	case .Write: access, disposition = win.GENERIC_WRITE, win.CREATE_ALWAYS
	case .Directory: access, flags = win.FILE_READ_ATTRIBUTES, win.FILE_FLAG_BACKUP_SEMANTICS
	}
	h, code := win_open(path, access, share, disposition, flags, a)
	if code == 0 && mode == .Append {
		info, ec := native_fstat(h)
		if ec != 0 || info.kind == .Symlink {
			_ = native_close(h)
			return {}, ec if ec != 0 else Os_Code(1920)
		}
	}
	h.append_mode = mode == .Append || mode == .Append_New
	return h, code
}

@(private)
native_close :: proc(h: Handle) -> Os_Code {
	if !win.CloseHandle(h.value) do return win_error()
	return 0
}

@(private)
native_read :: proc(h: Handle, dst: []byte) -> (int, Os_Code) {
	n: win.DWORD
	if !win.ReadFile(h.value, raw_data(dst), win.DWORD(min(len(dst), int(max(i32)))), &n, nil) {
		code := win_error()
		if code != Os_Code(win.ERROR_HANDLE_EOF) do return 0, code
	}
	return int(n), 0
}

@(private)
native_write :: proc(h: Handle, data: []byte) -> (int, Os_Code) {
	n: win.DWORD
	position: win.OVERLAPPED
	overlapped: ^win.OVERLAPPED
	if h.append_mode {
		position.Offset = max(u32)
		position.OffsetHigh = max(u32)
		overlapped = &position
	}
	if !win.WriteFile(h.value, raw_data(data), win.DWORD(min(len(data), int(max(i32)))), &n, overlapped) do return 0, win_error()
	return int(n), 0
}

@(private)
native_sync :: proc(h: Handle) -> Os_Code {
	if !win.FlushFileBuffers(h.value) do return win_error()
	return 0
}

@(private)
native_chmod :: proc(_: Handle) -> Os_Code { return 0 }

@(private)
native_rewind :: proc(h: Handle) -> Os_Code {
	if !win.SetFilePointerEx(h.value, 0, nil, win.FILE_BEGIN) do return win_error()
	return 0
}

@(private)
native_truncate :: proc(h: Handle, size: i64) -> Os_Code {
	old: win.LARGE_INTEGER
	if !win.SetFilePointerEx(h.value, 0, &old, win.FILE_CURRENT) do return win_error()
	if !win.SetFilePointerEx(h.value, win.LARGE_INTEGER(size), nil, win.FILE_BEGIN) do return win_error()
	code: Os_Code
	if !win.SetEndOfFile(h.value) do code = win_error()
	if !win.SetFilePointerEx(h.value, old, nil, win.FILE_BEGIN) && code == 0 do code = win_error()
	return code
}

@(private)
native_mkdir :: proc(path: string, a: mem.Allocator) -> Os_Code {
	text, code := wide_path(path, a)
	if code != 0 do return code
	defer delete(text, a)
	if !win.CreateDirectoryW(win.LPCWSTR(raw_data(text)), nil) do return win_error()
	return 0
}

@(private)
native_remove :: proc(path: string, _: mem.Allocator) -> Os_Code {
	if strings.contains_rune(path, 0) || len(path) > int(max(i32)) do return INVALID_PATH
	if path == "" do return Os_Code(win.ERROR_PATH_NOT_FOUND)
	// Removal is also used after an allocation failure.
	text: [32768]u16
	if win.MultiByteToWideChar(win.CP_UTF8, 0, raw_data(path), i32(len(path)), raw_data(text[:]), len(text)-1) == 0 {
		return win_error()
	}
	p := win.LPCWSTR(raw_data(text[:]))
	if win.DeleteFileW(p) do return 0
	file_code := win_error()
	if win.RemoveDirectoryW(p) do return 0
	dir_code := win_error()
	if dir_code != NOT_DIRECTORY do return dir_code
	if file_code != Os_Code(win.ERROR_ACCESS_DENIED) do return file_code
	attrs := win.GetFileAttributesW(p)
	if attrs == win.INVALID_FILE_ATTRIBUTES || attrs & win.FILE_ATTRIBUTE_READONLY == 0 do return file_code
	if !win.SetFileAttributesW(p, attrs & ~win.FILE_ATTRIBUTE_READONLY) do return win_error()
	if !win.DeleteFileW(p) do return win_error()
	return 0
}

@(private)
native_remove_empty_dir :: proc(path: string, expected: Stat, a: mem.Allocator) -> Os_Code {
	flags := win.FILE_FLAG_BACKUP_SEMANTICS | win.FILE_FLAG_OPEN_REPARSE_POINT
	h, code := win_open(path, win.DELETE | win.FILE_READ_ATTRIBUTES, win.FILE_SHARE_READ, win.OPEN_EXISTING, flags, a)
	if code != 0 do return code
	info: win.BY_HANDLE_FILE_INFORMATION
	if !win.GetFileInformationByHandle(h.value, &info) {
		code = win_error()
	} else if info.dwFileAttributes & (win.FILE_ATTRIBUTE_DIRECTORY | win.FILE_ATTRIBUTE_REPARSE_POINT) != win.FILE_ATTRIBUTE_DIRECTORY {
		code = NOT_DIRECTORY
	} else if u64(info.dwVolumeSerialNumber) != expected.device ||
	          (u64(info.nFileIndexHigh)<<32 | u64(info.nFileIndexLow)) != expected.inode {
		code = Os_Code(win.ERROR_ACCESS_DENIED)
	} else {
		code = remove_verified_windows_dir(h, expected)
	}
	close_code := native_close(h)
	return code if code != 0 else close_code
}

@(private)
remove_verified_windows_dir :: proc(h: Handle, expected: Stat) -> Os_Code {
	// Refuse file systems whose identity cannot be represented by Stat.
	file_id: win.FILE_ID_INFO
	if !win.GetFileInformationByHandleEx(h.value, .FileIdInfo, &file_id, size_of(file_id)) do return win_error()
	id := transmute([2]u64le)file_id.FileId.Identifier
	if id[1] != 0 || u64(id[0]) != expected.inode do return Os_Code(win.ERROR_ACCESS_DENIED)
	// FILE_DISPOSITION_INFO contains one BOOLEAN. Windows checks emptiness
	// and deletes the directory referenced by this same handle.
	delete_on_close: win.BOOLEAN = true
	if !win.SetFileInformationByHandle(h.value, .FileDispositionInfo, &delete_on_close, size_of(delete_on_close)) do return win_error()
	return 0
}

@(private)
native_rename :: proc(old, target: string, a: mem.Allocator) -> Os_Code {
	p, ec := wide_path(old, a)
	if ec != 0 do return ec
	defer delete(p, a)
	q, qc := wide_path(target, a)
	if qc != 0 do return qc
	defer delete(q, a)
	if !win.MoveFileExW(win.LPCWSTR(raw_data(p)), win.LPCWSTR(raw_data(q)), win.MOVEFILE_REPLACE_EXISTING | win.MOVEFILE_WRITE_THROUGH) do return win_error()
	return 0
}

@(private)
native_stat :: proc(path: string, follow: bool, a: mem.Allocator) -> (Stat, Os_Code) {
	flags := win.FILE_FLAG_BACKUP_SEMANTICS
	if !follow do flags |= win.FILE_FLAG_OPEN_REPARSE_POINT
	h, code := win_open(path, win.FILE_READ_ATTRIBUTES, SHARE_ALL, win.OPEN_EXISTING, flags, a)
	if code != 0 do return {}, code
	info, ec := native_fstat(h)
	cc := native_close(h)
	if ec != 0 do return {}, ec
	if cc != 0 do return {}, cc
	if follow && info.kind == .Symlink do info.kind = .Other
	return info, 0
}

@(private)
native_fstat :: proc(h: Handle) -> (Stat, Os_Code) {
	if win.GetFileType(h.value) != win.FILE_TYPE_DISK do return {}, 0
	info: win.BY_HANDLE_FILE_INFORMATION
	if !win.GetFileInformationByHandle(h.value, &info) do return {}, win_error()
	kind := File_Kind.Regular
	if info.dwFileAttributes & win.FILE_ATTRIBUTE_DIRECTORY != 0 do kind = .Directory
	if info.dwFileAttributes & win.FILE_ATTRIBUTE_REPARSE_POINT != 0 {
		tag: win.FILE_ATTRIBUTE_TAG_INFO
		if !win.GetFileInformationByHandleEx(h.value, .FileAttributeTagInfo, &tag, size_of(tag)) do return {}, win_error()
		if tag.ReparseTag & 0x20000000 != 0 do kind = .Symlink
	}
	size := i64(u64(info.nFileSizeHigh)<<32 | u64(info.nFileSizeLow))
	mtime := i64(u64(info.ftLastWriteTime.dwHighDateTime)<<32 | u64(info.ftLastWriteTime.dwLowDateTime))/10_000_000 - 11_644_473_600
	inode := u64(info.nFileIndexHigh)<<32 | u64(info.nFileIndexLow)
	return {kind, size, mtime, u64(info.dwVolumeSerialNumber), inode}, 0
}

@(private)
native_list :: proc(path: string, names: ^[dynamic]string, a: mem.Allocator) -> Os_Code {
	search, ae := join_path(path, "*", a)
	if ae != nil do return OOM
	defer delete(search, a)
	wpath, code := wide_path(search, a)
	if code != 0 do return code
	defer delete(wpath, a)
	find: win.WIN32_FIND_DATAW
	h := win.FindFirstFileW(win.LPCWSTR(raw_data(wpath)), &find)
	if h == win.INVALID_HANDLE_VALUE {
		code = win_error()
		if code == Os_Code(win.ERROR_FILE_NOT_FOUND) {
			info, ec := native_stat(path, true, a)
			if ec == 0 && info.kind == .Directory do return 0
			if ec != 0 do return ec
			return NOT_DIRECTORY
		}
		return code
	}
	for {
		end := 0
		for end < len(find.cFileName) && find.cFileName[end] != 0 do end += 1
		name, ne := win.utf16_to_utf8(find.cFileName[:end], a)
		if ne != nil {
			code = OOM
			break
		}
		if name == "." || name == ".." {
			delete(name, a)
		} else if _, app_err := append(names, name); app_err != nil {
			delete(name, a)
			code = OOM
			break
		}
		if !win.FindNextFileW(h, &find) {
			code = win_error()
			if code == Os_Code(win.ERROR_NO_MORE_FILES) do code = 0
			break
		}
	}
	if !win.FindClose(h) && code == 0 do code = win_error()
	return code
}

@(private)
native_remove_tree :: proc(sys: ^System, path: string, a: mem.Allocator) -> Error {
	// While enumerating, pin the entry without following a reparse point.
	// Denying delete-sharing prevents renaming it out from under the walk.
	code := inject(sys, .Open_Dir, path)
	h: Handle
	if code == 0 {
		h, code = win_open(path, win.FILE_READ_ATTRIBUTES, SHARE_HELD, win.OPEN_EXISTING,
			win.FILE_FLAG_OPEN_REPARSE_POINT | win.FILE_FLAG_BACKUP_SEMANTICS, a)
	}
	if is_absent(code) do return {}
	if code != 0 do return path_error(code, "open", path, a)
	info, ec := native_fstat(h)
	err: Error
	if ec != 0 {
		err = path_error(ec, "stat", path, a)
	} else if info.kind == .Directory {
		err = remove_children(sys, path, a)
	}
	cc := native_close(h)
	if err.kind != .None do return err
	if cc != 0 do return path_error(cc, "close", path, a)
	code = inject(sys, .Remove, path)
	if code == 0 do code = native_remove(path, a)
	if is_absent(code) do return {}
	return path_error(code, "unlinkat", path, a)
}

@(private)
remove_children :: proc(sys: ^System, path: string, a: mem.Allocator) -> Error {
	names, err := list_dir(sys, path, a)
	if err.kind != .None do return err
	defer destroy_names(names, a)
	first: Error
	for name in names {
		p, ae := join_path(path, name, a)
		if ae != nil {
			fault.destroy(&first)
			return fault.out_of_memory()
		}
		child_err := native_remove_tree(sys, p, a)
		delete(p, a)
		if first.kind == .None {
			first = child_err
		} else {
			fault.destroy(&child_err)
		}
	}
	return first
}

@(private)
native_contains :: proc(sys: ^System, want: Stat, path: string, a: mem.Allocator) -> (bool, Error) {
	candidate, ae := strings.clone(path, a)
	if ae != nil do return false, fault.out_of_memory()
	defer delete(candidate, a)
	resolved := false
	for {
		code := inject(sys, .Open_Dir, candidate)
		h: Handle
		if code == 0 {
			h, code = win_open(candidate, win.FILE_READ_ATTRIBUTES, SHARE_ALL, win.OPEN_EXISTING, win.FILE_FLAG_BACKUP_SEMANTICS, a)
		}
		if code == 0 {
			info: Stat
			code = inject(sys, .Stat, candidate)
			if code == 0 do info, code = native_fstat(h)
			if code != 0 {
				_ = native_close(h)
				return false, path_error(code, "stat", candidate, a)
			}
			if info.kind == .Directory {
				if info.device == want.device && info.inode == want.inode {
					_ = native_close(h)
					return true, {}
				}
				if !resolved {
					final, ec := final_path(h, a)
					_ = native_close(h)
					if ec != 0 do return false, path_error(ec, "GetFinalPathNameByHandle", candidate, a)
					delete(candidate, a)
					candidate, resolved = final, true
				} else {
					_ = native_close(h)
				}
			} else {
				_ = native_close(h)
			}
		} else if !is_absent(code) && code != NOT_DIRECTORY {
			return false, path_error(code, "open", candidate, a)
		}
		parent, pe := gostd.dir_path(candidate, a)
		if pe != nil do return false, fault.out_of_memory()
		if parent == candidate || len(parent) < gostd.volume_name_len_windows(candidate) {
			delete(parent, a)
			return false, {}
		}
		delete(candidate, a)
		candidate = parent
	}
}

@(private)
final_path :: proc(h: Handle, a: mem.Allocator) -> (string, Os_Code) {
	count := win.GetFinalPathNameByHandleW(h.value, nil, 0, 0)
	if count == 0 do return "", win_error()
	raw, ae := make([]u16, int(count), a)
	if ae != nil do return "", OOM
	defer delete(raw, a)
	n := win.GetFinalPathNameByHandleW(h.value, win.LPCWSTR(raw_data(raw)), count, 0)
	if n == 0 do return "", win_error()
	if n >= count do return "", Os_Code(win.ERROR_INSUFFICIENT_BUFFER)
	path, pe := win.utf16_to_utf8(raw[:n], a)
	if pe != nil do return "", OOM
	return path, 0
}
