package iroh

import "core:crypto"

import iroh_peers "peers"

FRAME_MAX :: 65_536
FRAME_HEADER :: 5
PROTOCOL :: 1

Frame_Kind :: enum u8 {
	Hello = 0x01, Ready = 0x02, Peer = 0x03, Connected = 0x04,
	Content = 0x05, End = 0x06, Done = 0x07, Failed = 0x0f,
	Serve = 0x41, Fetch = 0x42, Refuse = 0x43, Release = 0x44,
	Send_Content = 0x45, Send_End = 0x46, Accept = 0x47,
}

Link_End :: enum u8 { None, Closed, Timeout }
Frame_End :: enum u8 { None, Closed, Timeout, Protocol }
Frame_Read :: proc(data: rawptr, out: []byte, deadline: i64) -> Link_End
Frame_Write :: proc(data: rawptr, bytes: []byte, deadline: i64) -> Link_End
Frame :: struct { kind: Frame_Kind, body: []byte }
Helper_Failure :: enum u8 { Setup = 1, Unreachable, Refused, Lost, Protocol }

@(private)
START_MAX :: 32 + 1 + 1 + 254 + 4 + 64 + MAX_CONTACT

@(private)
frame_length :: proc(kind: Frame_Kind, n: int) -> bool {
	switch kind {
	case .Hello: return n == 2
	case .Ready: return n >= 2 && n <= MAX_CONTACT
	case .Peer: return n == 68
	case .Connected: return n == 32
	case .Content, .Send_Content: return n > 0 && n <= FRAME_MAX
	case .End, .Done, .Send_End, .Accept: return n == 0
	case .Failed: return n == 1
	case .Serve: return n >= 38 && n <= 38+254
	case .Fetch: return n >= 38+64+2 && n <= START_MAX
	case .Refuse, .Release: return n == 4
	}
	return false
}

// read fills each requested slice or reports why it could not. The frame
// borrows buffer until reuse. The caller wipes buffer, including on failure.
read_frame :: proc(data: rawptr, read: Frame_Read, buffer: []byte, deadline: i64, expected: []Frame_Kind) -> (Frame, Frame_End) {
	header: [FRAME_HEADER]byte
	if end := read(data, header[:], deadline); end != .None do return {}, Frame_End(end)
	r := Wire_Reader{bytes = header[:]}
	kind := Frame_Kind(read_byte(&r))
	n := int(read_u32(&r))
	if !frame_length(kind, n) || n > len(buffer) do return {}, .Protocol

	admitted := kind == .Failed
	for k in expected do admitted |= k == kind
	if !admitted do return {}, .Protocol
	body := buffer[:n]
	if n != 0 {
		if end := read(data, body, deadline); end != .None do return {}, Frame_End(end)
	}
	if kind == .Hello && (body[0] != PROTOCOL || body[1] != 0) do return {}, .Protocol
	if kind == .Failed && (body[0] < byte(Helper_Failure.Setup) || body[0] > byte(Helper_Failure.Protocol)) {
		return {}, .Protocol
	}
	return {kind, body}, .None
}

write_frame :: proc(data: rawptr, write: Frame_Write, kind: Frame_Kind, body: []byte, deadline: i64) -> Frame_End {
	if !frame_length(kind, len(body)) do return .Protocol
	size := u32_bytes(u32(len(body)))
	header := [FRAME_HEADER]byte{byte(kind), size[0], size[1], size[2], size[3]}
	if end := write(data, header[:], deadline); end != .None do return Frame_End(end)
	if len(body) == 0 do return .None
	return Frame_End(write(data, body, deadline))
}

// A Ready frame supplies contact fields only. Its relay borrows body.
decode_ready :: proc(body: []byte, loopback: bool) -> (Ticket, bool) {
	t: Ticket
	r := Wire_Reader{bytes = body}
	if !read_contact(&r, &t) || r.at != len(body) do return {}, false
	for &addr in t.addresses[:t.count] {
		if !usable_address(&addr, loopback) do return {}, false
	}
	return t, true
}

decode_peer :: proc(body: []byte) -> (connection: u32, id: iroh_peers.Id, send_id: [32]byte, ok: bool) {
	if len(body) != 68 do return 0, {}, {}, false
	r := Wire_Reader{bytes = body}
	connection = read_u32(&r)
	copy(id[:], take(&r, 32))
	copy(send_id[:], take(&r, 32))
	if !iroh_peers.valid_id(&id) do return 0, {}, {}, false
	return connection, id, send_id, true
}

decode_connected :: proc(body: []byte) -> (iroh_peers.Id, bool) {
	id: iroh_peers.Id
	if len(body) != len(id) do return {}, false
	copy(id[:], body)
	if !iroh_peers.valid_id(&id) do return {}, false
	return id, true
}

// A nil ticket writes Serve. The only frame buffer containing the key is
// cleared after the synchronous write callback, including on write failure.
write_start :: proc(data: rawptr, write: Frame_Write, key: ^[32]byte, relay: Relay, timeout: i64, ticket: ^Ticket, deadline: i64) -> Frame_End {
	assert(iroh_peers.key_present(key))
	if timeout <= 0 || timeout > 3_600_000_000_000 do return .Protocol
	switch relay.mode {
	case .None, .Default, .Loopback:
		if relay.url != "" do return .Protocol
	case .Url:
		if len(relay.url) > 254 || !check_relay_url(relay.url) do return .Protocol
	case: return .Protocol
	}
	kind := Frame_Kind.Serve
	if ticket != nil {
		if !iroh_peers.valid_id(&ticket.sender) || !valid_contact(ticket) do return .Protocol
		for &addr in ticket.addresses[:ticket.count] {
			if !usable_address(&addr, relay.mode == .Loopback) do return .Protocol
		}
		kind = .Fetch
	}
	bytes: [START_MAX]byte
	defer crypto.zero_explicit(&bytes, size_of(bytes))
	copy(bytes[:32], key[:])
	bytes[32] = byte(relay.mode)
	bytes[33] = byte(len(relay.url))
	at := 34 + copy(bytes[34:], relay.url)
	millis := u32_bytes(u32((timeout + 999_999) / 1_000_000))
	copy(bytes[at:at+4], millis[:])
	at += 4
	if ticket != nil {
		copy(bytes[at:at+32], ticket.sender[:])
		copy(bytes[at+32:at+64], ticket.send_id[:])
		at += 64
		at += write_contact(bytes[at:], ticket)
	}
	return write_frame(data, write, kind, bytes[:at], deadline)
}

write_answer :: proc(data: rawptr, write: Frame_Write, kind: Frame_Kind, connection: u32, deadline: i64) -> Frame_End {
	if kind != .Refuse && kind != .Release do return .Protocol
	body := u32_bytes(connection)
	return write_frame(data, write, kind, body[:], deadline)
}
