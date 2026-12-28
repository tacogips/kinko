package kinko_archive

import "core:mem"
import "core:slice"
import "core:strconv"
import "core:strings"

import "../fault"
import "../gostd"
import "../secret"

Restored :: struct {
	meta, vault, config, marker, bootstrap: []byte,
	has_bootstrap: bool,
}

@(private)
encode_manifest :: proc(out: ^gostd.Json_Out, entries: []Entry, bootstrap: bool, now_ns: i64) {
	stamp: [35]byte
	gostd.json_append_raw(out, "{\n  \"version\": 1,\n  \"created_at_utc\": ")
	gostd.json_append_string(out, gostd.format_rfc3339(now_ns, false, stamp[:]))
	gostd.json_append_raw(out, ",\n  \"bootstrap_present\": ")
	gostd.json_append_raw(out, "true" if bootstrap else "false")
	gostd.json_append_raw(out, ",\n  \"files\": [")
	for entry, i in entries {
		gostd.json_append_raw(out, ",\n    " if i != 0 else "\n    ")
		gostd.json_append_string(out, entry.name)
	}
	if len(entries) != 0 do gostd.json_append_raw(out, "\n  ")
	gostd.json_append_raw(out, "]\n}\n")
}

@(private)
manifest_type_error :: proc(a: mem.Allocator, v: gostd.Json_Value, field, target: string, index := -1) -> fault.Error {
	kinds := [gostd.Json_Kind]string{.Null = "null", .Bool = "bool", .Number = "number", .String = "string", .Array = "array", .Object = "object"}
	prefix :: "parse archive manifest: json: cannot unmarshal "
	if field == "" {
		return message(a, fault.EXIT_POLICY, {prefix, kinds[v.kind], " into Go value of type ", target}, .Syntax)
	}
	if index >= 0 {
		digits: [24]byte
		position, _ := strconv.write_uint(digits[:], u64(index), 10)
		return message(a, fault.EXIT_POLICY, {
			prefix, kinds[v.kind], " into restoreManifest.", field, ".", position, " of type ", target,
		}, .Syntax)
	}
	numeric := v.kind == .Number && target == "int"
	return message(a, fault.EXIT_POLICY, {
		prefix, kinds[v.kind], " " if numeric else "", v.raw if numeric else "",
		" into Go struct field restoreManifest.", field, " of type ", target,
	}, .Syntax)
}

@(private)
read_manifest :: proc(doc: ^gostd.Json_Document, raw: []byte, private, a: mem.Allocator) -> (i64, bool, []gostd.Json_Value, fault.Error) {
	err := gostd.json_parse(doc, raw, private)
	if err.kind != .None {
		defer gostd.json_error_destroy(&err)
		if err.kind == .Out_Of_Memory do return 0, false, nil, fault.out_of_memory(fault.EXIT_IO)
		return 0, false, nil, message(a, fault.EXIT_POLICY, {"parse archive manifest: ", err.text}, .Syntax)
	}
	if doc.root.kind != .Object && doc.root.kind != .Null {
		return 0, false, nil, manifest_type_error(a, doc.root, "", "kinko.restoreManifest")
	}
	version: i64
	bootstrap: bool
	files: []gostd.Json_Value
	for member in doc.root.members {
		v := member.value
		switch {
		case strings.equal_fold(member.name, "version"):
			if v.kind == .Null do continue
			end: int
			value, valid := strconv.parse_i64_of_base(v.raw, 10, &end)
			if v.kind != .Number || !valid || end != len(v.raw) {
				return 0, false, nil, manifest_type_error(a, v, member.name, "int")
			}
			version = value
		case strings.equal_fold(member.name, "created_at_utc"):
			if v.kind != .Null && v.kind != .String do return 0, false, nil, manifest_type_error(a, v, member.name, "string")
		case strings.equal_fold(member.name, "bootstrap_present"):
			if v.kind == .Null do continue
			if v.kind != .Bool do return 0, false, nil, manifest_type_error(a, v, member.name, "bool")
			bootstrap = v.raw == "true"
		case strings.equal_fold(member.name, "files"):
			if v.kind != .Null && v.kind != .Array do return 0, false, nil, manifest_type_error(a, v, member.name, "[]string")
			for item, index in v.items {
				if item.kind != .Null && item.kind != .String do return 0, false, nil, manifest_type_error(a, item, member.name, "string", index)
			}
			files = v.items
		}
	}
	return version, bootstrap, files, {}
}

@(private)
list_matches :: proc(files: []gostd.Json_Value, expected: []string, a: mem.Allocator) -> (bool, fault.Error) {
	if len(files) != len(expected) do return false, {}
	names, converted: [5]string
	defer for name in converted do delete(name, a)
	windows := true
	for value, i in files {
		names[i] = value.text
		windows = windows && strings.contains(value.text, "\\") && !strings.contains(value.text, "/")
	}
	slice.sort(names[:len(files)])
	if slice.equal(names[:len(files)], expected) do return true, {}
	if !windows do return false, {}
	for name, i in names[:len(files)] {
		owned, ae := strings.clone(name, a)
		if ae != nil do return false, fault.out_of_memory(fault.EXIT_IO)
		converted[i] = owned
		for &b in transmute([]byte)owned {
			if b == '\\' do b = '/'
		}
	}
	slice.sort(converted[:len(files)])
	return slice.equal(converted[:len(files)], expected), {}
}

// On success all returned slices borrow z.
check_manifest :: proc(z: ^Zip, allocator: mem.Allocator) -> (Restored, fault.Error) {
	required := [5]string{MANIFEST_NAME, VAULT_ENTRIES[0], VAULT_ENTRIES[1], VAULT_ENTRIES[2], VAULT_ENTRIES[3]}
	slots: [5]^Zip_Entry
	bootstrap: ^Zip_Entry
	extra_bootstrap := false
	for &entry in z.entries {
		name := entry.name
		if strings.has_prefix(name, "/") {
			return {}, entry_error(allocator, "archive entry name must not be absolute: ", name)
		}
		if name == ".." || strings.has_prefix(name, "../") || strings.has_suffix(name, "/..") || strings.contains(name, "/../") {
			return {}, entry_error(allocator, "archive entry name must not contain \"..\": ", name)
		}
		i, _ := slice.linear_search(required[:], name)
		if i >= 0 && slots[i] == nil {
			slots[i] = &entry
		} else if strings.has_prefix(name, BOOTSTRAP_PREFIX) {
			base := name[len(BOOTSTRAP_PREFIX):]
			if base == "" || strings.contains(base, "/") {
				return {}, entry_error(allocator, "invalid bootstrap archive entry name: ", name)
			}
			extra_bootstrap = bootstrap != nil
			bootstrap = &entry
		} else {
			return {}, entry_error(allocator, "unexpected archive entry name: ", name)
		}
	}
	for slot, i in slots {
		if slot == nil do return {}, entry_error(allocator, "required archive entry missing: ", required[i])
	}
	if extra_bootstrap do return {}, policy("archive contains more than one bootstrap config entry")

	arena: secret.Arena
	secret.arena_init(&arena, allocator)
	defer secret.arena_destroy(&arena)
	doc: gostd.Json_Document
	defer gostd.json_destroy(&doc)
	a := secret.arena_allocator(&arena)
	version, includes, files, err := read_manifest(&doc, slots[0].data, a, allocator)
	if err.kind != .None do return {}, err
	if version != 1 {
		number: [24]byte
		n, _ := strconv.write_int(number[:], version, 10)
		return {}, entry_error(allocator, "unsupported manifest version: ", n)
	}
	names := [5]string{required[1], required[2], required[3], required[4], ""}
	count := len(names) - 1
	if bootstrap != nil {
		names[count] = bootstrap.name
		count += 1
	}
	slice.sort(names[:count])
	equal, compare_err := list_matches(files, names[:count], a)
	if compare_err.kind != .None do return {}, compare_err
	if !equal do return {}, policy("manifest file list does not match archive contents")
	if includes != (bootstrap != nil) do return {}, policy("manifest bootstrap_present does not match archive contents")
	return {
		meta = slots[1].data, vault = slots[2].data, config = slots[3].data, marker = slots[4].data,
		bootstrap = bootstrap.data if includes else nil, has_bootstrap = includes,
	}, {}
}
