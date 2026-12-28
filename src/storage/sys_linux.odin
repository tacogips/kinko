package storage

import "core:mem"
import "core:strings"
import "core:sys/linux"
import "core:sys/posix"
import "../fault"

@(private)
native_hostname :: proc(_: rawptr, a: mem.Allocator) -> (string, Error) {
	info: posix.utsname
	if posix.uname(&info) != 0 do return "", path_error(os_errno(), "uname", "", a)
	name := string(cstring(&info.nodename[0]))
	if len(name) == 0 || len(name) == 64 {
		data, err := read_file(nil, "/proc/sys/kernel/hostname", a)
		if err.kind != .None do return "", err
		defer delete(data, a)
		fallback, ae := strings.clone(strings.trim_right(string(data), "\n"), a)
		if ae != nil do return "", fault.out_of_memory()
		return fallback, {}
	}
	host, ae := strings.clone(name, a)
	if ae != nil do return "", fault.out_of_memory()
	return host, {}
}

@(private)
search_dir :: proc(sys: ^System, parent: posix.FD, p: cstring, display: string) -> (posix.FD, Os_Code) {
	code := inject(sys, .Open_Dir, display)
	if code != 0 do return -1, code
	for {
		h, err := linux.openat(linux.Fd(parent), p, {.PATH, .DIRECTORY, .CLOEXEC}, {})
		if err == .NONE do return posix.FD(h), 0
		if err != .EINTR do return -1, Os_Code(err)
	}
}
