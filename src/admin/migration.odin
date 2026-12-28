package admin

import "core:crypto"
import "core:strings"

import "../app"
import "../fault"
import "../gostd"
import "../input"
import "../secret"
import "../storage"
import "../vault"

Migration_Options :: struct { yes, json: bool }

migration :: proc(h: ^Host, o: Migration_Options) -> fault.Error {
	rt := h.rt
	dir := rt.opts.data_dir
	sys := h.env.sys
	a := context.allocator
	meta, err := vault.load_meta(sys, dir, a)
	if err.kind != .None do return migration_load_error("Failed to load vault metadata.", err)
	defer vault.destroy_meta(&meta)
	if err = validate_machine_id(&meta); err.kind != .None do return err
	if !o.yes || meta.machine_id != "" do return print_migration(rt, o, meta.machine_id == "", false)

	reader: input.Line_Reader
	defer input.line_reader_destroy(&reader)
	answers := input.answers(&rt.stdin, &reader)
	password: secret.Secret
	secret.init(&password, h.backing)
	defer secret.destroy(&password)
	err = input.read_answer_secret(&answers, &rt.stderr, "Re-enter password: ", &password)
	if err.kind != .None do return diagnostic(13, "Failed to read vault password.", err)

	mutation: storage.Lock
	if err = storage.acquire_mutation_lock(sys, dir, &mutation, a); err.kind != .None {
		return diagnostic(12, "Migration could not acquire mutation lock.", err)
	}
	defer storage.release_lock(&mutation)

	vault.destroy_meta(&meta)
	meta, err = vault.load_meta(sys, dir, a)
	if err.kind != .None do return migration_load_error("Failed to reload vault metadata under mutation lock.", err)
	if err = validate_machine_id(&meta); err.kind != .None do return err

	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	err = vault.unwrap_dek(&meta, secret.view(&password), &dek, h.backing)
	if err.kind == .Decrypt_Failed do return diagnostic(10, "Vault password verification failed.", err)
	if err.kind != .None do return diagnostic(14, "Vault metadata is invalid.", err)
	pending := meta.machine_id == ""
	if pending {
		id, ok := vault.new_machine_id(sys)
		stamp: [40]byte
		now := gostd.format_rfc3339(sys.now_unix_ns(sys.data), false, stamp[:])
		if !ok || vault.set_meta_text(&meta, &meta.machine_id, string(id[:])) != nil ||
		   vault.set_meta_text(&meta, &meta.updated_at, now) != nil {
			return fault.fixed(13, "Migration \"assign-machine-id\" failed.")
		}
	}
	_, err = vault.save_meta(sys, dir, &meta, a)
	if err.kind != .None do return diagnostic(13, "Failed to persist migrated vault metadata atomically.", err)
	return print_migration(rt, o, pending, pending)
}

@(private)
migration_load_error :: proc(message: string, err: fault.Error) -> fault.Error {
	return diagnostic(13 if fault.is_path_error(err) else 14, message, err)
}

@(private)
validate_machine_id :: proc(meta: ^vault.Meta) -> fault.Error {
	if meta.machine_id != "" && !vault.is_valid_machine_id(meta.machine_id) {
		return fault.fixed(14, "Vault machine_id is invalid.", .Metadata_Invalid)
	}
	return {}
}

@(private)
print_migration :: proc(rt: ^app.Runtime, o: Migration_Options, pending, applied: bool) -> fault.Error {
	text: string
	switch {
	case o.json:
		mode := "apply" if o.yes else "preview"
		pending_text := "true" if pending else "false"
		applied_text := "true" if applied else "false"
		a := context.temp_allocator
		json, ae := strings.concatenate({`{"mode":"`, mode, `","steps":[{"name":"assign-machine-id","pending":`,
			pending_text, `,"applied":`, applied_text, "}]}\n"}, a)
		if ae != nil do return fault.fixed(13, "Failed to write migration output.")
		return write_migration(rt, json)
	case !pending:
		text = "no pending migrations\n"
	case applied:
		text = "migrations applied\napplied assign-machine-id\n"
	case:
		text = "migration preview\npending assign-machine-id\n"
	}
	return write_migration(rt, text)
}

@(private)
write_migration :: proc(rt: ^app.Runtime, text: string) -> fault.Error {
	err := app.write(&rt.stdout, transmute([]byte)text)
	if err.kind != .None do return diagnostic(13, "Failed to write migration output.", err)
	return {}
}
