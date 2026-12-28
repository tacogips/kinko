package bws

import "core:mem"
import "core:os"
import "core:strings"
import win "core:sys/windows"

import "../fault"
import "../gostd"
import "../storage"

read_config_file :: proc(path, _: string, a: mem.Allocator) -> (map[string]string, fault.Error) {
	before, err := storage.lstat(nil, path, a)
	if err.kind != .None do return nil, fault.wrap(err, "inspect BWS config", a)
	if before.kind == .Symlink do return nil, fault.fixed(1, "BWS config must not be a symlink")
	clean, ae := gostd.clean_path(path, a)
	if ae != nil do return nil, fault.out_of_memory()
	if strings.index_byte(clean, 0) >= 0 do return nil, fault.fixed(1, "open BWS config: invalid argument")
	wide := win.utf8_to_utf16(clean, a)
	if wide == nil do return nil, fault.out_of_memory()
	file := win.CreateFileW(cstring16(raw_data(wide)), win.GENERIC_READ, win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE,
		nil, win.OPEN_EXISTING, win.FILE_FLAG_BACKUP_SEMANTICS | win.FILE_FLAG_OPEN_REPARSE_POINT, nil)
	if file == win.INVALID_HANDLE_VALUE do return nil, config_path_error("open BWS config", "open", clean, i32(win.GetLastError()), a)
	defer win.CloseHandle(file)
	info: win.BY_HANDLE_FILE_INFORMATION
	if !win.GetFileInformationByHandle(file, &info) {
		return nil, config_path_error("inspect opened BWS config", "stat", clean, i32(win.GetLastError()), a)
	}
	inode := u64(info.nFileIndexHigh) << 32 | u64(info.nFileIndexLow)
	if u64(info.dwVolumeSerialNumber) != before.device || inode != before.inode {
		return nil, fault.fixed(1, "BWS config changed while being opened")
	}
	return nil, fault.fixed(1, "BWS config must be a regular file with mode 0600")
}

secure_home_mode :: proc(_: string, _: mem.Allocator) -> fault.Error { return {} }

write_child_config :: proc(path, contents: string, a: mem.Allocator) -> fault.Error {
	file: storage.File
	e := storage.create_new(nil, path, &file, a)
	if e.kind != .None do return e
	err := storage.file_write(nil, &file, transmute([]byte)contents, a)
	close := storage.file_close(nil, &file, a)
	if err.kind != .None {
		fault.destroy(&close)
		return err
	}
	return close
}

bws_temp_directory :: os.temp_directory
