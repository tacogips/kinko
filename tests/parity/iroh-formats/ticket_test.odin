#+test
package parity_iroh_formats

import "core:crypto/sha2"
import "core:encoding/base32"
import "core:strings"
import "core:testing"

import "../../../src/iroh"

TICKET :: #load("../../vectors/iroh-formats/ticket.txt", string)
TICKET_RAW :: #load("../../vectors/iroh-formats/ticket.bin", string)
@(rodata)
ticket_bytes := #load("../../vectors/iroh-formats/ticket.bin", []byte)

ticket_text :: proc(raw: []byte, dst: []byte) -> string {
	copy(dst, "kinko1")
	b32, err := base32.encode_into_buf(dst[6:], raw, options = {.No_Padding})
	assert(err == nil)
	for &b in b32 {
		if b >= 'A' && b <= 'Z' do b += 'a' - 'A'
	}
	return string(dst[:6+len(b32)])
}

signed_ticket :: proc(body: []byte, dst: []byte) -> string {
	raw: [600]byte
	copy(raw[:], body)
	hash: sha2.Context_256
	sha2.init_256(&hash)
	sha2.update(&hash, transmute([]byte)string("kinko.iroh.ticket.v1\x00"))
	sha2.update(&hash, body)
	sum: [32]byte
	sha2.final(&hash, sum[:])
	copy(raw[len(body):], sum[:4])
	return ticket_text(raw[:len(body)+4], dst)
}

expect_ticket_end :: proc(t: ^testing.T, text: string, want: iroh.Ticket_End) {
	a := context.allocator
	ticket, got := iroh.decode_ticket(text, a)
	defer delete(ticket.relay, a)
	testing.expect_value(t, got, want)
}

@(test)
ticket_vectors_and_damage :: proc(t: ^testing.T) {
	a := context.allocator
	ticket, end := iroh.decode_ticket("\t " + TICKET + "\r\n", a)
	defer delete(ticket.relay, a)
	if !testing.expect_value(t, end, iroh.Ticket_End.None) do return
	testing.expect_value(t, ticket.relay, "https://relay.example/Path/")
	testing.expect_value(t, ticket.count, 2)
	testing.expect(t, !ticket.addresses[0].v6 && ticket.addresses[0].port == 4123)
	testing.expect(t, ticket.addresses[1].v6 && ticket.addresses[1].port == 65_000)
	s, err := iroh.encode_ticket(&ticket, a)
	defer delete(s, a)
	testing.expect(t, err.kind == .None && s == TICKET)

	fail := Fail_Alloc{backing = a, fail_at = 1}
	none, fail_end := iroh.decode_ticket(TICKET, {fail_allocation, &fail})
	testing.expect(t, fail_end == .Out_Of_Memory && none.relay == "")

	buffer: [1025]byte
	for i in 0..<len(TICKET) {
		copy(buffer[:], TICKET)
		buffer[i] = 'a' if buffer[i] != 'a' else 'b'
		expect_ticket_end(t, string(buffer[:len(TICKET)]), .Invalid)
	}
	raw: [len(TICKET_RAW)]byte
	for i in 0..<len(raw) {
		copy(raw[:], ticket_bytes)
		raw[i] ~= 1
		expect_ticket_end(t, ticket_text(raw[:], buffer[:]), .Invalid)
	}
	upper, upper_err := strings.to_upper(TICKET[6:], a)
	if !testing.expect(t, upper_err == nil) do return
	defer delete(upper, a)
	copy(buffer[:], "kinko1")
	copy(buffer[6:], upper)
	expect_ticket_end(t, string(buffer[:len(TICKET)]), .Invalid)
	expect_ticket_end(t, TICKET + "=", .Invalid)
	expect_ticket_end(t, "kinko1", .Invalid)
	expect_ticket_end(t, "kinko1qq", .Invalid)
	expect_ticket_end(t, ticket_text({0, 1, 2, 3}, buffer[:]), .Invalid)
	expect_ticket_end(t, string(buffer[:]), .Invalid)
	expect_ticket_end(t, signed_ticket({0}, buffer[:]), .Invalid)
	expect_ticket_end(t, signed_ticket({1}, buffer[:]), .Invalid)
	expect_ticket_end(t, signed_ticket({2}, buffer[:]), .Newer)
	copy(raw[:], ticket_bytes)
	raw[0] = 2
	expect_ticket_end(t, ticket_text(raw[:], buffer[:]), .Invalid)
}

@(test)
ticket_contact_constraints :: proc(t: ^testing.T) {
	a := context.allocator
	vector, end := iroh.decode_ticket(TICKET, a)
	defer delete(vector.relay, a)
	if !testing.expect(t, end == .None) do return
	buf: [1024]byte
	body: [len(TICKET_RAW) + 8]byte
	body_len := len(TICKET_RAW)-4
	for i in 1..<body_len {
		expect_ticket_end(t, signed_ticket(ticket_bytes[:i], buf[:]), .Invalid)
	}
	copy(body[:], ticket_bytes)
	expect_ticket_end(t, signed_ticket(body[:body_len+1], buf[:]), .Invalid)
	for patch in ([?]struct{index: int, value: byte}{
		{66, 'f'}, {66+len("https://relay.example/Path/"), 9},
		{67+len("https://relay.example/Path/"), 5}, {65, 255},
	}) {
		copy(body[:], ticket_bytes)
		body[patch.index] = patch.value
		expect_ticket_end(t, signed_ticket(body[:body_len], buf[:]), .Invalid)
	}
	copy(body[:], ticket_bytes[:65])
	for i in 1..<33 do body[i] = 0
	body[65], body[66] = 0, 1
	copy(body[67:74], []byte{4, 192, 0, 2, 3, 4, 0})
	expect_ticket_end(t, signed_ticket(body[:74], buf[:]), .Invalid)
	copy(body[:65], ticket_bytes[:65])
	body[66] = 0
	expect_ticket_end(t, signed_ticket(body[:67], buf[:]), .Invalid)
	body[66] = 2
	copy(body[74:81], body[67:74])
	expect_ticket_end(t, signed_ticket(body[:81], buf[:]), .Invalid)
	body[66], body[72] = 1, 0
	expect_ticket_end(t, signed_ticket(body[:74], buf[:]), .Invalid)

	// 478 raw bytes and 771 characters with eight IPv6 contacts.
	url: [255]byte
	url_prefix :: "https://relay.example/"
	copy(url[:], url_prefix)
	for &b in url[len(url_prefix):] do b = 'z'
	maximal := vector
	maximal.relay = string(url[:])
	maximal.count = len(maximal.addresses)
	for &addr, i in maximal.addresses {
		addr = vector.addresses[1]
		addr.ip[15] = byte(i)
	}
	text, err := iroh.encode_ticket(&maximal, a)
	defer delete(text, a)
	testing.expect(t, err.kind == .None && len(text) == 771)
	result, result_end := iroh.decode_ticket(text, a)
	defer delete(result.relay, a)
	testing.expect(t, result_end == .None && result.count == 8 && len(result.relay) == 255)

	for i in 0..<4 {
		bad := vector
		switch i {
		case 0: bad.count = 9
		case 1: bad.addresses[1] = bad.addresses[0]
		case 2: bad.relay, bad.count = "", 0
		case 3: bad.addresses[1].port = 0
		}
		encoded, encode_err := iroh.encode_ticket(&bad, a)
		testing.expect(t, encoded == "" && encode_err.code == 11)
		delete(encoded, a)
	}
}

@(test)
relay_and_address_grammar :: proc(t: ^testing.T) {
	for url in ([?]string{"https://Relay.Example", "https://use1-1.relay.n0.iroh.link./",
	                       "https://192.0.2.1:65535/A9.-_~//", "https://a:1", "https://9-x.y."}) {
		testing.expectf(t, iroh.check_relay_url(url), "valid relay %s", url)
	}
	for url in ([?]string{
		"https://", "https:///x", "http://host", "https://host ", "https://host/\n", "https://u@host",
		"https://XN--a.com", "https://XN--bcher-kva.example", "https://xN--a.com", "https://x.xn--a.com",
		"https://ö.com", "https://host/é", "https://host:0", "https://host:65536", "https://host:0443",
		"https://host:", "https://host/a%20b", "https://host/?q=x", "https://host/#x", "https://[::1]",
		"https://1.2.3", "https://1.2.3.256", "https://1.2.3.01", "https://1.2.3.4.",
		"https://0x1f", "https://-a.host", "https://a-.host", "https://a..host", "https://host..",
	}) {
		testing.expectf(t, !iroh.check_relay_url(url), "invalid relay %s", url)
	}
	bytes: [256]byte
	prefix :: "https://a/"
	copy(bytes[:], prefix)
	for &b in bytes[len(prefix):] do b = 'x'
	testing.expect(t, iroh.check_relay_url(string(bytes[:255])))
	testing.expect(t, !iroh.check_relay_url(string(bytes[:])))
	_, good := iroh.parse_relay(string(bytes[:254]))
	_, too_long := iroh.parse_relay(string(bytes[:255]))
	testing.expect(t, good && !too_long)
	for c in ([?]struct{text: string, mode: iroh.Relay_Mode}{
		{"\t ", .Default}, {" default ", .Default}, {"none", .None}, {"loopback\n", .Loopback},
		{" https://Relay.Example ", .Url},
	}) {
		relay, ok := iroh.parse_relay(c.text)
		testing.expect(t, ok && relay.mode == c.mode)
	}
	for rejected in ([?]iroh.Address{
		{ip = {0 = 127, 1 = 0, 2 = 0, 3 = 1}, port = 0},
		{port = 80}, {port = 80, v6 = true},
		{ip = {0 = 224, 1 = 1, 2 = 2, 3 = 3}, port = 80},
		{ip = {0 = 255, 1 = 255, 2 = 255, 3 = 255}, port = 80},
		{ip = {0 = 0xff, 1 = 2}, v6 = true, port = 80},
		{ip = {0 = 0xfe, 1 = 0xbf, 15 = 1}, v6 = true, port = 80},
		{ip = {10 = 255, 11 = 255, 12 = 127, 15 = 1}, v6 = true, port = 80},
	}) {
		x := rejected
		testing.expect(t, !iroh.usable_address(&x, false) && !iroh.usable_address(&x, true))
	}
	for accepted in ([?]struct{x: iroh.Address, loopback: bool}{
		{{ip = {0 = 127, 1 = 4, 2 = 3, 3 = 2}, port = 80}, true},
		{{ip = {15 = 1}, v6 = true, port = 80}, true},
		{{ip = {0 = 10, 1 = 0, 2 = 1, 3 = 1}, port = 80}, false},
		{{ip = {0 = 169, 1 = 254, 2 = 1, 3 = 1}, port = 80}, false},
		{{ip = {0 = 0xfd, 15 = 1}, v6 = true, port = 80}, false},
	}) {
		x := accepted.x
		testing.expect(t, iroh.usable_address(&x, accepted.loopback) && !iroh.usable_address(&x, !accepted.loopback))
	}
}
