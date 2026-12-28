#+vet explicit-allocators
package shell

import "core:mem"
import "core:slice"
import "core:strings"

import "../app"
import "../fault"
import "../gostd"
import "../secret"
import "../secrets"

Hook_Options :: struct { shell: string }
HOOK_KEYS :: "KINKO_HOOK_KEYS"

hook_shell :: proc(name: string, allocator: mem.Allocator) -> (string, fault.Error) {
	trimmed := gostd.trim_space(name)
	if trimmed == "" || lower_equals(trimmed, "bash") do return "bash", {}
	quoted, qe := gostd.quote(name, allocator)
	if qe != nil do return "", fault.out_of_memory(11)
	defer delete(quoted, allocator)
	text, ae := strings.concatenate({"unsupported hook shell ", quoted, "; supported shell: bash"}, allocator)
	if ae != nil do return "", fault.out_of_memory(11)
	return "", {kind = .Invalid, code = 11, text = text, allocator = allocator}
}

hook_enter :: proc(h: ^secrets.Host, o: Hook_Options) -> fault.Error {
	a := context.allocator
	if _, err := hook_shell(o.shell, a); err.kind != .None do return err
	// Hook enter authorizes redirected output and skips confirmation.
	ref := secrets.current_scope(h)
	opened: secrets.Opened_Vault
	defer secrets.close_vault(&opened)
	if err := secrets.open_vault(h, &opened); err.kind != .None do return fault.recode(err, 13)

	rendered: secret.Arena
	secret.arena_init(&rendered, h.backing)
	defer secret.arena_destroy(&rendered)
	private_a := secret.arena_allocator(&rendered)
	excluded, exclude_err := parse_excluded_keys({HOOK_KEYS}, private_a)
	if exclude_err.kind != .None do return secrets.command_error(exclude_err)
	entries, ee := secrets.merged_view(&opened.data, ref.profile, ref.path, private_a)
	if ee != nil do return fault.out_of_memory(13)
	tracked, te := strings.builder_make(private_a)
	if te != nil do return fault.out_of_memory(13)
	for entry in entries {
		if entry.key in excluded do continue
		if len(tracked.buf) != 0 && write_parts(&tracked, " ") != nil do return fault.out_of_memory(13)
		if write_parts(&tracked, entry.key) != nil do return fault.out_of_memory(13)
	}
	out, ae := strings.builder_make(private_a)
	if ae != nil do return fault.out_of_memory(13)
	if err := render_assignment(&out, .Posix, HOOK_KEYS, strings.to_string(tracked), a); err.kind != .None do return err
	if _, newline_err := strings.write_byte(&out, '\n'); newline_err != nil do return fault.out_of_memory(13)
	if err := render_exports(&opened.data, &out, .Posix, {}, ref, excluded); err.kind != .None do return err
	if err := app.write(&h.rt.stdout, out.buf[:]); err.kind != .None {
		fault.destroy(&err)
		return fault.fixed(13, "failed to write hook tracking state")
	}
	return {}
}

hook_leave :: proc(h: ^secrets.Host, o: Hook_Options) -> fault.Error {
	a := context.allocator
	if _, err := hook_shell(o.shell, a); err.kind != .None do return err
	raw, _ := app.env_lookup(&h.rt.env, HOOK_KEYS)
	names, ae := strings.fields_proc(raw, gostd.is_space, a)
	if ae != nil do return fault.out_of_memory(11)
	defer delete(names, a)
	for name in names {
		err := secrets.validate_env_key(name, a)
		if err.kind != .None do return hook_key_error(name, err, a)
		if name == HOOK_KEYS do return hook_key_error(name, fault.fixed(11, "reserved tracking key", .Invalid), a)
	}
	slice.sort(names)
	out, be := strings.builder_make(a)
	if be != nil do return fault.out_of_memory(13)
	defer strings.builder_destroy(&out)
	for name, i in names {
		if i > 0 && name == names[i - 1] do continue
		if write_parts(&out, "unset ", name, "\n") != nil do return fault.out_of_memory(13)
	}
	if write_parts(&out, "unset " + HOOK_KEYS + "\n") != nil do return fault.out_of_memory(13)
	if err := app.write(&h.rt.stdout, out.buf[:]); err.kind != .None {
		fault.destroy(&err)
		return fault.fixed(13, "failed to write hook cleanup")
	}
	return {}
}

@(private)
hook_key_error :: proc(name: string, source: fault.Error, a: mem.Allocator) -> fault.Error {
	err := source
	defer fault.destroy(&err)
	if err.kind == .Out_Of_Memory do return fault.out_of_memory(11)
	quoted, qe := gostd.quote(name, a)
	if qe != nil do return fault.out_of_memory(11)
	defer delete(quoted, a)
	text, ae := strings.concatenate({"invalid " + HOOK_KEYS + " entry ", quoted, ": ", err.text}, a)
	if ae != nil do return fault.out_of_memory(11)
	return {kind = .Invalid, code = 11, text = text, allocator = a}
}
