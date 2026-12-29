#+test
package parity_iroh_formats

import "core:crypto"
import "core:slice"
import "core:testing"

import "../../../src/iroh"

@(rodata)
frames := #load("../../vectors/iroh-formats/ready.bin", []byte)

Input :: struct { bytes: []byte, at, split, calls: int, deadline: i64 }

split_read :: proc(data: rawptr, out: []byte, deadline: i64) -> iroh.Link_End {
	source := (^Input)(data)
	if deadline != source.deadline do return .Timeout
	source.calls += 1
	for at := 0; at < len(out); {
		n := min(source.split, len(out) - at, len(source.bytes) - source.at)
		if n == 0 do return .Closed
		copy(out[at:at+n], source.bytes[source.at:source.at+n])
		source.at += n
		at += n
	}
	return .None
}

@(test)
frame_sequences_and_lengths :: proc(t: ^testing.T) {
	body: [iroh.FRAME_MAX]byte
	defer crypto.zero_explicit(&body, size_of(body))
	for split in 1..=9 {
		source := Input{bytes = frames, split = split, deadline = 70}
		hello, first := iroh.read_frame(&source, split_read, body[:], 70, {.Hello})
		testing.expect(t, first == .None && hello.kind == .Hello && source.calls == 2)
		ready, next := iroh.read_frame(&source, split_read, body[:], 70, {.Ready})
		testing.expect(t, next == .None && ready.kind == .Ready && source.calls == 4)
		ticket, ok := iroh.decode_ready(ready.body, false)
		testing.expect(t, ok && ticket.count == 2 && ticket.relay == "https://relay.example/Path/")
		_, wrong_mode := iroh.decode_ready(ready.body, true)
		testing.expect(t, !wrong_mode)
	}
	for bad in ([?]struct{bytes: []byte, expected: iroh.Frame_Kind}{
		{{0x14, 0, 0, 0, 0}, .Hello},
		{{0x01, 2, 0, 0, 0, 2, 0}, .Hello},
		{{0x01, 1, 0, 0, 0, 1}, .Hello},
		{{0x02, 2, 0, 0, 0, 0, 0}, .Hello},
		{{0x05, 1, 0, 1, 0}, .Content},
		{{0x05, 0, 0, 0, 0}, .Content},
		{{0x06, 1, 0, 0, 0, 0}, .End},
		{{0x07, 0, 0, 0, 0}, .End},
		{{0x0f, 1, 0, 0, 0, 0}, .Ready},
		{{0x0f, 1, 0, 0, 0, 6}, .Connected},
		{{0x04, 31, 0, 0, 0}, .Connected},
		{{0x43, 4, 0, 0, 0, 1, 0, 0, 0}, .Peer},
	}) {
		source := Input{bytes = bad.bytes, split = 1}
		_, end := iroh.read_frame(&source, split_read, body[:], 0, {bad.expected})
		testing.expect(t, end == .Protocol)
	}
	for length in 0..<7 {
		source := Input{bytes = frames[:length], split = 1}
		_, end := iroh.read_frame(&source, split_read, body[:], 0, {.Hello})
		testing.expect(t, end == .Closed)
	}
	source := Input{bytes = frames, split = 2, deadline = 1}
	_, end := iroh.read_frame(&source, split_read, body[:], 0, {.Hello})
	testing.expect(t, end == .Timeout)
	failed: [6]byte = {0x0f, 1, 0, 0, 0, 3}
	source = {bytes = failed[:], split = 1}
	reply, failed_end := iroh.read_frame(&source, split_read, body[:], 0, {.Ready})
	testing.expect(t, failed_end == .None && reply.kind == .Failed && reply.body[0] == 3)
}

Output :: struct { data: [512]byte, used, calls: int, fail_body: bool, deadline: i64 }

capture_write :: proc(user: rawptr, input: []byte, deadline: i64) -> iroh.Link_End {
	out := (^Output)(user)
	out.calls += 1
	if out.deadline != deadline do return .Timeout
	if out.fail_body && out.calls > 1 do return .Closed
	if len(input) > len(out.data) - out.used do return .Closed
	out.used += copy(out.data[out.used:], input)
	return .None
}

@(test)
helper_start_and_response_frames :: proc(t: ^testing.T) {
	a := context.allocator
	ticket, ticket_end := iroh.decode_ticket(TICKET, a)
	defer delete(ticket.relay, a)
	if !testing.expect(t, ticket_end == .None) do return
	key: [32]byte
	defer crypto.zero_explicit(&key, size_of(key))
	fixture_key(&key)
	captured: Output
	defer crypto.zero_explicit(&captured.data, size_of(captured.data))

	relay := iroh.Relay{.None, ""}
	end := iroh.write_start(&captured, capture_write, &key, relay, 1_000_000_001, nil, 0)
	testing.expect(t, end == .None && captured.used == 43 && captured.calls == 2)
	testing.expect(t, slice.equal(captured.data[:5], []byte{0x41, 38, 0, 0, 0}))
	testing.expect(t, slice.equal(captured.data[5:37], key[:]))
	testing.expect(t, slice.equal(captured.data[37:43], []byte{0, 0, 0xe9, 3, 0, 0}))

	captured.used, captured.calls = 0, 0
	end = iroh.write_start(&captured, capture_write, &key, relay, 1_000_000_000, &ticket, 0)
	if !testing.expect(t, end == .None && captured.used == len(ticket_bytes) + 38) do return
	testing.expect(t, captured.data[0] == 0x42)
	testing.expect(t, slice.equal(captured.data[43:captured.used], ticket_bytes[1:len(ticket_bytes)-4]))

	captured.used, captured.calls, captured.fail_body = 0, 0, true
	end = iroh.write_start(&captured, capture_write, &key, relay, 1_000_000_000, nil, 0)
	testing.expect(t, end == .Closed && captured.used == 5)
	captured.used, captured.calls, captured.fail_body = 0, 0, false
	end = iroh.write_answer(&captured, capture_write, .Release, 0x12345678, 0)
	testing.expect(t, end == .None && captured.used == 9)
	testing.expect(t, slice.equal(captured.data[:9], []byte{0x44, 4, 0, 0, 0, 0x78, 0x56, 0x34, 0x12}))
	testing.expect(t, iroh.write_answer(&captured, capture_write, .End, 0, 0) == .Protocol)

	peer: [68]byte
	copy(peer[:4], captured.data[5:9])
	copy(peer[4:36], ticket.sender[:])
	copy(peer[36:], ticket.send_id[:])
	number, id, send, ok := iroh.decode_peer(peer[:])
	testing.expect(t, ok && number == 0x12345678 && id == ticket.sender && send == ticket.send_id)
	connected, connected_ok := iroh.decode_connected(peer[4:36])
	testing.expect(t, connected_ok && connected == ticket.sender)
	for &b in peer[4:36] do b = 0
	_, wrong := iroh.decode_connected(peer[4:36])
	testing.expect(t, !wrong)
}
