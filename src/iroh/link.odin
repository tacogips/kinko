package iroh

import "core:mem"

import "../fault"
import "../process"
import "../provider"

Link :: struct {
	data: rawptr,
	read: Frame_Read, // Fills out by the absolute monotonic deadline.
	write: Frame_Write,
	now: proc(data: rawptr) -> i64,
	stop: proc(data: rawptr), // Called exactly once by the controller.
}

Starter :: struct {
	data: rawptr,
	start: proc(data: rawptr, allocator: mem.Allocator) -> (Link, fault.Error),
}

@(private)
SECOND :: 1_000_000_000
@(private)
FRAME_TIME :: 30 * SECOND
@(private)
TRANSFER_TIME :: 25 * 60 * SECOND

@(private)
HELPER_MISSING :: "The helper program kinko-iroh was not found."
@(private)
HELPER_MISMATCH :: "The helper program kinko-iroh does not match this kinko."

@(private)
Pipe_Link :: struct { pipe: process.Piped, allocator: mem.Allocator }

@(private)
start_link :: proc(_: rawptr, a: mem.Allocator) -> (Link, fault.Error) {
	path, err := process.helper_path("kinko-iroh", a)
	if err.kind != .None do return {}, err
	defer delete(path, a)
	link, ae := new(Pipe_Link, a)
	if ae != nil do return {}, fault.out_of_memory()
	link.allocator = a
	link.pipe, err = process.start_piped(path, {path}, nil, a, a)
	if err.kind != .None {
		free(link, a)
		// The program was found. A failed exec is a setup failure.
		if err.kind == .Not_Found do err.kind = .Other
		return {}, err
	}
	return {link, pipe_read, pipe_write, pipe_now, pipe_stop}, {}
}

@(private)
pipe_end :: proc(p: ^process.Piped, end: process.Piped_End) -> Link_End {
	switch end {
	case .None: return .None
	case .Timeout:
		process.stop_piped(p, 0)
		return .Timeout
	case .Closed, .Io: return .Closed
	}
	unreachable()
}

@(private)
pipe_read :: proc(data: rawptr, out: []byte, deadline: i64) -> Link_End {
	p := &((^Pipe_Link)(data)).pipe
	return pipe_end(p, process.piped_read(p, out, deadline))
}

@(private)
pipe_write :: proc(data: rawptr, bytes: []byte, deadline: i64) -> Link_End {
	p := &((^Pipe_Link)(data)).pipe
	return pipe_end(p, process.piped_write(p, bytes, deadline))
}

@(private)
pipe_now :: proc(data: rawptr) -> i64 {
	return process.piped_now(&((^Pipe_Link)(data)).pipe)
}

@(private)
pipe_stop :: proc(data: rawptr) {
	link := (^Pipe_Link)(data)
	process.stop_piped(&link.pipe, 5 * SECOND)
	free(link, link.allocator)
}

@(private)
deadline_after :: proc(link: ^Link, span: i64) -> i64 {
	return min(link.now(link.data), max(i64) - span) + span
}

@(private)
read_hello :: proc(link: ^Link, buffer: []byte) -> Frame_End {
	frame, end := read_frame(link.data, link.read, buffer, deadline_after(link, 5 * SECOND), {.Hello})
	if end == .None && frame.kind == .Failed {
		return .Closed if frame.body[0] == byte(Helper_Failure.Setup) else .Protocol
	}
	return end
}

@(private)
provider_fault :: proc($text: string, class: provider.Class = .Rejected) -> provider.Fault {
	return {err = fault.fixed(16, text), class = class}
}

@(private)
startup_fault :: proc(err: fault.Error, $setup: string) -> provider.Fault {
	owned := err
	defer fault.destroy(&owned)
	#partial switch err.kind {
	case .Not_Found: return provider_fault(HELPER_MISSING)
	case .Out_Of_Memory: return {err = fault.out_of_memory(), class = .Rejected}
	case: return provider_fault(setup)
	}
}
