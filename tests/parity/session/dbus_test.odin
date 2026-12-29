#+test
package parity_session

import byteops "core:bytes"
import "core:encoding/hex"
import "core:strings"
import "core:testing"

import "../../../src/fault"
import "../../../src/session/dbus"
import "../../fixture"

GET :: #load("../../vectors/session/dbus_get.tsv", string)
SET :: #load("../../vectors/session/dbus_set.tsv", string)
SET_DISMISSED :: #load("../../vectors/session/dbus_set_dismissed.tsv", string)
DELETE :: #load("../../vectors/session/dbus_delete.tsv", string)
DELETE_DISMISSED :: #load("../../vectors/session/dbus_delete_dismissed.tsv", string)
UNLOCK_DISMISSED :: #load("../../vectors/session/dbus_unlock_dismissed.tsv", string)
MISSING :: #load("../../vectors/session/dbus_missing.tsv", string)
ERROR_TEXT :: #load("../../vectors/session/dbus_error_text.tsv", string)
ERROR_NAME :: #load("../../vectors/session/dbus_error_name.tsv", string)

Distortion :: enum { None, Truncate, Large_Message, Large_Header, Bad_Endian, Bad_Body }

Peer :: struct {
	t: ^testing.T,
	table: string,
	readable: []byte,
	at, phase: int,
	reply_owned: []byte,
	distort: Distortion,
}

// D-Bus framing for fixtures. The client and godbus may order header fields
// differently since the protocol treats them as a map. Compare every field,
// the fixed header and the body independently.
word :: proc(b: []byte) -> int {
	return int(b[0]) | int(b[1]) << 8 | int(b[2]) << 16 | int(b[3]) << 24
}

Request :: struct { fields: [9]string, body: []byte, ok: bool }

decode_request :: proc(b: []byte) -> Request {
	if len(b) < 16 do return {}
	fields_end := 16 + word(b[12:16])
	body_start := (fields_end + 7) & ~int(7)
	if body_start > len(b) || len(b) - body_start != word(b[4:8]) do return {}
	out := Request{body = b[body_start:]}
	for i := 16; i < fields_end; {
		i = (i + 7) & ~int(7)
		if fields_end - i < 5 do return {}
		field, typ := int(b[i]), b[i+2]
		if field < 1 || field >= len(out.fields) || out.fields[field] != "" ||
		   b[i+1] != 1 || b[i+3] != 0 {
			return {}
		}
		i += 4
		n: int
		switch typ {
		case 'o', 's':
			if fields_end - i < 4 do return {}
			n = word(b[i:i+4])
			i += 4
		case 'g':
			n = int(b[i])
			i += 1
		case: return {}
		}
		if n >= fields_end - i || b[i+n] != 0 do return {}
		out.fields[field] = string(b[i:i+n])
		i += n + 1
	}
	out.ok = true
	return out
}

drop_reply :: proc(p: ^Peer) {
	wipe(p.reply_owned)
	delete(p.reply_owned, A())
	p.reply_owned, p.readable, p.at = nil, nil, 0
}

peer_read :: proc(ctx: rawptr, dst: []byte) -> (int, fault.Error) {
	p := (^Peer)(ctx)
	n := min(3, len(dst), len(p.readable) - p.at)
	copy(dst[:n], p.readable[p.at:p.at+n])
	p.at += n
	return n, {}
}

peer_write :: proc(ctx: rawptr, b: []byte) -> fault.Error {
	p := (^Peer)(ctx)
	if p.at != len(p.readable) do return fault.fixed(1, "scripted peer: unread response")
	drop_reply(p)
	if p.phase < 3 {
		expected := [3]string{"\x00AUTH\r\n", "AUTH EXTERNAL 31303030\r\n", "BEGIN\r\n"}
		replies := [3]string{"REJECTED EXTERNAL DBUS_COOKIE_SHA1\r\n", "OK 01020304\r\n", ""}
		phase := p.phase
		p.phase += 1
		if string(b) != expected[phase] {
			testing.expectf(p.t, false, "auth phase %d: %q (wanted %q)", phase, string(b), expected[phase])
			return fault.fixed(1, "scripted peer: authentication mismatch")
		}
		p.readable = bytes(replies[phase])
		return {}
	}
	line, has := strings.split_lines_iterator(&p.table)
	tab := strings.index_byte(line, '\t')
	if !has || tab < 0 do return fault.fixed(1, "scripted peer: unexpected method call")
	raw, e := hex.decode(bytes(line[:tab]), A())
	if e != nil do return fault.fixed(1, "scripted peer: bad request fixture")
	defer { wipe(raw); delete(raw, A()) }
	actual, expected := decode_request(b), decode_request(raw)
	if !actual.ok || !expected.ok || !byteops.equal(b[:12], raw[:12]) ||
	   actual.fields != expected.fields || !byteops.equal(actual.body, expected.body) {
		testing.expectf(p.t, false, "D-Bus request mismatch for method %s", expected.fields[3])
		return fault.fixed(1, "scripted peer: request does not match godbus")
	}
	raw_reply, re := hex.decode(bytes(line[tab+1:]), A())
	if re != nil do return fault.fixed(1, "scripted peer: bad reply fixture")
	p.reply_owned, p.readable = raw_reply, raw_reply
	if p.distort != .None {
		switch p.distort {
		case .None:
		case .Truncate: p.readable = raw_reply[:len(raw_reply)-1]
		case .Large_Message: raw_reply[7] = 0xff
		case .Large_Header: raw_reply[15] = 0xff
		case .Bad_Endian: raw_reply[0] = 'B'
		case .Bad_Body:
			at := (16 + word(raw_reply[12:16]) + 7) & ~int(7)
			raw_reply[at+3] = 0xff
		}
		p.distort = .None
	}
	return {}
}

peer_connect :: proc(c: ^dbus.Client, p: ^Peer, a := context.allocator) -> fault.Error {
	return dbus.connect(c, {p, peer_read, peer_write}, 1000, a)
}

@(test)
bus_addresses_accept_unix_sockets_only :: proc(t: ^testing.T) {
	buffer: [16]byte
	for c in ([?]struct { entry, want: string }{
		{"unix:path=/run/bus", "/run/bus\x00"},
		{"unix:path=/a,guid=0", "/a\x00"},
		{"unix:path=%2fa", "/a\x00"},
		{"unix:path=/ignored,path=/a", "/a\x00"},
		{"unix:abstract=x", "\x00x"},
		{"unix:abstract=%00%2f", "\x00\x00/"},
		{"tcp:host=localhost,port=1", ""},
		{"nonce-tcp:", ""}, {"unix:", ""},
		{"unix:path=/a,abstract=x", ""},
		{"unix:path=/%2", ""}, {"unix:path=/%zz", ""}, {"unix:path=/%00", ""},
		{"unix:path=/123456789012345", ""},
		{"unix:abstract=1234567890123456", ""},
	}) {
		for &b in buffer do b = 0xaa
		n, ok := dbus.parse_address(c.entry, buffer[:])
		testing.expect_value(t, ok, c.want != "")
		testing.expect_value(t, n, len(c.want))
		if ok && n == len(c.want) {
			testing.expect_value(t, string(buffer[:n]), c.want)
			for b in buffer[n:] do testing.expect_value(t, b, 0)
		}
	}
	for entry in ([2]string{"unix:path=/a", "unix:abstract=x"}) {
		for length in ([2]int{0, 1}) {
			buffer[0] = 0xaa
			n, ok := dbus.parse_address(entry, buffer[:length])
			testing.expect_value(t, n, 0)
			testing.expect_value(t, ok, false)
			if length != 0 do testing.expect_value(t, buffer[0], 0)
		}
	}
	n, ok := dbus.parse_address("unix:abstract=x", buffer[:2])
	testing.expect(t, n == 2 && ok)
	testing.expect_value(t, string(buffer[:2]), "\x00x")
}

@(test)
dbus_get_matches_godbus_wire_and_wipes :: proc(t: ^testing.T) {
	p := Peer{t = t, table = GET}
	defer drop_reply(&p)
	c: dbus.Client
	defer dbus.destroy(&c)
	needle := [?][]byte{bytes("fake-dbus-value")}
	record: fixture.Wiping
	a := fixture.wiping_allocator(&record, needle[:])
	if !ok(t, peer_connect(&c, &p, a)) do return
	out: [24]byte
	defer wipe(out[:])
	n, err := dbus.get_secret(&c, "svc", "demo", out[:])
	if !ok(t, err) do return
	testing.expect(t, string(out[:n]) == "fake-dbus-value")
	testing.expect(t, p.table == "" && p.at == len(p.readable))
	testing.expect(t, !dbus.needs_reconnect(&c))
	dbus.destroy(&c)
	dbus.destroy(&c)
	testing.expect(t, record.freed > 0 && !record.failed)
}

@(test)
dbus_set_and_dismissal_wipe_outbound_wire :: proc(t: ^testing.T) {
	cases := [?]string{SET, SET_DISMISSED}
	for table, i in cases {
		p := Peer{t = t, table = table}
		defer drop_reply(&p)
		c: dbus.Client
		defer dbus.destroy(&c)
		needle := [?][]byte{bytes("fake-dbus-value")}
		record: fixture.Wiping
		if !ok(t, peer_connect(&c, &p, fixture.wiping_allocator(&record, needle[:]))) do return
		err := dbus.set_secret(&c, "svc", "demo", needle[0])
		defer fault.destroy(&err)
		testing.expect_value(t, err.text, "" if i == 0 else "prompt dismissed")
		testing.expect(t, p.table == "" && p.at == len(p.readable))
		dbus.destroy(&c)
		testing.expect(t, record.freed > 0 && !record.failed)
	}
}

@(test)
dbus_delete_matches_godbus_wire :: proc(t: ^testing.T) {
	cases := [?]string{DELETE, DELETE_DISMISSED}
	for table, i in cases {
		p := Peer{t = t, table = table}
		defer drop_reply(&p)
		c: dbus.Client
		defer dbus.destroy(&c)
		if !ok(t, peer_connect(&c, &p)) do return
		err := dbus.delete_secret(&c, "svc", "demo")
		defer fault.destroy(&err)
		testing.expect_value(t, err.text, "" if i == 0 else "prompt dismissed")
		testing.expect(t, p.table == "" && p.at == len(p.readable))
	}
}

@(test)
dbus_dismissed_unlock_and_error_replies :: proc(t: ^testing.T) {
	Case :: struct { table, message: string, kind: fault.Kind }
	cases := [?]Case{
		{UNLOCK_DISMISSED, "failed to unlock correct collection '/org/freedesktop/secrets/collection/login'", .Other},
		{MISSING, "secret not found in keyring", .Not_Found},
		{ERROR_TEXT, "simulated D-Bus failure", .Other},
		{ERROR_NAME, "org.freedesktop.DBus.Error.Failed", .Other},
	}
	for v in cases {
		p := Peer{t = t, table = v.table}
		defer drop_reply(&p)
		c: dbus.Client
		defer dbus.destroy(&c)
		if !ok(t, peer_connect(&c, &p)) do return
		err := dbus.delete_secret(&c, "svc", "demo")
		defer fault.destroy(&err)
		testing.expect_value(t, err.kind, v.kind)
		testing.expect_value(t, err.text, v.message)
		testing.expect(t, p.table == "" && p.at == len(p.readable))
		testing.expect(t, !dbus.needs_reconnect(&c))
	}
}

@(test)
dbus_rejects_bad_messages_and_destroy_is_idempotent :: proc(t: ^testing.T) {
	c: dbus.Client
	dbus.destroy(&c)
	for distort in ([?]Distortion{.Truncate, .Large_Message, .Large_Header, .Bad_Endian, .Bad_Body}) {
		p := Peer{t = t, table = GET, distort = distort}
		defer drop_reply(&p)
		err := peer_connect(&c, &p)
		defer fault.destroy(&err)
		testing.expect(t, err.kind != .None && dbus.needs_reconnect(&c))
		dbus.destroy(&c)
		dbus.destroy(&c)
	}
}

@(test)
dbus_oversize_output_closes_session :: proc(t: ^testing.T) {
	p := Peer{t = t, table = GET}
	defer drop_reply(&p)
	c: dbus.Client
	defer dbus.destroy(&c)
	if !ok(t, peer_connect(&c, &p)) do return
	out: [4]byte
	n, err := dbus.get_secret(&c, "svc", "demo", out[:])
	defer fault.destroy(&err)
	testing.expect_value(t, err.text, "secret too long")
	testing.expect(t, n == 0 && out == {} && p.table == "" && p.at == len(p.readable))
}
