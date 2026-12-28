package process

import "core:sys/linux"
import "core:sys/posix"

@(private)
exec_access :: proc(path: cstring) -> (posix.Errno, posix.Errno) {
	code := posix.Errno(linux.faccessat2(linux.AT_FDCWD, path, linux.X_OK, linux.FD_Flags{.EACCESS}))
	if code != .ENOSYS && code != .EPERM do return code, code
	if posix.getuid() != posix.geteuid() || posix.getgid() != posix.getegid() do return code, code
	return code, posix.Errno(linux.faccessat(linux.AT_FDCWD, path, linux.X_OK))
}
