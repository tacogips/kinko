package iroh_link

import "core:mem"

import "../../../src/fault"
import "../../../src/iroh"
import peers "../../../src/iroh/peers"

SECOND :: 1_000_000_000
HELLO := [2]byte{1, 0}
READY := [9]byte{0, 1, 4, 127, 0, 0, 1, 0xac, 0x1c}
SEND_ID := [32]byte{0 = 71, 31 = 23}
FIXTURE_KEY := [32]byte{0 = 137, 3 = 224, 20 = 78}

Incoming :: struct {
	kind: iroh.Frame_Kind,
	body: []byte,
	end: iroh.Link_End,
	at: i64, // Header becomes readable at this time.
	body_at: i64,
}

Script :: struct {
	data: rawptr,
	next: proc(data: rawptr, deadline: i64) -> Incoming,
	sent: proc(data: rawptr, kind: iroh.Frame_Kind, body: []byte, deadline: i64) -> iroh.Link_End,
	clock: i64,
	last_read_by, last_write_by: i64,
	starts, stops: int,
	bad: bool,
	start_error: fault.Error,
	incoming: []byte,
	outgoing: iroh.Frame_Kind,
	outgoing_size: int,
}

bind :: proc(s: ^Script) -> iroh.Link {
	return {s, read, write, now, stop}
}

starter :: proc(s: ^Script) -> iroh.Starter {
	return {s, start}
}

start :: proc(data: rawptr, _: mem.Allocator) -> (iroh.Link, fault.Error) {
	s := (^Script)(data)
	s.starts += 1
	if s.start_error.kind != .None do return {}, s.start_error
	return bind(s), {}
}

peer_bytes :: proc(connection: u32, id: peers.Id, send_id: [32]byte) -> [68]byte {
	out: [68]byte
	id, send_id := id, send_id
	n := u32le(connection)
	copy(out[:4], (cast(^[4]byte)&n)[:])
	copy(out[4:36], id[:])
	copy(out[36:], send_id[:])
	return out
}

@(private)
now :: proc(data: rawptr) -> i64 {
	return ((^Script)(data)).clock
}

@(private)
stop :: proc(data: rawptr) {
	((^Script)(data)).stops += 1
}

@(private)
read :: proc(data: rawptr, out: []byte, by: i64) -> iroh.Link_End {
	s := (^Script)(data)
	s.last_read_by = by
	if s.incoming != nil {
		if s.clock >= by do return .Timeout
		if len(s.incoming) != len(out) {
			s.bad = true
			return .Closed
		}
		copy(out, s.incoming)
		s.incoming = nil
		return .None
	}
	if len(out) != iroh.FRAME_HEADER {
		s.bad = true
		return .Closed
	}
	frame := s.next(s.data, by)
	s.clock = max(s.clock, frame.at)
	if s.clock >= by do return .Timeout
	if frame.end != .None do return frame.end
	out[0] = byte(frame.kind)
	for i in 0..<4 do out[1+i] = byte(len(frame.body) >> uint(8*i))
	if len(frame.body) != 0 {
		s.incoming = frame.body
		s.clock = max(s.clock, frame.body_at)
	}
	return .None
}

@(private)
write :: proc(data: rawptr, bytes: []byte, by: i64) -> iroh.Link_End {
	s := (^Script)(data)
	s.last_write_by = by
	if s.clock >= by do return .Timeout
	if s.outgoing_size != 0 {
		kind, size := s.outgoing, s.outgoing_size
		s.outgoing_size = 0
		if len(bytes) != size {
			s.bad = true
			return .Closed
		}
		return s.sent(s.data, kind, bytes, by)
	}
	if len(bytes) != iroh.FRAME_HEADER {
		s.bad = true
		return .Closed
	}
	s.outgoing = iroh.Frame_Kind(bytes[0])
	for i in 0..<4 do s.outgoing_size |= int(bytes[1+i]) << uint(8*i)
	if s.outgoing_size == 0 do return s.sent(s.data, s.outgoing, nil, by)
	return .None
}
