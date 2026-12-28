package dbus

import "core:crypto"
import "core:mem"
import "core:unicode/utf8"

import "../../secret"

@(private)
MAX_MESSAGE :: 128 << 20
@(private)
MAX_ARRAY :: 64 << 20
@(private)
MAX_DEPTH :: 32

@(private)
wipe :: proc(b: []byte) {
	if len(b) > 0 do crypto.zero_explicit(raw_data(b), len(b))
}

@(private)
Writer :: struct { data: secret.Secret, failed: bool }

@(private)
writer_init :: proc(w: ^Writer, a: mem.Allocator) { secret.init(&w.data, a) }
@(private)
writer_destroy :: proc(w: ^Writer) { secret.destroy(&w.data); w^ = {} }
@(private)
writer_view :: proc(w: ^Writer) -> []byte { return transmute([]byte)secret.view(&w.data) }

@(private)
put :: proc(w: ^Writer, data: []byte) {
	if w.failed do return
	w.failed = len(data) > MAX_MESSAGE - len(writer_view(w)) || secret.add(&w.data, data) != nil
}

@(private)
padding :: proc(at, n: int) -> int { return (-at) & (n - 1) }

@(private)
align_write :: proc(w: ^Writer, n: int) {
	zeros: [8]byte
	put(w, zeros[:padding(len(writer_view(w)), n)])
}

@(private)
put_byte :: proc(w: ^Writer, b: byte) { put(w, {b}) }

@(private)
uint_bytes :: proc(x: u32) -> [4]byte {
	return {byte(x), byte(x >> 8), byte(x >> 16), byte(x >> 24)}
}

@(private)
put_uint :: proc(w: ^Writer, x: u32) {
	align_write(w, 4)
	b := uint_bytes(x)
	put(w, b[:])
}

@(private)
put_text :: proc(w: ^Writer, s: string) {
	if len(s) >= MAX_MESSAGE || !valid_text(s) {
		w.failed = true
		return
	}
	put_uint(w, u32(len(s)))
	put(w, transmute([]byte)s)
	put_byte(w, 0)
}

@(private)
put_sig :: proc(w: ^Writer, s: string) {
	if len(s) > 255 {
		w.failed = true
		return
	}
	put_byte(w, byte(len(s)))
	put(w, transmute([]byte)s)
	put_byte(w, 0)
}

@(private)
patch :: proc(w: ^Writer, offset: int, x: u32) {
	if w.failed do return
	b := uint_bytes(x)
	copy(writer_view(w)[offset:offset+4], b[:])
}

@(private)
Array_Mark :: struct { length_at, start: int }

@(private)
start_array :: proc(w: ^Writer, alignment: int) -> Array_Mark {
	align_write(w, 4)
	at := len(writer_view(w))
	put_uint(w, 0)
	align_write(w, alignment)
	return {at, len(writer_view(w))}
}

@(private)
end_array :: proc(w: ^Writer, a: Array_Mark) {
	n := len(writer_view(w)) - a.start
	if n > MAX_ARRAY do w.failed = true
	patch(w, a.length_at, u32(n))
}

@(private)
put_bytes :: proc(w: ^Writer, b: []byte) {
	a := start_array(w, 1)
	put(w, b)
	end_array(w, a)
}

@(private)
Reader :: struct {
	data: []byte,
	pos: int,
	failed: bool,
}

@(private)
take :: proc(r: ^Reader, count: int) -> []byte {
	if r.failed || count < 0 || count > len(r.data) - r.pos {
		r.failed = true
		return nil
	}
	at := r.pos
	r.pos += count
	return r.data[at:r.pos]
}

@(private)
align_read :: proc(r: ^Reader, n: int) {
	for b in take(r, padding(r.pos, n)) {
		if b != 0 do r.failed = true
	}
}

@(private)
get_byte :: proc(r: ^Reader) -> byte {
	b := take(r, 1)
	return b[0] if len(b) == 1 else 0
}

@(private)
read_uint :: proc(b: []byte) -> u32 {
	return u32(b[0]) | u32(b[1]) << 8 | u32(b[2]) << 16 | u32(b[3]) << 24
}

@(private)
get_uint :: proc(r: ^Reader) -> u32 {
	align_read(r, 4)
	b := take(r, 4)
	return read_uint(b) if len(b) == 4 else 0
}

@(private)
valid_text :: proc(s: string) -> bool {
	if !utf8.valid_string(s) do return false
	for b in transmute([]byte)s {
		if b == 0 do return false
	}
	return true
}

@(private)
get_terminated :: proc(r: ^Reader, n: int) -> string {
	value := string(take(r, n))
	if get_byte(r) != 0 || !valid_text(value) do r.failed = true
	return value
}

@(private)
get_text :: proc(r: ^Reader) -> string {
	n := get_uint(r)
	return get_terminated(r, int(n))
}

@(private)
get_sig :: proc(r: ^Reader) -> string {
	n := get_byte(r)
	return get_terminated(r, int(n))
}

@(private)
get_bool :: proc(r: ^Reader) -> bool {
	n := get_uint(r)
	if n > 1 do r.failed = true
	return n == 1
}

@(private)
valid_path :: proc(path: string) -> bool {
	if path == "/" do return true
	if len(path) < 2 || path[0] != '/' do return false
	segment := false
	for b in transmute([]byte)path[1:] {
		switch b {
		case 'A'..='Z', 'a'..='z', '0'..='9', '_': segment = true
		case '/':
			if !segment do return false
			segment = false
		case: return false
		}
	}
	return segment
}

@(private)
get_path :: proc(r: ^Reader) -> string {
	path := get_text(r)
	if !valid_path(path) do r.failed = true
	return path
}

// An array has its own bounds. Its element start is aligned to 8 in the
// containing message for structs and dicts, so use the original offset.
@(private)
get_array :: proc(r: ^Reader, n: int) -> Reader {
	size := get_uint(r)
	align_read(r, n)
	at := r.pos
	if size > MAX_ARRAY {
		r.failed = true
		return {failed = true}
	}
	_ = take(r, int(size))
	return {r.data[:r.pos], at, r.failed}
}

@(private)
read_bytes :: proc(r: ^Reader) -> []byte {
	a := get_array(r, 1)
	if a.failed do return nil
	return a.data[a.pos:]
}

@(private)
at_end :: proc(r: Reader) -> bool { return !r.failed && r.pos == len(r.data) }

// Reads the type of an unknown header field without interpreting its value.
// Variant signatures are bounded independently from the containing signature.
@(private)
type_shape :: proc(sig: string, pos: ^int, depth: int) -> int {
	if depth > MAX_DEPTH || pos^ >= len(sig) do return 0
	b := sig[pos^]
	pos^ += 1
	switch b {
	case 'y', 'g', 'v': return 1
	case 'n', 'q': return 2
	case 'b', 'u', 'i', 's', 'o', 'h': return 4
	case 'x', 't', 'd': return 8
	case 'a':
		return 4 if type_shape(sig, pos, depth+1) != 0 else 0
	case '(', '{':
		closing := byte(')') if b == '(' else byte('}')
		count := 0
		for pos^ < len(sig) && sig[pos^] != closing {
			if type_shape(sig, pos, depth+1) == 0 do return 0
			count += 1
		}
		if pos^ >= len(sig) || count == 0 || (b == '{' && count != 2) do return 0
		pos^ += 1
		return 8
	}
	return 0
}

@(private)
skip_value :: proc(r: ^Reader, sig: string, pos: ^int, depth: int) {
	if r.failed || depth > MAX_DEPTH || pos^ >= len(sig) {
		r.failed = true
		return
	}
	b := sig[pos^]
	pos^ += 1
	switch b {
	case 's': _ = get_text(r)
	case 'o': _ = get_path(r)
	case 'g': _ = get_sig(r)
	case 'b': _ = get_bool(r)
	case 'v':
		inner := get_sig(r)
		i := 0
		skip_value(r, inner, &i, depth+1)
		if i != len(inner) do r.failed = true
	case 'a':
		align := type_shape(sig, pos, depth+1)
		if align == 0 {
			r.failed = true
			return
		}
		_ = get_array(r, align)
	case '(', '{':
		align_read(r, 8)
		closing := byte(')') if b == '(' else byte('}')
		for !r.failed && pos^ < len(sig) && sig[pos^] != closing {
			skip_value(r, sig, pos, depth+1)
		}
		if !r.failed && pos^ < len(sig) {
			pos^ += 1
		} else {
			r.failed = true
		}
	case 'y', 'n', 'q', 'u', 'i', 'h', 'x', 't', 'd':
		pos^ -= 1
		align := type_shape(sig, pos, depth)
		align_read(r, align)
		_ = take(r, align)
	case: r.failed = true
	}
}
