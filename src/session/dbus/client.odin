package dbus

import "core:fmt"
import "core:mem"
import "core:strings"

import "../../fault"

Transport :: struct {
	ctx: rawptr,
	read: proc(ctx: rawptr, dst: []byte) -> (n: int, err: fault.Error),
	write: proc(ctx: rawptr, src: []byte) -> fault.Error,
}

// One synchronous operation at a time. The caller owns the transport.
Client :: struct {
	transport: Transport,
	allocator: mem.Allocator,
	serial: u32,
	broken: bool,
	prompt_path, prompt_sender: string,
	prompt_signal: Message,
}

@(private)
Message :: struct {
	data: []byte,
	body: []byte,
	kind: byte,
	reply_to: u32,
	path, iface, member, error_name, signature, sender: string,
}

@(private)
BUS :: "org.freedesktop.DBus"
@(private)
BUS_PATH :: "/org/freedesktop/DBus"
@(private)
SECRETS :: "org.freedesktop.secrets"
@(private)
PROMPT :: "org.freedesktop.Secret.Prompt"

destroy :: proc(c: ^Client) {
	free_message(c, &c.prompt_signal)
	c^ = {}
}

needs_reconnect :: proc(c: ^Client) -> bool { return c.broken }

@(private)
free_message :: proc(c: ^Client, m: ^Message) {
	if m.data != nil { wipe(m.data); delete(m.data, c.allocator) }
	m^ = {}
}

@(private)
protocol_error :: proc(c: ^Client) -> fault.Error {
	c.broken = true
	return fault.fixed(1, "dbus: invalid message", .Invalid)
}

@(private)
read_exact :: proc(c: ^Client, dst: []byte) -> fault.Error {
	for at := 0; at < len(dst); {
		n, err := c.transport.read(c.transport.ctx, dst[at:])
		if err.kind != .None {
			c.broken = true
			return err
		}
		if n <= 0 || n > len(dst) - at {
			c.broken = true
			return fault.fixed(1, "dbus: connection closed")
		}
		at += n
	}
	return {}
}

@(private)
send_bytes :: proc(c: ^Client, bytes: []byte) -> fault.Error {
	err := c.transport.write(c.transport.ctx, bytes)
	if err.kind != .None do c.broken = true
	return err
}

@(private)
read_line :: proc(c: ^Client, buf: []byte) -> (string, fault.Error) {
	for i in 0..<len(buf) {
		if err := read_exact(c, buf[i:i+1]); err.kind != .None do return "", err
		if buf[i] == '\n' {
			if i > 0 && buf[i-1] == '\r' do return string(buf[:i-1]), {}
			break
		}
	}
	c.broken = true
	return "", fault.fixed(1, "dbus: authentication failed", .Invalid)
}

@(private)
auth_external :: proc(c: ^Client, euid: int) -> fault.Error {
	if e := send_bytes(c, {0, 'A', 'U', 'T', 'H', '\r', '\n'}); e.kind != .None do return e
	buf: [4096]byte
	line, err := read_line(c, buf[:])
	if err.kind != .None do return err
	if strings.has_prefix(line, "REJECTED ") && strings.contains(line[8:], " EXTERNAL ") ||
	   strings.has_suffix(line, " EXTERNAL") && strings.has_prefix(line, "REJECTED ") {
		decimal: [24]byte
		id := fmt.bprintf(decimal[:], "%d", euid)
		request: [80]byte
		prefix :: "AUTH EXTERNAL "
		n := copy(request[:], prefix)
		hex := "0123456789abcdef"
		for b in transmute([]byte)id {
			request[n] = hex[b >> 4]
			request[n+1] = hex[b & 15]
			n += 2
		}
		n += copy(request[n:], "\r\n")
		if e := send_bytes(c, request[:n]); e.kind != .None do return e
		line, err = read_line(c, buf[:])
		if err.kind != .None do return err
		if strings.has_prefix(line, "OK ") && len(line) > 3 {
			return send_bytes(c, transmute([]byte)string("BEGIN\r\n"))
		}
	}
	c.broken = true
	return fault.fixed(1, "dbus: authentication failed", .Invalid)
}

connect :: proc(c: ^Client, t: Transport, euid: int, allocator := context.allocator) -> fault.Error {
	destroy(c)
	c^ = {transport = t, allocator = allocator}
	if err := auth_external(c, euid); err.kind != .None do return err
	reply, err := call_text(c, BUS, BUS_PATH, BUS, "Hello")
	defer free_message(c, &reply)
	if err.kind != .None do return err
	r := body_reader(reply, "s")
	name := get_text(&r)
	if !at_end(r) || !strings.has_prefix(name, ":") do return protocol_error(c)
	return {}
}

@(private)
put_header :: proc(w: ^Writer, field: byte, signature, value: string) {
	align_write(w, 8)
	put_byte(w, field)
	put_sig(w, signature)
	if signature == "g" do put_sig(w, value)
	else do put_text(w, value)
}

@(private)
begin_call :: proc(w: ^Writer, c: ^Client, destination, path, iface, member, signature: string) -> int {
	writer_init(w, c.allocator)
	put(w, {'l', 1, 0, 1})
	put_uint(w, 0)
	// Serial zero is reserved.
	c.serial += 1
	if c.serial == 0 do c.serial = 1
	put_uint(w, c.serial)
	header := start_array(w, 8)
	put_header(w, 1, "o", path)
	put_header(w, 2, "s", iface)
	put_header(w, 3, "s", member)
	put_header(w, 6, "s", destination)
	if signature != "" do put_header(w, 8, "g", signature)
	end_array(w, header)
	align_write(w, 8)
	return len(writer_view(w))
}

@(private)
parse_header :: proc(m: ^Message, headers: []byte) -> bool {
	r := Reader{data = headers}
	seen: bit_set[0..=9; u16]
	for !r.failed && r.pos < len(headers) {
		align_read(&r, 8)
		field := get_byte(&r)
		sig := get_sig(&r)
		if field == 0 do return false
		if field <= 9 {
			i := int(field)
			if i in seen do return false
			seen += {i}
			signatures := [10]string{"", "o", "s", "s", "s", "u", "s", "s", "g", "u"}
			if sig != signatures[i] do return false
		}
		switch field {
		case 1: m.path = get_path(&r)
		case 2: m.iface = get_text(&r)
		case 3: m.member = get_text(&r)
		case 4: m.error_name = get_text(&r)
		case 5: m.reply_to = get_uint(&r)
		case 7: m.sender = get_text(&r)
		case 8: m.signature = get_sig(&r)
		case 9:
			if get_uint(&r) != 0 do return false
		case:
			i := 0
			skip_value(&r, sig, &i, 0)
			if i != len(sig) do return false
		}
	}
	return at_end(r)
}

@(private)
receive :: proc(c: ^Client) -> (Message, fault.Error) {
	fixed: [16]byte
	if err := read_exact(c, fixed[:]); err.kind != .None do return {}, err
	// The supported Linux targets use little-endian messages.
	if fixed[0] != 'l' || fixed[1] < 1 || fixed[1] > 4 || fixed[3] != 1 || read_uint(fixed[8:]) == 0 {
		return {}, protocol_error(c)
	}
	body_size := read_uint(fixed[4:])
	header_size := read_uint(fixed[12:])
	if header_size > MAX_ARRAY || body_size > MAX_MESSAGE do return {}, protocol_error(c)
	body_start := int(header_size) + padding(int(header_size), 8)
	total := body_start + int(body_size)
	if total > MAX_MESSAGE - len(fixed) do return {}, protocol_error(c)
	data, ae := make([]byte, total, c.allocator)
	if ae != nil {
		c.broken = true
		return {}, fault.out_of_memory()
	}

	m := Message{data = data, kind = fixed[1], body = data[body_start:]}
	published := false
	defer if !published do free_message(c, &m)
	if err := read_exact(c, data); err.kind != .None do return {}, err
	for b in data[int(header_size):body_start] {
		if b != 0 do return {}, protocol_error(c)
	}
	if !parse_header(&m, data[:int(header_size)]) do return {}, protocol_error(c)
	if (m.kind == 2 || m.kind == 3) && m.reply_to == 0 ||
	   m.kind == 3 && m.error_name == "" ||
	   m.kind == 4 && (m.path == "" || m.iface == "" || m.member == "") ||
	   len(m.body) != 0 && m.signature == "" {
		return {}, protocol_error(c)
	}
	published = true
	return m, {}
}

@(private)
is_completion :: proc(c: ^Client, m: Message) -> bool {
	return c.prompt_path != "" && m.kind == 4 && m.path == c.prompt_path &&
		m.iface == PROMPT && m.member == "Completed" && m.sender == c.prompt_sender
}

@(private)
invoke :: proc(c: ^Client, w: ^Writer, body_at: int) -> (Message, fault.Error) {
	if w.failed do return {}, fault.out_of_memory()
	if c.broken do return {}, fault.fixed(1, "dbus: connection closed")
	serial := c.serial
	patch(w, 4, u32(len(writer_view(w)) - body_at))
	if err := send_bytes(c, writer_view(w)); err.kind != .None do return {}, err
	for {
		m, err := receive(c)
		if err.kind != .None do return {}, err
		if is_completion(c, m) && c.prompt_signal.kind == 0 {
			c.prompt_signal, m = m, {}
		} else if m.reply_to == serial {
			if m.kind == 2 do return m, {}
			if m.kind == 3 {
				text := m.error_name
				if strings.has_prefix(m.signature, "s") {
					r := Reader{data = m.body}
					text = get_text(&r)
					if r.failed {
						free_message(c, &m)
						return {}, protocol_error(c)
					}
				}
				e := fault.fail(1, text)
				free_message(c, &m)
				return {}, e
			}
		}
		free_message(c, &m)
	}
}

@(private)
call_text :: proc(c: ^Client, dest, path, iface, member: string, args: ..string) -> (Message, fault.Error) {
	sigs := [3]string{"", "s", "ss"}
	assert(len(args) <= 2)
	w: Writer
	start := begin_call(&w, c, dest, path, iface, member, sigs[len(args)])
	defer writer_destroy(&w)
	for arg in args do put_text(&w, arg)
	return invoke(c, &w, start)
}

@(private)
body_reader :: proc(m: Message, signature: string) -> Reader {
	return {data = m.body, failed = m.signature != signature}
}

@(private)
call_empty :: proc(c: ^Client, dest, path, iface, method: string, args: ..string) -> fault.Error {
	m, err := call_text(c, dest, path, iface, method, ..args)
	defer free_message(c, &m)
	if err.kind != .None do return err
	if !at_end(body_reader(m, "")) do return protocol_error(c)
	return {}
}
