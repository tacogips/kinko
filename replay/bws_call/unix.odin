#+build darwin, linux
package main

import "core:mem"
import "core:strings"
import "core:sys/posix"
import "../../src/process"

PID :: posix.pid_t(51)
OUT :: posix.FD(10)
ERR :: posix.FD(11)
Stream :: enum u8 { Out, Err }

Sim :: struct {
	steps: []State,
	at: int,
	root, op: string,
	version_exact, version_started, version, invalid, exposed: bool,
	at_end, started, waited, exited, output_limit, read_error, json_bad, output_sent, closing: bool,
	home: [4096]byte,
	home_len, kills, polls, reads, waits: int,
	clock, timeout: i64,
	status: i32,
	open_fds: bit_set[Stream; u8],
}

simulated_ops :: proc(s: ^Sim) -> process.Unix_Ops {
	return {s, spawn, poll, read, write, close, wait, kill, now, pause}
}

peek :: proc(s: ^Sim) -> string {
	if s.at >= len(s.steps) do return ""
	return s.steps[s.at].event
}

consume_exit :: proc(s: ^Sim) {
	event := peek(s)
	if event == "exit_good" || event == "exit_bad" {
		s.exited = true
		s.status = 0 if event == "exit_good" else 0x100
		s.at += 1
	}
}

spawn :: proc(data: rawptr, request: ^process.Request, child: ^process.Unix_Child, _: mem.Allocator) -> posix.Errno {
	s := (^Sim)(data)
	s.version = len(request.argv) == 2 && request.argv[1] == "--version"
	s.at_end, s.started, s.waited, s.exited = false, false, false, false
	s.output_limit, s.read_error, s.json_bad, s.output_sent, s.closing = false, false, false, false, false
	s.timeout, s.status = request.timeout_ns, 0
	s.polls, s.reads, s.waits = 0, 0, 0
	s.open_fds = {}
	s.home_len = 0
	for entry in request.env {
		if strings.has_prefix(entry, "HOME=") {
			dir := entry[len("HOME="):]
			if !strings.has_prefix(dir, s.root) || len(dir) >= len(s.home) do s.invalid = true
			s.home_len = copy(s.home[:], dir)
		}
		if strings.contains(entry, VALUE) do s.invalid = true
	}
	if s.home_len == 0 || request.stdin != nil do s.invalid = true
	exposed := false
	for arg in request.argv {
		if strings.contains(arg, TOKEN) do s.invalid = true
		if arg == VALUE do exposed = true
	}
	if s.version {
		s.version_started = true
		if exposed do s.invalid = true
	} else {
		if peek(s) == "start_fails" {
			s.at += 1
			s.at_end = true
			return .EACCES
		}
		if peek(s) != "start" || exposed != (s.op == "Write") {
			s.invalid = true
			return .EIO
		}
		s.at += 1
		s.exposed |= exposed
		for state in s.steps[s.at:] {
			if state.event == "complete_bad" do s.json_bad = true
		}
	}
	s.started = true
	s.open_fds = {.Out, .Err}
	child^ = {PID, -1, OUT, ERR}
	return nil
}

poll :: proc(data: rawptr, fds: []posix.pollfd, _: i32) -> (int, posix.Errno) {
	s := (^Sim)(data)
	s.polls += 1
	if s.polls > 32 {
		s.invalid = true
		return 0, .EIO
	}
	if s.polls % 2 == 1 do return 0, .EINTR
	// The model's streams_open flag means at least one open stream. Close
	// stderr early so replay also exercises stdout outliving a reaped child.
	if !s.version && .Err in s.open_fds {
		for &fd in fds {
			if fd.fd == ERR {
				fd.revents = {.IN}
				return 1, nil
			}
		}
	}
	consume_exit(s)
	event := peek(s)
	if s.version || event == "close_streams" || s.closing {
		if !s.closing && !s.version do s.at += 1
		s.closing = true
		for &fd in fds {
			if fd.fd != -1 do fd.revents = {.IN}
		}
		return card(s.open_fds), nil
	}
	switch event {
	case "deadline":
		s.at += 1
		s.clock = s.timeout
		return 0, nil
	case "too_large", "read_error":
		fds[0].revents = {.IN}
		return 1, nil
	case:
		s.invalid = true
		s.clock = s.timeout
		return 0, nil
	}
}

read :: proc(data: rawptr, fd: posix.FD, dest: []byte) -> (int, posix.Errno) {
	s := (^Sim)(data)
	s.reads += 1
	if s.reads % 2 == 1 do return 0, .EINTR
	if fd == ERR do return 0, nil
	if !s.closing {
		event := peek(s)
		s.at += 1
		switch event {
		case "too_large":
			s.output_limit = true
			return 1025, nil
		case "read_error":
			s.read_error = true
			return 0, .EIO
		case:
			s.invalid = true
			return 0, .EIO
		}
	}
	if s.output_sent do return 0, nil
	s.output_sent = true
	if s.version do return copy(dest, "bws 2.0.0" if s.version_exact else "bws 2.1.0"), nil
	if s.json_bad do return copy(dest, "{"), nil
	switch s.op {
	case "Write":
		return copy(dest, `{"id":"item","key":"ITEM","projectId":"fixture-project","note":"note","value":"fixture-replay-value","revisionDate":"1"}`), nil
	case "Read": return copy(dest, "[]"), nil
	case "Delete": return copy(dest, "deleted"), nil
	}
	s.invalid = true
	return 0, .EIO
}

write :: proc(data: rawptr, _: posix.FD, _: []byte) -> (int, posix.Errno) {
	(^Sim)(data).invalid = true
	return 0, .EIO
}

close :: proc(data: rawptr, fd: posix.FD) {
	s := (^Sim)(data)
	stream := Stream.Out if fd == OUT else Stream.Err
	if (fd != OUT && fd != ERR) || stream not_in s.open_fds do s.invalid = true
	s.open_fds -= {stream}
}

wait :: proc(data: rawptr, pid: posix.pid_t, no_hang: bool) -> (posix.pid_t, i32, posix.Errno) {
	s := (^Sim)(data)
	s.waits += 1
	if s.waits % 2 == 1 do return 0, 0, .EINTR
	consume_exit(s)
	if pid != PID || s.waited {
		s.invalid = true
		return 0, 0, .ECHILD
	}
	if s.exited || s.version {
		s.waited = true
		event := peek(s)
		s.at_end = s.version || event == "complete_good" || event == "complete_bad" ||
			(event == "" && s.at > 0)
		return PID, s.status, nil
	}
	if !no_hang {
		s.invalid = true
		return 0, 0, .ECHILD
	}
	return 0, 0, nil
}

kill :: proc(data: rawptr, pid: posix.pid_t) -> posix.Errno {
	s := (^Sim)(data)
	if pid != PID || s.waited || s.exited || peek(s) != "kill_and_reap" do s.invalid = true
	s.at += 1
	s.kills += 1
	s.exited = true
	s.status = 9
	return nil
}

now :: proc(data: rawptr) -> i64 { return (^Sim)(data).clock }

pause :: proc(data: rawptr, ns: i64) {
	s := (^Sim)(data)
	if peek(s) == "deadline" {
		s.at += 1
		s.clock = s.timeout
	} else {
		s.clock += ns
		if peek(s) == "" do s.invalid = true
	}
}
