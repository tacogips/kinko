package vault

import "core:mem"
import "core:slice"
import "core:strings"
import "../fault"
import "../gostd"
import "../storage"

@(private)
pointer_component :: proc(key: string, a: mem.Allocator) -> (text: string, err: mem.Allocator_Error) {
	n := len(key)
	for b in transmute([]byte)key {
		if b == '~' || b == '/' do n += 1
	}
	buf := make([]byte, n, a) or_return
	i := 0
	for b in transmute([]byte)key {
		switch b {
		case '~': buf[i], buf[i+1] = '~', '0'; i += 2
		case '/': buf[i], buf[i+1] = '~', '1'; i += 2
		case: buf[i] = b; i += 1
		}
	}
	return string(buf), nil
}

@(private)
map_type_error :: proc(v: gostd.Json_Value, structure, field, key, target: string, a: mem.Allocator) -> fault.Error {
	escaped, ae := pointer_component(key, a)
	if ae != nil do return fault.out_of_memory()
	defer discard_text(escaped, a)
	path, pe := strings.concatenate({field, ".", escaped}, a)
	if pe != nil do return fault.out_of_memory()
	defer discard_text(path, a)
	return type_error(v, structure, path, target, a)
}

@(private)
decode_scope :: proc(v: gostd.Json_Value, dst: ^Scope, structure, field: string, a: mem.Allocator) -> fault.Error {
	if v.kind == .Null {
		destroy_scope(dst, a)
		return {}
	}
	if v.kind != .Object do return type_error(v, structure, field, "map[string]string", a)
	if reserve_entries(dst, len(v.members), a) != nil do return fault.out_of_memory()
	for m in v.members {
		if m.value.kind != .String && m.value.kind != .Null {
			return map_type_error(m.value, structure, field, m.name, "string", a)
		}
		if put_value(dst, m.name, m.value.text, a) != nil do return fault.out_of_memory()
	}
	return {}
}

@(private)
decode_paths :: proc(v: gostd.Json_Value, dst: ^map[string]Scope, field: string, a: mem.Allocator) -> fault.Error {
	if v.kind == .Null do return {}
	if v.kind != .Object do return type_error(v, "vaultData", field, "map[string]map[string]string", a)
	if reserve_entries(dst, len(v.members), a) != nil do return fault.out_of_memory()
	for m in v.members {
		escaped, ae := pointer_component(m.name, a)
		if ae != nil do return fault.out_of_memory()
		defer discard_text(escaped, a)
		nested, ce := strings.concatenate({field, ".", escaped}, a)
		if ce != nil do return fault.out_of_memory()
		defer discard_text(nested, a)
		value: Scope
		err := decode_scope(m.value, &value, "vaultData", nested, a)
		if err.kind != .None {
			destroy_scope(&value, a)
			return err
		}
		slot, se := owned_entry(dst, m.name, a)
		if se != nil {
			destroy_scope(&value, a)
			return fault.out_of_memory()
		}
		destroy_scope(slot, a)
		slot^ = value
	}
	return {}
}

@(private)
decode_profiles :: proc(v: gostd.Json_Value, dst: ^Profiles, a: mem.Allocator) -> fault.Error {
	if v.kind == .Null {
		destroy_profiles(dst, a)
		return {}
	}
	if v.kind != .Object do return type_error(v, "vaultData", "profiles", "map[string]map[string]map[string]string", a)
	if reserve_entries(dst, len(v.members), a) != nil do return fault.out_of_memory()
	for m in v.members {
		escaped, ae := pointer_component(m.name, a)
		if ae != nil do return fault.out_of_memory()
		defer discard_text(escaped, a)
		nested, ce := strings.concatenate({"profiles.", escaped}, a)
		if ce != nil do return fault.out_of_memory()
		defer discard_text(nested, a)
		value: map[string]Scope
		err := decode_paths(m.value, &value, nested, a)
		if err.kind != .None {
			destroy_paths(&value, a)
			return err
		}
		slot, se := owned_entry(dst, m.name, a)
		if se != nil {
			destroy_paths(&value, a)
			return fault.out_of_memory()
		}
		destroy_paths(slot, a)
		slot^ = value
	}
	return {}
}

@(private)
decode_vault_document :: proc(raw: []byte, a: mem.Allocator) -> (Vault_Data, fault.Error) {
	doc: gostd.Json_Document
	defer gostd.json_destroy(&doc)
	err := parse_json(&doc, raw, a)
	if err.kind != .None do return {}, err
	if doc.root.kind != .Object && doc.root.kind != .Null {
		return {}, type_error(doc.root, "", "", "kinko.vaultData", a)
	}
	data := Vault_Data{allocator = a}
	ok := false
	defer { if !ok { destroy_vault(&data) } }
	for m in doc.root.members {
		if field_matches(m.name, "profiles") {
			err = decode_profiles(m.value, &data.profiles, a)
		} else if field_matches(m.name, "shared") {
			err = decode_scope(m.value, &data.shared, "vaultData", "shared", a)
		}
		if err.kind != .None do return {}, err
	}
	if data.profiles == nil {
		profiles, ae := make(Profiles, 0, a)
		if ae != nil do return {}, fault.out_of_memory()
		data.profiles = profiles
	}
	if data.shared == nil {
		shared, ae := make(Scope, 0, a)
		if ae != nil do return {}, fault.out_of_memory()
		data.shared = shared
	}
	ok = true
	return data, {}
}

@(private)
ordered_keys :: proc(m: $M/map[string]$V, a: mem.Allocator) -> (keys: []string, err: mem.Allocator_Error) {
	keys = slice.map_keys(m, a) or_return
	slice.sort(keys)
	return keys, nil
}

@(private)
encode_member :: proc(out: ^gostd.Json_Out, key: string, value: $V, a: mem.Allocator) -> mem.Allocator_Error {
	when V == string {
		append_field(out, key, value)
		return nil
	} else {
		gostd.json_append_string(out, key)
		gostd.json_append_raw(out, ":")
		return encode_map(out, value, a)
	}
}

@(private)
encode_map :: proc(out: ^gostd.Json_Out, values: $M/map[string]$V, a: mem.Allocator) -> mem.Allocator_Error {
	gostd.json_append_raw(out, "{")
	if out.buffer == nil && out.sink == nil {
		// Ordering does not change the byte count. Iterate entries directly,
		// without allocating keys or looking the values up again.
		out.used += max(0, len(values) - 1)
		for key, value in values do encode_member(out, key, value, a) or_return
	} else {
		keys := ordered_keys(values, a) or_return
		defer delete(keys, a)
		for key, i in keys {
			if i != 0 do gostd.json_append_raw(out, ",")
			encode_member(out, key, values[key], a) or_return
		}
	}
	gostd.json_append_raw(out, "}")
	return nil
}

@(private)
encode_vault :: proc(out: ^gostd.Json_Out, data: ^Vault_Data, a: mem.Allocator) -> mem.Allocator_Error {
	gostd.json_append_raw(out, "{\"profiles\":")
	encode_map(out, data.profiles, a) or_return
	if len(data.shared) != 0 {
		gostd.json_append_raw(out, ",\"shared\":")
		encode_map(out, data.shared, a) or_return
	}
	gostd.json_append_raw(out, "}")
	return nil
}

@(private)
load_encrypted :: proc(sys: ^storage.System, data_dir, name, aad: string, dek: ^Dek, a: mem.Allocator) -> ([]byte, fault.Error) {
	path, ae := storage.vault_path(data_dir, name, a)
	if ae != nil do return nil, fault.out_of_memory()
	defer delete(path, a)
	blob, err := storage.read_envelope(sys, path, a)
	if err.kind != .None do return nil, err
	defer delete(blob, a)
	return open_blob(dek[:], string(blob), aad, a)
}

@(private)
save_encrypted :: proc(sys: ^storage.System, data_dir, name, aad: string, dek: ^Dek, plain: []byte, a: mem.Allocator) -> (storage.Replace_Outcome, fault.Error) {
	path, ae := storage.vault_path(data_dir, name, a)
	if ae != nil do return .Not_Replaced, fault.out_of_memory()
	defer delete(path, a)
	blob, err := seal_blob(sys, dek[:], plain, aad, a)
	if err.kind != .None do return .Not_Replaced, err
	defer delete(blob, a)
	return storage.replace_file(sys, path, transmute([]byte)blob, a)
}

load_vault :: proc(sys: ^storage.System, data_dir: string, dek: ^Dek, allocator: mem.Allocator) -> (Vault_Data, fault.Error) {
	plain, err := load_encrypted(sys, data_dir, storage.VAULT_FILE, AAD_VAULT_DATA, dek, allocator)
	if err.kind != .None do return {}, err
	defer { wipe(plain); delete(plain, allocator) }
	return decode_vault(plain, allocator)
}

save_vault :: proc(sys: ^storage.System, data_dir: string, dek: ^Dek, data: ^Vault_Data, allocator: mem.Allocator) -> (storage.Replace_Outcome, fault.Error) {
	out: gostd.Json_Out
	if encode_vault(&out, data, allocator) != nil do return .Not_Replaced, fault.out_of_memory()
	plain, ae := make([]byte, out.used, allocator)
	if ae != nil do return .Not_Replaced, fault.out_of_memory()
	defer { wipe(plain); delete(plain, allocator) }
	out = {buffer = plain}
	if encode_vault(&out, data, allocator) != nil do return .Not_Replaced, fault.out_of_memory()
	return save_encrypted(sys, data_dir, storage.VAULT_FILE, AAD_VAULT_DATA, dek, plain, allocator)
}

load_config :: proc(sys: ^storage.System, data_dir: string, dek: ^Dek, allocator: mem.Allocator) -> (Config, fault.Error) {
	a := allocator
	plain, err := load_encrypted(sys, data_dir, storage.CONFIG_FILE, AAD_CONFIG, dek, a)
	if err.kind != .None do return {}, err
	defer { wipe(plain); delete(plain, a) }
	return decode_config(plain, a)
}

@(private)
decode_config_document :: proc(plain: []byte, a: mem.Allocator) -> (Config, fault.Error) {
	doc: gostd.Json_Document
	defer gostd.json_destroy(&doc)
	err := parse_json(&doc, plain, a)
	if err.kind != .None do return {}, err
	config := Config{allocator = a}
	err = decode_scope(doc.root, &config.values, "", "", a)
	if err.kind != .None {
		destroy_config(&config)
		return {}, err
	}
	if config.values == nil {
		values, ae := make(Scope, 0, a)
		if ae != nil do return {}, fault.out_of_memory()
		config.values = values
	}
	return config, {}
}

save_config :: proc(sys: ^storage.System, data_dir: string, dek: ^Dek, config: ^Config, allocator: mem.Allocator) -> (storage.Replace_Outcome, fault.Error) {
	out: gostd.Json_Out
	if encode_map(&out, config.values, allocator) != nil do return .Not_Replaced, fault.out_of_memory()
	plain, ae := make([]byte, out.used, allocator)
	if ae != nil do return .Not_Replaced, fault.out_of_memory()
	defer { wipe(plain); delete(plain, allocator) }
	out = {buffer = plain}
	if encode_map(&out, config.values, allocator) != nil do return .Not_Replaced, fault.out_of_memory()
	return save_encrypted(sys, data_dir, storage.CONFIG_FILE, AAD_CONFIG, dek, plain, allocator)
}
