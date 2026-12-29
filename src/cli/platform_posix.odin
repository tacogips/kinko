#+build darwin, linux
package cli

import "core:sys/posix"

@(private)
ignore_pipe_notification :: proc "c" (_: posix.Signal) {}

install_sigpipe :: proc() {
	// A caught signal is reset on exec. SIG_IGN would survive into the child.
	posix.signal(.SIGPIPE, ignore_pipe_notification)
}
