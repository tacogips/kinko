#+build darwin, linux
package process

import "core:mem"
import "core:strings"
import "core:sys/posix"

import "../fault"
import "../gostd"

@(private)
UNIX_NOT_FOUND :: "executable file not found in $PATH"
@(private)
RELATIVE_PROGRAM :: "cannot run executable found relative to current directory"

// Interprets access checks without consulting the file system. fallback is the
// effective-access error again when no separate real-ID check was possible.
unix_executable :: proc(is_dir: bool, mode: u32, effective, fallback: posix.Errno) -> bool {
	if is_dir do return false
	if effective != .ENOSYS && effective != .EPERM do return effective == nil
	if fallback != .ENOSYS && fallback != .EPERM do return fallback == nil
	return mode & 0o111 != 0
}

@(private)
Path_Check :: struct {
	code: posix.Errno,
	is_dir, stat_failed: bool,
}

@(private)
stat_executable :: proc(path: string, allocator: mem.Allocator) -> (check: Path_Check, alloc_err: mem.Allocator_Error) {
	if has_nul(path) do return {code = .EINVAL, stat_failed = true}, nil
	if len(path) == max(int) do return {}, .Out_Of_Memory
	native := make([]byte, len(path) + 1, allocator) or_return
	defer delete(native, allocator)
	copy(native, path)
	name := cstring(raw_data(native))
	info: posix.stat_t
	if posix.stat(name, &info) != .OK do return {code = posix.errno(), stat_failed = true}, nil
	if posix.S_ISDIR(info.st_mode) do return {code = .EACCES, is_dir = true}, nil
	effective, fallback := exec_access(name)
	if unix_executable(false, u32(transmute(posix._mode_t)info.st_mode), effective, fallback) do return {}, nil
	if effective != .ENOSYS && effective != .EPERM do return {code = effective}, nil
	if fallback != .ENOSYS && fallback != .EPERM do return {code = fallback}, nil
	return {code = .EACCES}, nil
}

// A successful lookup returns a path owned by allocator.
look_path :: proc(name: string, inherited: []string, allocator: mem.Allocator) -> (path: string, err: fault.Error) {
	if name == "" do return "", fault.fixed(1, "exec: no command", .Invalid)
	if name == "/" do return "", fault.fixed(1, "exec: \"/\": is a directory", .Invalid)
	if strings.contains(name, "/") {
		copied, alloc_err := strings.clone(name, allocator)
		if alloc_err != nil do return "", fault.out_of_memory()
		return copied, {}
	}
	path_env, _ := env_value(inherited, "PATH", false)
	if name == "." || name == ".." || has_nul(name) || path_env == "" {
		return "", lookup_error(name, UNIX_NOT_FOUND, allocator)
	}
	for {
		separator := strings.index_byte(path_env, ':')
		entry := path_env
		if separator >= 0 {
			entry = path_env[:separator]
			path_env = path_env[separator + 1:]
		}
		dir := entry if entry != "" else "."
		raw, alloc_err := strings.concatenate({dir, "/", name}, allocator)
		if alloc_err != nil do return "", fault.out_of_memory()
		candidate, clean_err := gostd.clean_path_posix(raw, allocator)
		delete(raw, allocator)
		if clean_err != nil do return "", fault.out_of_memory()
		check, stat_err := stat_executable(candidate, allocator)
		if stat_err != nil {
			delete(candidate, allocator)
			return "", fault.out_of_memory()
		}
		if check.code == nil {
			if gostd.is_abs_path_posix(candidate) do return candidate, {}
			delete(candidate, allocator)
			return "", lookup_error(name, RELATIVE_PROGRAM, allocator)
		}
		delete(candidate, allocator)
		if separator < 0 do break
	}
	return "", lookup_error(name, UNIX_NOT_FOUND, allocator)
}

// An explicit program name is checked here, while look_path leaves it to spawn.
find_program :: proc(name: string, inherited: []string, allocator: mem.Allocator) -> (path: string, err: fault.Error) {
	if !strings.contains(name, "/") do return look_path(name, inherited, allocator)
	check, alloc_err := stat_executable(name, allocator)
	if alloc_err != nil do return "", fault.out_of_memory()
	if check.is_dir do return "", lookup_error(name, "is a directory", allocator, .Invalid)
	if check.code == nil {
		path, alloc_err = strings.clone(name, allocator)
		if alloc_err != nil do return "", fault.out_of_memory()
		return path, {}
	}
	buffer: [1024]byte
	detail := gostd.errno_text(i32(check.code), buffer[:])
	if !check.stat_failed {
		return "", lookup_error(name, detail, allocator, .Invalid)
	}
	message, err_alloc := strings.concatenate({"stat ", name, ": ", detail}, allocator)
	if err_alloc != nil do return "", fault.out_of_memory()
	defer delete(message, allocator)
	return "", lookup_error(name, message, allocator)
}
