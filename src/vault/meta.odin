package vault

import "core:mem"
import "core:strconv"
import "core:strings"
import "../fault"
import "../gostd"
import "../storage"

Meta :: struct {
	version: i64,
	salt_password_b64, wrapped_dek_pass_b64, session_pub_key_b64, enc_session_priv_key_b64: string,
	session_key_source, updated_at, machine_id: string,
	kdf: Kdf_Params,
	has_kdf: bool,
	allocator: mem.Allocator,
}

@(private)
meta_texts :: proc(meta: ^Meta) -> [8]^string {
	return {&meta.salt_password_b64, &meta.wrapped_dek_pass_b64, &meta.session_pub_key_b64,
		&meta.enc_session_priv_key_b64, &meta.session_key_source, &meta.updated_at, &meta.machine_id, &meta.kdf.algorithm}
}

destroy_meta :: proc(meta: ^Meta) {
	for field in meta_texts(meta) do delete(field^, meta.allocator)
	meta^ = {}
}

set_meta_text :: proc(meta: ^Meta, field: ^string, value: string) -> mem.Allocator_Error {
	owned := strings.clone(value, meta.allocator) or_return
	delete(field^, meta.allocator)
	field^ = owned
	return nil
}

clone_meta :: proc(meta: ^Meta, allocator: mem.Allocator) -> (Meta, fault.Error) {
	next := Meta{
		version = meta.version, has_kdf = meta.has_kdf, allocator = allocator,
		kdf = {time = meta.kdf.time, memory = meta.kdf.memory, threads = meta.kdf.threads, key_len = meta.kdf.key_len},
	}
	fields := meta_texts(&next)
	for source, i in meta_texts(meta) {
		if set_meta_text(&next, fields[i], source^) != nil {
			destroy_meta(&next)
			return {}, fault.out_of_memory()
		}
	}
	return next, {}
}

@(private)
parse_kdf_fields :: proc(v: gostd.Json_Value, name: string, out: ^Meta, a: mem.Allocator) -> fault.Error {
	if v.kind == .Null {
		out.kdf, out.has_kdf = {}, false
		return {}
	}
	if v.kind != .Object do return type_error(v, "vaultMeta", name, "kinko.kdfParams", a)
	out.has_kdf = true
	for m in v.members {
		err: fault.Error
		switch {
		case field_matches(m.name, "algorithm"):
			err = assign_json_text(m.value, &out.kdf.algorithm, "vaultMeta", "kdf_params_password.algorithm", a)
		case field_matches(m.name, "time"):
			err = read_json_uint(m.value, &out.kdf.time, "vaultMeta", "kdf_params_password.time", a)
		case field_matches(m.name, "memory"):
			err = read_json_uint(m.value, &out.kdf.memory, "vaultMeta", "kdf_params_password.memory", a)
		case field_matches(m.name, "threads"):
			err = read_json_uint(m.value, &out.kdf.threads, "vaultMeta", "kdf_params_password.threads", a)
		case field_matches(m.name, "key_len"):
			err = read_json_uint(m.value, &out.kdf.key_len, "vaultMeta", "kdf_params_password.key_len", a)
		}
		if err.kind != .None do return err
	}
	return {}
}

parse_meta :: proc(raw: []byte, allocator: mem.Allocator, version_label := "unsupported vault version") -> (Meta, fault.Error) {
	a := allocator
	doc: gostd.Json_Document
	defer gostd.json_destroy(&doc)
	err := parse_json(&doc, raw, a)
	if err.kind != .None do return {}, err
	if doc.root.kind != .Object && doc.root.kind != .Null {
		return {}, type_error(doc.root, "", "", "kinko.vaultMeta", a)
	}
	borrowed: Meta
	for m in doc.root.members {
		switch {
		case field_matches(m.name, "version"):
			err = read_json_int(m.value, &borrowed.version, "vaultMeta", "version", a)
		case field_matches(m.name, "salt_password_b64"):
			err = assign_json_text(m.value, &borrowed.salt_password_b64, "vaultMeta", "salt_password_b64", a)
		case field_matches(m.name, "wrapped_dek_pass_b64"):
			err = assign_json_text(m.value, &borrowed.wrapped_dek_pass_b64, "vaultMeta", "wrapped_dek_pass_b64", a)
		case field_matches(m.name, "session_pub_key_b64"):
			err = assign_json_text(m.value, &borrowed.session_pub_key_b64, "vaultMeta", "session_pub_key_b64", a)
		case field_matches(m.name, "enc_session_priv_key_b64"):
			err = assign_json_text(m.value, &borrowed.enc_session_priv_key_b64, "vaultMeta", "enc_session_priv_key_b64", a)
		case field_matches(m.name, "session_key_source"):
			err = assign_json_text(m.value, &borrowed.session_key_source, "vaultMeta", "session_key_source", a)
		case field_matches(m.name, "kdf_params_password"):
			err = parse_kdf_fields(m.value, "kdf_params_password", &borrowed, a)
		case field_matches(m.name, "updated_at"):
			err = assign_json_text(m.value, &borrowed.updated_at, "vaultMeta", "updated_at", a)
		case field_matches(m.name, "machine_id"):
			err = assign_json_text(m.value, &borrowed.machine_id, "vaultMeta", "machine_id", a)
		}
		if err.kind != .None do return {}, err
	}
	if borrowed.version != 1 {
		buf: [22]byte
		n, _ := strconv.write_int(buf[:], borrowed.version, 10)
		return {}, formatted_error({version_label, ": ", n}, .Invalid, a)
	}
	if !borrowed.has_kdf {
		borrowed.kdf = DEFAULT_KDF
		borrowed.has_kdf = true
	}
	if borrowed.kdf.key_len == 0 do borrowed.kdf.key_len = 32
	return clone_meta(&borrowed, a)
}

load_meta :: proc(sys: ^storage.System, data_dir: string, allocator: mem.Allocator) -> (Meta, fault.Error) {
	path, ae := storage.vault_path(data_dir, storage.META_FILE, allocator)
	if ae != nil do return {}, fault.out_of_memory()
	defer delete(path, allocator)
	b, err := storage.read_file(sys, path, allocator)
	if err.kind != .None do return {}, err
	defer delete(b, allocator)
	return parse_meta(b, allocator)
}

@(private)
encode_meta :: proc(out: ^gostd.Json_Out, meta: ^Meta) {
	gostd.json_append_raw(out, "{")
	append_number(out, "version", meta.version)
	gostd.json_append_raw(out, ",")
	append_field(out, "salt_password_b64", meta.salt_password_b64)
	gostd.json_append_raw(out, ",")
	append_field(out, "wrapped_dek_pass_b64", meta.wrapped_dek_pass_b64)
	gostd.json_append_raw(out, ",")
	append_field(out, "session_pub_key_b64", meta.session_pub_key_b64)
	gostd.json_append_raw(out, ",")
	append_field(out, "enc_session_priv_key_b64", meta.enc_session_priv_key_b64)
	append_optional_field(out, "session_key_source", meta.session_key_source)
	if meta.has_kdf {
		gostd.json_append_raw(out, ",\"kdf_params_password\":{")
		append_field(out, "algorithm", meta.kdf.algorithm)
		gostd.json_append_raw(out, ",")
		append_number(out, "time", i64(meta.kdf.time))
		gostd.json_append_raw(out, ",")
		append_number(out, "memory", i64(meta.kdf.memory))
		gostd.json_append_raw(out, ",")
		append_number(out, "threads", i64(meta.kdf.threads))
		gostd.json_append_raw(out, ",")
		append_number(out, "key_len", i64(meta.kdf.key_len))
		gostd.json_append_raw(out, "}")
	}
	append_optional_field(out, "updated_at", meta.updated_at)
	append_optional_field(out, "machine_id", meta.machine_id)
	gostd.json_append_raw(out, "}")
}

save_meta :: proc(sys: ^storage.System, data_dir: string, meta: ^Meta, allocator: mem.Allocator) -> (storage.Replace_Outcome, fault.Error) {
	a := allocator
	path, ae := storage.vault_path(data_dir, storage.META_FILE, a)
	if ae != nil do return .Not_Replaced, fault.out_of_memory()
	defer delete(path, a)
	info, err := storage.lstat(sys, path, a)
	if err.kind == .None {
		if info.kind == .Symlink do return .Not_Replaced, fault.fixed(1, "meta target must not be a symlink", .Invalid)
		if info.kind != .Regular do return .Not_Replaced, fault.fixed(1, "meta target must be a regular file", .Invalid)
	} else if err.kind == .Not_Exist {
		fault.destroy(&err)
	} else {
		return .Not_Replaced, err
	}
	out: gostd.Json_Out
	encode_meta(&out, meta)
	compact, ce := make([]byte, out.used, a)
	if ce != nil do return .Not_Replaced, fault.out_of_memory()
	defer delete(compact, a)
	out = {buffer = compact}
	encode_meta(&out, meta)
	out = {}
	gostd.json_append_indented(&out, string(compact))
	pretty, pe := make([]byte, out.used, a)
	if pe != nil do return .Not_Replaced, fault.out_of_memory()
	defer delete(pretty, a)
	out = {buffer = pretty}
	gostd.json_append_indented(&out, string(compact))
	return storage.replace_file(sys, path, pretty, a)
}
