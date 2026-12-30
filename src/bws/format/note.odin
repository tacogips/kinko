package format

import "core:fmt"
import "core:mem"
import "core:strconv"
import "core:strings"
import "../../fault"
import "../../gostd"
import "../../sync/model"

Note :: struct { format: int, machine, profile, scope, path, key: string }

encode_note :: proc(note: Note, a: mem.Allocator) -> (string, fault.Error) {
	w := work_for(a)
	n, clean, err := normalize_note(note, w)
	if err.kind != .None do return "", err
	defer delete(clean, w.scratch)
	return render(n, put_note, a)
}

@(private)
put_note :: proc(out: ^gostd.Json_Out, n: Note) {
	gostd.json_append_raw(out, "{\"kinko_sync_format\":")
	model.put_integer(out, n.format)
	model.put_string(out, "machine_id", n.machine)
	model.put_string(out, "profile", n.profile, true)
	model.put_string(out, "scope", n.scope)
	model.put_string(out, "logical_path" if n.format == 2 else "path", n.path, true)
	model.put_string(out, "key", n.key)
	gostd.json_append_raw(out, "}")
}

// The result borrows plain strings from text. Decoded and normalized strings
// are owned by a.
parse_note :: proc(text: string, a: mem.Allocator) -> (Note, fault.Error) {
	opened: Open_Note
	if err := open_note(&opened, text, work_for(a)); err.kind != .None do return {}, err
	defer close_note(&opened)
	n := opened.note
	if err := keep(text, a, &n.machine, &n.profile, &n.scope, &n.path, &n.key); err.kind != .None do return {}, err
	return n, {}
}

@(private)
Open_Note :: struct {
	note: Note,
	doc: gostd.Json_Document,
	clean: string,
	scratch: mem.Allocator,
}

@(private)
open_note :: proc(opened: ^Open_Note, text: string, w: Work) -> fault.Error {
	if gostd.trim_space(text) == "" do return fault.fixed(1, "BWS note is missing")
	opened.scratch = w.scratch
	doc, err := parse_json(text, w, levels = 1)
	if err.kind != .None do return fault.wrap(err, "parse BWS note", w.a)
	opened.doc = doc
	published := false
	defer if !published do close_note(opened)
	tag := 0
	fields := [?]Field{{name = "kinko_sync_format", number = &tag}}
	if err = decode_fields(opened.doc.root, fields[:], "", "struct { Format int `json:\"kinko_sync_format\"` }", false, w.a); err.kind != .None {
		return fault.wrap(err, "parse BWS note", w.a)
	}
	opened.note, err = decode_note(opened.doc.root, tag, w.a)
	if err.kind != .None do return err
	opened.note, opened.clean, err = normalize_note(opened.note, w)
	if err.kind != .None do return err
	published = true
	return {}
}

@(private)
close_note :: proc(opened: ^Open_Note) {
	gostd.json_destroy(&opened.doc)
	delete(opened.clean, opened.scratch)
	opened^ = {}
}

@(private)
decode_note :: proc(root: gostd.Json_Value, tag: int, a: mem.Allocator) -> (Note, fault.Error) {
	n := Note{format = tag}
	if tag != 1 && tag != 2 do return {}, model.message(a, "unsupported BWS note format %d", tag)
	fields := [?]Field{
		{name = "kinko_sync_format", number = &n.format},
		{name = "machine_id", text = &n.machine}, {name = "profile", text = &n.profile},
		{name = "scope", text = &n.scope}, {name = "path" if tag == 1 else "logical_path", text = &n.path},
		{name = "key", text = &n.key},
	}
	typ := "bwsNoteMetadata" if tag == 1 else "bwsNoteMetadataV2"
	if err := decode_fields(root, fields[:], typ, "kinko.bwsNoteMetadata" if tag == 1 else "kinko.bwsNoteMetadataV2", true, a); err.kind != .None {
		return {}, fault.wrap(err, "parse BWS note" if tag == 1 else "parse BWS format-2 note", a)
	}
	return n, {}
}

@(private)
normalize_note :: proc(n: Note, w: Work) -> (Note, string, fault.Error) {
	a := w.a
	if n.format != 1 && n.format != 2 do return {}, "", model.message(a, "unsupported kinko sync note format %d", n.format)
	if !model.is_lower_hex(n.machine, MACHINE_ID_LEN) do return {}, "", fault.fixed(1, "BWS note machine_id is invalid")
	if err := model.check_key(n.key, a); err.kind != .None do return {}, "", fault.wrap(err, "BWS note key is invalid", a)
	if n.format == 1 {
		if n.scope != model.SCOPE_SHARED && n.scope != model.SCOPE_PATH {
			err := model.quoted_error("unsupported scope kind %s", n.scope, a)
			return {}, "", fault.wrap(err, "BWS note scope is invalid", a)
		}
		scope, err := normalize_scope({n.profile, n.path, n.scope == model.SCOPE_SHARED}, w.scratch)
		if err.kind != .None do return {}, "", fault.wrap(err, "BWS note scope is invalid", a)
		out := n
		out.path = scope.path
		return out, scope.path, {}
	}
	if n.key == RESERVED_KEY do return {}, "", fault.fixed(1, "reserved BWS access-token key must not appear in a sync note")
	switch n.scope {
	case model.SCOPE_SHARED:
		if n.profile != "" || n.path != "" do return {}, "", fault.fixed(1, "shared BWS note must not include profile or logical_path")
	case model.SCOPE_PATH:
		if n.profile == "" do return {}, "", fault.fixed(1, "path BWS note profile is required")
		if err := model.check_logical(n.path); err.kind != .None do return {}, "", fault.wrap(err, "BWS note logical_path is invalid", a)
	case:
		return {}, "", model.quoted_error("unsupported BWS note scope %s", n.scope, a)
	}
	return n, "", {}
}

// Any allocated error text belongs to the caller and uses a.
check_name :: proc(machine, name: string, n: Note, a := context.allocator) -> fault.Error {
	normalized, clean, err := normalize_note(n, Work{a, a})
	if err.kind != .None do return err
	defer delete(clean, a)
	return match_normalized_name(machine, name, normalized)
}

@(private)
match_normalized_name :: proc(machine, name: string, n: Note) -> fault.Error {
	hash, key, ok := parse_name(machine, name)
	if !ok do return fault.fixed(1, "BWS secret name is malformed or belongs to another machine")
	if machine != n.machine do return fault.fixed(1, "BWS note machine_id does not match secret name")
	tag := "kinko.scope.v2" if n.format == 2 else "kinko.scope.v1"
	expected := scope_hash_raw(tag, n.profile, n.scope, n.path)
	if hash != string(expected[:]) {
		if n.format == 2 do return fault.fixed(1, "BWS note logical scope does not match secret name")
		return fault.fixed(1, "BWS note scope does not match secret name")
	}
	if key != n.key do return fault.fixed(1, "BWS note key does not match secret name")
	return {}
}

@(private)
render :: proc(data: $T, write: proc(^gostd.Json_Out, T), a: mem.Allocator) -> (string, fault.Error) {
	out: gostd.Json_Out
	write(&out, data)
	buffer, alloc_err := make([]byte, out.used, a)
	if alloc_err != nil do return "", fault.out_of_memory()
	out = {buffer = buffer}
	write(&out, data)
	return string(buffer), {}
}

@(private)
scope_ref_text :: proc(profile, path: string) -> string {
	return fmt.tprintf("profile=%q path=%q", profile, path)
}

@(private)
parse_json :: proc(text: string, w: Work, levels := max(int)) -> (gostd.Json_Document, fault.Error) {
	doc: gostd.Json_Document
	if err := gostd.json_outline(&doc, transmute([]byte)text, w.scratch, levels, prefix = true); err.kind != .None {
		return {}, parser_error(err, w.a)
	}
	rest := strings.trim_left(text[doc.used:], " \t\r\n")
	if rest == "" do return doc, {}
	gostd.json_destroy(&doc)
	extra: gostd.Json_Document
	if err := gostd.json_outline(&extra, transmute([]byte)rest, w.scratch, levels, prefix = true); err.kind != .None {
		return {}, parser_error(err, w.a)
	}
	gostd.json_destroy(&extra)
	return {}, fault.fixed(1, "multiple JSON values")
}

@(private)
parser_error :: proc(input: gostd.Json_Error, a: mem.Allocator) -> fault.Error {
	err := input
	defer gostd.json_error_destroy(&err)
	if err.kind == .Out_Of_Memory do return fault.out_of_memory()
	if err.text == "unexpected end of JSON input" do return fault.fixed(1, "unexpected EOF")
	return fault.fail(1, err.text, allocator = a)
}

@(private)
Field :: struct {
	name: string,
	text: ^string,
	number: ^int,
	flag: ^bool,
	node: ^gostd.Json_Value,
}

@(private)
decode_fields :: proc(value: gostd.Json_Value, fields: []Field, path, type_name: string, strict: bool, a: mem.Allocator) -> fault.Error {
	if value.kind == .Null do return {}
	if value.kind != .Object do return type_error(value, "", type_name, a)
	for member in value.members {
		found := false
		v := member.value
		for f in fields {
			if !strings.equal_fold(f.name, member.name) do continue
			found = true
			if f.node != nil {
				f.node^ = v
				break
			}
			if v.kind == .Null do break
			if f.text != nil {
				if v.kind != .String do return type_error(v, fmt.tprintf("%s.%s", path, f.name), "string", a)
				f.text^ = v.text
			} else if f.number != nil {
				i, ok := json_int(v)
				if !ok do return type_error(v, fmt.tprintf("%s.%s", path, f.name), "int", a)
				f.number^ = i
			} else {
				if v.kind != .Bool do return type_error(v, fmt.tprintf("%s.%s", path, f.name), "bool", a)
				f.flag^ = v.raw == "true"
			}
			break
		}
		if !found && strict do return model.quoted_error("json: unknown field %s", member.name, a)
	}
	return {}
}

@(private)
json_int :: proc(v: gostd.Json_Value) -> (int, bool) {
	if v.kind == .Null do return 0, true
	if v.kind != .Number || strings.contains_any(v.raw, ".eE") do return 0, false
	return strconv.parse_int(v.raw, 10)
}

@(private)
type_error :: proc(v: gostd.Json_Value, field, type_name: string, a: mem.Allocator) -> fault.Error {
	kind := model.json_kind_name(v)
	if v.kind == .Number && type_name == "int" do kind = fmt.tprintf("number %s", v.raw)
	if field == "" do return model.message(a, "json: cannot unmarshal %s into Go value of type %s", kind, type_name)
	return model.message(a, "json: cannot unmarshal %s into Go struct field %s of type %s", kind, field, type_name)
}
