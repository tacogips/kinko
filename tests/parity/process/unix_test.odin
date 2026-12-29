#+build darwin, linux
package parity_process

import "core:c"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"

import "../../../src/fault"
import "../../../src/process"
import "../../fixture"

@(test)
unix_decode_and_signal :: proc(t: ^testing.T) {
	cases := [?]struct { raw: u32, exit: process.Exit }{
		{0, {0, 0, false}}, {0x2c00, {44, 0, false}},
		{0xff9d2c00, {44, 0, false}}, {0x01002c00, {44, 0, false}},
		{0xffffff00, {255, 0, false}}, {9, {0, 9, false}}, {0x8b, {0, 11, true}},
	}
	for item in cases do testing.expect_value(t, process.decode_status(i32(item.raw)), item.exit)

	a := context.temp_allocator
	result := run_helper(t, a, 64, 5_000_000_000, nil, "signal", "15")
	testing.expect_value(t, result.failure, .None)
	testing.expect_value(t, result.code, 255)
	testing.expect_value(t, result.text, "signal: terminated")
	for word in ([3]string{"300", "16751916", "-1"}) {
		result = run_helper(t, a, 64, 5_000_000_000, nil, "exit", word)
		testing.expect_value(t, result.code, 255 if word == "-1" else 44)
	}
}

@(test)
unix_lookup :: proc(t: ^testing.T) {
	a := context.temp_allocator
	b: fixture.Bench
	fixture.make_runtime(t, &b)
	explicit := strings.concatenate({b.root, "/not-an-image"}, a) or_else ""
	if !testing.expect(t, os.write_entire_file(explicit, "not executable format\n", {.Read_User, .Write_User, .Execute_User}) == nil) do return
	path_env := strings.concatenate({"PATH=", b.root, "/./"}, a) or_else ""

	dir_path, dir := process.look_path("/", nil, a)
	testing.expect(t, dir_path == "" && dir.text == "exec: \"/\": is a directory")
	for name in ([]string{"", ".", "..", "not-a-kinko-test-program", "bad\x00name"}) {
		_, err := process.look_path(name, {path_env}, a)
		testing.expect(t, err.kind != .None)
	}
	resolved, lookup := process.look_path("not-an-image", {path_env}, a)
	testing.expect(t, lookup.kind == .None, lookup.text)
	testing.expect_value(t, resolved, explicit)
	resolved, lookup = process.look_path("/a/../b//", nil, a)
	testing.expect(t, lookup.kind == .None)
	testing.expect_value(t, resolved, "/a/../b//")
	_, err := process.start_child(explicit, {explicit}, nil, a, a)
	testing.expect_value(t, err.text, strings.concatenate({"fork/exec ", explicit, ": exec format error"}, a) or_else "")

	_, err = process.find_program(b.root, nil, a)
	testing.expect(t, strings.has_suffix(err.text, "is a directory"))
	missing := strings.concatenate({b.root, "/missing"}, a) or_else ""
	_, err = process.find_program(missing, nil, a)
	testing.expect(t, strings.has_suffix(err.text, ": no such file or directory"))
	result := process.run_captured(nil, {path = missing, argv = {missing}}, a, a)
	testing.expect_value(t, result.failure, .Start)
	testing.expect_value(t, result.text, strings.concatenate({"fork/exec ", missing, ": no such file or directory"}, a) or_else "")
}

@(test)
unix_executable_rules :: proc(t: ^testing.T) {
	for c in ([?]struct { dir: bool, mode: u32, effective, fallback: posix.Errno, ok: bool }{
		{true, 0o777, nil, nil, false},
		{false, 0o644, nil, nil, true},
		{false, 0o755, .EACCES, nil, false},
		{false, 0o644, .EPERM, nil, true},
		{false, 0o755, .ENOSYS, .EACCES, false},
		{false, 0o755, .EPERM, .ENOSYS, true},
		{false, 0o644, .ENOSYS, .EPERM, false},
	}) {
		testing.expect_value(t, process.unix_executable(c.dir, c.mode, c.effective, c.fallback), c.ok)
	}
}

@(test)
unix_stdin_pipes :: proc(t: ^testing.T) {
	a := context.temp_allocator
	data := make([]byte, 512 << 10, a) or_else nil
	for &ch, i in data do ch = byte(i % 251)
	result := run_helper(t, a, len(data), 5_000_000_000, data, "echo")
	testing.expect(t, result.failure == .None, result.text)
	testing.expect_value(t, string(result.stdout), string(data))
	testing.expect_value(t, len(result.stderr), 128 << 10)

	result = run_helper(t, a, 0, 5_000_000_000, data, "drop-input")
	testing.expect(t, result.failure == .None, result.text)
	testing.expect_value(t, result.code, 7)
	testing.expect_value(t, result.text, "exit status 7")
}

@(test)
unix_close_on_exec :: proc(t: ^testing.T) {
	a := context.temp_allocator
	b: fixture.Bench
	fixture.make_runtime(t, &b)
	output := strings.concatenate({b.root, "/descriptor-status"}, a) or_else ""

	pair: [2]posix.FD
	if !testing.expect(t, posix.pipe(&pair) == .OK) do return
	defer posix.close(pair[0])
	defer posix.close(pair[1])

	digits: [24]byte
	fd, ok := strconv.write_int(digits[:], i64(pair[0]), 10)
	if !testing.expect(t, ok) do return
	for close_on_exec in ([2]bool{false, true}) {
		flags := c.int(posix.FD_CLOEXEC) if close_on_exec else c.int(0)
		if !testing.expect(t, posix.fcntl(pair[0], .SETFD, flags) != -1) do return
		result := run_helper(t, a, 64, 5_000_000_000, nil, "fd", output, fd)
		if !testing.expect(t, result.failure == .None && result.code == 0, result.text) do return
		data, read := os.read_entire_file(output, a)
		if !testing.expect(t, read == nil) do return
		testing.expect_value(t, string(data), "closed" if close_on_exec else "open")
	}
}

Mode :: enum {
	Duplex, Timeout_Exited, Timeout_Alive, Pause, Wait_Error, Invalid_Status,
	Read_Error, Read_Interrupted_Deadline, Too_Large, Start_Error, Kill_Raced,
}

Script :: struct {
	t: ^testing.T,
	mode: Mode,
	starts, polls, reads_out, reads_err, writes, waits, kills, sleeps: int,
	closed: bit_set[Script_Fd; u8],
	now: i64,
	ended: bool,
}
Script_Fd :: enum u8 { In, Out, Err }

script_spawn :: proc(ctx: rawptr, r: ^process.Request, child: ^process.Unix_Child, _: mem.Allocator) -> posix.Errno {
	s := (^Script)(ctx)
	s.starts += 1
	testing.expect_value(s.t, r.path, "/script")
	if s.mode == .Start_Error do return .EACCES
	child^ = {99, 10 if r.stdin != nil else -1, 11, 12}
	return nil
}

script_poll :: proc(ctx: rawptr, items: []posix.pollfd, ms: i32) -> (int, posix.Errno) {
	s := (^Script)(ctx)
	s.polls += 1
	if s.mode == .Timeout_Alive || s.mode == .Timeout_Exited || s.mode == .Kill_Raced {
		if s.polls == 1 {
			testing.expect_value(s.t, ms, 5)
			s.now += 3_000_000
			return 0, .EINTR
		}
		testing.expect_value(s.t, ms, 2)
		s.now += 2_000_000
		return 0, nil
	}
	if s.polls == 1 do return 0, .EINTR
	ready := 0
	for &item in items {
		if item.fd == -1 do continue
		item.revents = item.events
		ready += 1
	}
	return ready, nil
}

script_read :: proc(ctx: rawptr, fd: posix.FD, out: []byte) -> (int, posix.Errno) {
	s := (^Script)(ctx)
	count := &s.reads_out if fd == 11 else &s.reads_err
	count^ += 1
	if count^ == 1 {
		if s.mode == .Read_Interrupted_Deadline do s.now += 5_000_000
		return 0, .EINTR
	}
	if fd == 11 && s.mode == .Read_Error do return 0, .EIO
	answer := "out" if fd == 11 else "err"
	if count^ == 2 && (s.mode == .Duplex || s.mode == .Too_Large || s.mode == .Pause) {
		copy(out, answer)
		return len(answer), nil
	}
	return 0, nil
}

script_write :: proc(ctx: rawptr, fd: posix.FD, data: []byte) -> (int, posix.Errno) {
	s := (^Script)(ctx)
	testing.expect_value(s.t, fd, 10)
	s.writes += 1
	switch s.writes {
	case 1:
		testing.expect_value(s.t, string(data), "abcdef")
		return 0, .EINTR
	case 2:
		testing.expect_value(s.t, string(data), "abcdef")
		return 2, nil
	case:
		testing.expect_value(s.t, string(data), "cdef")
		return 0, .EPIPE
	}
}

script_close :: proc(ctx: rawptr, fd: posix.FD) {
	s := (^Script)(ctx)
	flag := Script_Fd(fd - 10)
	testing.expect(s.t, flag not_in s.closed)
	s.closed += {flag}
}

script_wait :: proc(ctx: rawptr, pid: posix.pid_t, no_hang: bool) -> (posix.pid_t, i32, posix.Errno) {
	s := (^Script)(ctx)
	s.waits += 1
	testing.expect_value(s.t, pid, 99)
	testing.expect(s.t, !s.ended, "only one successful wait per child")
	if s.waits % 2 == 1 do return 0, 0, .EINTR
	if !no_hang {
		testing.expect_value(s.t, s.kills, 1)
		s.ended = true
		return pid, 0x700 if s.mode == .Kill_Raced else 9, nil
	}
	#partial switch s.mode {
	case .Duplex, .Timeout_Exited:
		s.ended = true
		return pid, 0x01000700, nil
	case .Wait_Error:
		return 0, 0, .ECHILD
	case .Invalid_Status:
		s.ended = true
		return pid, 0x7f, nil
	case:
		return 0, 0, nil
	}
}

script_kill :: proc(ctx: rawptr, pid: posix.pid_t) -> posix.Errno {
	s := (^Script)(ctx)
	testing.expect_value(s.t, pid, 99)
	testing.expect(s.t, !s.ended && s.waits > 0, "check waitpid before signaling")
	s.kills += 1
	return .ESRCH if s.mode == .Kill_Raced else nil
}

script_ops :: proc(s: ^Script) -> process.Unix_Ops {
	return {
		ctx = s, spawn = script_spawn, poll = script_poll, read = script_read, write = script_write,
		close = script_close, waitpid = script_wait, kill = script_kill,
		now = proc(ctx: rawptr) -> i64 { return ((^Script)(ctx)).now },
		sleep = proc(ctx: rawptr, ns: i64) {
			script := (^Script)(ctx)
			expected: i64 = 1_000_000 if script.sleeps == 0 else 500_000
			testing.expect_value(script.t, ns, expected)
			script.sleeps += 1
			script.now += ns
		},
	}
}

@(test)
scripted_unix_runner :: proc(t: ^testing.T) {
	for c in ([?]struct { mode: Mode, failure: process.Failure, code, kills: int, text: string }{
		{.Duplex, .None, 7, 0, "exit status 7"},
		{.Timeout_Exited, .Timeout, 7, 0, "timed out"},
		{.Timeout_Alive, .Timeout, 255, 1, "timed out"},
		{.Kill_Raced, .Timeout, 7, 1, "timed out"},
		{.Pause, .Timeout, 255, 1, "timed out"},
		{.Wait_Error, .Io, 0, 0, "wait: no child processes"},
		{.Invalid_Status, .Io, 0, 0, "wait: invalid child status"},
		{.Read_Error, .Io, 255, 1, "read output: input/output error"},
		{.Read_Interrupted_Deadline, .Timeout, 255, 1, "timed out"},
		{.Too_Large, .Too_Large, 255, 1, "output too large"},
		{.Start_Error, .Start, 0, 0, "fork/exec /script: permission denied"},
	}) {
		a := context.temp_allocator
		s := Script{t = t, mode = c.mode}
		ops := script_ops(&s)
		runner := process.unix_runner(&ops)
		r := process.Request{path = "/script", argv = {"argv0"}, stdout_limit = 50}
		#partial switch c.mode {
		case .Duplex: r.stdin = transmute([]byte)string("abcdef")
		case .Timeout_Exited, .Timeout_Alive, .Kill_Raced, .Read_Interrupted_Deadline: r.timeout_ns = 5_000_000
		case .Pause: r.timeout_ns = 1_500_000
		case .Too_Large: r.stdout_limit = 2
		case:
		}
		result := runner.run(runner.data, r, a, a)
		testing.expect_value(t, result.failure, c.failure)
		testing.expect_value(t, result.code, c.code)
		testing.expect_value(t, result.text, c.text)
		testing.expect_value(t, s.starts, 1)
		testing.expect_value(t, s.kills, c.kills)
		#partial switch c.mode {
		case .Duplex:
			testing.expect_value(t, string(result.stdout), "out")
			testing.expect_value(t, string(result.stderr), "err")
			testing.expect_value(t, s.writes, 3)
			testing.expect_value(t, s.closed, {.In, .Out, .Err})
		case .Start_Error:
			testing.expect_value(t, s.polls, 0)
			testing.expect_value(t, s.closed, {})
		case:
			testing.expect_value(t, s.closed, {.Out, .Err})
		}
		if c.mode == .Pause do testing.expect_value(t, s.sleeps, 2)
	}
}

@(test)
capture_allocates_only_final_output_in_the_secret_allocator :: proc(t: ^testing.T) {
	a := context.allocator
	for fail_at in ([3]int{1, 2, 0}) {
		s := Script{t = t, mode = .Duplex}
		ops := script_ops(&s)
		w: fixture.Wiping
		wiping := fixture.wiping_allocator(&w, {transmute([]byte)string("out")})
		f := Fail_Allocator{wiping, 0, fail_at}
		backing := mem.Allocator{fail_alloc, &f}
		result := process.run_captured_unix(&ops, {path = "/script", stdout_limit = 50}, backing, a)
		testing.expect(t, s.ended)
		testing.expect_value(t, s.kills, 0)
		testing.expect_value(t, s.closed, {.Out, .Err})
		testing.expect_value(t, result.code, 7)
		testing.expect_value(t, f.seen, 1 if fail_at == 1 else 2)
		if fail_at == 0 {
			testing.expect_value(t, result.failure, .None)
			testing.expect_value(t, result.text, "exit status 7")
			testing.expect_value(t, string(result.stdout), "out")
			testing.expect_value(t, string(result.stderr), "err")
			delete(result.text, a)
			for &byte in result.stdout do byte = 0
			delete(result.stdout, backing)
			delete(result.stderr, backing)
		} else {
			testing.expect_value(t, result.failure, .Io)
			testing.expect_value(t, result.text, "out of memory")
			testing.expect(t, result.stdout == nil && result.stderr == nil)
		}
		testing.expect(t, !w.failed && w.blocks == nil)
	}
}

@(test)
capture_keeps_the_first_failure_when_output_allocation_fails :: proc(t: ^testing.T) {
	a := context.allocator
	s := Script{t = t, mode = .Pause}
	ops := script_ops(&s)
	f := Fail_Allocator{a, 0, 1}
	result := process.run_captured_unix(&ops, {path = "/script", timeout_ns = 1_500_000, stdout_limit = 50},
		{fail_alloc, &f}, a)
	testing.expect_value(t, result.failure, .Timeout)
	testing.expect_value(t, result.text, "timed out")
	testing.expect(t, result.stdout == nil && result.stderr == nil)
	testing.expect(t, s.ended && s.kills == 1 && f.seen == 1)
	testing.expect_value(t, s.closed, {.Out, .Err})
}

@(test)
unix_runner_checks_nul_before_spawn :: proc(t: ^testing.T) {
	s := Script{t = t, mode = .Start_Error}
	ops := script_ops(&s)
	a := context.temp_allocator
	runner := process.unix_runner(&ops)
	result := runner.run(runner.data, {path = "/script", env = {"BAD=\x00"}}, a, a)
	testing.expect_value(t, result.failure, .Start)
	testing.expect_value(t, s.starts, 0)
}

PIPED_SECOND :: i64(time.Second)

piped_helper :: proc(t: ^testing.T, args: []string) -> (process.Piped, bool) {
	path := helper_path(t)
	if path == "" do return {}, false
	a := context.temp_allocator
	argv := make([]string, len(args) + 1, a) or_else nil
	if !testing.expect(t, argv != nil) do return {}, false
	argv[0] = path
	copy(argv[1:], args)
	child, err := process.start_piped(path, argv, nil, a, a)
	return child, testing.expect(t, err.kind == .None, err.text)
}

expect_piped_reaped :: proc(t: ^testing.T, pid: posix.pid_t) {
	status: i32
	testing.expect(t, posix.waitpid(pid, &status, {.NOHANG}) == -1 && posix.errno() == .ECHILD)
}

@(test)
piped_round_trip_and_graceful_stop :: proc(t: ^testing.T) {
	p, ok := piped_helper(t, {"piped-echo"})
	defer process.stop_piped(&p, 0)
	if !ok do return
	pid := p.child.pid
	for fd in ([2]posix.FD{p.child.stdin, p.child.stdout}) {
		fd_flags := posix.fcntl(fd, .GETFD)
		io_flags := posix.fcntl(fd, .GETFL)
		testing.expect(t, fd_flags >= 0 && fd_flags & posix.FD_CLOEXEC != 0)
		testing.expect(t, io_flags >= 0 && io_flags & posix.O_NONBLOCK != 0)
	}
	a := context.temp_allocator
	sent := make([]byte, 60_000, a) or_else nil
	received := make([]byte, len(sent), a) or_else nil
	if !testing.expect(t, len(sent) > 0 && len(received) == len(sent)) do return
	for &b, i in sent do b = byte(i % 251)
	testing.expect_value(t, process.piped_write(&p, sent, process.piped_now(&p) + 5 * PIPED_SECOND), .None)
	testing.expect_value(t, process.piped_read(&p, received, process.piped_now(&p) + 5 * PIPED_SECOND), .None)
	testing.expect(t, string(received) == string(sent))
	testing.expect_value(t, process.stop_piped(&p, PIPED_SECOND), process.Exit{code = 7})
	expect_piped_reaped(t, pid)
	testing.expect_value(t, process.stop_piped(&p, 0), {})
}

@(test)
piped_closed_input_keeps_output_open :: proc(t: ^testing.T) {
	p, ok := piped_helper(t, {"piped-drop-input"})
	defer process.stop_piped(&p, 0)
	if !ok do return
	pid := p.child.pid
	deadline := process.piped_now(&p) + 5 * PIPED_SECOND
	ready: [5]byte
	testing.expect_value(t, process.piped_read(&p, ready[:], deadline), .None)
	testing.expect_value(t, string(ready[:]), "ready")
	testing.expect_value(t, process.piped_write(&p, {1}, deadline), .Closed)
	testing.expect_value(t, p.child.stdin, -1)
	testing.expect_value(t, process.piped_write(&p, {1}, process.piped_now(&p) + 60 * PIPED_SECOND), .Closed)
	testing.expect_value(t, process.piped_write(&p, nil, deadline), .Closed)
	rest: [4]byte
	testing.expect_value(t, process.piped_read(&p, rest[:], deadline), .None)
	testing.expect_value(t, string(rest[:]), "rest")
	testing.expect_value(t, process.stop_piped(&p, PIPED_SECOND), process.Exit{code = 7})
	expect_piped_reaped(t, pid)
}

@(test)
piped_short_output_closes_reads :: proc(t: ^testing.T) {
	p, ok := piped_helper(t, {"streams", "1", "0", "7"})
	defer process.stop_piped(&p, 0)
	if !ok do return
	b: [2]byte
	deadline := process.piped_now(&p) + 5 * PIPED_SECOND
	testing.expect_value(t, process.piped_read(&p, b[:], deadline), .Closed)
	testing.expect_value(t, process.piped_read(&p, b[:], deadline), .Closed)
	testing.expect_value(t, process.stop_piped(&p, PIPED_SECOND), process.Exit{code = 7})
}

@(test)
piped_deadlines_and_unread_output :: proc(t: ^testing.T) {
	for args in ([2][]string{{"sleep"}, {"streams", "1048576", "0", "7"}}) {
		p, ok := piped_helper(t, args)
		defer process.stop_piped(&p, 0)
		if !ok do return
		pid := p.child.pid
		if args[0] == "sleep" {
			buf: [1]byte
			testing.expect_value(t, process.piped_read(&p, buf[:], process.piped_now(&p) + 20_000_000), .Timeout)
			data := make([]byte, 1 << 20, context.temp_allocator) or_else nil
			if !testing.expect(t, data != nil) do return
			testing.expect_value(t, process.piped_write(&p, data, process.piped_now(&p) + 20_000_000), .Timeout)
		}
		testing.expect_value(t, p.child.pid, pid)
		grace: i64 = 0 if args[0] == "sleep" else 20_000_000
		testing.expect_value(t, process.stop_piped(&p, grace), process.Exit{signal = 9})
		expect_piped_reaped(t, pid)
	}
}

@(test)
piped_wait_does_not_drain_a_descendants_output :: proc(t: ^testing.T) {
	p, ok := piped_helper(t, {"piped-held-output"})
	defer process.stop_piped(&p, 0)
	if !ok do return
	pid := p.child.pid
	buffer: [1]byte
	testing.expect_value(t, process.piped_read(&p, buffer[:], process.piped_now(&p) + 100_000_000), .Timeout)
	start := process.piped_now(&p)
	testing.expect_value(t, process.stop_piped(&p, 500_000_000), process.Exit{code = 7})
	testing.expect(t, process.piped_now(&p) - start < 500_000_000)
	expect_piped_reaped(t, pid)
}

Piped_Fault :: enum { None, Spawn, Poll, Read, Write, Wait, Kill, Pipe }
Piped_Script :: struct {
	t: ^testing.T,
	now: i64,
	fault_at: Piped_Fault,
	interrupt: bool,
	ready_after: int,
	io_count: []int,
	polls, reads, writes, waits, kills, sleeps: int,
	reaped: bool,
	closed: bit_set[Piped_Fd; u8],
}
Piped_Fd :: enum u8 { Input, Output }

scripted_piped_ops :: proc(s: ^Piped_Script) -> process.Unix_Ops {
	ops := process.piped_ops()
	ops.ctx = s
	ops.spawn = proc(ctx: rawptr, r: ^process.Request, child: ^process.Unix_Child, _: mem.Allocator) -> posix.Errno {
		s := (^Piped_Script)(ctx)
		testing.expect(s.t, r.stdin == nil && r.path == "/script" && len(r.argv) == 1 && r.argv[0] == "argv0" && len(r.env) == 0)
		if s.fault_at == .Spawn do return .EACCES
		child^ = {99, 0, 11, -1}
		return nil
	}
	ops.now = proc(ctx: rawptr) -> i64 { return (^Piped_Script)(ctx).now }
	ops.poll = proc(ctx: rawptr, items: []posix.pollfd, ms: i32) -> (int, posix.Errno) {
		s := (^Piped_Script)(ctx)
		s.polls += 1
		testing.expect(s.t, ms > 0 && len(items) == 1)
		if .OUT in items[0].events do testing.expect_value(s.t, items[0].fd, 0)
		if .IN in items[0].events do testing.expect_value(s.t, items[0].fd, 11)
		if s.fault_at == .Poll do return 0, .EIO
		if s.interrupt && s.polls == 1 {
			s.now += 1_000_000
			return 0, .EINTR
		}
		if s.polls < s.ready_after {
			s.now += i64(ms) * 1_000_000
			return 0, nil
		}
		items[0].revents = items[0].events
		return 1, nil
	}
	ops.read = proc(ctx: rawptr, fd: posix.FD, bytes: []byte) -> (int, posix.Errno) {
		s := (^Piped_Script)(ctx)
		i := s.reads
		s.reads += 1
		testing.expect_value(s.t, fd, 11)
		if s.fault_at == .Read do return 0, .EIO
		if s.interrupt && i < 2 do return 0, .EINTR if i == 0 else .EAGAIN
		if i < len(s.io_count) do return s.io_count[i], nil
		bytes[0] = byte('r')
		return 1, nil
	}
	ops.write = proc(ctx: rawptr, fd: posix.FD, bytes: []byte) -> (int, posix.Errno) {
		s := (^Piped_Script)(ctx)
		i := s.writes
		s.writes += 1
		testing.expect_value(s.t, fd, 0)
		if s.fault_at == .Write do return 0, .EIO
		if s.fault_at == .Pipe do return 0, .EPIPE
		if s.interrupt && i < 2 do return 0, .EINTR if i == 0 else .EAGAIN
		if i < len(s.io_count) do return s.io_count[i], nil
		testing.expect(s.t, len(bytes) > 0 && bytes[0] == byte('w'))
		return 1, nil
	}
	ops.close = proc(ctx: rawptr, fd: posix.FD) {
		s := (^Piped_Script)(ctx)
		testing.expect(s.t, fd == 0 || fd == 11)
		end := Piped_Fd.Input if fd == 0 else Piped_Fd.Output
		testing.expect(s.t, end not_in s.closed)
		if end == .Output do testing.expect(s.t, s.reaped || s.fault_at == .Wait)
		s.closed += {end}
	}
	ops.waitpid = proc(ctx: rawptr, pid: posix.pid_t, no_hang: bool) -> (posix.pid_t, i32, posix.Errno) {
		s := (^Piped_Script)(ctx)
		s.waits += 1
		testing.expect(s.t, pid == 99 && .Input in s.closed && .Output not_in s.closed && !s.reaped)
		if s.interrupt && s.waits == 1 do return 0, 0, .EINTR
		if s.fault_at == .Wait do return 0, 0, .ECHILD
		if no_hang && (s.fault_at == .Kill || s.interrupt) do return 0, 0, nil
		s.reaped = true
		return pid, 9 if !no_hang && s.fault_at != .Kill else 0x700, nil
	}
	ops.kill = proc(ctx: rawptr, pid: posix.pid_t) -> posix.Errno {
		s := (^Piped_Script)(ctx)
		s.kills += 1
		testing.expect(s.t, pid == 99 && s.waits > 0 && !s.reaped && .Output not_in s.closed)
		if s.interrupt && s.kills == 1 do return .EINTR
		return .ESRCH if s.fault_at == .Kill else nil
	}
	ops.sleep = proc(ctx: rawptr, ns: i64) {
		s := (^Piped_Script)(ctx)
		s.sleeps += 1
		testing.expect_value(s.t, ns, 1_000_000 if s.sleeps == 1 else 500_000)
		s.now += ns
	}
	return ops
}

start_piped_script :: proc(s: ^Piped_Script) -> (process.Piped, fault.Error) {
	a := context.temp_allocator
	return process.start_piped_with(scripted_piped_ops(s), "/script", {"argv0"}, nil, a, a)
}

@(test)
piped_short_counts_and_interrupted_syscalls :: proc(t: ^testing.T) {
	s := Piped_Script{t = t, interrupt = true}
	p, err := start_piped_script(&s)
	defer process.stop_piped(&p, 0)
	if !testing.expect(t, err.kind == .None, err.text) do return
	b: [2]byte
	testing.expect_value(t, process.piped_read(&p, b[:], PIPED_SECOND), .None)
	testing.expect_value(t, string(b[:]), "rr")
	testing.expect_value(t, process.piped_write(&p, {'w', 'w'}, PIPED_SECOND), .None)
	testing.expect_value(t, s.reads, 4)
	testing.expect_value(t, s.writes, 4)
	testing.expect_value(t, s.polls, 9)
	testing.expect_value(t, process.stop_piped(&p, 1_500_000), process.Exit{signal = 9})
	testing.expect_value(t, s.sleeps, 2)
	testing.expect_value(t, s.waits, 5)
	testing.expect_value(t, s.kills, 2)
	testing.expect_value(t, s.closed, {.Input, .Output})
	testing.expect_value(t, process.piped_now(&p), 2_500_000)
}

@(test)
piped_stopped_and_expired_calls_do_not_poll :: proc(t: ^testing.T) {
	original := posix.fcntl(0, .GETFD)
	p: process.Piped
	b: [1]byte
	// Exercise the fallback clock without depending on its epoch.
	first := process.piped_now(&p)
	testing.expect(t, process.piped_now(&p) >= first)
	for i in 0..<2 {
		s := Piped_Script{t = t, now = 1_000_000, ready_after = 2}
		if i == 1 {
			err: fault.Error
			p, err = start_piped_script(&s)
			if !testing.expect(t, err.kind == .None, err.text) do return
			testing.expect_value(t, process.piped_read(&p, nil, 0), .None)
			testing.expect_value(t, process.piped_write(&p, nil, 0), .None)
			testing.expect_value(t, process.piped_read(&p, b[:], s.now), .Timeout)
			testing.expect_value(t, process.piped_write(&p, b[:], s.now), .Timeout)
			testing.expect_value(t, s.polls, 0)
			testing.expect_value(t, process.piped_read(&p, b[:], s.now + 1), .Timeout)
			testing.expect_value(t, s.polls, 1)
			testing.expect_value(t, s.reads, 0)
			testing.expect_value(t, process.stop_piped(&p, 0), process.Exit{code = 7})
		}
		deadline := process.piped_now(&p) + 60 * PIPED_SECOND
		testing.expect_value(t, process.piped_read(&p, b[:], deadline), .Closed)
		testing.expect_value(t, process.piped_write(&p, b[:], deadline), .Closed)
		testing.expect_value(t, process.piped_read(&p, nil, deadline), .Closed)
		testing.expect_value(t, process.piped_write(&p, nil, deadline), .Closed)
		testing.expect_value(t, process.stop_piped(&p, 0), {})
		testing.expect_value(t, s.polls, i)
		testing.expect_value(t, s.waits, i)
		testing.expect_value(t, s.kills, 0)
	}
	testing.expect_value(t, posix.fcntl(0, .GETFD), original)
}

@(test)
piped_invalid_counts_and_io_failures :: proc(t: ^testing.T) {
	for count in ([3]int{0, -1, 2}) {
		s := Piped_Script{t = t, io_count = {count}}
		p, err := start_piped_script(&s)
		defer process.stop_piped(&p, 0)
		if !testing.expect(t, err.kind == .None, err.text) do return
		b: [1]byte
		testing.expect_value(t, process.piped_read(&p, b[:], PIPED_SECOND), .Closed if count == 0 else .Io)
		testing.expect_value(t, process.piped_write(&p, b[:], PIPED_SECOND), .Io)
		testing.expect_value(t, s.reads, 1)
		testing.expect_value(t, s.writes, 1)
	}
	for which in ([?]Piped_Fault{.Spawn, .Poll, .Read, .Write, .Wait, .Kill, .Pipe}) {
		s := Piped_Script{t = t, fault_at = which}
		p, err := start_piped_script(&s)
		if which == .Spawn {
			testing.expect_value(t, err.text, "fork/exec /script: permission denied")
			testing.expect_value(t, process.stop_piped(&p, 0), {})
			continue
		}
		defer process.stop_piped(&p, 0)
		if !testing.expect(t, err.kind == .None, err.text) do return
		b: [1]byte
		#partial switch which {
		case .Poll, .Read: testing.expect_value(t, process.piped_read(&p, b[:], PIPED_SECOND), .Io)
		case .Write: testing.expect_value(t, process.piped_write(&p, b[:], PIPED_SECOND), .Io)
		case .Pipe:
			testing.expect_value(t, process.piped_write(&p, b[:], PIPED_SECOND), .Closed)
			testing.expect_value(t, process.piped_write(&p, b[:], PIPED_SECOND), .Closed)
			testing.expect_value(t, s.writes, 1)
			testing.expect_value(t, process.piped_read(&p, b[:], PIPED_SECOND), .None)
		case:
		}
		testing.expect_value(t, process.stop_piped(&p, 0), process.Exit{code = 255 if which == .Wait else 7})
		testing.expect_value(t, s.kills, 1 if which == .Kill else 0)
		testing.expect_value(t, s.closed, {.Input, .Output})
	}
}

piped_descriptor_count :: proc(t: ^testing.T) -> int {
	entries, err := os.read_all_directory_by_path("/dev/fd", context.temp_allocator)
	testing.expect(t, err == nil)
	return len(entries)
}

@(test)
piped_start_failure_cleans_up_descriptors_and_native_args :: proc(t: ^testing.T) {
	path := helper_path(t)
	if path == "" do return
	a := context.temp_allocator
	before := piped_descriptor_count(t)
	for at in 1..=7 {
		w: fixture.Wiping
		wiping := fixture.wiping_allocator(&w, {transmute([]byte)string("PRIVATE=fixture")})
		f := Fail_Allocator{wiping, 0, at}
		p, err := process.start_piped(path, {path, "exit", "7"}, {"PRIVATE=fixture"}, {fail_alloc, &f}, a)
		defer process.stop_piped(&p, 0)
		if at <= 6 {
			testing.expect_value(t, err.kind, .Other)
			testing.expect(t, strings.has_suffix(err.text, ": cannot allocate memory"))
			testing.expect_value(t, process.stop_piped(&p, 0), {})
		} else {
			testing.expect_value(t, err.kind, .None)
			testing.expect_value(t, process.stop_piped(&p, PIPED_SECOND), process.Exit{code = 7})
		}
		testing.expect(t, !w.failed && w.blocks == nil)
		testing.expect_value(t, piped_descriptor_count(t), before)
	}
	missing := strings.concatenate({path, ".missing"}, a) or_else ""
	p, err := process.start_piped(missing, {"argv0"}, nil, a, a)
	testing.expect(t, err.kind != .None)
	testing.expect(t, strings.has_suffix(err.text, ": no such file or directory"))
	testing.expect_value(t, process.piped_read(&p, nil, 0), .Closed)
	testing.expect_value(t, process.piped_write(&p, {1}, 0), .Closed)
	testing.expect_value(t, process.stop_piped(&p, 0), {})
	testing.expect_value(t, piped_descriptor_count(t), before)
}
