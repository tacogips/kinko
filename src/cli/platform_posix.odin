#+build darwin, linux
package cli

import "core:sys/posix"

import "../app"

@(private)
ignore_pipe_notification :: proc "c" (_: posix.Signal) {}

install_sigpipe :: proc() {
	// A caught signal is reset on exec. SIG_IGN would survive into the child.
	posix.signal(.SIGPIPE, ignore_pipe_notification)
}

explorer_check :: proc(_: ^app.Output) -> bool {
	return false
}
