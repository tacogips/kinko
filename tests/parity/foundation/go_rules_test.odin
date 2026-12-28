package parity_foundation

import "core:crypto/sha2"
import "core:encoding/hex"
import "core:mem"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"

import "../../../src/gostd"
import "../../fixture"

VECTORS :: #load("../../vectors/foundation/go1.27.3.json", string)
SPAN_VECTORS :: #load("../../vectors/foundation/go1.27.3-spans.json", string)
WINDOWS_CLEAN :: #load("../../vectors/foundation/windows-clean.json", string)

@(test)
go_text_vectors :: proc(t: ^testing.T) {
	doc: gostd.Json_Document
	defer gostd.json_destroy(&doc)
	err := gostd.json_parse(&doc, transmute([]byte)string(VECTORS), context.allocator)
	defer gostd.json_error_destroy(&err)
	if !testing.expect(t, err.kind == .None, err.text) do return
	for group in doc.root.members {
		for entry in group.value.members {
			s, expected := entry.name, entry.value
			switch group.name {
			case "quote":
				value, quote_err := gostd.quote(s, context.allocator)
				defer delete(value, context.allocator)
				testing.expect(t, quote_err == nil)
				testing.expect_value(t, value, expected.text)
			case "base64":
				value, at, base_err := gostd.base64_decode(s, context.allocator)
				defer delete(value, context.allocator)
				if expected.kind == .Number {
					offset, _ := strconv.parse_int(expected.raw, 10)
					testing.expect(t, base_err == .Corrupt && at == offset, s)
				} else {
					testing.expect(t, base_err == .None, s)
					testing.expect_value(t, string(value), expected.text)
				}
			case "csv":
				check_csv(t, s, expected)
			case "duration":
				ns, unit, duration_err := gostd.parse_duration(s)
				if expected.kind == .String {
					message, alloc_err := gostd.duration_error_text(s, unit, duration_err, context.allocator)
					defer delete(message, context.allocator)
					testing.expect(t, alloc_err == nil)
					testing.expect_value(t, message, expected.text)
				} else {
					want, ok := strconv.parse_i64(expected.items[0].raw, 10)
					testing.expect(t, duration_err == .None && ok && ns == want, s)
					buffer: [64]byte
					testing.expect_value(t, gostd.format_duration(ns, buffer[:]), expected.items[1].text)
				}
			case "json":
				check_json(t, s, expected.text)
			case "json_bytes":
				input: [32]byte
				decoded, ok := hex.decode_into_buffer(transmute([]byte)s, input[:])
				if testing.expect(t, ok, s) do check_json(t, string(decoded), expected.text)
			case "slash_path":
				path, path_err := gostd.clean_slash_path(s, context.allocator)
				defer delete(path, context.allocator)
				testing.expect(t, path_err == nil)
				testing.expect_value(t, path, expected.text)
			case "time":
				buffer: [35]byte
				text, ok := gostd.normalize_rfc3339(s, buffer[:])
				testing.expect(t, ok == (expected.kind != .Null), s)
				if ok do testing.expect_value(t, text, expected.text)
			case:
				testing.expect(t, false, "unexpected vector group")
			}
		}
	}
}

@(private)
check_csv :: proc(t: ^testing.T, s: string, expected: gostd.Json_Value) {
	items: [dynamic]string
	defer {
		for item in items do delete(item, context.allocator)
		delete(items)
	}
	line, column, err := gostd.csv_first_record(s, &items)
	if expected.kind == .String {
		bare := strings.contains(expected.text, "bare")
		testing.expect(t, err == (.Bare_Quote if bare else gostd.Csv_Error.Quote), s)
		if s == "\"a\n" {
			testing.expect(t, line == 1 && column == 4)
		}
	} else {
		testing.expect(t, err == .None, s)
		testing.expect_value(t, len(items), len(expected.items))
		for item, i in items {
			if i < len(expected.items) do testing.expect_value(t, item, expected.items[i].text)
		}
	}
}

@(private)
equal_json_values :: proc(a, b: gostd.Json_Value) -> bool {
	if a.kind != b.kind || a.text != b.text || a.raw != b.raw ||
	   len(a.items) != len(b.items) || len(a.members) != len(b.members) {
		return false
	}
	for item, i in a.items {
		if !equal_json_values(item, b.items[i]) do return false
	}
	for member, i in a.members {
		if member.name != b.members[i].name || !equal_json_values(member.value, b.members[i].value) {
			return false
		}
	}
	return true
}

@(private)
check_json :: proc(t: ^testing.T, s, expected: string) {
	doc, borrowed: gostd.Json_Document
	defer gostd.json_destroy(&doc)
	defer gostd.json_destroy(&borrowed)
	err := gostd.json_parse(&doc, transmute([]byte)s, context.allocator)
	defer gostd.json_error_destroy(&err)
	borrow_err := gostd.json_parse_borrowed(&borrowed, transmute([]byte)s, context.allocator)
	defer gostd.json_error_destroy(&borrow_err)
	testing.expect_value(t, borrow_err.kind, err.kind)
	testing.expect_value(t, borrow_err.text, err.text)
	testing.expect_value(t, borrowed.used, doc.used)
	testing.expect(t, equal_json_values(doc.root, borrowed.root))
	if strings.has_prefix(expected, "invalid ") || expected == "unexpected end of JSON input" {
		testing.expect(t, err.kind == .Syntax, s)
		testing.expect_value(t, err.text, expected)
	} else {
		testing.expect(t, err.kind == .None, err.text)
		if doc.root.kind == .String {
			storage: [256]byte
			out := gostd.Json_Out{buffer = storage[:]}
			gostd.json_append_string(&out, doc.root.text)
			testing.expect_value(t, string(storage[:out.used]), expected)
		} else {
			testing.expect_value(t, len(doc.root.members), 2)
			if len(doc.root.members) != 2 do return
			testing.expect_value(t, doc.root.members[0].name, "x")
			testing.expect_value(t, doc.root.members[0].value.raw, "1")
			testing.expect_value(t, doc.root.members[1].name, "x")
			testing.expect_value(t, doc.root.members[1].value.raw, "2")
		}
	}
}

@(private)
json_sink :: proc(data: rawptr, part: []byte) {
	out := (^gostd.Json_Out)(data)
	gostd.json_append_raw(out, string(part))
}

@(test)
json_writer_modes_and_prefix :: proc(t: ^testing.T) {
	data := "  { \"a\" : [ 9.00 , \"\u2028<\\u003c\" ] , \"b\" : {} } \n"
	want := "{\"a\":[9.00,\"\\u2028\\u003c\\u003c\"],\"b\":{}}"
	count: gostd.Json_Out
	gostd.json_append_compact(&count, data)
	testing.expect_value(t, count.used, len(want))
	buffer: [128]byte
	direct := gostd.Json_Out{buffer = buffer[:]}
	sink := gostd.Json_Out{sink = json_sink, sink_data = &direct}
	gostd.json_append_compact(&sink, data)
	testing.expect_value(t, sink.used, count.used)
	testing.expect_value(t, string(buffer[:direct.used]), want)
	direct.used = 0
	gostd.json_append_indented(&direct, want)
	testing.expect_value(t, string(buffer[:direct.used]),
		"{\n  \"a\": [\n    9.00,\n    \"\\u2028\\u003c\\u003c\"\n  ],\n  \"b\": {}\n}")
	doc: gostd.Json_Document
	defer gostd.json_destroy(&doc)
	input := " \t[]\n[1]"
	err := gostd.json_parse(&doc, transmute([]byte)input, context.allocator, prefix = true)
	defer gostd.json_error_destroy(&err)
	testing.expect(t, err.kind == .None)
	testing.expect_value(t, doc.used, 4)
	testing.expect_value(t, doc.root.raw, "[]")
}

@(test)
json_long_spans_keep_escaping_and_owned_text :: proc(t: ^testing.T) {
	span :: "0123456789abcdef0123456789abcdef0123456789abcde"
	// The first malformed byte falls just after a vector boundary.
	plain := span + "_\xff\t<&\u2028" + span + "\\\""
	escaped := "\"" + span + "_\uFFFD\\t\\u003c\\u0026\\u2028" + span + "\\\\\\\"\""
	options := [2]bool{true, false}
	for html in options {
		want := escaped if html else "\"" + span + "_\uFFFD\\t<&\\u2028" + span + "\\\\\\\"\""
		storage: [256]byte
		count: gostd.Json_Out
		gostd.json_append_string(&count, plain, html)
		out := gostd.Json_Out{buffer = storage[:count.used]}
		sink := gostd.Json_Out{sink = json_sink, sink_data = &out}
		gostd.json_append_string(&sink, plain, html)
		testing.expect_value(t, sink.used, len(want))
		testing.expect_value(t, string(storage[:sink.used]), want)
	}
	input: [256]byte
	n := copy(input[:], escaped)
	want := span + "_\uFFFD\t<&\u2028" + span + "\\\""
	needles := [1][]byte{transmute([]byte)want}
	w: fixture.Wiping
	allocator := fixture.wiping_allocator(&w, needles[:])
	doc: gostd.Json_Document
	defer gostd.json_destroy(&doc)
	err := gostd.json_parse(&doc, input[:n], allocator)
	defer gostd.json_error_destroy(&err)
	if !testing.expect(t, err.kind == .None, err.text) do return
	input[1] = 'X'
	testing.expect_value(t, doc.root.raw[1], byte('X'))
	testing.expect_value(t, doc.root.text, want)
	gostd.json_destroy(&doc)
	testing.expect(t, w.freed > 0 && !w.failed && w.blocks == nil)
}

@(test)
json_many_small_containers_share_storage :: proc(t: ^testing.T) {
	count :: 512
	row :: `{"key":["value",{"inner":[1,2]}],"key":false}`
	input: [1 + count * (len(row) + 1)]byte
	out := gostd.Json_Out{buffer = input[:]}
	gostd.json_append_raw(&out, "[")
	for i in 0..<count {
		if i != 0 do gostd.json_append_raw(&out, ",")
		gostd.json_append_raw(&out, row)
	}
	gostd.json_append_raw(&out, "]")
	state := Failing{context.allocator, 0, 0}
	allocator := mem.Allocator{fail_allocation, &state}
	doc: gostd.Json_Document
	defer gostd.json_destroy(&doc)
	err := gostd.json_parse(&doc, input[:out.used], allocator)
	defer gostd.json_error_destroy(&err)
	if !testing.expect(t, err.kind == .None && len(doc.root.items) == count, err.text) do return
	for item in doc.root.items {
		if !testing.expect(t, len(item.members) == 2) do return
		first, second := item.members[0], item.members[1]
		testing.expect_value(t, first.value.items[0].text, "value")
		testing.expect_value(t, first.value.items[1].members[0].value.items[1].raw, "2")
		testing.expect_value(t, first.name, second.name)
		testing.expect_value(t, second.value.raw, "false")
	}
	testing.expect(t, state.calls < 64, "JSON storage should be shared across rows and their strings")
}

@(test)
base64_contiguous_and_fallback_cleanup :: proc(t: ^testing.T) {
	allocator := context.allocator
	examples := [?]struct{raw, want: string}{
		{"YWJj", "abc"}, {"YWJjZGV=", "abcde"}, {"YWJjZG==", "abcd"},
		{"YW\rJj\nZ\rG=\n=", "abcd"}, {"\r\n\r\n", ""},
	}
	for example in examples {
		value, _, err := gostd.base64_decode(example.raw, allocator)
		defer delete(value, allocator)
		testing.expect(t, err == .None, example.raw)
		testing.expect_value(t, string(value), example.want)
	}
	nonzero: [255]byte
	needles: [255][]byte
	for i in 0..<len(nonzero) {
		nonzero[i] = byte(i + 1)
		needles[i] = nonzero[i:i + 1]
	}
	w: fixture.Wiping
	wiping := fixture.wiping_allocator(&w, needles[:])
	value, at, err := gostd.base64_decode("c2VjcmV0LWJ5dGVzYWJjZ!V=", wiping)
	testing.expect(t, value == nil && err == .Corrupt && at == 21)
	testing.expect(t, w.freed == 1 && !w.failed && w.blocks == nil)

	state := Failing{allocator, 1, 0}
	limited := mem.Allocator{fail_allocation, &state}
	value, _, err = gostd.base64_decode("YWJjZGV=", limited)
	testing.expect(t, value == nil && err == .Out_Of_Memory)
	state.calls = 0
	value, at, err = gostd.base64_decode("YWJjZ!V=", limited)
	testing.expect(t, value == nil && err == .Corrupt && at == 5)
	state.calls = 0
	value, _, err = gostd.base64_decode("YWJj\r\n\r\n", limited)
	defer delete(value, limited)
	testing.expect(t, err == .None)
	testing.expect_value(t, string(value), "abc")
}

@(test)
go_trim_and_base64_span_vectors :: proc(t: ^testing.T) {
	doc: gostd.Json_Document
	defer gostd.json_destroy(&doc)
	err := gostd.json_parse(&doc, transmute([]byte)string(SPAN_VECTORS), context.allocator)
	defer gostd.json_error_destroy(&err)
	if !testing.expect(t, err.kind == .None && len(doc.root.members) == 3, err.text) do return
	for group in doc.root.members {
		switch group.name {
		case "trim_space_hex":
			for entry in group.value.members {
				input, expected: [32]byte
				s, ok := hex.decode_into_buffer(transmute([]byte)entry.name, input[:])
				want, want_ok := hex.decode_into_buffer(transmute([]byte)entry.value.text, expected[:])
				if testing.expect(t, ok && want_ok) do testing.expect_value(t, gostd.trim_space(string(s)), string(want))
			}
		case "base64_short":
			for entry in group.value.members {
				expected: [20]byte
				want, ok := hex.decode_into_buffer(transmute([]byte)entry.value.text, expected[:])
				value, at, decode_err := gostd.base64_decode(entry.name, context.allocator)
				defer delete(value, context.allocator)
				testing.expect(t, ok && at == 0 && decode_err == .None && string(value) == string(want), entry.name)
			}
		case "base64_bad_offsets":
			input: [48]byte
			for &b in input do b = 'A'
			if !testing.expect(t, len(group.value.items) == len(input)) do return
			for entry, i in group.value.items {
				input[i] = '!'
				value, at, decode_err := gostd.base64_decode(string(input[:]), context.allocator)
				defer delete(value, context.allocator)
				input[i] = 'A'
				want, ok := strconv.parse_int(entry.raw, 10)
				testing.expect(t, ok && decode_err == .Corrupt && value == nil && at == want)
			}
		case: testing.expect(t, false, "unexpected span vector group")
		}
	}
}

@(test)
base64_block_and_line_break_paths_agree :: proc(t: ^testing.T) {
	wrapped: [17]byte
	copy(wrapped[:], "\nYWJjZGVmZ2hpamts")
	for a in 0..<256 {
		for b in 0..<256 {
			wrapped[7], wrapped[8] = byte(a), byte(b)
			// The added LF makes the length indivisible by four and forces
			// the fallback. Its error offsets include that extra byte.
			value, at, err := gostd.base64_decode(string(wrapped[1:]), context.allocator)
			defer delete(value, context.allocator)
			expected, expected_at, expected_err := gostd.base64_decode(string(wrapped[:]), context.allocator)
			defer delete(expected, context.allocator)
			if expected_err == .Corrupt do expected_at -= 1
			if !testing.expect(t, err == expected_err && at == expected_at && string(value) == string(expected)) do return
		}
	}
}

@(private)
trim_space_forward :: proc(s: string) -> string {
	start := 0
	for start < len(s) {
		r, width := utf8.decode_rune_in_string(s[start:])
		if !gostd.is_space(r) do break
		start += width
	}
	end := start
	for r, index in s[start:] {
		if !gostd.is_space(r) {
			_, width := utf8.decode_rune_in_string(s[start + index:])
			end = start + index + width
		}
	}
	return s[start:end]
}

@(test)
trim_space_preserves_forward_slice :: proc(t: ^testing.T) {
	items := [?]string{
		"", "x", "\t", "\n", "\v", "\f", "\r", " ", "\u0085", "\u00a0", "\u1680", "\u2000", "\u2001", "\u2002", "\u2003",
		"\u2004", "\u2005", "\u2006", "\u2007", "\u2008", "\u2009", "\u200a", "\u2028", "\u2029", "\u202f", "\u205f",
		"\u3000", "\u200b", "\u200e", "\u200f", "\ufeff", "\xc2", "\x85", "\xe2\x80", "\xe2\x80\x80\x80", "\xe1\xc2\x85",
	}
	input: [12]byte
	for a in items {
		for b in items {
			for c in items {
				n := copy(input[:], a)
				n += copy(input[n:], b)
				n += copy(input[n:], c)
				s := string(input[:n])
				want := trim_space_forward(s)
				result := gostd.trim_space(s)
				if !testing.expect(t, len(result) == len(want) && raw_data(result) == raw_data(want)) do return
			}
		}
	}
}

@(test)
json_depth_is_bounded :: proc(t: ^testing.T) {
	doc: gostd.Json_Document
	defer gostd.json_destroy(&doc)
	raw: [20002]byte
	for i in 0..<10001 {
		raw[i] = '['
		raw[len(raw) - i - 1] = ']'
	}
	err := gostd.json_parse(&doc, raw[1:len(raw)-1], context.allocator)
	defer gostd.json_error_destroy(&err)
	testing.expect(t, err.kind == .None, err.text)
	err = gostd.json_parse(&doc, raw[:], context.allocator)
	testing.expect_value(t, err.text, "exceeded max depth")
}

@(test)
go_print_table_checksum :: proc(t: ^testing.T) {
	sha: sha2.Context_256
	sha2.init_256(&sha)
	bitmap: [4096]byte
	for base := 0; base < 0x110000; base += len(bitmap) {
		for i in 0..<len(bitmap) {
			bitmap[i] = 1 if gostd.is_print(rune(base + i)) else 0
		}
		sha2.update(&sha, bitmap[:])
	}
	digest: [sha2.DIGEST_SIZE_256]byte
	sha2.final(&sha, digest[:])
	text := string(hex.encode(digest[:], context.allocator))
	defer delete(text, context.allocator)
	testing.expect_value(t, text, "0557adde1a9973a2936eb4f729e5dfdc215ee3edd6b4069a6fef886f4eca826a")
}

@(test)
windows_paths_match_go :: proc(t: ^testing.T) {
	doc: gostd.Json_Document
	defer gostd.json_destroy(&doc)
	err := gostd.json_parse(&doc, transmute([]byte)string(WINDOWS_CLEAN), context.allocator)
	defer gostd.json_error_destroy(&err)
	if !testing.expect(t, err.kind == .None, err.text) do return
	for entry in doc.root.members {
		result, alloc_err := gostd.clean_path_windows(entry.name, context.allocator)
		defer delete(result, context.allocator)
		testing.expect(t, alloc_err == nil)
		testing.expect(t, result == entry.value.text, entry.name)
	}
	testing.expect(t, gostd.is_abs_path_windows(`\\?\C:\a`))
	testing.expect(t, gostd.is_abs_path_windows(`//host/share`))
	testing.expect(t, !gostd.is_abs_path_windows(`\a`))
	testing.expect(t, !gostd.is_abs_path_windows(`C:a`))
	directories := [?][2]string{
		{`C:\a\b`, `C:\a`},
		{`//host/share/a`, `\\host\share\`},
		{`//host/share`, `\\host\share`},
		{`//?/C:/a/b`, `\\?\C:\a`},
		{`/??/c:`, `\??\c:`},
		{`foo:bar\baz`, `foo:bar`},
		{`ab:c/d`, `ab:c`},
	}
	for pair in directories {
		result, alloc_err := gostd.dir_path_windows(pair[0], context.allocator)
		defer delete(result, context.allocator)
		testing.expect(t, alloc_err == nil)
		testing.expect_value(t, result, pair[1])
	}
}

@(test)
time_and_errno_edges :: proc(t: ^testing.T) {
	buf: [gostd.ERRNO_TEXT_MIN]byte
	testing.expect_value(t, gostd.DARWIN_ERRORS[106], "interface output queue is full")
	testing.expect_value(t, gostd.LINUX_ERRORS[133], "memory page has hardware error")
	testing.expect_value(t, gostd.LINUX_ERRORS[41], "")
	testing.expect_value(t, gostd.LINUX_ERRORS[58], "")
	testing.expect_value(t, gostd.DARWIN_ERRORS[2], "no such file or directory")
	when ODIN_OS != .Windows {
		testing.expect_value(t, gostd.errno_text(-2147483648, buf[:]), "errno -2147483648")
		testing.expect_value(t, gostd.errno_text(2, buf[:]), "no such file or directory")
		p, err := gostd.abs_path("/lexical/alias", "../missing/.", context.allocator)
		defer delete(p, context.allocator)
		testing.expect(t, err == .None)
		testing.expect_value(t, p, "/lexical/missing")
	}
	time: [35]byte
	testing.expect_value(t, gostd.format_rfc3339(-1, true, time[:]), "1969-12-31T23:59:59.999999999Z")
	testing.expect_value(t, gostd.format_rfc3339(0, true, time[:]), "1970-01-01T00:00:00Z")
}

@(test)
json_allocator_failures :: proc(t: ^testing.T) {
	data: string = `{"a":["chunk", "hello"],"b":{"inner": [1, null, "\uD800"]}}`
	modes := [2]type_of(gostd.json_parse){gostd.json_parse, gostd.json_parse_borrowed}
	for parse in modes {
		for at in 1..=32 {
			state := Failing{context.allocator, at, 0}
			allocator := mem.Allocator{fail_allocation, &state}
			doc: gostd.Json_Document
			err := parse(&doc, transmute([]byte)data, allocator, false)
			if state.calls >= at {
				testing.expect(t, err.kind == .Out_Of_Memory)
				testing.expect(t, doc.allocator.procedure == nil)
			} else {
				testing.expect(t, err.kind == .None)
			}
			gostd.json_error_destroy(&err)
			gostd.json_destroy(&doc)
		}
	}
}

@(test)
json_borrowed_strings_only_alias_unescaped_ascii :: proc(t: ^testing.T) {
	data :: "{\"plain\":\"ascii\",\"escaped\":\"escaped-\\u0041SCII\",\"\u00e9\":\"\u00e9\",\"invalid\":\"\xff\",\"empty\":\"\"}"
	input: [len(data) + 2]byte
	copy(input[:], data + "[]")
	needles := [1][]byte{transmute([]byte)string("escaped-ASCII")}
	w: fixture.Wiping
	allocator := fixture.wiping_allocator(&w, needles[:])
	doc: gostd.Json_Document
	defer gostd.json_destroy(&doc)
	err := gostd.json_parse_borrowed(&doc, input[:], allocator, prefix = true)
	defer gostd.json_error_destroy(&err)
	if !testing.expect(t, err.kind == .None && len(doc.root.members) == 5, err.text) do return
	testing.expect_value(t, doc.used, len(data))
	members := doc.root.members
	testing.expect(t, raw_data(members[0].name) == &input[2])
	testing.expect(t, raw_data(members[0].value.text) == &input[10])
	testing.expect(t, inside_json_input(members[4].value.text, input[:]) && members[4].value.text == "")
	testing.expect(t, !inside_json_input(members[2].name, input[:]))
	for member, i in members[1:4] {
		want := [3]string{"escaped-ASCII", "\u00e9", "\ufffd"}
		testing.expect(t, !inside_json_input(member.value.text, input[:]))
		testing.expect_value(t, member.value.text, want[i])
	}
	gostd.json_destroy(&doc)
	testing.expect(t, w.freed > 0 && !w.failed && w.blocks == nil)
	testing.expect_value(t, string(input[:]), data + "[]")
}

@(private)
inside_json_input :: proc(s: string, input: []byte) -> bool {
	start := uintptr(raw_data(input))
	address := uintptr(raw_data(s))
	return address >= start && address < start + uintptr(len(input))
}
