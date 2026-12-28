package process

import "core:mem"
import win "core:sys/windows"

import "../fault"

@(private)
WINDOWS_PATH_OPS :: Windows_Path_Ops{nil, windows_stat, windows_same_file}

@(private)
windows_stat :: proc(_: rawptr, path: string, allocator: mem.Allocator) -> (info: Windows_Path_Stat, err: mem.Allocator_Error) {
	if has_nul(path) do return {operation = "Stat", code = i32(win.ERROR_INVALID_PARAMETER)}, nil
	native := windows_wide(path, allocator) or_return
	defer delete(native, allocator)
	name := cstring16(raw_data(native))
	attributes: win.WIN32_FILE_ATTRIBUTE_DATA
	if win.GetFileAttributesExW(name, win.GetFileExInfoStandard, &attributes) {
		if attributes.dwFileAttributes & win.FILE_ATTRIBUTE_REPARSE_POINT == 0 {
			return {directory = attributes.dwFileAttributes & win.FILE_ATTRIBUTE_DIRECTORY != 0}, nil
		}
	} else {
		code := win.GetLastError()
		if code == win.ERROR_FILE_NOT_FOUND || code == win.ERROR_PATH_NOT_FOUND {
			return {operation = "GetFileAttributesEx", code = i32(code)}, nil
		}
	}
	handle := win.CreateFileW(name, 0, win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE, nil, win.OPEN_EXISTING, win.FILE_FLAG_BACKUP_SEMANTICS, nil)
	if !valid_handle(handle) do return {operation = "CreateFile", code = i32(win.GetLastError())}, nil
	defer close_handle(handle)
	meta: win.BY_HANDLE_FILE_INFORMATION
	if !win.GetFileInformationByHandle(handle, &meta) {
		return {operation = "GetFileInformationByHandle", code = i32(win.GetLastError())}, nil
	}
	return {directory = meta.dwFileAttributes & win.FILE_ATTRIBUTE_DIRECTORY != 0}, nil
}

@(private)
windows_identity :: proc(path: string, allocator: mem.Allocator) -> (id: [3]u32, ok: bool, err: mem.Allocator_Error) {
	native := windows_wide(path, allocator) or_return
	defer delete(native, allocator)
	handle := win.CreateFileW(cstring16(raw_data(native)), 0, win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE, nil, win.OPEN_EXISTING, win.FILE_FLAG_BACKUP_SEMANTICS | win.FILE_FLAG_OPEN_REPARSE_POINT, nil)
	if !valid_handle(handle) do return
	defer close_handle(handle)
	info: win.BY_HANDLE_FILE_INFORMATION
	if !win.GetFileInformationByHandle(handle, &info) do return
	return {info.dwVolumeSerialNumber, info.nFileIndexHigh, info.nFileIndexLow}, true, nil
}

@(private)
windows_same_file :: proc(_: rawptr, a, b: string, allocator: mem.Allocator) -> (same: bool, err: mem.Allocator_Error) {
	a_id, a_ok := windows_identity(a, allocator) or_return
	if !a_ok do return
	b_id, b_ok := windows_identity(b, allocator) or_return
	return b_ok && a_id == b_id, nil
}

look_path :: proc(name: string, inherited: []string, allocator: mem.Allocator) -> (path: string, err: fault.Error) {
	return windows_lookup(name, inherited, WINDOWS_PATH_OPS, false, allocator)
}

find_program :: proc(name: string, inherited: []string, allocator: mem.Allocator) -> (path: string, err: fault.Error) {
	return windows_lookup(name, inherited, WINDOWS_PATH_OPS, true, allocator)
}
