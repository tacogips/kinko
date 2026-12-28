#+build darwin, linux
package bws

import "core:mem"
import "core:strings"
import "core:sys/posix"
import "../fault"
import "../gostd"

read_config_file :: proc(path, selected: string, a: mem.Allocator) -> (map[string]string, fault.Error) {
	if strings.index_byte(path, 0) >= 0 {
		return nil, config_path_error("inspect BWS config", "lstat", path, i32(posix.Errno.EINVAL), a)
	}
	original, ae := strings.clone_to_cstring(path, a)
	if ae != nil do return nil, fault.out_of_memory()
	before, after: posix.stat_t
	if posix.lstat(original, &before) != .OK {
		return nil, config_path_error("inspect BWS config", "lstat", path, i32(posix.errno()), a)
	}
	if posix.S_ISLNK(before.st_mode) do return nil, fault.fixed(1, "BWS config must not be a symlink")
	clean, ce := gostd.clean_path(path, a)
	if ce != nil do return nil, fault.out_of_memory()
	p, pe := strings.clone_to_cstring(clean, a)
	if pe != nil do return nil, fault.out_of_memory()
	fd: posix.FD
	for {
		fd = posix.open(p, {.NOFOLLOW, .NONBLOCK, .CLOEXEC}, {})
		if fd >= 0 do break
		code := posix.errno()
		if code == .EINTR do continue
		heading := "inspect opened BWS config" if code == .ELOOP else "open BWS config"
		return nil, config_path_error(heading, "open", clean, i32(code), a)
	}
	defer posix.close(fd)
	if posix.fstat(fd, &after) != .OK {
		return nil, config_path_error("inspect opened BWS config", "stat", clean, i32(posix.errno()), a)
	}
	if before.st_dev != after.st_dev || before.st_ino != after.st_ino {
		return nil, fault.fixed(1, "BWS config changed while being opened")
	}
	if !posix.S_ISREG(after.st_mode) || after.st_mode & (posix.S_IRWXU | posix.S_IRWXG | posix.S_IRWXO) != {.IRUSR, .IWUSR} {
		return nil, fault.fixed(1, "BWS config must be a regular file with mode 0600")
	}
	if after.st_uid != posix.getuid() do return nil, fault.fixed(1, "BWS config must be owned by the current user")
	return parse_config(&fd, read_config_bytes, selected, a)
}

read_config_bytes :: proc(data: rawptr, buf: []byte) -> (int, i32) {
	for {
		n := posix.read((^posix.FD)(data)^, raw_data(buf), uint(len(buf)))
		if n >= 0 do return int(n), 0
		code := posix.errno()
		if code != .EINTR do return 0, i32(code)
	}
}

secure_home_mode :: proc(path: string, a: mem.Allocator) -> fault.Error {
	p, ae := strings.clone_to_cstring(path, a)
	if ae != nil do return fault.out_of_memory()
	defer delete(p, a)
	if posix.chmod(p, {.IRUSR, .IWUSR, .IXUSR}) == .OK do return {}
	return config_path_error("chmod BWS home", "chmod", path, i32(posix.errno()), a)
}

write_child_config :: proc(path, contents: string, a: mem.Allocator) -> fault.Error {
	p, ae := strings.clone_to_cstring(path, a)
	if ae != nil do return fault.out_of_memory()
	defer delete(p, a)
	fd := posix.open(p, {.WRONLY, .CREAT, .EXCL, .NOFOLLOW, .CLOEXEC}, {.IRUSR, .IWUSR})
	if fd < 0 do return config_path_error("write BWS config", "open", path, i32(posix.errno()), a)
	err: fault.Error
	bytes := transmute([]byte)contents
	for len(bytes) > 0 {
		n := posix.write(fd, raw_data(bytes), uint(len(bytes)))
		if n > 0 {
			bytes = bytes[n:]
		} else {
			code := posix.errno() if n < 0 else posix.Errno.EIO
			if code == .EINTR do continue
			err = config_path_error("write BWS config", "write", path, i32(code), a)
			break
		}
	}
	if posix.close(fd) != .OK && err.kind == .None {
		err = config_path_error("write BWS config", "close", path, i32(posix.errno()), a)
	}
	return err
}
