#+build darwin, linux
package process

import "core:mem"
import "core:sys/posix"

import "../fault"
import "../gostd"
import capture "kernel"

Piped_End :: enum u8 { None, Closed, Timeout, Io }

// Owns the child and its pipe ends until stop_piped. A zero value is stopped.
// May be moved. Any context borrowed by ops must live until the last use.
Piped :: struct { ops: Unix_Ops, child: Unix_Child }

piped_ops :: proc() -> Unix_Ops {
	ops := os_ops()
	ops.spawn = spawn_piped
	return ops
}

start_piped :: proc(path: string, argv, env: []string, secret, allocator: mem.Allocator) -> (Piped, fault.Error) {
	return start_piped_with(piped_ops(), path, argv, env, secret, allocator)
}

start_piped_with :: proc(ops: Unix_Ops, path: string, argv, env: []string, secret, allocator: mem.Allocator) -> (Piped, fault.Error) {
	if err := validate_start(path, argv, env, allocator); err.kind != .None do return {}, err
	r := Request{path = path, argv = argv, env = env}
	child: Unix_Child
	if code := ops.spawn(ops.ctx, &r, &child, secret); code != nil {
		buffer: [gostd.ERRNO_TEXT_MIN]byte
		return {}, start_error(path, gostd.errno_text(i32(code), buffer[:]), allocator)
	}
	assert(child.pid > 0 && child.stdin >= 0 && child.stdout >= 0 && child.stderr == -1)
	return {ops, child}, {}
}

piped_now :: proc(p: ^Piped) -> i64 {
	if p.ops.now == nil do return monotonic_ns()
	return p.ops.now(p.ops.ctx)
}

@(private)
piped_ready :: proc(p: ^Piped, fd: posix.FD, events: posix.Poll_Event, deadline: i64) -> Piped_End {
	for {
		now := piped_now(p)
		if now >= deadline do return .Timeout
		remaining := max(i64)
		if now >= 0 || deadline <= max(i64) + now do remaining = deadline - now
		items := [1]posix.pollfd{{fd = fd, events = events}}
		ready, code := p.ops.poll(p.ops.ctx, items[:], poll_milliseconds(remaining))
		if code == .EINTR || code == .EAGAIN do continue
		if code != nil || ready < 0 || .NVAL in items[0].revents do return .Io
		if ready > 0 && items[0].revents != {} {
			if piped_now(p) >= deadline do return .Timeout
			return .None
		}
	}
}

// Fills out by deadline. On failure the contents of out are unspecified.
piped_read :: proc(p: ^Piped, out: []byte, deadline: i64) -> Piped_End {
	if p.child.pid <= 0 || p.child.stdout < 0 do return .Closed
	for remaining := out; len(remaining) > 0; {
		if end := piped_ready(p, p.child.stdout, {.IN}, deadline); end != .None do return end
		n, code := p.ops.read(p.ops.ctx, p.child.stdout, remaining)
		if code == .EINTR || code == .EAGAIN do continue
		if code != nil || n < 0 || n > len(remaining) do return .Io
		if n == 0 do return .Closed
		remaining = remaining[n:]
	}
	return .None
}

piped_write :: proc(p: ^Piped, bytes: []byte, deadline: i64) -> Piped_End {
	if p.child.pid <= 0 || p.child.stdin < 0 do return .Closed
	for remaining := bytes; len(remaining) > 0; {
		if end := piped_ready(p, p.child.stdin, {.OUT}, deadline); end != .None do return end
		n, code := p.ops.write(p.ops.ctx, p.child.stdin, remaining)
		if code == .EINTR || code == .EAGAIN do continue
		if code == .EPIPE {
			close_unix(&p.ops, &p.child.stdin)
			return .Closed
		}
		if code != nil || n <= 0 || n > len(remaining) do return .Io
		remaining = remaining[n:]
	}
	return .None
}

stop_piped :: proc(p: ^Piped, grace_ns: i64) -> Exit {
	if p.child.pid <= 0 do return {}
	close_unix(&p.ops, &p.child.stdin)
	pid := p.child.pid
	start := piped_now(p)
	pause: i64 = NS_PER_MS
	state: capture.State
	reaped: posix.pid_t
	status: i32
	code: posix.Errno
	for {
		reaped, status, code = wait_unix(&p.ops, pid, true)
		if code != nil || reaped != 0 {
			state = capture.step(state, capture.EXITED)
			break
		}
		remaining := timeout_remaining(start, piped_now(p), grace_ns) if grace_ns > 0 else 0
		if remaining == 0 {
			state = capture.step(state, capture.FAILED_TIMEOUT)
			break
		}
		p.ops.sleep(p.ops.ctx, min(pause, remaining))
		pause = min(pause * 2, 10 * NS_PER_MS)
	}

	if capture.must_kill(state) {
		for p.ops.kill(p.ops.ctx, pid) == .EINTR {}
		state = capture.step(state, capture.KILLED)
		reaped, status, code = wait_unix(&p.ops, pid, false)
		state = capture.step(state, capture.EXITED)
	}
	close_unix(&p.ops, &p.child.stdout)
	p.child = {0, -1, -1, -1}
	exit := decode_status(status)
	if !state.reaped || code != nil || reaped != pid || exit.signal == 0x7f do return {code = 255}
	return exit
}
