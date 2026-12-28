package gostd

import "core:mem"
import "core:unicode/utf8"

is_space :: proc(r: rune) -> bool {
	return (r >= 9 && r <= 13) || r == 32 || r == 0x85 || r == 0xa0 ||
	       r == 0x1680 || (r >= 0x2000 && r <= 0x200a) || r == 0x2028 ||
	       r == 0x2029 || r == 0x202f || r == 0x205f || r == 0x3000
}

is_control :: proc(r: rune) -> bool {
	return (r >= 0 && r < 32) || (r >= 127 && r < 160)
}

is_print :: proc(r: rune) -> bool {
	first, last := 0, len(PRINT_RANGES)
	for first < last {
		middle := first + (last - first) / 2
		span := PRINT_RANGES[middle]
		if r < span[0] {
			last = middle
		} else if r > span[1] {
			first = middle + 1
		} else {
			return true
		}
	}
	return false
}

// The result borrows the input. Only the trimmed ends are scanned.
trim_space :: proc(s: string) -> string {
	start, end := 0, len(s)
	for start < end {
		r, width := rune(s[start]), 1
		if r >= utf8.RUNE_SELF do r, width = utf8.decode_rune_in_string(s[start:end])
		if !is_space(r) do break
		start += width
	}
	for start < end {
		r, width := rune(s[end - 1]), 1
		if r >= utf8.RUNE_SELF do r, width = utf8.decode_last_rune_in_string(s[start:end])
		if !is_space(r) do break
		end -= width
	}
	return s[start:end]
}

@(private)
HEX :: "0123456789abcdef"

@(private)
hex_escape :: proc(out: ^Json_Out, prefix: byte, code: u32, digits: int) {
	tmp: [10]byte
	alphabet := HEX
	value := code
	tmp[0], tmp[1] = '\\', prefix
	for i in 0..<digits {
		tmp[digits + 1 - i] = alphabet[value & 15]
		value >>= 4
	}
	json_append_raw(out, string(tmp[:2 + digits]))
}

@(private)
append_quote :: proc(out: ^Json_Out, s: string, delimiter: byte, time_style: bool) {
	delim := [1]byte{delimiter}
	json_append_raw(out, string(delim[:]))
	for index := 0; index < len(s); {
		r, width := utf8.decode_rune_in_string(s[index:])
		raw := s[index:index + width]
		index += width
		if time_style && (r < 32 || r >= 128) {
			for i in 0..<len(raw) do hex_escape(out, 'x', u32(raw[i]), 2)
			continue
		}
		if width == 1 && (raw[0] == delimiter || raw[0] == '\\') {
			escaped := [2]byte{'\\', raw[0]}
			json_append_raw(out, string(escaped[:]))
			continue
		}
		if time_style {
			json_append_raw(out, raw)
			continue
		}
		if r == 0xfffd && width == 1 {
			hex_escape(out, 'x', u32(raw[0]), 2)
			continue
		}
		switch r {
		case 7: json_append_raw(out, "\\a")
		case 8: json_append_raw(out, "\\b")
		case 9: json_append_raw(out, "\\t")
		case 10: json_append_raw(out, "\\n")
		case 11: json_append_raw(out, "\\v")
		case 12: json_append_raw(out, "\\f")
		case 13: json_append_raw(out, "\\r")
		case:
			if is_print(r) {
				json_append_raw(out, raw)
			} else if r < 32 || r == 127 {
				hex_escape(out, 'x', u32(r), 2)
			} else if r <= 0xffff {
				hex_escape(out, 'u', u32(r), 4)
			} else {
				hex_escape(out, 'U', u32(r), 8)
			}
		}
	}
	json_append_raw(out, string(delim[:]))
}

@(private)
make_quote :: proc(s: string, delimiter: byte, time_style: bool, allocator: mem.Allocator) -> (string, mem.Allocator_Error) {
	count: Json_Out
	append_quote(&count, s, delimiter, time_style)
	data, err := make([]byte, count.used, allocator)
	if err != nil do return "", err
	out := Json_Out{buffer = data}
	append_quote(&out, s, delimiter, time_style)
	return string(data), nil
}

quote :: proc(s: string, allocator: mem.Allocator) -> (string, mem.Allocator_Error) {
	return make_quote(s, '"', false, allocator)
}

quote_time :: proc(s: string, allocator: mem.Allocator) -> (string, mem.Allocator_Error) {
	return make_quote(s, '"', true, allocator)
}

quote_rune :: proc(r: rune, allocator: mem.Allocator) -> (string, mem.Allocator_Error) {
	tmp, width := utf8.encode_rune(r)
	return make_quote(string(tmp[:width]), '\'', false, allocator)
}
