package gostd

import "base:intrinsics"
import "core:crypto"
import "core:mem"

Base64_Error :: enum u8 { None, Corrupt, Out_Of_Memory }

@(private)
ALPHABET :: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

// Sextet of each alphabet byte, 0xff for every other byte.
@(private, rodata)
base64_sextets := [256]byte{
	0..<'+' = 0xff, '+' = 62, ','..='.' = 0xff, '/' = 63,
	'0' = 52, '1' = 53, '2' = 54, '3' = 55, '4' = 56, '5' = 57, '6' = 58, '7' = 59, '8' = 60, '9' = 61,
	':'..='@' = 0xff,
	'A' = 0, 'B' = 1, 'C' = 2, 'D' = 3, 'E' = 4, 'F' = 5, 'G' = 6, 'H' = 7, 'I' = 8,
	'J' = 9, 'K' = 10, 'L' = 11, 'M' = 12, 'N' = 13, 'O' = 14, 'P' = 15, 'Q' = 16, 'R' = 17,
	'S' = 18, 'T' = 19, 'U' = 20, 'V' = 21, 'W' = 22, 'X' = 23, 'Y' = 24, 'Z' = 25,
	'['..='`' = 0xff,
	'a' = 26, 'b' = 27, 'c' = 28, 'd' = 29, 'e' = 30, 'f' = 31, 'g' = 32, 'h' = 33, 'i' = 34,
	'j' = 35, 'k' = 36, 'l' = 37, 'm' = 38, 'n' = 39, 'o' = 40, 'p' = 41, 'q' = 42, 'r' = 43,
	's' = 44, 't' = 45, 'u' = 46, 'v' = 47, 'w' = 48, 'x' = 49, 'y' = 50, 'z' = 51,
	'{'..=255 = 0xff,
}

@(private)
decode64 :: proc(s: string, into: []byte) -> (used, bad: int, ok: bool) {
	end := 0
	for end < len(s) {
		x: u32
		size := 0
		for size < 4 {
			if end == len(s) do return used, end - size, size == 0
			b := s[end]
			end += 1
			value := base64_sextets[b]
			if value != 0xff {
				x = (x << 6) | u32(value)
				size += 1
				continue
			}
			if b == '\r' || b == '\n' do continue
			if b != '=' || size < 2 do return 0, end - 1, false
			for end < len(s) && (s[end] == '\r' || s[end] == '\n') do end += 1
			if size == 2 {
				if end == len(s) do return 0, end, false
				if s[end] != '=' do return 0, end - 1, false
				end += 1
				for end < len(s) && (s[end] == '\r' || s[end] == '\n') do end += 1
			}
			if end < len(s) do return 0, end, false
			break
		}
		x <<= uint(6 * (4 - size))
		for i in 0..<size - 1 {
			if into != nil do into[used] = byte(x >> uint(16 - 8 * i))
			used += 1
		}
	}
	return used, 0, true
}

// Decode contiguous quanta in one pass. On failure the caller wipes the entire
// buffer and lets decode64 handle line breaks or report the error.
@(private)
decode64_contiguous :: proc(s: string, data: []byte, padding: int) -> bool {
	full := len(s) - (4 if padding != 0 else 0)
	i, j := 0, 0
	// Each eight-byte store writes six decoded bytes and two zero bytes.
	// The next block or the tail overwrites those zeros.
	for full - i >= 8 && len(data) - j >= 8 {
		q := s[i:][:8]
		a, b, c, d := base64_sextets[q[0]], base64_sextets[q[1]], base64_sextets[q[2]], base64_sextets[q[3]]
		e, f, g, h := base64_sextets[q[4]], base64_sextets[q[5]], base64_sextets[q[6]], base64_sextets[q[7]]
		if (a | b | c | d | e | f | g | h) & 0x80 != 0 do return false
		x := u64(a) << 58 | u64(b) << 52 | u64(c) << 46 | u64(d) << 40 |
		     u64(e) << 34 | u64(f) << 28 | u64(g) << 22 | u64(h) << 16
		out := data[j:][:8]
		intrinsics.unaligned_store((^u64be)(raw_data(out)), u64be(x))
		i += 8
		j += 6
	}
	for ; i < full; i += 4 {
		q := s[i:][:4]
		a, b, c, d := base64_sextets[q[0]], base64_sextets[q[1]], base64_sextets[q[2]], base64_sextets[q[3]]
		if (a | b | c | d) & 0x80 != 0 do return false
		out := data[j:][:3]
		out[0] = (a << 2) | (b >> 4)
		out[1] = (b << 4) | (c >> 2)
		out[2] = (c << 6) | d
		j += 3
	}
	if padding != 0 {
		q := s[full:][:3]
		a, b := base64_sextets[q[0]], base64_sextets[q[1]]
		if (a | b) & 0x80 != 0 do return false
		data[j] = (a << 2) | (b >> 4)
		if padding == 1 {
			c := base64_sextets[q[2]]
			if c & 0x80 != 0 do return false
			data[j + 1] = (b << 4) | (c >> 2)
		}
	}
	return true
}

base64_decode :: proc(s: string, allocator: mem.Allocator) -> ([]byte, int, Base64_Error) {
	failed_size := 0
	if len(s) != 0 && len(s) % 4 == 0 {
		padding := 0
		if s[len(s) - 1] == '=' {
			padding = 2 if s[len(s) - 2] == '=' else 1
		}
		n := len(s) / 4 * 3 - padding
		data, err := make([]byte, n, allocator)
		if err == nil {
			if decode64_contiguous(s, data, padding) do return data, 0, .None
			crypto.zero_explicit(raw_data(data), n)
			delete(data, allocator)
		} else {
			failed_size = n
		}
	}
	n, bad, ok := decode64(s, nil)
	if !ok do return nil, bad, .Corrupt
	if n == 0 do return nil, 0, .None
	// Diagnose corrupt input before an allocation failure. Irregular input may fit
	// in a smaller allocation than the estimate from the contiguous path.
	if n == failed_size do return nil, 0, .Out_Of_Memory
	data, alloc_err := make([]byte, n, allocator)
	if alloc_err != nil do return nil, 0, .Out_Of_Memory
	_, _, _ = decode64(s, data)
	return data, 0, .None
}

base64_encode :: proc(data: []byte, allocator: mem.Allocator) -> (string, mem.Allocator_Error) {
	if len(data) / 3 >= max(int) / 4 do return "", .Out_Of_Memory
	extra := 4 if len(data) % 3 != 0 else 0
	out, err := make([]byte, (len(data) / 3) * 4 + extra, allocator)
	if err != nil do return "", err
	alphabet := ALPHABET
	for i := 0; i < len(data); i += 3 {
		j := (i / 3) * 4
		a := data[i]
		b, c := byte(0), byte(0)
		if i + 1 < len(data) do b = data[i + 1]
		if i + 2 < len(data) do c = data[i + 2]
		out[j] = alphabet[a >> 2]
		out[j + 1] = alphabet[((a & 3) << 4) | (b >> 4)]
		out[j + 2] = alphabet[((b & 15) << 2) | (c >> 6)] if i + 1 < len(data) else '='
		out[j + 3] = alphabet[c & 63] if i + 2 < len(data) else '='
	}
	return string(out), nil
}
