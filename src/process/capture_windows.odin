package process

import "core:mem"
import win "core:sys/windows"

import capture "kernel"

@(private)
Windows_Failure :: struct { event: u8, text: string, code: win.DWORD }

@(private)
spawn_captured_windows :: proc(r: Request, reads: ^[2]win.HANDLE, secret: mem.Allocator) -> (win.HANDLE, win.DWORD) {
	writes: [3]win.HANDLE
	defer for handle in writes do close_handle(handle)
	nul := [?]u16{'N', 'U', 'L', 0}
	writes[0] = win.CreateFileW(cstring16(raw_data(nul[:])), win.GENERIC_READ, win.FILE_SHARE_READ | win.FILE_SHARE_WRITE, nil, win.OPEN_EXISTING, 0, nil)
	if !valid_handle(writes[0]) do return nil, win.GetLastError()
	for &read, i in reads {
		if !win.CreatePipe(&read, &writes[i + 1], nil, 0) do return nil, win.GetLastError()
	}
	for handle in writes {
		if !win.SetHandleInformation(handle, win.HANDLE_FLAG_INHERIT, win.HANDLE_FLAG_INHERIT) do return nil, win.GetLastError()
	}
	return create_windows(r.path, r.argv, r.env, writes, secret)
}

@(private)
observe_windows :: proc(c: ^Capture, exit: ^Exit, handle: win.HANDLE, ms: win.DWORD) {
	if c.state.reaped do return
	exited, code, operation, err := wait_windows(handle, ms)
	if err != 0 do capture_failure(c, capture.FAILED_IO, operation, i32(err))
	if exited || err != 0 {
		exit.code = code
		c.state = capture.step(c.state, capture.EXITED)
	}
}

@(private)
finish_windows :: proc(c: ^Capture, exit: ^Exit, handle: win.HANDLE, failure: Windows_Failure) {
	observe_windows(c, exit, handle, 0)
	if capture.done(c.state) do return
	capture_failure(c, failure.event, failure.text, i32(failure.code))
	if capture.must_kill(c.state) {
		// ERROR_ACCESS_DENIED also means the child exited after the zero-time
		// wait. Always collect the status, retaining the first failure.
		win.TerminateProcess(handle, 1)
		c.state = capture.step(c.state, capture.KILLED)
		observe_windows(c, exit, handle, win.INFINITE)
	}
}

@(private)
read_windows :: proc(c: ^Capture, stream: int, pipe: ^win.HANDLE, buffer: []byte) -> (bool, Windows_Failure) {
	available, got: u32
	code: win.DWORD
	if !win.PeekNamedPipe(pipe^, nil, 0, nil, &available, nil) {
		code = win.GetLastError()
	} else if available == 0 {
		return false, {}
	} else if !win.ReadFile(pipe^, raw_data(buffer), min(available, u32(len(buffer))), &got, nil) {
		code = win.GetLastError()
	}
	if code == win.ERROR_BROKEN_PIPE || (code == 0 && got == 0) {
		close_handle(pipe^)
		pipe^ = nil
		c.state = capture.step(c.state, capture.OUT_CLOSED if stream == 0 else capture.ERR_CLOSED)
		return false, {}
	}
	if code != 0 do return false, {capture.FAILED_IO, "read output: ", code}
	if stream == 0 && int(got) > c.stdout_limit - c.output[0].used {
		return false, {capture.FAILED_TOO_LARGE, "output too large", 0}
	}
	if !add_output(c, stream, buffer[:got]) do return false, {capture.FAILED_IO, "out of memory", 0}
	return true, {}
}

run_captured :: proc(_: rawptr, r: Request, secret, allocator: mem.Allocator) -> Result {
	if r.stdin != nil do return {failure = .Start, text = "standard input for a captured child is not supported on Windows"}
	if err := validate_start(r.path, r.argv, r.env, allocator); err.kind != .None {
		return {failure = .Start, text = err.text}
	}

	start := monotonic_ns()
	reads: [2]win.HANDLE
	defer for handle in reads do close_handle(handle)
	handle, code := spawn_captured_windows(r, &reads, secret)
	if code != 0 {
		err := windows_start_error(r.path, code, allocator)
		return {failure = .Start, text = err.text}
	}
	defer close_handle(handle)

	c: Capture
	init_capture(&c, r.stdout_limit, allocator)
	defer destroy_capture(&c)
	exit: Exit
	buffer: [READ_SIZE]byte
	defer wipe(buffer[:])
	pause: i64 = NS_PER_MS
	for !capture.done(c.state) {
		remaining := timeout_remaining(start, monotonic_ns(), r.timeout_ns)
		if remaining == 0 {
			finish_windows(&c, &exit, handle, {capture.FAILED_TIMEOUT, "timed out", 0})
			break
		}

		progress := false
		failure: Windows_Failure
		for &pipe, i in reads {
			if pipe == nil do continue
			read, err := read_windows(&c, i, &pipe, buffer[:])
			progress |= read
			if err.event != 0 {
				failure = err
				break
			}
		}
		if failure.event != 0 {
			finish_windows(&c, &exit, handle, failure)
			break
		}
		if capture.done(c.state) do break
		if progress {
			pause = NS_PER_MS
			continue
		}
		remaining = timeout_remaining(start, monotonic_ns(), r.timeout_ns)
		ms := win.DWORD(windows_pause_ms(pause, remaining))
		if c.state.reaped {
			win.Sleep(ms)
		} else {
			observe_windows(&c, &exit, handle, ms)
		}
		pause = min(pause * 2, 10 * NS_PER_MS)
	}
	complete_status(&c, exit, true)
	return capture_result(&c, secret)
}
