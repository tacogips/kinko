package folder

import "core:crypto"
import "core:crypto/hmac"
import "core:crypto/sha2"
import "core:encoding/base64"
import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"

import "../fault"
import "../gostd"
import "../storage"
import "../vault"

CONFIG_KEY :: "folders.v1"
FOLDER_ROOT :: storage.FOLDER_ROOT
ZERO_TIME :: "0001-01-01T00:00:00Z"

Record :: struct {
	name, profile, path, backend, folder_id: string,
	created_at, updated_at: string,
}
Records :: struct { items: [dynamic]Record, allocator: mem.Allocator }

@(private)
message :: proc(a: mem.Allocator, parts: ..string) -> fault.Error {
	text, ae := strings.concatenate(parts, a)
	if ae != nil do return fault.out_of_memory()
	return {kind = .Other, code = 1, text = text, allocator = a}
}

@(private)
quoted_error :: proc(a: mem.Allocator, label, value: string, suffix := "") -> fault.Error {
	q, ae := gostd.quote(value, a)
	if ae != nil do return fault.out_of_memory()
	defer delete(q, a)
	return message(a, label, q, suffix)
}

check_name :: proc(name: string, allocator: mem.Allocator) -> fault.Error {
	a := allocator
	if name == "" do return fault.fixed(1, "folder name must not be empty")
	if gostd.trim_space(name) != name || name == "." || name == ".." {
		return quoted_error(a, "invalid folder name ", name)
	}
	if name[0] == '-' do return quoted_error(a, "folder name must not start with '-': ", name)
	for r in name {
		if gostd.is_control(r) do return quoted_error(a, "folder name must not contain control characters: ", name)
	}
	if gostd.is_abs_path(name) do return quoted_error(a, "folder name must be one relative path element: ", name)
	if strings.contains_any(name, "/\\") do return quoted_error(a, "folder name must not contain path separators: ", name)
	clean, ae := gostd.clean_path(name, a)
	if ae != nil do return fault.out_of_memory()
	defer delete(clean, a)
	if clean != name do return quoted_error(a, "folder name must be one relative path element: ", name)
	return {}
}

@(private)
require_name :: proc(command, name: string, a: mem.Allocator) -> fault.Error {
	if name == "" do return message(a, "folder ", command, " requires <name>")
	if command == "add" && !utf8.valid_string(name) do return quoted_error(a, "invalid folder name ", name)
	return check_name(name, a)
}

@(private)
record_fields :: proc(r: ^Record) -> [7]^string {
	return {&r.name, &r.profile, &r.path, &r.backend, &r.folder_id, &r.created_at, &r.updated_at}
}

@(private)
FIELD_NAMES := [?]string{"name", "profile", "path", "backend", "folder_id", "created_at", "updated_at"}

@(private)
destroy_record :: proc(r: ^Record, a: mem.Allocator) {
	for field in record_fields(r) {
		wipe(transmute([]byte)field^)
		delete(field^, a)
	}
	r^ = {}
}

destroy_records :: proc(records: ^Records) {
	for &item in records.items do destroy_record(&item, records.allocator)
	delete(records.items)
	records^ = {}
}

@(private)
clone_record :: proc(src: ^Record, a: mem.Allocator) -> (Record, fault.Error) {
	out: Record
	fields := record_fields(&out)
	for input, i in record_fields(src) {
		value, ae := strings.clone(input^, a)
		if ae != nil {
			destroy_record(&out, a)
			return {}, fault.out_of_memory()
		}
		fields[i]^ = value
	}
	return out, {}
}

@(private)
less :: proc(a, b: Record) -> bool {
	if a.profile != b.profile do return a.profile < b.profile
	if a.path != b.path do return a.path < b.path
	return a.name < b.name
}

@(private)
field_equal :: proc(name, tag: string) -> bool {
	return strings.equal_fold(name, tag)
}

@(private)
type_error :: proc(v: gostd.Json_Value, structure, field, target: string, a: mem.Allocator) -> fault.Error {
	names := [?]string{"null", "bool", "number", "string", "array", "object"}
	if structure == "" do return message(a, "json: cannot unmarshal ", names[v.kind], " into Go value of type ", target)
	last := field[strings.last_index_byte(field, '.') + 1:]
	into := "" if last != "" && strings.trim_left(last, "0123456789") == "" else "Go struct field "
	return message(a, "json: cannot unmarshal ", names[v.kind], " into ", into, structure, ".", field, " of type ", target)
}

@(private)
decode_record :: proc(node: gostd.Json_Value, dst: ^Record, key: string, index: int, a: mem.Allocator) -> fault.Error {
	if node.kind == .Null do return {}
	index_buf: [48]byte
	prefix := fmt.bprintf(index_buf[:], "%s.%d", key, index)
	if node.kind != .Object do return type_error(node, "folderConfigPayload", prefix, "kinko.FolderRecord", a)
	fields := record_fields(dst)
	for member in node.members {
		for tag, i in FIELD_NAMES {
			if !field_equal(member.name, tag) do continue
			if member.value.kind == .Null do break
			if member.value.kind != .String {
				field_buf: [48 + 64]byte
				field := fmt.bprintf(field_buf[:], "%s.%s", prefix, member.name)
				target := "time.Time" if i >= 5 else "string"
				return type_error(member.value, "folderConfigPayload", field, target, a)
			}
			value := member.value.text
			time_buf: [35]byte
			if i >= 5 {
				normalized, ok := gostd.normalize_rfc3339(value, time_buf[:])
				if !ok do return time_error(value, a)
				value = normalized
			}
			owned, ae := strings.clone(value, a)
			if ae != nil do return fault.out_of_memory()
			wipe(transmute([]byte)fields[i]^)
			delete(fields[i]^, a)
			fields[i]^ = owned
			break
		}
	}
	return {}
}

@(private)
decode_records :: proc(root: gostd.Json_Value, r: ^Records, a: mem.Allocator) -> fault.Error {
	if root.kind == .Null do return {}
	if root.kind != .Object do return type_error(root, "", "", "kinko.folderConfigPayload", a)
	for member in root.members {
		if !field_equal(member.name, "folders") do continue
		nodes := member.value.items
		if member.value.kind != .Null && member.value.kind != .Array {
			return type_error(member.value, "folderConfigPayload", member.name, "[]kinko.FolderRecord", a)
		}
		for &item in r.items[min(len(r.items), len(nodes)):] do destroy_record(&item, a)
		if member.value.kind == .Null || len(nodes) == 0 {
			clear(&r.items)
			continue
		}
		if resize(&r.items, len(nodes)) != nil do return fault.out_of_memory()
		for node, i in nodes {
			err := decode_record(node, &r.items[i], member.name, i, a)
			if err.kind != .None do return err
		}
	}
	for &item in r.items {
		for field in ([2]^string{&item.created_at, &item.updated_at}) {
			if field^ == "" {
				value, ae := strings.clone(ZERO_TIME, a)
				if ae != nil do return fault.out_of_memory()
				field^ = value
			}
		}
	}
	return {}
}

load_records :: proc(config: ^vault.Config, allocator: mem.Allocator) -> (Records, fault.Error) {
	a := allocator
	out := Records{allocator = a}
	raw := gostd.trim_space(config.values[CONFIG_KEY])
	if raw == "" do return out, {}
	doc: gostd.Json_Document
	defer gostd.json_destroy(&doc)
	parsed := gostd.json_parse(&doc, transmute([]byte)raw, a)
	if parsed.kind == .Out_Of_Memory do return {}, fault.out_of_memory()
	if parsed.kind != .None {
		err := fault.Error{kind = .Syntax, code = 1, text = parsed.text, allocator = parsed.allocator}
		return {}, fault.wrap(err, "decode folder config", a)
	}
	items, ae := make([dynamic]Record, 0, 0, a)
	if ae != nil do return {}, fault.out_of_memory()
	out.items = items
	err := decode_records(doc.root, &out, a)
	if err.kind != .None {
		destroy_records(&out)
		return {}, fault.wrap(err, "decode folder config", a)
	}
	slice.stable_sort_by(out.items[:], less)
	return out, {}
}

@(private)
field_json :: proc(out: ^gostd.Json_Out, key, value: string) {
	gostd.json_append_string(out, key)
	gostd.json_append_raw(out, ":")
	gostd.json_append_string(out, value)
}

@(private)
time_text :: proc(value: string) -> string {
	return ZERO_TIME if value == "" else value
}

@(private)
valid_saved_time :: proc(s: string) -> bool {
	n := len(s)
	return n < 6 || s[n-3] != ':' || s[n-5:n-3] < "24"
}

@(private)
encode_records :: proc(out: ^gostd.Json_Out, items: []Record) {
	gostd.json_append_raw(out, "{\"folders\":[")
	for &item, i in items {
		if i > 0 do gostd.json_append_raw(out, ",")
		gostd.json_append_raw(out, "{")
		for field, j in record_fields(&item) {
			if j > 0 do gostd.json_append_raw(out, ",")
			value := time_text(field^) if j >= 5 else field^
			field_json(out, FIELD_NAMES[j], value)
		}
		gostd.json_append_raw(out, "}")
	}
	gostd.json_append_raw(out, "]}")
}

store_records :: proc(config: ^vault.Config, records: ^Records, allocator: mem.Allocator) -> fault.Error {
	if len(records.items) == 0 {
		vault.remove_config(config, CONFIG_KEY)
		return {}
	}
	a := allocator
	for r in records.items {
		if !valid_saved_time(r.created_at) || !valid_saved_time(r.updated_at) {
			return fault.fixed(1, "encode folder config: timezone hour outside of range [0,23]")
		}
	}
	slice.stable_sort_by(records.items[:], less)
	out: gostd.Json_Out
	encode_records(&out, records.items[:])
	data, ae := make([]byte, out.used, a)
	if ae != nil do return fault.out_of_memory()
	defer { wipe(data); delete(data, a) }
	out = {buffer = data}
	encode_records(&out, records.items[:])
	if vault.put_config(config, CONFIG_KEY, string(data)) != nil do return fault.out_of_memory()
	return {}
}

find :: proc(records: ^Records, profile, path, name: string, allocator: mem.Allocator) -> (index: int, err: fault.Error) {
	clean, ae := gostd.clean_path(path, allocator)
	if ae != nil do return -1, fault.out_of_memory()
	defer delete(clean, allocator)
	for &item, i in records.items {
		if item.name != name || item.profile != profile do continue
		match, e := scope_matches(&item, profile, clean, allocator)
		if e.kind != .None do return -1, e
		if match do return i, {}
	}
	return -1, {}
}

@(private)
scope_matches :: proc(r: ^Record, profile, clean: string, a: mem.Allocator) -> (bool, fault.Error) {
	if r.profile != profile do return false, {}
	other, ae := gostd.clean_path(r.path, a)
	if ae != nil do return false, fault.out_of_memory()
	defer delete(other, a)
	return clean == other, {}
}

mountpoint :: proc(record: ^Record, allocator: mem.Allocator) -> (string, fault.Error) {
	path, ae := storage.join_path(record.path, record.name, allocator)
	if ae != nil do return "", fault.out_of_memory()
	return path, {}
}

derive_id :: proc(profile, path, name: string, out: ^[64]byte, allocator: mem.Allocator) -> fault.Error {
	clean, ae := gostd.clean_path(path, allocator)
	if ae != nil do return fault.out_of_memory()
	defer delete(clean, allocator)
	state: sha2.Context_256
	sha2.init_256(&state)
	for part in ([?]string{"kinko.folder.v1\x00", profile, "\x00", clean, "\x00", name}) {
		sha2.update(&state, transmute([]byte)part)
	}
	digest: [32]byte
	sha2.final(&state, digest[:])
	hex := "0123456789abcdef"
	for b, i in digest {
		out[2*i] = hex[b >> 4]
		out[2*i+1] = hex[b & 15]
	}
	return {}
}

derive_secret :: proc(dek: ^vault.Dek, r: ^Record, out: ^[44]byte, allocator: mem.Allocator) -> fault.Error {
	clean, ae := gostd.clean_path(r.path, allocator)
	if ae != nil do return fault.out_of_memory()
	defer delete(clean, allocator)
	mac: hmac.Context
	defer crypto.zero_explicit(&mac, size_of(mac))
	hmac.init(&mac, .SHA256, dek[:])
	for part in ([?]string{"kinko.folder.secret.v1\x00", r.profile, "\x00", clean, "\x00", r.name, "\x00", r.folder_id}) {
		hmac.update(&mac, transmute([]byte)part)
	}
	digest: [32]byte
	defer wipe(digest[:])
	hmac.final(&mac, digest[:])
	_, err := base64.encode_into_buf(out[:43], digest[:], options = {.No_Padding})
	assert(err == nil)
	out[43] = '\n'
	return {}
}

@(private)
wipe :: proc(bytes: []byte) {
	if len(bytes) > 0 do crypto.zero_explicit(raw_data(bytes), len(bytes))
}
