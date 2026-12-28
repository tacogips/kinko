#+build darwin, linux
package process

import "core:sys/posix"
import "core:time"

os_ops :: proc() -> Unix_Ops {
	return {
		spawn = spawn_captured,
		poll = proc(_: rawptr, fds: []posix.pollfd, timeout_ms: i32) -> (int, posix.Errno) {
			n := posix.poll(raw_data(fds), posix.nfds_t(len(fds)), timeout_ms)
			if n < 0 do return 0, posix.errno()
			return int(n), nil
		},
		read = proc(_: rawptr, fd: posix.FD, bytes: []byte) -> (int, posix.Errno) {
			n := posix.read(fd, raw_data(bytes), len(bytes))
			if n < 0 do return 0, posix.errno()
			return int(n), nil
		},
		write = write_pipe,
		close = proc(_: rawptr, fd: posix.FD) { posix.close(fd) },
		waitpid = proc(_: rawptr, pid: posix.pid_t, no_hang: bool) -> (posix.pid_t, i32, posix.Errno) {
			status: i32
			reaped := posix.waitpid(pid, &status, {.NOHANG} if no_hang else {})
			if reaped < 0 do return 0, 0, posix.errno()
			return reaped, status, nil
		},
		kill = proc(_: rawptr, pid: posix.pid_t) -> posix.Errno {
			if posix.kill(pid, .SIGKILL) != .OK do return posix.errno()
			return nil
		},
		now = proc(_: rawptr) -> i64 { return monotonic_ns() },
		sleep = proc(_: rawptr, ns: i64) { time.sleep(time.Duration(ns)) },
	}
}

@(private)
write_pipe :: proc(_: rawptr, fd: posix.FD, bytes: []byte) -> (int, posix.Errno) {
	when ODIN_OS == .Darwin {
		// spawn_captured installed F_SETNOSIGPIPE on this descriptor.
		n := posix.write(fd, raw_data(bytes), len(bytes))
		if n < 0 do return 0, posix.errno()
		return int(n), nil
	} else {
		// Consume only a SIGPIPE caused by this write. Keep the caller's
		// disposition and any pre-existing pending signal intact.
		mask, prior, pending: posix.sigset_t
		posix.sigemptyset(&mask)
		posix.sigaddset(&mask, .SIGPIPE)
		if code := posix.pthread_sigmask(.BLOCK, &mask, &prior); code != nil do return 0, code
		defer posix.pthread_sigmask(.SETMASK, &prior, nil)
		posix.sigpending(&pending)
		had_pending := posix.sigismember(&pending, .SIGPIPE) == 1

		n := posix.write(fd, raw_data(bytes), len(bytes))
		if n >= 0 do return int(n), nil
		code := posix.errno()
		if code == .EPIPE && !had_pending {
			posix.sigpending(&pending)
			if posix.sigismember(&pending, .SIGPIPE) == 1 {
				signal: posix.Signal
				posix.sigwait(&mask, &signal)
			}
		}
		return 0, code
	}
}
