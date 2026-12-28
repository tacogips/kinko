package admin

import "core:crypto"
import "core:crypto/sha2"
import "core:fmt"

import "../fault"
import "../gostd"
import "../input"
import "../secret"
import "../session"
import "../storage"
import "../vault"

explosion :: proc(h: ^Host) -> fault.Error {
	if err := require_mount_guard(h); err.kind != .None do return err
	reader := input.Line_Reader{input = &h.rt.stdin}
	defer input.line_reader_destroy(&reader)
	_, err := explosion_flow(h, &reader)
	return err
}

@(private)
explosion_flow :: proc(h: ^Host, reader: ^input.Line_Reader) -> (bool, fault.Error) {
	rt := h.rt
	dir := rt.opts.data_dir
	sys := h.env.sys
	a := context.allocator
	quiet(&rt.stderr, "DANGER: This will permanently delete all vault data in the current data dir.\nAll registered data will be lost and this action cannot be undone.\nPassword re-entry is required for this operation.\n")
	meta_path, me := storage.vault_path(dir, storage.META_FILE, a)
	if me != nil do return false, fault.out_of_memory()
	defer delete(meta_path, a)
	authenticated: []byte
	defer delete(authenticated, a)
	meta: vault.Meta
	defer vault.destroy_meta(&meta)
	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	if err := verify_explosion_password(h, reader, meta_path, &authenticated, &meta, &dek); err.kind != .None do return false, err
	clean, ae := gostd.clean_path(dir, a)
	if ae != nil do return false, fault.out_of_memory()
	defer delete(clean, a)
	if err := validate_explosion_target(h, clean); err.kind != .None do return false, err
	if err := check_mounts(h, &dek); err.kind != .None do return false, err

	yes, err := input.confirm(reader, &rt.stderr, "Are you absolutely sure? [y/N]: ")
	if err.kind != .None do return false, err
	if !yes {
		quiet(&rt.stdout, "aborted\n")
		return false, {}
	}
	token := explosion_token(clean)
	line: secret.Secret
	secret.init(&line, h.backing)
	defer secret.destroy(&line)
	prompt := fmt.tprintf("Type confirmation token \"%s\" to proceed: ", string(token[:]))
	if err = input.read_secret_buffered(reader, &rt.stderr, prompt, &line); err.kind != .None do return false, err
	if secret.view(&line) != string(token[:]) {
		quiet(&rt.stdout, "aborted\n")
		return false, {}
	}

	mutation: storage.Lock
	if err = storage.acquire_mutation_lock(sys, dir, &mutation, a); err.kind != .None {
		return false, diagnostic(12, "Explosion could not acquire mutation lock.", err)
	}
	defer storage.release_lock(&mutation)
	if err = validate_explosion_target(h, clean); err.kind != .None do return false, err
	publication: storage.Lock
	if err = session.acquire_session_lock(h.env, dir, &publication, a); err.kind != .None do return false, err
	defer storage.release_lock(&publication)
	// Compare the same metadata bytes used for password verification before touching the session.
	current, read_err := storage.read_file(sys, meta_path, a)
	if read_err.kind != .None do return false, fault.wrap(read_err, "reload vault metadata under mutation lock")
	defer delete(current, a)
	if string(current) != string(authenticated) {
		return false, fault.fixed(1, "refusing explosion: vault metadata changed during confirmation")
	}
	if err = check_mounts(h, &dek); err.kind != .None do return false, err
	err = session.delete_wrap_key_for(h.env, dir, &meta)
	if err.kind != .None {
		quiet(&rt.stderr, fmt.tprintf("warning: session wrap key cleanup failed: %s\n", err.text))
		fault.destroy(&err)
	}
	if err = storage.purge_data_files(sys, dir, a); err.kind != .None do return false, err
	quiet(&rt.stdout, "explosion completed: kinko data files removed\n")
	return true, {}
}

@(private)
verify_explosion_password :: proc(h: ^Host, reader: ^input.Line_Reader, meta_path: string, raw: ^[]byte, meta: ^vault.Meta, dek: ^vault.Dek) -> fault.Error {
	rt := h.rt
	password, sanitized: secret.Secret
	secret.init(&password, h.backing)
	defer secret.destroy(&password)
	answers := input.answers(&rt.stdin, reader)
	err := input.read_answer_secret(&answers, &rt.stderr, "Re-enter password: ", &password)
	if err.kind != .None do return err
	secret.init(&sanitized, h.backing)
	defer secret.destroy(&sanitized)
	err = secret.sanitize_password(secret.view(&password), &sanitized)
	if err.kind != .None do return fault.wrap(err, "password is invalid")
	a := context.allocator
	raw^, err = storage.read_file(h.env.sys, meta_path, a)
	if err.kind == .None do meta^, err = vault.parse_meta(raw^, a)
	if err.kind != .None do return fault.wrap(err, "load vault metadata")
	err = vault.unwrap_dek(meta, secret.view(&sanitized), dek, h.backing)
	if err.kind == .Decrypt_Failed {
		fault.destroy(&err)
		return fault.fixed(1, "password is invalid", .Credential)
	}
	return fault.wrap(err, "verify password")
}

@(private)
check_mounts :: proc(h: ^Host, dek: ^vault.Dek) -> fault.Error {
	dir := h.rt.opts.data_dir
	config, err := vault.load_config(h.env.sys, dir, dek, h.backing)
	if err.kind != .None do return fault.wrap(err, "load encrypted config")
	defer vault.destroy_config(&config)
	err = h.mounts.check(h.mounts.data, h.env.sys, dir, &config, h.backing)
	if err.kind != .None do return fault.recode(err, 1)
	return {}
}

// Returns the 12 uppercase hexadecimal digits for an already cleaned path.
explosion_token :: proc(clean_path: string) -> [12]byte {
	state: sha2.Context_256
	sha2.init_256(&state)
	sha2.update(&state, transmute([]byte)string("kinko.explosion.v1:"))
	sha2.update(&state, transmute([]byte)clean_path)
	digest: [32]byte
	sha2.final(&state, digest[:])
	hex := "0123456789ABCDEF"
	token: [12]byte
	for b, i in digest[:6] {
		token[2*i], token[2*i+1] = hex[b >> 4], hex[b & 15]
	}
	return token
}
