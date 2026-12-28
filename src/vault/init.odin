package vault

import "core:crypto"
import "core:mem"
import "../fault"
import "../gostd"
import "../secret"
import "../storage"

new_machine_id :: proc(sys: ^storage.System) -> ([16]byte, bool) {
	bytes: [8]byte
	if !sys.random(sys.data, bytes[:]) do return {}, false
	hex := "0123456789abcdef"
	id: [16]byte
	for b, i in bytes {
		id[2*i], id[2*i+1] = hex[b>>4], hex[b&15]
	}
	return id, true
}

is_valid_machine_id :: proc(id: string) -> bool {
	if len(id) != 16 do return false
	for b in transmute([]byte)id {
		if !(b >= '0' && b <= '9') && !(b >= 'a' && b <= 'f') do return false
	}
	return true
}

init_vault :: proc(sys: ^storage.System, data_dir, password: string, allocator: mem.Allocator, kdf := DEFAULT_KDF) -> fault.Error {
	a := allocator
	sanitized: secret.Secret
	secret.init(&sanitized, a)
	defer secret.destroy(&sanitized)
	err := secret.sanitize_password(password, &sanitized)
	if err.kind != .None do return fault.wrap(err, "normalize password", a)
	salt: [16]byte
	dek: Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	if !sys.random(sys.data, salt[:]) || !sys.random(sys.data, dek[:]) {
		return fault.fixed(1, "read random bytes", .Invalid)
	}
	wrapped, we := wrap_dek(sys, secret.view(&sanitized), salt[:], kdf, &dek, a)
	if we.kind != .None do return we
	defer delete(wrapped, a)
	public, private_blob, ke := new_session_keys(sys, &dek, a)
	if ke.kind != .None do return fault.wrap(ke, "generate session key material", a)
	defer delete(public, a)
	defer delete(private_blob, a)
	id, ok := new_machine_id(sys)
	if !ok do return fault.fixed(1, "generate machine id: read random bytes", .Invalid)
	salt_text, ae := gostd.base64_encode(salt[:], a)
	if ae != nil do return fault.out_of_memory()
	defer delete(salt_text, a)
	buf: [40]byte
	now := gostd.format_rfc3339(sys.now_unix_ns(sys.data), false, buf[:])
	meta := Meta{
		version = 1, salt_password_b64 = salt_text, wrapped_dek_pass_b64 = wrapped,
		session_pub_key_b64 = public, enc_session_priv_key_b64 = private_blob,
		session_key_source = "random", updated_at = now, machine_id = string(id[:]), kdf = kdf, has_kdf = true,
	}
	_, err = save_meta(sys, data_dir, &meta, a)
	if err.kind != .None do return err
	empty_vault: Vault_Data
	_, err = save_vault(sys, data_dir, &dek, &empty_vault, a)
	if err.kind != .None do return err
	empty_config: Config
	_, err = save_config(sys, data_dir, &dek, &empty_config, a)
	if err.kind != .None do return err
	marker, me := storage.vault_path(data_dir, storage.VAULT_MARKER, a)
	if me != nil do return fault.out_of_memory()
	defer delete(marker, a)
	return fault.wrap(storage.write_private(sys, marker, transmute([]byte)string("kinko-vault-v1\n"), a), "write vault marker", a)
}

uses_legacy_session_key :: proc(meta: ^Meta) -> bool {
	return meta != nil && gostd.trim_space(meta.session_key_source) == ""
}

migrate_legacy_session_key :: proc(sys: ^storage.System, data_dir: string, meta: ^Meta, dek: ^Dek, allocator: mem.Allocator) -> (storage.Replace_Outcome, fault.Error) {
	if !uses_legacy_session_key(meta) do return .Not_Replaced, {}
	next, err := clone_meta(meta, meta.allocator)
	if err.kind != .None do return .Not_Replaced, err
	defer destroy_meta(&next)
	public, private_blob, ke := new_session_keys(sys, dek, allocator)
	if ke.kind != .None do return .Not_Replaced, ke
	defer delete(public, allocator)
	defer delete(private_blob, allocator)
	buf: [40]byte
	now := gostd.format_rfc3339(sys.now_unix_ns(sys.data), false, buf[:])
	if set_meta_text(&next, &next.session_pub_key_b64, public) != nil ||
	   set_meta_text(&next, &next.enc_session_priv_key_b64, private_blob) != nil ||
	   set_meta_text(&next, &next.session_key_source, "random") != nil ||
	   set_meta_text(&next, &next.updated_at, now) != nil {
		return .Not_Replaced, fault.out_of_memory()
	}
	outcome, save_err := save_meta(sys, data_dir, &next, allocator)
	if outcome != .Not_Replaced {
		destroy_meta(meta)
		meta^, next = next, {}
	}
	return outcome, save_err
}
