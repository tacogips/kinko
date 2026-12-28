package process

import "core:mem"
import vmem "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:time"

import "../secret"
import capture "kernel"

@(private)
STDERR_LIMIT :: 1 << 20
@(private)
READ_SIZE :: 64 << 10
@(private)
NS_PER_MS :: 1_000_000

@(private)
Capture :: struct {
	state: capture.State,
	result: Result,
	output: [2]secret.Secret,
	stdout_limit: int,
	allocator: mem.Allocator,
}

@(private)
init_capture :: proc(c: ^Capture, limit: int, allocator: mem.Allocator) {
	c.stdout_limit = max(0, limit)
	c.allocator = allocator
	for &out in c.output do secret.init(&out, {capture_scratch, nil})
}

// Secret uses only exact-sized byte allocations and wipes each before freeing it.
// Map large buffers separately so freed pages cannot stay in the malloc cache.
@(private)
capture_scratch :: proc(_: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	if mode == .Free && old_size >= READ_SIZE {
		vmem.release(old, uint(old_size))
		return nil, nil
	}
	if mode == .Alloc && size >= READ_SIZE {
		data, reserve_err := vmem.reserve(uint(size))
		if reserve_err != nil do return nil, reserve_err
		err := vmem.commit(raw_data(data), uint(size))
		if err != nil {
			vmem.release(raw_data(data), uint(size))
			return nil, err
		}
		return data, nil
	}
	if mode == .Alloc || mode == .Free {
		return os.heap_allocator_proc(nil, mode, size, alignment, old, old_size, loc)
	}
	return nil, .Mode_Not_Implemented
}

@(private)
destroy_capture :: proc(c: ^Capture) {
	for &out in c.output do secret.destroy(&out)
}

// Feed the first fault to the kernel before recording the message.
@(private)
capture_failure :: proc(c: ^Capture, event: u8, prefix: string, code: i32 = 0) {
	prior := c.state.failure
	c.state = capture.step(c.state, event)
	if prior != capture.NONE || c.state.failure == capture.NONE do return
	switch c.state.failure {
	case capture.TIMEOUT: c.result.failure = .Timeout
	case capture.TOO_LARGE: c.result.failure = .Too_Large
	case capture.IO: c.result.failure = .Io
	}
	if code == 0 {
		c.result.text = prefix
	} else {
		text, err := system_text(prefix, code, c.allocator)
		c.result.text = text if err == nil else "out of memory"
	}
}

@(private)
add_output :: proc(c: ^Capture, stream: int, bytes: []byte) -> bool {
	out := &c.output[stream]
	limit := c.stdout_limit if stream == 0 else STDERR_LIMIT
	room := limit - len(secret.view(out))
	if len(bytes) > room {
		if stream == 0 do return false
		c.result.stderr_truncated = true
	}
	part := bytes[:min(room, len(bytes))]
	return secret.add(out, part) == nil
}

@(private)
capture_result :: proc(c: ^Capture, backing: mem.Allocator) -> Result {
	result := c.result
	err: mem.Allocator_Error
	result.stdout, err = slice.clone(transmute([]byte)secret.view(&c.output[0]), backing)
	secret.destroy(&c.output[0])
	if err == nil {
		result.stderr, err = slice.clone(transmute([]byte)secret.view(&c.output[1]), backing)
	}
	secret.destroy(&c.output[1])
	if err != nil {
		wipe(result.stdout)
		delete(result.stdout, backing)
		result.stdout = nil
		if result.failure == .None {
			// At this point text can only be an allocated status message or empty.
			delete(result.text, c.allocator)
			result.failure = .Io
			result.text = "out of memory"
		}
	}
	return result
}

@(private)
complete_status :: proc(c: ^Capture, exit: Exit, windows: bool) {
	c.result.code = 255 if exit.signal != 0 else exit.code
	if c.result.failure != .None do return
	text: string
	err: mem.Allocator_Error
	if windows {
		text, err = exit_text(exit.code, true, c.allocator)
	} else {
		text, err = unix_status_text(exit, c.allocator)
	}
	if err != nil {
		c.result.failure = .Io
		c.result.text = "out of memory"
	} else {
		c.result.text = text
	}
}

@(private)
timeout_remaining :: proc(start, now, timeout: i64) -> i64 {
	if timeout == 0 do return max(i64)
	if timeout < 0 do return 0
	return max(0, timeout - max(0, now - start))
}

@(private)
monotonic_ns :: proc() -> i64 { return i64(time.tick_diff({}, time.tick_now())) }

@(private)
poll_milliseconds :: proc(ns: i64) -> i32 {
	return i32(min(i64(max(i32)), ns / NS_PER_MS + i64(ns % NS_PER_MS != 0)))
}
