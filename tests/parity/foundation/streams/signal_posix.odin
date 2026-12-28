#+build darwin, linux
package main

import "core:sys/posix"

prepare_signal :: proc(mode: string) {
	if mode == "ignore" {
		posix.signal(.SIGPIPE, auto_cast posix.SIG_IGN)
	} else {
		posix.signal(.SIGPIPE, auto_cast posix.SIG_DFL)
	}
	if mode == "blocked" {
		mask: posix.sigset_t
		posix.sigemptyset(&mask)
		posix.sigaddset(&mask, .SIGPIPE)
		posix.pthread_sigmask(.BLOCK, &mask, nil)
	}
}
