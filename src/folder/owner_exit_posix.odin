#+build darwin, linux
package folder

import "base:runtime"
import "core:c"
import "core:sync"
import "core:sys/posix"

import "../fault"
import "../gostd"

@(private)
OWNER_SIGNALS :: [?]posix.Signal{.SIGINT, .SIGTERM, .SIGHUP}

@(private)
owner_signals: struct {
	mutex: sync.Mutex,
	pipes: [2]posix.FD,
	write_fd, writers: i32,
	previous: [len(OWNER_SIGNALS)]posix.sigaction_t,
	count: int,
}

@(private)
platform_exit :: proc() -> Owner_Exit {
	return {nil, owner_arm, owner_wait, owner_disarm}
}

@(private)
owner_signal :: proc "c" (_: posix.Signal) {
	context = runtime.default_context()
	code := posix.errno()
	sync.atomic_add_explicit(&owner_signals.writers, 1, .Seq_Cst)
	fd := sync.atomic_load_explicit(&owner_signals.write_fd, .Seq_Cst) - 1
	if fd >= 0 {
		notice: byte = 1
		posix.write(posix.FD(fd), &notice, 1)
	}
	sync.atomic_sub_explicit(&owner_signals.writers, 1, .Seq_Cst)
	posix.errno(code)
}

@(private)
owner_error :: proc(code: posix.Errno) -> fault.Error {
	buffer: [gostd.ERRNO_TEXT_MIN]byte
	return message(context.allocator, "register folder owner exit signals: ", gostd.errno_text(i32(code), buffer[:]))
}

@(private)
owner_arm :: proc(_: rawptr) -> fault.Error {
	sync.mutex_lock(&owner_signals.mutex)
	defer sync.mutex_unlock(&owner_signals.mutex)
	if owner_signals.count != 0 do return fault.fixed(1, "folder owner exit signals already in use")
	fds: [2]posix.FD
	if posix.pipe(&fds) != .OK do return owner_error(posix.errno())
	owner_signals.pipes = fds
	armed := false
	defer if !armed do reset_signals()
	for fd in fds {
		if posix.fcntl(fd, .SETFD, c.int(posix.FD_CLOEXEC)) == -1 do return owner_error(posix.errno())
		if posix.fcntl(fd, .SETFL, c.int(posix.O_NONBLOCK)) == -1 do return owner_error(posix.errno())
	}
	action: posix.sigaction_t
	action.sa_handler = owner_signal
	action.sa_flags = {.RESTART}
	posix.sigemptyset(&action.sa_mask)
	for signal in OWNER_SIGNALS do posix.sigaddset(&action.sa_mask, signal)
	sync.atomic_store_explicit(&owner_signals.write_fd, i32(fds[1]) + 1, .Relaxed)
	for signal, i in OWNER_SIGNALS {
		if posix.sigaction(signal, &action, &owner_signals.previous[i]) != .OK do return owner_error(posix.errno())
		owner_signals.count += 1
	}
	armed = true
	return {}
}

@(private)
owner_wait :: proc(_: rawptr) {
	item := posix.pollfd{fd = owner_signals.pipes[0], events = {.IN}}
	for posix.poll(&item, 1, -1) < 0 {
		if posix.errno() != .EINTR do return
	}
}

@(private)
reset_signals :: proc() {
	signals := OWNER_SIGNALS
	for owner_signals.count > 0 {
		owner_signals.count -= 1
		i := owner_signals.count
		posix.sigaction(signals[i], &owner_signals.previous[i], nil)
	}
	sync.atomic_store_explicit(&owner_signals.write_fd, 0, .Seq_Cst)
	// A handler that already read the old descriptor must finish before it can be reused.
	for sync.atomic_load_explicit(&owner_signals.writers, .Seq_Cst) != 0 do posix.sched_yield()
	for fd in owner_signals.pipes do posix.close(fd)
}

@(private)
owner_disarm :: proc(_: rawptr) {
	sync.mutex_lock(&owner_signals.mutex)
	defer sync.mutex_unlock(&owner_signals.mutex)
	if owner_signals.count != 0 do reset_signals()
}
