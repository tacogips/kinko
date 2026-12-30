package vault

import "core:crypto"
import "core:mem"
import "core:strconv"
import "core:strings"
import "../fault"
import "../gostd"

@(private)
wipe :: proc(data: []byte) {
	if len(data) != 0 do crypto.zero_explicit(raw_data(data), len(data))
}

@(private)
wipe_string :: proc(data: string) {
	wipe(transmute([]byte)data)
}

@(private)
formatted_error :: proc(parts: []string, kind: fault.Kind, a: mem.Allocator) -> fault.Error {
	text, ae := strings.concatenate(parts, a)
	if ae != nil do return fault.out_of_memory()
	return {kind = kind, code = 1, text = text, allocator = a}
}

@(private)
// When borrowing, the input must outlive the document.
parse_json :: proc(doc: ^gostd.Json_Document, b: []byte, a: mem.Allocator, borrow := false) -> fault.Error {
	err := gostd.json_parse_borrowed(doc, b, a) if borrow else gostd.json_parse(doc, b, a)
	switch err.kind {
	case .None: return {}
	case .Out_Of_Memory: return fault.out_of_memory()
	case .Syntax, .Type:
		return {kind = .Syntax, code = 1, text = err.text, allocator = err.allocator}
	}
	unreachable()
}

@(private)
type_error :: proc(value: gostd.Json_Value, structure, field, target: string, a: mem.Allocator, integer := false) -> fault.Error {
	kind := ""
	switch value.kind {
	case .Null: kind = "null"
	case .Bool: kind = "bool"
	case .Number: kind = "number"
	case .String: kind = "string"
	case .Array: kind = "array"
	case .Object: kind = "object"
	}
	number := value.raw if value.kind == .Number && integer else ""
	spacing := " " if number != "" else ""
	if structure == "" && field == "" {
		return formatted_error({"json: cannot unmarshal ", kind, spacing, number, " into Go value of type ", target}, .Syntax, a)
	}
	dot := "." if structure != "" && field != "" else ""
	return formatted_error({"json: cannot unmarshal ", kind, spacing, number, " into Go struct field ", structure, dot, field, " of type ", target}, .Syntax, a)
}

@(private)
assign_json_text :: proc(v: gostd.Json_Value, dst: ^string, structure, field: string, a: mem.Allocator) -> fault.Error {
	if v.kind == .Null do return {}
	if v.kind != .String do return type_error(v, structure, field, "string", a)
	dst^ = v.text
	return {}
}

@(private)
read_json_int :: proc(v: gostd.Json_Value, dst: ^i64, structure, field: string, a: mem.Allocator) -> fault.Error {
	if v.kind == .Null do return {}
	if v.kind == .Number {
		n: int
		i, ok := strconv.parse_i64_of_base(v.raw, 10, &n)
		if ok && n == len(v.raw) {
			dst^ = i
			return {}
		}
	}
	return type_error(v, structure, field, "int", a, true)
}

@(private)
read_json_uint :: proc(v: gostd.Json_Value, dst: ^$T, structure, field: string, a: mem.Allocator) -> fault.Error where T == u32 || T == u8 {
	if v.kind == .Null do return {}
	if v.kind == .Number && v.raw[0] != '-' {
		n: int
		i, ok := strconv.parse_u64_of_base(v.raw, 10, &n)
		if ok && n == len(v.raw) && i <= u64(max(T)) {
			dst^ = T(i)
			return {}
		}
	}
	return type_error(v, structure, field, "uint32" when T == u32 else "uint8", a, true)
}

@(private)
append_field :: proc(out: ^gostd.Json_Out, name, value: string) {
	gostd.json_append_string(out, name)
	gostd.json_append_raw(out, ":")
	gostd.json_append_string(out, value)
}

@(private)
append_number :: proc(out: ^gostd.Json_Out, name: string, value: i64) {
	buf: [22]byte
	raw, _ := strconv.write_int(buf[:], value, 10)
	gostd.json_append_string(out, name)
	gostd.json_append_raw(out, ":")
	gostd.json_append_raw(out, raw)
}

@(private)
append_optional_field :: proc(out: ^gostd.Json_Out, name, value: string) {
	if value == "" do return
	gostd.json_append_raw(out, ",")
	append_field(out, name, value)
}

// All persisted struct field names are lowercase ASCII. Go's fold also maps
// these two Unicode characters to ASCII for case-insensitive matching.
@(private)
field_matches :: proc(key, field: string) -> bool {
	if key == field do return true
	i := 0
	for original in key {
		r := original
		switch r {
		case 'A'..='Z': r += 'a'-'A'
		case 0x017f: r = 's'
		case 0x212a: r = 'k'
		}
		if i >= len(field) || r != rune(field[i]) do return false
		i += 1
	}
	return i == len(field)
}
