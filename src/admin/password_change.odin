package admin

import "core:crypto"

import "../fault"
import "../gostd"
import "../input"
import "../secret"
import "../session"
import "../storage"
import "../vault"

password_change :: proc(h: ^Host, o: input.Change_Options) -> fault.Error {
	rt := h.rt
	dir := rt.opts.data_dir
	sys := h.env.sys
	a := context.allocator
	current_raw, next_raw, current, next: secret.Secret
	secret.init(&current_raw, h.backing)
	defer secret.destroy(&current_raw)
	secret.init(&next_raw, h.backing)
	defer secret.destroy(&next_raw)
	err := input.read_change(&rt.stdin, &rt.stderr, &rt.env, o, &current_raw, &next_raw)
	if err.kind != .None do return fault.recode(err, 11)
	secret.init(&current, h.backing)
	defer secret.destroy(&current)
	if err = secret.sanitize_password(secret.view(&current_raw), &current); err.kind != .None {
		return diagnostic(11, "Current password is invalid.", err)
	}
	secret.destroy(&current_raw)
	secret.init(&next, h.backing)
	defer secret.destroy(&next)
	if err = secret.sanitize_password(secret.view(&next_raw), &next); err.kind != .None {
		return diagnostic(11, "New password does not satisfy policy requirements.", err)
	}
	secret.destroy(&next_raw)

	mutation: storage.Lock
	if err = storage.acquire_mutation_lock(sys, dir, &mutation, a); err.kind != .None {
		return diagnostic(12, "Password change could not acquire mutation lock.", err)
	}
	defer storage.release_lock(&mutation)
	previous, load_err := vault.load_meta(sys, dir, a)
	if load_err.kind != .None do return diagnostic(13, "Failed to load vault metadata.", load_err)
	defer vault.destroy_meta(&previous)
	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	err = vault.unwrap_dek(&previous, secret.view(&current), &dek, h.backing)
	rejected :: "Metadata/KDF parameters rejected by safety validation."
	#partial switch err.kind {
	case .None:
	case .Metadata_Invalid: return diagnostic(14, rejected, err)
	case .Decrypt_Failed: return diagnostic(10, "Current password is invalid.", err)
	case: return diagnostic(13, "Failed to verify current password.", err)
	}
	if current.used == next.used && crypto.compare_constant_time(current.data[:current.used], next.data[:next.used]) == 1 {
		return fault.fixed(11, "New password must differ from current password.")
	}
	secret.destroy(&current)

	params, kdf_err := vault.floor_kdf(previous.kdf if previous.has_kdf else vault.DEFAULT_KDF, a)
	if kdf_err.kind != .None do return diagnostic(14, rejected, kdf_err)
	updated, clone_err := vault.clone_meta(&previous, a)
	if clone_err.kind != .None do return diagnostic(13, "Failed to produce new password wrap.", clone_err)
	defer vault.destroy_meta(&updated)
	err = update_password_wrap(h, &updated, params, &dek, secret.view(&next))
	if err.kind != .None do return diagnostic(13, "Failed to produce new password wrap.", err)
	secret.destroy(&next)
	err = update_session_keys(h, &updated, &dek)
	if err.kind != .None do return diagnostic(13, "Failed to update session key material.", err)

	if err = commit_password_change(h, &previous, &updated); err.kind != .None do return err
	quiet(&rt.stdout, "Password changed successfully. Vault is now locked.\n")
	return {}
}

@(private)
update_password_wrap :: proc(h: ^Host, meta: ^vault.Meta, params: vault.Kdf_Params, dek: ^vault.Dek, password: string) -> fault.Error {
	sys := h.env.sys
	salt: [16]byte
	if !sys.random(sys.data, salt[:]) do return fault.fixed(1, "read random bytes")
	wrapped, err := vault.wrap_dek(sys, password, salt[:], params, dek, h.backing)
	if err.kind != .None do return err
	defer delete(wrapped, h.backing)
	encoded, ae := gostd.base64_encode(salt[:], meta.allocator)
	if ae != nil do return fault.out_of_memory()
	defer delete(encoded, meta.allocator)
	if vault.set_meta_text(meta, &meta.salt_password_b64, encoded) != nil ||
	   vault.set_meta_text(meta, &meta.wrapped_dek_pass_b64, wrapped) != nil {
		return fault.out_of_memory()
	}
	// The algorithm string owns storage in the cloned metadata.
	meta.kdf.time = params.time
	meta.kdf.memory = params.memory
	meta.kdf.threads = params.threads
	meta.kdf.key_len = params.key_len
	if vault.set_meta_text(meta, &meta.kdf.algorithm, params.algorithm) != nil do return fault.out_of_memory()
	meta.has_kdf = true
	return {}
}

@(private)
update_session_keys :: proc(h: ^Host, meta: ^vault.Meta, dek: ^vault.Dek) -> fault.Error {
	sys := h.env.sys
	a := meta.allocator
	pub, enc, err := vault.new_session_keys(sys, dek, a)
	if err.kind != .None do return err
	defer delete(pub, a)
	defer delete(enc, a)
	stamp: [40]byte
	now := gostd.format_rfc3339(sys.now_unix_ns(sys.data), false, stamp[:])
	if vault.set_meta_text(meta, &meta.session_pub_key_b64, pub) != nil ||
	   vault.set_meta_text(meta, &meta.enc_session_priv_key_b64, enc) != nil ||
	   vault.set_meta_text(meta, &meta.session_key_source, "random") != nil ||
	   vault.set_meta_text(meta, &meta.updated_at, now) != nil {
		return fault.out_of_memory()
	}
	return {}
}

@(private)
commit_password_change :: proc(h: ^Host, previous, updated: ^vault.Meta) -> fault.Error {
	sys := h.env.sys
	dir := h.rt.opts.data_dir
	outcome, err := vault.save_meta(sys, dir, updated, context.allocator)
	if err.kind != .None {
		failed :: "Failed to persist password update atomically. No changes were applied."
		if outcome == .Not_Replaced do return diagnostic(13, failed, err)
		return rollback_password_change(h, previous, err, failed,
			"Failed to confirm password update, and rollback failed. The new password may already be in effect.")
	}
	if err = session.delete_wrap_key_for(h.env, dir, previous); err.kind != .None {
		return rollback_password_change(h, previous, err,
			"Failed to revoke previous session wrap key. Password change was rolled back.",
			"Failed to revoke previous session wrap key after password update, and rollback failed.")
	}
	if err = session.lock(h.env, dir, &h.rt.stderr); err.kind != .None {
		return rollback_password_change(h, previous, err,
			"Failed to revoke active sessions. Password change was rolled back.",
			"Failed to revoke active sessions after password update, and rollback failed.")
	}
	return {}
}

@(private)
rollback_password_change :: proc(h: ^Host, previous: ^vault.Meta, failure: fault.Error, restored, uncertain: string) -> fault.Error {
	err := failure
	defer fault.destroy(&err)
	_, rollback_err := vault.save_meta(h.env.sys, h.rt.opts.data_dir, previous, context.allocator)
	if rollback_err.kind != .None do return diagnostic(13, uncertain, rollback_err)
	return fault.fail(13, restored, err.text, err.kind)
}
