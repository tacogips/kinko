#+build darwin, linux
package process

import "core:mem"
import "core:sys/posix"

import "../gostd"
import capture "kernel"

Unix_Child :: struct { pid: posix.pid_t, stdin, stdout, stderr: posix.FD }
Unix_Ops :: struct {
	ctx: rawptr,
	spawn: proc(ctx: rawptr, r: ^Request, child: ^Unix_Child, secret: mem.Allocator) -> posix.Errno,
	poll: proc(ctx: rawptr, fds: []posix.pollfd, timeout_ms: i32) -> (ready: int, err: posix.Errno),
	read: proc(ctx: rawptr, fd: posix.FD, buffer: []byte) -> (n: int, err: posix.Errno),
	write: proc(ctx: rawptr, fd: posix.FD, bytes: []byte) -> (n: int, err: posix.Errno),
	close: proc(ctx: rawptr, fd: posix.FD),
	waitpid: proc(ctx: rawptr, pid: posix.pid_t, no_hang: bool) -> (reaped: posix.pid_t, status: i32, err: posix.Errno),
	kill: proc(ctx: rawptr, pid: posix.pid_t) -> posix.Errno,
	now: proc(ctx: rawptr) -> i64,
	sleep: proc(ctx: rawptr, ns: i64),
}

// Borrows ops, which must outlive the runner.
unix_runner :: proc(ops: ^Unix_Ops) -> Runner {
	return {ops, proc(data: rawptr, r: Request, secret, allocator: mem.Allocator) -> Result {
		return run_captured_unix((^Unix_Ops)(data), r, secret, allocator)
	}}
}

run_captured :: proc(_: rawptr, r: Request, secret, allocator: mem.Allocator) -> Result {
	ops := os_ops()
	return run_captured_unix(&ops, r, secret, allocator)
}

@(private)
wait_unix :: proc(ops: ^Unix_Ops, pid: posix.pid_t, no_hang: bool) -> (posix.pid_t, i32, posix.Errno) {
	for {
		reaped, status, code := ops.waitpid(ops.ctx, pid, no_hang)
		if code != .EINTR do return reaped, status, code
	}
}

@(private)
observe_unix :: proc(c: ^Capture, exit: ^Exit, ops: ^Unix_Ops, pid: posix.pid_t, no_hang: bool) {
	if c.state.reaped do return
	reaped, status, code := wait_unix(ops, pid, no_hang)
	if code != nil {
		capture_failure(c, capture.FAILED_IO, "wait: ", i32(code))
	} else if reaped == 0 && no_hang {
		return
	} else {
		decoded := decode_status(status)
		if reaped != pid || decoded.signal == 0x7f {
			capture_failure(c, capture.FAILED_IO, "wait: invalid child status")
		} else {
			exit^ = decoded
		}
	}
	c.state = capture.step(c.state, capture.EXITED)
}

@(private)
close_unix :: proc(ops: ^Unix_Ops, fd: ^posix.FD) {
	if fd^ == -1 do return
	ops.close(ops.ctx, fd^)
	fd^ = -1
}

@(private)
Unix_Failure :: struct { event: u8, text: string, code: posix.Errno }

@(private)
finish_unix :: proc(c: ^Capture, exit: ^Exit, ops: ^Unix_Ops, pid: posix.pid_t, failure: Unix_Failure) {
	observe_unix(c, exit, ops, pid, true)
	if capture.done(c.state) do return
	capture_failure(c, failure.event, failure.text, i32(failure.code))
	if capture.must_kill(c.state) {
		for ops.kill(ops.ctx, pid) == .EINTR {}
		c.state = capture.step(c.state, capture.KILLED)
		observe_unix(c, exit, ops, pid, false)
	}
}

@(private)
read_unix :: proc(c: ^Capture, stream: int, ops: ^Unix_Ops, fd: ^posix.FD, buffer: []byte, start, timeout: i64) -> Unix_Failure {
	n: int
	code: posix.Errno
	for {
		n, code = ops.read(ops.ctx, fd^, buffer)
		if code != .EINTR do break
		if timeout != 0 && timeout_remaining(start, ops.now(ops.ctx), timeout) == 0 {
			return {capture.FAILED_TIMEOUT, "timed out", nil}
		}
	}
	if code == .EAGAIN do return {}
	if code != nil do return {capture.FAILED_IO, "read output: ", code}
	if n < 0 || n > len(buffer) do return {capture.FAILED_IO, "read output: ", .EIO}
	if n == 0 {
		close_unix(ops, fd)
		event := capture.OUT_CLOSED if stream == 0 else capture.ERR_CLOSED
		c.state = capture.step(c.state, event)
		return {}
	}
	if stream == 0 && n > c.stdout_limit - c.output[0].used {
		return {capture.FAILED_TOO_LARGE, "output too large", nil}
	}
	if !add_output(c, stream, buffer[:n]) do return {capture.FAILED_IO, "out of memory", nil}
	return {}
}

@(private)
write_unix :: proc(ops: ^Unix_Ops, fd: ^posix.FD, remaining: ^[]byte, start, timeout: i64) -> Unix_Failure {
	n: int
	code: posix.Errno
	for {
		part := remaining^[:min(READ_SIZE, len(remaining^))]
		n, code = ops.write(ops.ctx, fd^, part)
		if code != .EINTR do break
		if timeout != 0 && timeout_remaining(start, ops.now(ops.ctx), timeout) == 0 {
			return {capture.FAILED_TIMEOUT, "timed out", nil}
		}
	}
	if code == .EAGAIN do return {}
	if code == .EPIPE {
		close_unix(ops, fd)
		return {}
	}
	if code != nil do return {capture.FAILED_IO, "write input: ", code}
	if n <= 0 || n > min(READ_SIZE, len(remaining^)) do return {capture.FAILED_IO, "write input: ", .EIO}
	remaining^ = remaining^[n:]
	if len(remaining^) == 0 do close_unix(ops, fd)
	return {}
}

run_captured_unix :: proc(ops: ^Unix_Ops, r: Request, secret, allocator: mem.Allocator) -> Result {
	if err := validate_start(r.path, r.argv, r.env, allocator); err.kind != .None {
		return {failure = .Start, text = err.text}
	}

	start := ops.now(ops.ctx)
	child: Unix_Child
	request := r
	if code := ops.spawn(ops.ctx, &request, &child, secret); code != nil {
		buffer: [1024]byte
		err := start_error(r.path, gostd.errno_text(i32(code), buffer[:]), allocator)
		return {failure = .Start, text = err.text}
	}
	defer close_unix(ops, &child.stdin)
	defer close_unix(ops, &child.stdout)
	defer close_unix(ops, &child.stderr)

	c: Capture
	init_capture(&c, r.stdout_limit, allocator)
	defer destroy_capture(&c)
	exit: Exit
	buffer: [READ_SIZE]byte
	defer wipe(buffer[:])
	input := r.stdin
	if len(input) == 0 do close_unix(ops, &child.stdin)
	pause: i64 = NS_PER_MS
	for !capture.done(c.state) {
		remaining := timeout_remaining(start, ops.now(ops.ctx), r.timeout_ns)
		if remaining == 0 {
			finish_unix(&c, &exit, ops, child.pid, {capture.FAILED_TIMEOUT, "timed out", nil})
			break
		}
		if c.state.out_closed && c.state.err_closed {
			observe_unix(&c, &exit, ops, child.pid, true)
			if capture.done(c.state) do break
			remaining = timeout_remaining(start, ops.now(ops.ctx), r.timeout_ns)
			if remaining == 0 do continue
			if child.stdin == -1 {
				if remaining > 0 do ops.sleep(ops.ctx, min(pause, remaining))
				pause = min(pause * 2, 10 * NS_PER_MS)
				continue
			}
		}

		items := [3]posix.pollfd{
			{fd = child.stdout, events = {.IN}},
			{fd = child.stderr, events = {.IN}},
			{fd = child.stdin, events = {.OUT}},
		}
		length := 2 if child.stdin == -1 else 3
		wait_ms := -1 if r.timeout_ns == 0 else poll_milliseconds(remaining)
		ready, code := ops.poll(ops.ctx, items[:length], wait_ms)
		if code == .EINTR do continue
		failure: Unix_Failure
		if code != nil {
			failure = {capture.FAILED_IO, "read output: ", code}
		} else if ready > 0 {
			fds := [2]^posix.FD{&child.stdout, &child.stderr}
			for fd, i in fds {
				if fd^ == -1 || items[i].revents == {} do continue
				failure = read_unix(&c, i, ops, fd, buffer[:], start, r.timeout_ns)
				if failure.event != 0 do break
			}
			if failure.event == 0 && child.stdin != -1 && items[2].revents != {} {
				failure = write_unix(ops, &child.stdin, &input, start, r.timeout_ns)
			}
		}
		if failure.event != 0 {
			finish_unix(&c, &exit, ops, child.pid, failure)
			break
		}
	}
	complete_status(&c, exit, false)
	return capture_result(&c, secret)
}
