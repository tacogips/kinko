package storage

import "core:mem"
import "core:strings"
import "core:sys/posix"
import "../fault"

@(private)
native_hostname :: proc(_: rawptr, a: mem.Allocator) -> (string, Error) {
	buf: [256]byte
	if posix.gethostname(raw_data(buf[:]), len(buf)) != .OK {
		return "", path_error(os_errno(), "gethostname", "", a)
	}
	host, ae := strings.clone(string(cstring(&buf[0])), a)
	if ae != nil do return "", fault.out_of_memory()
	return host, {}
}

@(private)
search_dir :: proc(sys: ^System, parent: posix.FD, p: cstring, display: string) -> (posix.FD, Os_Code) {
	code := inject(sys, .Open_Dir, display)
	if code != 0 do return -1, code
	for {
		h := posix.openat(parent, p, posix.O_SEARCH + {.DIRECTORY, .CLOEXEC})
		if h >= 0 do return h, 0
		code = os_errno()
		if code != Os_Code(posix.Errno.EINTR) do return -1, code
	}
}
