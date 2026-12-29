#+build darwin, linux
package storage

import "core:mem"
import "core:strings"
import "core:sys/posix"
import "../fault"

Handle :: distinct int
NO_HANDLE :: Handle(0)
INVALID_PATH :: Os_Code(posix.Errno.EINVAL)
NOT_DIRECTORY :: Os_Code(posix.Errno.ENOTDIR)
IO_ERROR :: Os_Code(posix.Errno.EIO)
EXISTS_CODE :: Os_Code(posix.Errno.EEXIST)

@(private)
is_absent :: proc(code: Os_Code) -> bool { return code == Os_Code(posix.Errno.ENOENT) }
@(private)
is_exist :: proc(code: Os_Code) -> bool { return code == EXISTS_CODE }
@(private)
os_errno :: proc() -> Os_Code { return Os_Code(posix.errno()) }
@(private)
fd :: proc(h: Handle) -> posix.FD { return posix.FD(h - 1) }

@(private)
c_path :: proc(path: string, a: mem.Allocator) -> (cstring, Os_Code) {
	if strings.contains_rune(path, 0) do return nil, INVALID_PATH
	s, ae := strings.clone_to_cstring(path, a)
	if ae != nil do return nil, OOM
	return s, 0
}

@(private)
native_pid :: proc(_: rawptr) -> i64 { return i64(posix.getpid()) }

@(private)
native_process_state :: proc(_: rawptr, pid: i64) -> Process_State {
	if pid <= 0 || pid > i64(max(i32)) do return .Unknown
	if posix.kill(posix.pid_t(pid), .NONE) == .OK do return .Running
	#partial switch posix.errno() {
	case .EPERM: return .Running
	case .ESRCH: return .Gone
	}
	return .Unknown
}

@(private)
native_open :: proc(path: string, mode: Open_Mode, a: mem.Allocator) -> (Handle, Os_Code) {
	p, code := c_path(path, a)
	if code != 0 do return 0, code
	defer delete(p, a)
	flags: posix.O_Flags = {.CLOEXEC}
	switch mode {
	case .Read:
	case .Read_Regular: flags += {.NOFOLLOW, .NONBLOCK}
	case .Replace, .Intent, .Lock: flags += {.WRONLY, .CREAT, .EXCL}
	case .Append_New: flags += {.RDWR, .APPEND, .CREAT, .EXCL}
	case .Append: flags += {.RDWR, .APPEND, .NOFOLLOW}
	case .Write: flags += {.WRONLY, .CREAT, .TRUNC}
	case .Directory: flags += {.DIRECTORY}
	}
	for {
		h := posix.open(p, flags, {.IRUSR, .IWUSR})
		if h >= 0 do return Handle(int(h) + 1), 0
		code = os_errno()
		if code != Os_Code(posix.Errno.EINTR) do return 0, code
	}
}

@(private)
native_close :: proc(h: Handle) -> Os_Code {
	if posix.close(fd(h)) != .OK do return os_errno()
	return 0
}

@(private)
native_read :: proc(h: Handle, dst: []byte) -> (int, Os_Code) {
	for {
		n := posix.read(fd(h), raw_data(dst), uint(len(dst)))
		if n >= 0 do return int(n), 0
		code := os_errno()
		if code != Os_Code(posix.Errno.EINTR) do return 0, code
	}
}

@(private)
native_write :: proc(h: Handle, data: []byte) -> (int, Os_Code) {
	for {
		n := posix.write(fd(h), raw_data(data), uint(len(data)))
		if n >= 0 do return int(n), 0
		code := os_errno()
		if code != Os_Code(posix.Errno.EINTR) do return 0, code
	}
}

@(private)
native_sync :: proc(h: Handle) -> Os_Code {
	when ODIN_OS == .Darwin {
		for {
			if posix.fcntl(fd(h), posix.FCNTL_Cmd(51)) == 0 do return 0
			code := os_errno()
			if code == Os_Code(posix.Errno.ENOTSUP) do break
			if code != Os_Code(posix.Errno.EINTR) do return code
		}
	}
	for {
		if posix.fsync(fd(h)) == .OK do return 0
		code := os_errno()
		if code != Os_Code(posix.Errno.EINTR) do return code
	}
}

@(private)
native_chmod :: proc(h: Handle) -> Os_Code {
	if posix.fchmod(fd(h), {.IRUSR, .IWUSR}) != .OK do return os_errno()
	return 0
}

@(private)
native_rewind :: proc(h: Handle) -> Os_Code {
	if posix.lseek(fd(h), 0, .SET) < 0 do return os_errno()
	return 0
}

@(private)
native_truncate :: proc(h: Handle, size: i64) -> Os_Code {
	for {
		if posix.ftruncate(fd(h), posix.off_t(size)) == .OK do return 0
		code := os_errno()
		if code != Os_Code(posix.Errno.EINTR) do return code
	}
}

@(private)
native_mkdir :: proc(path: string, a: mem.Allocator) -> Os_Code {
	p, code := c_path(path, a)
	if code != 0 do return code
	defer delete(p, a)
	if posix.mkdir(p, {.IRUSR, .IWUSR, .IXUSR}) != .OK do return os_errno()
	return 0
}

@(private)
native_remove :: proc(path: string, _: mem.Allocator) -> Os_Code {
	if strings.contains_rune(path, 0) do return INVALID_PATH
	// Removing a staged file must still work after the request allocator fails.
	buf: [4096]byte
	if len(path) >= len(buf) do return Os_Code(posix.Errno.ENAMETOOLONG)
	copy(buf[:], path)
	p := cstring(&buf[0])
	if posix.unlink(p) == .OK do return 0
	unlink_code := os_errno()
	if posix.rmdir(p) == .OK do return 0
	code := os_errno()
	return unlink_code if code == NOT_DIRECTORY else code
}

@(private)
native_remove_empty_dir :: proc(path: string, expected: Stat, a: mem.Allocator) -> Os_Code {
	split := strings.last_index(path, "/") + 1
	parent_path := path[:split] if split > 0 else "."
	parent_name, code := c_path(parent_path, a)
	if code != 0 do return code
	defer delete(parent_name, a)
	parent, open_code := search_dir(nil, posix.AT_FDCWD, parent_name, parent_path)
	if open_code != 0 do return open_code
	name: cstring
	name, code = c_path(path[split:], a)
	if code == 0 {
		defer delete(name, a)
		// POSIX has no inode-conditional rmdir. Pin the parent, verify the
		// leaf immediately before deletion, and let the kernel reject links,
		// files and nonempty directories even if the leaf changes again.
		info: posix.stat_t
		if posix.fstatat(parent, name, &info, {.SYMLINK_NOFOLLOW}) != .OK {
			code = os_errno()
		} else if info.st_mode & posix.S_IFMT != posix.S_IFDIR {
			code = NOT_DIRECTORY
		} else if u64(info.st_dev) != expected.device || u64(info.st_ino) != expected.inode {
			code = Os_Code(posix.Errno.ESTALE)
		} else if posix.unlinkat(parent, name, {.REMOVEDIR}) != .OK {
			code = os_errno()
		}
	}
	if posix.close(parent) != .OK && code == 0 do code = os_errno()
	return code
}

@(private)
native_rename :: proc(old, target: string, a: mem.Allocator) -> Os_Code {
	p, ec := c_path(old, a)
	if ec != 0 do return ec
	defer delete(p, a)
	q, qc := c_path(target, a)
	if qc != 0 do return qc
	defer delete(q, a)
	if posix.rename(p, q) != 0 do return os_errno()
	return 0
}

@(private)
convert_stat :: proc(s: ^posix.stat_t) -> Stat {
	kind := File_Kind.Other
	switch s.st_mode & posix.S_IFMT {
	case posix.S_IFREG: kind = .Regular
	case posix.S_IFDIR: kind = .Directory
	case posix.S_IFLNK: kind = .Symlink
	}
	return {kind, i64(s.st_size), i64(s.st_mtim.tv_sec), u64(s.st_dev), u64(s.st_ino)}
}

@(private)
native_stat :: proc(path: string, follow: bool, a: mem.Allocator) -> (Stat, Os_Code) {
	p, code := c_path(path, a)
	if code != 0 do return {}, code
	defer delete(p, a)
	info: posix.stat_t
	rc := posix.stat(p, &info) if follow else posix.lstat(p, &info)
	if rc != .OK do return {}, os_errno()
	return convert_stat(&info), 0
}

@(private)
native_fstat :: proc(h: Handle) -> (Stat, Os_Code) {
	info: posix.stat_t
	if posix.fstat(fd(h), &info) != .OK do return {}, os_errno()
	return convert_stat(&info), 0
}

@(private)
native_list :: proc(path: string, names: ^[dynamic]string, a: mem.Allocator) -> Os_Code {
	p, code := c_path(path, a)
	if code != 0 do return code
	defer delete(p, a)
	dir := posix.opendir(p)
	if dir == nil do return os_errno()
	for {
		posix.errno(.NONE)
		ent := posix.readdir(dir)
		if ent == nil {
			code = os_errno()
			break
		}
		name := string(cstring(&ent.d_name[0]))
		if name == "." || name == ".." do continue
		code = append_name(names, name, a)
		if code != 0 do break
	}
	if posix.closedir(dir) != .OK && code == 0 do code = os_errno()
	return code
}

@(private)
native_remove_at :: proc(sys: ^System, parent: posix.FD, name: cstring, path: string, a: mem.Allocator) -> Error {
	if code := inject(sys, .Remove, path); code != 0 do return path_error(code, "unlinkat", path, a)
	if posix.unlinkat(parent, name, {}) == .OK do return {}
	unlink_code := os_errno()
	if is_absent(unlink_code) do return {}
	if unlink_code != Os_Code(posix.Errno.EPERM) && unlink_code != Os_Code(posix.Errno.EISDIR) && unlink_code != Os_Code(posix.Errno.EACCES) {
		return path_error(unlink_code, "unlinkat", path, a)
	}
	if code := inject(sys, .Open_Dir, path); code != 0 do return path_error(code, "open", path, a)
	code: Os_Code
	child: posix.FD
	for {
		child = posix.openat(parent, name, {.DIRECTORY, .NOFOLLOW, .CLOEXEC})
		if child >= 0 do break
		code = os_errno()
		if code == Os_Code(posix.Errno.EINTR) do continue
		if is_absent(code) do return {}
		if code == NOT_DIRECTORY || code == Os_Code(posix.Errno.ELOOP) {
			return path_error(unlink_code, "unlinkat", path, a)
		}
		return path_error(code, "open", path, a)
	}
	dir := posix.fdopendir(child)
	if dir == nil {
		code = os_errno()
		_ = posix.close(child)
		return path_error(code, "open", path, a)
	}
	err := native_remove_children(sys, child, dir, path, a)
	if posix.closedir(dir) != .OK && err.kind == .None do err = path_error(os_errno(), "close", path, a)
	if err.kind != .None do return err
	if posix.unlinkat(parent, name, {.REMOVEDIR}) != .OK {
		code = os_errno()
		if !is_absent(code) do return path_error(code, "unlinkat", path, a)
	}
	return {}
}

@(private)
native_remove_children :: proc(sys: ^System, child: posix.FD, dir: posix.DIR, path: string, a: mem.Allocator) -> Error {
	if code := inject(sys, .List_Dir, path); code != 0 do return path_error(code, "readdirent", path, a)
	first: Error
	for {
		names: [128]cstring
		count := 0
		defer { for name in names[:count] do delete(name, a) }
		for count < len(names) {
			posix.errno(.NONE)
			ent := posix.readdir(dir)
			if ent == nil {
				code := os_errno()
				if code != 0 {
					if first.kind != .None do return first
					return path_error(code, "readdirent", path, a)
				}
				break
			}
			name := string(cstring(&ent.d_name[0]))
			if name == "." || name == ".." do continue
			owned, ae := strings.clone_to_cstring(name, a)
			if ae != nil {
				fault.destroy(&first)
				return fault.out_of_memory()
			}
			names[count] = owned
			count += 1
		}
		removed := false
		for name in names[:count] {
			nested, ae := join_path(path, string(name), a)
			if ae != nil {
				fault.destroy(&first)
				return fault.out_of_memory()
			}
			err := native_remove_at(sys, child, name, nested, a)
			delete(nested, a)
			if err.kind == .None {
				removed = true
			} else if first.kind == .None {
				first = err
			} else {
				fault.destroy(&err)
			}
		}
		if count < len(names) do return first
		// Successful removals can invalidate iteration offsets. If the whole
		// batch failed, advance so those entries cannot block later batches.
		if removed do posix.rewinddir(dir)
	}
}

@(private)
native_remove_tree :: proc(sys: ^System, path: string, a: mem.Allocator) -> Error {
	p, code := c_path(path, a)
	if code != 0 do return path_error(code, "unlinkat", path, a)
	defer delete(p, a)
	return native_remove_at(sys, posix.AT_FDCWD, p, path, a)
}

@(private)
native_contains :: proc(sys: ^System, want: Stat, path: string, a: mem.Allocator) -> (bool, Error) {
	candidate, ae := strings.clone(path, a)
	if ae != nil do return false, fault.out_of_memory()
	defer delete(candidate, a)
	h: posix.FD = -1
	defer { if h >= 0 { _ = posix.close(h) } }
	for {
		p, code := c_path(candidate, a)
		if code != 0 do return false, path_error(code, "open", candidate, a)
		h, code = search_dir(sys, posix.AT_FDCWD, p, candidate)
		delete(p, a)
		if code == 0 do break
		if !is_absent(code) && code != NOT_DIRECTORY do return false, path_error(code, "open", candidate, a)
		parent, e := gostd_dir(candidate, a)
		if e != nil do return false, fault.out_of_memory()
		if parent == candidate {
			delete(parent, a)
			return false, path_error(code, "open", candidate, a)
		}
		delete(candidate, a)
		candidate = parent
	}
	last: Stat
	have_last := false
	for {
		code := inject(sys, .Stat, candidate)
		info: Stat
		if code == 0 do info, code = native_fstat(Handle(int(h) + 1))
		if code != 0 do return false, path_error(code, "stat", candidate, a)
		if info.device == want.device && info.inode == want.inode do return true, {}
		if have_last && info.device == last.device && info.inode == last.inode do return false, {}
		last, have_last = info, true
		parent, ec := search_dir(sys, h, "..", candidate)
		if ec != 0 do return false, path_error(ec, "open", candidate, a)
		_ = posix.close(h)
		h = parent
	}
}
