package iroh

import "core:crypto/sha2"
import "core:encoding/base32"
import "core:mem"
import "core:slice"
import "core:strings"

import "../fault"
import "../gostd"
import iroh_kernel "kernel"
import iroh_peers "peers"

Ticket :: struct {
	sender: iroh_peers.Id,
	send_id: [32]byte,
	relay: string,
	addresses: [8]Address,
	count: int,
}
Ticket_End :: enum u8 { None, Invalid, Newer, Out_Of_Memory }

BAD_TICKET :: "The ticket is not valid."
NEWER_TICKET :: "The ticket needs a newer kinko."

@(private)
TICKET_PREFIX :: "kinko1"
@(private)
MAX_CONTACT :: 1 + 255 + 1 + 8*19
@(private)
MAX_TICKET :: 1 + 32 + 32 + MAX_CONTACT + 4

@(private, rodata)
ticket_encode_table := [32]byte{
	'a', 'b', 'c', 'd', 'e', 'f', 'g', 'h',
	'i', 'j', 'k', 'l', 'm', 'n', 'o', 'p',
	'q', 'r', 's', 't', 'u', 'v', 'w', 'x',
	'y', 'z', '2', '3', '4', '5', '6', '7',
}

@(private, rodata)
ticket_decode_table := [256]i8{
	0..<'2' = -1, '2' = 26, '3' = 27, '4' = 28, '5' = 29, '6' = 30, '7' = 31,
	'8'..<'a' = -1,
	'a' = 0, 'b' = 1, 'c' = 2, 'd' = 3, 'e' = 4, 'f' = 5, 'g' = 6, 'h' = 7,
	'i' = 8, 'j' = 9, 'k' = 10, 'l' = 11, 'm' = 12, 'n' = 13, 'o' = 14, 'p' = 15,
	'q' = 16, 'r' = 17, 's' = 18, 't' = 19, 'u' = 20, 'v' = 21, 'w' = 22, 'x' = 23,
	'y' = 24, 'z' = 25, '{'..=255 = -1,
}

@(private)
Wire_Reader :: struct { bytes: []byte, at: int, bad: bool }

@(private)
take :: proc(r: ^Wire_Reader, need: int) -> []byte {
	if r.bad || !iroh_kernel.fits(u64(r.at), u64(need), u64(len(r.bytes))) {
		r.bad = true
		return nil
	}
	start := r.at
	r.at += need
	return r.bytes[start:r.at]
}

@(private)
read_byte :: proc(r: ^Wire_Reader) -> byte {
	bytes := take(r, 1)
	return 0 if r.bad else bytes[0]
}

@(private)
read_u16 :: proc(r: ^Wire_Reader) -> u16 {
	bytes := take(r, 2)
	if r.bad do return 0
	return u16(bytes[0]) | u16(bytes[1]) << 8
}

@(private)
read_u32 :: proc(r: ^Wire_Reader) -> u32 {
	bytes := take(r, 4)
	if r.bad do return 0
	return u32(bytes[0]) | u32(bytes[1]) << 8 | u32(bytes[2]) << 16 | u32(bytes[3]) << 24
}

@(private)
u16_bytes :: proc(n: u16) -> [2]byte {
	return {byte(n), byte(n >> 8)}
}

@(private)
u32_bytes :: proc(n: u32) -> [4]byte {
	return {byte(n), byte(n >> 8), byte(n >> 16), byte(n >> 24)}
}

@(private)
ticket_sum :: proc(bytes: []byte) -> [4]byte {
	hash: sha2.Context_256
	sha2.init_256(&hash)
	sha2.update(&hash, transmute([]byte)string("kinko.iroh.ticket.v1"))
	sha2.update(&hash, {0})
	sha2.update(&hash, bytes)
	digest: [32]byte
	sha2.final(&hash, digest[:])
	return {digest[0], digest[1], digest[2], digest[3]}
}

@(private)
valid_contact :: proc(t: ^Ticket) -> bool {
	if (t.relay != "" && !check_relay_url(t.relay)) || t.count < 0 || t.count > len(t.addresses) ||
	   (t.count == 0 && t.relay == "") {
		return false
	}
	for &addr, i in t.addresses[:t.count] {
		if !usable_address(&addr, true) && !usable_address(&addr, false) do return false
		width := 16 if addr.v6 else 4
		for &earlier in t.addresses[:i] {
			if addr.v6 == earlier.v6 && addr.port == earlier.port &&
			   slice.equal(addr.ip[:width], earlier.ip[:width]) {
				return false
			}
		}
	}
	return true
}

// The caller supplies MAX_CONTACT writable bytes and a validated contact.
@(private)
write_contact :: proc(dst: []byte, t: ^Ticket) -> int {
	dst[0] = byte(len(t.relay))
	at := 1 + copy(dst[1:], t.relay)
	dst[at] = byte(t.count)
	at += 1
	for &addr in t.addresses[:t.count] {
		dst[at] = 6 if addr.v6 else 4
		width := 16 if addr.v6 else 4
		copy(dst[at+1:at+1+width], addr.ip[:width])
		at += 1 + width
		port := u16_bytes(addr.port)
		copy(dst[at:at+2], port[:])
		at += 2
	}
	return at
}

@(private)
read_contact :: proc(r: ^Wire_Reader, t: ^Ticket) -> bool {
	n := read_byte(r)
	t.relay = string(take(r, int(n)))
	t.count = int(read_byte(r))
	if t.count > len(t.addresses) do return false
	for &addr in t.addresses[:t.count] {
		family := read_byte(r)
		if family != 4 && family != 6 do return false
		addr.v6 = family == 6
		copy(addr.ip[:], take(r, 16 if addr.v6 else 4))
		addr.port = read_u16(r)
	}
	return !r.bad && valid_contact(t)
}

encode_ticket :: proc(t: ^Ticket, allocator: mem.Allocator) -> (string, fault.Error) {
	if !iroh_peers.valid_id(&t.sender) || !valid_contact(t) do return "", fault.fixed(11, BAD_TICKET)
	bytes: [MAX_TICKET]byte
	bytes[0] = 1
	copy(bytes[1:33], t.sender[:])
	copy(bytes[33:65], t.send_id[:])
	at := 65 + write_contact(bytes[65:], t)
	sum := ticket_sum(bytes[:at])
	copy(bytes[at:at+4], sum[:])
	raw := bytes[:at+4]
	size := len(TICKET_PREFIX) + base32.encoded_len(raw, {.No_Padding})
	text, ae := make([]byte, size, allocator)
	if ae != nil do return "", fault.out_of_memory()
	copy(text, TICKET_PREFIX)
	_, err := base32.encode_into_buf(text[len(TICKET_PREFIX):], raw, ticket_encode_table, {.No_Padding})
	assert(err == nil)
	return string(text), {}
}

// The relay in the returned ticket is owned by allocator.
decode_ticket :: proc(input: string, allocator: mem.Allocator) -> (Ticket, Ticket_End) {
	text := gostd.trim_space(input)
	if len(text) > 1024 || !strings.has_prefix(text, TICKET_PREFIX) do return {}, .Invalid
	buffer: [640]byte
	raw, err := base32.decode_into_buf(buffer[:], text[len(TICKET_PREFIX):], ticket_decode_table, {.Strict, .No_Padding})
	if err != nil || len(raw) < 5 do return {}, .Invalid
	bytes := raw[:len(raw)-4]
	sum := ticket_sum(bytes)
	if !slice.equal(sum[:], raw[len(bytes):]) do return {}, .Invalid
	if bytes[0] == 0 do return {}, .Invalid
	if bytes[0] > 1 do return {}, .Newer

	r := Wire_Reader{bytes = bytes, at = 1}
	t: Ticket
	copy(t.sender[:], take(&r, 32))
	copy(t.send_id[:], take(&r, 32))
	if !read_contact(&r, &t) || r.at != len(bytes) || !iroh_peers.valid_id(&t.sender) do return {}, .Invalid
	relay, ae := strings.clone(t.relay, allocator)
	if ae != nil do return {}, .Out_Of_Memory
	t.relay = relay
	return t, .None
}
