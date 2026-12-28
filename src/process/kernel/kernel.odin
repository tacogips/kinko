// Pure rules for one captured child process. Raven extracts this package to Lean.
package capture

NONE :: u8(0)
TIMEOUT :: u8(1)
TOO_LARGE :: u8(2)
IO :: u8(3)

EXITED :: u8(0) // waitpid returned the child
OUT_CLOSED :: u8(1)
ERR_CLOSED :: u8(2)
KILLED :: u8(3) // SIGKILL was sent
FAILED_TIMEOUT :: u8(4)
FAILED_TOO_LARGE :: u8(5)
FAILED_IO :: u8(6)

State :: struct {
	reaped, out_closed, err_closed, killed: bool,
	failure: u8,
}

done :: proc(s: State) -> bool {
	return s.reaped && (s.failure != NONE || (s.out_closed && s.err_closed))
}

// must_kill holds only while the process ID is still ours.
must_kill :: proc(s: State) -> bool {
	return s.failure != NONE && !s.reaped && !s.killed
}

// step applies one event. The first failure wins, and a finished call does not change.
step :: proc(s: State, event: u8) -> State {
	next := s
	if done(s) {
		return next
	}
	if event == EXITED {
		next.reaped = true
	} else if event == OUT_CLOSED {
		next.out_closed = true
	} else if event == ERR_CLOSED {
		next.err_closed = true
	} else if event == KILLED {
		if must_kill(s) {
			next.killed = true
		}
	} else if s.failure == NONE {
		if event == FAILED_TIMEOUT {
			next.failure = TIMEOUT
		} else if event == FAILED_TOO_LARGE {
			next.failure = TOO_LARGE
		} else if event == FAILED_IO {
			next.failure = IO
		}
	}
	return next
}
