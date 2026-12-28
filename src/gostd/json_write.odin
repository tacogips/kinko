package gostd

import "core:mem"
import "core:simd"
import "core:unicode/utf8"

Json_Out :: struct {
	buffer: []byte,
	used: int,
	sink: proc(data: rawptr, bytes: []byte),
	sink_data: rawptr,
}

json_append_raw :: proc(out: ^Json_Out, raw: string) {
	if out.sink != nil {
		out.sink(out.sink_data, transmute([]byte)raw)
	} else if out.buffer != nil {
		copy(out.buffer[out.used:out.used + len(raw)], raw)
	}
	out.used += len(raw)
}

@(private)
json_ascii_span :: proc(s: string, $html: bool) -> int {
	i := 0
	when simd.HAS_HARDWARE_SIMD {
		width :: size_of(simd.u8x16)
		for i <= len(s) - width {
			bytes: simd.u8x16 = ---
			mem.copy_non_overlapping(&bytes, raw_data(s[i:]), width)
			special := simd.lanes_lt(bytes, 32) | simd.lanes_gt(bytes, 127) |
			           simd.lanes_eq(bytes, '"') | simd.lanes_eq(bytes, '\\')
			when html {
				special |= simd.lanes_eq(bytes, '<') | simd.lanes_eq(bytes, '>') | simd.lanes_eq(bytes, '&')
			}
			if simd.reduce_or(special) != 0 do break
			i += width
		}
	}
	for i < len(s) {
		b := s[i]
		if b < 32 || b >= 128 || b == '"' || b == '\\' do break
		when html {
			if b == '<' || b == '>' || b == '&' do break
		}
		i += 1
	}
	return i
}

json_append_string :: proc(out: ^Json_Out, s: string, escape_html := true) {
	json_append_raw(out, "\"")
	for i := 0; i < len(s); {
		span := json_ascii_span(s[i:], true) if escape_html else json_ascii_span(s[i:], false)
		if span != 0 {
			json_append_raw(out, s[i:i + span])
			i += span
			if i == len(s) do break
		}
		r, n := utf8.decode_rune_in_string(s[i:])
		raw := s[i:i + n]
		i += n
		switch r {
		case '"': json_append_raw(out, "\\\"")
		case '\\': json_append_raw(out, "\\\\")
		case 8: json_append_raw(out, "\\b")
		case 9: json_append_raw(out, "\\t")
		case 10: json_append_raw(out, "\\n")
		case 12: json_append_raw(out, "\\f")
		case 13: json_append_raw(out, "\\r")
		case:
			if r < 32 || r == 0x2028 || r == 0x2029 || (escape_html && (r == '<' || r == '>' || r == '&')) {
				hex_escape(out, 'u', u32(r), 4)
			} else if r == 0xfffd && n == 1 {
				json_append_raw(out, "\uFFFD")
			} else {
				json_append_raw(out, raw)
			}
		}
	}
	json_append_raw(out, "\"")
}

@(private)
json_space :: proc(b: byte) -> bool {
	return b == ' ' || b == '\t' || b == '\r' || b == '\n'
}

json_append_compact :: proc(out: ^Json_Out, raw: string, escape_html := true) {
	in_string, escaped := false, false
	for i := 0; i < len(raw); {
		r, n := utf8.decode_rune_in_string(raw[i:])
		part := raw[i:i + n]
		i += n
		if !in_string && n == 1 && json_space(part[0]) do continue
		if in_string && !escaped && (r == 0x2028 || r == 0x2029 || (escape_html && (r == '<' || r == '>' || r == '&'))) {
			hex_escape(out, 'u', u32(r), 4)
		} else {
			json_append_raw(out, part)
		}
		if escaped {
			escaped = false
		} else if in_string && r == '\\' {
			escaped = true
		} else if r == '"' {
			in_string = !in_string
		}
	}
}

json_append_indented :: proc(out: ^Json_Out, compact: string, indent := "  ") {
	depth := 0
	in_string, escaped := false, false
	for i := 0; i < len(compact); i += 1 {
		b := compact[i]
		if in_string {
			json_append_raw(out, compact[i:i + 1])
			if escaped {
				escaped = false
			} else if b == '\\' {
				escaped = true
			} else if b == '"' {
				in_string = false
			}
			continue
		}
		switch b {
		case '"': in_string = true
		case '{', '[':
			depth += 1
			json_append_raw(out, compact[i:i + 1])
			if i + 1 < len(compact) && (compact[i + 1] == '}' || compact[i + 1] == ']') {
				i += 1
				depth -= 1
				json_append_raw(out, compact[i:i + 1])
			} else {
				json_line(out, indent, depth)
			}
			continue
		case '}', ']':
			depth -= 1
			json_line(out, indent, depth)
		case ',':
			json_append_raw(out, ",")
			json_line(out, indent, depth)
			continue
		case ':':
			json_append_raw(out, ": ")
			continue
		}
		json_append_raw(out, compact[i:i + 1])
	}
}

@(private)
json_line :: proc(out: ^Json_Out, indent: string, depth: int) {
	json_append_raw(out, "\n")
	for _ in 0..<depth do json_append_raw(out, indent)
}
