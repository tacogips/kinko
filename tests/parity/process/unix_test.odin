#+build darwin, linux
package parity_process

import "core:c"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:testing"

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
