package process

import "core:sys/posix"

@(private)
exec_access :: proc(path: cstring) -> (posix.Errno, posix.Errno) {
	if posix.faccessat(posix.AT_FDCWD, path, {.X_OK}, {.EACCESS}) == .OK do return nil, nil
	code := posix.errno()
	return code, code
}
