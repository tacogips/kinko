#+vet explicit-allocators
package secrets

import "core:mem"
import "core:strings"

import "../app"
import "../fault"
import "../gostd"
import "../input"
import "../secret"
import "../session"
import "../vault"
import "keys"

validate_env_key :: keys.validate_env_key

guard_sensitive_output :: proc(h: ^Host, a: ^input.Answers, action: string) -> fault.Error {
	if !app.is_terminal(h.rt.stdout.file) {
		if h.rt.opts.force do return {}
		return fault.fixed(1, "sensitive output blocked for non-tty/redirection (use --force)", .Invalid)
	}
	if !h.rt.opts.confirm do return {}
	allocator := context.allocator
	prompt, alloc_err := strings.concatenate({"Confirm ", action, "? [y/N]: "}, allocator)
	if alloc_err != nil do return fault.out_of_memory()
	defer delete(prompt, allocator)
	yes, err := input.confirm_tty(a.input, &h.rt.stderr, prompt)
	if err.kind != .None do return err
	if !yes do return fault.fixed(1, "aborted")
	return {}
}

@(private)
verify_password :: proc(h: ^Host, a: ^input.Answers, dek: ^vault.Dek) -> fault.Error {
	arena: secret.Arena
	secret.arena_init(&arena, h.backing)
	defer secret.arena_destroy(&arena)
	password: secret.Secret
	secret.init(&password, secret.arena_allocator(&arena))
	defer secret.destroy(&password)
	if err := input.read_answer_secret(a, &h.rt.stderr, "Re-enter password: ", &password); err.kind != .None {
		return err
	}
	_, err := session.verify_password(h.env, h.rt.opts.data_dir, secret.view(&password), dek)
	return err
}

@(private)
scope_title :: proc(ref: vault.Scope_Ref, a: mem.Allocator) -> (result: string, err: mem.Allocator_Error) {
	if ref.shared do return strings.clone("shared scope", a)
	profile := gostd.quote(ref.profile, a) or_return
	defer delete(profile, a)
	path := gostd.quote(ref.path, a) or_return
	defer delete(path, a)
	return strings.concatenate({"profile=", profile, " path=", path}, a)
}

@(private)
scope_value :: proc(data: ^vault.Vault_Data, ref: vault.Scope_Ref, key: string) -> (string, bool) {
	scope := vault.find_scope(data, ref)
	if scope == nil do return "", false
	return scope^[key]
}

@(private)
append_text :: proc(out: ^strings.Builder, parts: ..string) -> mem.Allocator_Error {
	for part in parts {
		if _, err := strings.write_string(out, part); err != nil do return err
	}
	return nil
}

@(private)
append_key_list :: proc(out: ^strings.Builder, entries: []Entry) -> mem.Allocator_Error {
	for entry, i in entries {
		if i > 0 do append_text(out, ",") or_return
		append_text(out, entry.key) or_return
	}
	return nil
}
