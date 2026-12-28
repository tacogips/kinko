#+build darwin, linux
package main

import "core:sys/posix"

fd_open :: proc(fd: int) -> bool { return posix.fcntl(posix.FD(fd), .GETFD) != -1 }

close_standard :: proc(fd: int) { posix.close(posix.FD(fd)) }

raise_signal :: proc(n: int) {
	sig := posix.Signal(n)
	posix.signal(sig, auto_cast posix.SIG_DFL)
	mask: posix.sigset_t
	posix.sigemptyset(&mask)
	posix.sigaddset(&mask, sig)
	posix.pthread_sigmask(.UNBLOCK, &mask, nil)
	posix.raise(sig)
	posix._exit(2)
}
