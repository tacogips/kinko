#+vet explicit-allocators
package secrets

import "core:mem"
import "core:slice"
import "core:strings"

import "../app"
import "../fault"
import "../gostd"
import "../input"
import "../secret"
import "../vault"

Get_Options :: struct { key: string, reveal: bool }
Show_Options :: struct { reveal, all_scopes: bool }
MASK :: "********"

mask_value :: proc(_: string) -> string { return MASK }

get :: proc(h: ^Host, o: Get_Options) -> fault.Error {
	if err := validate_env_key(o.key, context.allocator); err.kind != .None do return err
	opened: Opened_Vault
	defer close_vault(&opened)
	if err := open_vault(h, &opened); err.kind != .None do return err
	value, found := lookup(&opened.data, h.rt.opts.profile, h.rt.opts.path, o.key)
	if !found do return fault.fixed(1, "secret not found", .Not_Found)
	if !o.reveal do return write_display(h, MASK + "\n")
	answers := input.Answers{input = &h.rt.stdin}
	if err := guard_sensitive_output(h, &answers, "reveal secret"); err.kind != .None do return err
	rendered: secret.Arena
	secret.arena_init(&rendered, h.backing)
	defer secret.arena_destroy(&rendered)
	text, ae := strings.concatenate({value, "\n"}, secret.arena_allocator(&rendered))
	if ae != nil do return fault.out_of_memory()
	return write_display(h, text)
}

show :: proc(h: ^Host, o: Show_Options) -> fault.Error {
	if o.all_scopes do return show_all(h, o.reveal)
	opened: Opened_Vault
	defer close_vault(&opened)
	if err := open_vault(h, &opened); err.kind != .None do return err
	if o.reveal {
		answers := input.Answers{input = &h.rt.stdin}
		if err := guard_sensitive_output(h, &answers, "reveal all secrets"); err.kind != .None do return err
	}
	local := vault.find_scope(&opened.data, current_scope(h))
	if len(opened.data.shared) == 0 && (local == nil || len(local^) == 0) do return {}
	rendered: secret.Arena
	secret.arena_init(&rendered, h.backing)
	defer secret.arena_destroy(&rendered)
	out, ae := strings.builder_make(secret.arena_allocator(&rendered))
	if ae != nil do return fault.out_of_memory()
	if len(opened.data.shared) != 0 {
		if append_text(&out, "# shared\n") != nil do return fault.out_of_memory()
		if append_display_scope(&out, &opened.data.shared, o.reveal) != nil do return fault.out_of_memory()
	}
	if local != nil && len(local^) != 0 {
		if len(out.buf) != 0 && append_text(&out, "\n") != nil do return fault.out_of_memory()
		if append_text(&out, "# path=", h.rt.opts.path, "\n") != nil do return fault.out_of_memory()
		if append_display_scope(&out, local, o.reveal) != nil do return fault.out_of_memory()
	}
	return write_display(h, strings.to_string(out))
}

@(private)
write_display :: proc(h: ^Host, text: string) -> fault.Error {
	return fault.wrap(app.write(&h.rt.stdout, transmute([]byte)text), "write output", context.allocator)
}

@(private)
append_display_scope :: proc(out: ^strings.Builder, scope: ^vault.Scope, reveal: bool) -> mem.Allocator_Error {
	a := out.buf.allocator
	entries := scope_view(scope, a) or_return
	defer delete(entries, a)
	for entry in entries {
		value := entry.value if reveal else mask_value(entry.value)
		append_text(out, entry.key, "=", value, "\n") or_return
	}
	return nil
}

@(private)
Display_Path :: struct { normalized: string, scope: vault.Scope }

@(private)
show_all :: proc(h: ^Host, reveal: bool) -> fault.Error {
	reader: input.Line_Reader
	defer input.line_reader_destroy(&reader)
	answers := input.answers(&h.rt.stdin, &reader)
	opened: Opened_Vault
	defer close_vault(&opened)
	if err := verify_password(h, &answers, &opened.dek); err.kind != .None do return err
	if reveal {
		if err := guard_sensitive_output(h, &answers, "reveal all scopes"); err.kind != .None do return err
	}
	if err := load_vault(h, &opened); err.kind != .None do return err
	rendered: secret.Arena
	secret.arena_init(&rendered, h.backing)
	defer secret.arena_destroy(&rendered)
	a := secret.arena_allocator(&rendered)
	paths, err := display_paths(opened.data.profiles[h.rt.opts.profile], a)
	if err.kind != .None do return err
	out, ae := strings.builder_make(a)
	if ae != nil do return fault.out_of_memory()
	if append_text(&out, "# profile=", h.rt.opts.profile, "\n\n# shared\n") != nil do return fault.out_of_memory()
	if append_display_scope(&out, &opened.data.shared, reveal) != nil do return fault.out_of_memory()
	for &path in paths {
		if len(path.scope) == 0 do continue
		if append_text(&out, "\n# path=", path.normalized, "\n") != nil do return fault.out_of_memory()
		if append_display_scope(&out, &path.scope, reveal) != nil do return fault.out_of_memory()
	}
	return write_display(h, strings.to_string(out))
}

@(private)
display_paths :: proc(scopes: map[string]vault.Scope, a: mem.Allocator) -> ([]Display_Path, fault.Error) {
	raw_paths, names_err := sorted_keys(scopes, a)
	if names_err != nil do return nil, fault.out_of_memory()
	paths, alloc_err := make([]Display_Path, len(raw_paths), a)
	if alloc_err != nil do return nil, fault.out_of_memory()
	seen := make(map[string]string, a) // safety: this overload only sets the allocator
	for raw, i in raw_paths {
		normalized, state := normalize_stored_path(raw, NATIVE_PATH, a)
		switch state {
		case .Empty, .Relative, .Invalid:
			return nil, display_path_error(raw, state)
		case .No_Memory:
			return nil, fault.out_of_memory()
		case .Absolute:
		}
		when ODIN_OS == .Windows {
			if strings.index_byte(app.normalize_path_input(raw), 0) >= 0 do return nil, display_path_error(raw, .Invalid)
		}
		if previous, found := seen[normalized]; found do return nil, display_collision(previous, raw, normalized)
		if _, ae := map_insert(&seen, normalized, raw); ae != nil do return nil, fault.out_of_memory()
		paths[i] = {normalized, scopes[raw]}
	}
	slice.sort_by(paths, proc(a, b: Display_Path) -> bool { return a.normalized < b.normalized })
	return paths, {}
}

Path_Rules :: enum { Posix, Windows }
NATIVE_PATH :: Path_Rules.Windows when ODIN_OS == .Windows else Path_Rules.Posix
Stored_Path :: enum { Absolute, Empty, Relative, Invalid, No_Memory }

// The caller owns the normalized path on success. The other states return no path.
normalize_stored_path :: proc(raw: string, rules: Path_Rules, a: mem.Allocator) -> (string, Stored_Path) {
	path := app.normalize_path_input(raw)
	if path == "" do return "", .Empty
	absolute := gostd.is_abs_path_windows(path) if rules == .Windows else gostd.is_abs_path_posix(path)
	if !absolute do return "", .Relative
	if rules == NATIVE_PATH && strings.index_byte(path, 0) < 0 {
		result, err := gostd.abs_path("", path, a)
		switch err {
		case .None: return result, .Absolute
		case .Out_Of_Memory: return "", .No_Memory
		case .Invalid: return "", .Invalid
		}
	}
	// Preserve NUL for prune to classify without a system call.
	clean := gostd.clean_path_windows if rules == .Windows else gostd.clean_path_posix
	result, err := clean(path, a)
	if err != nil do return "", .No_Memory
	return result, .Absolute
}

@(private)
display_path_error :: proc(raw: string, state: Stored_Path) -> fault.Error {
	a := context.allocator
	quoted, qe := gostd.quote(raw, a)
	if qe != nil do return fault.out_of_memory()
	defer delete(quoted, a)
	parts: []string
	#partial switch state {
	case .Empty: parts = {"cannot render all scopes: stored path ", quoted, " is invalid"}
	case .Relative: parts = {"cannot render all scopes: stored path ", quoted, " is relative; only normalized absolute paths are supported"}
	case: parts = {"cannot render all scopes: normalize stored path ", quoted, ": invalid argument"}
	}
	text, ae := strings.concatenate(parts, a)
	if ae != nil do return fault.out_of_memory()
	return {kind = .Invalid, code = 1, text = text, allocator = a}
}

@(private)
display_collision :: proc(previous, raw, normalized: string) -> fault.Error {
	a := context.allocator
	first, fe := gostd.quote(previous, a)
	if fe != nil do return fault.out_of_memory()
	defer delete(first, a)
	second, se := gostd.quote(raw, a)
	if se != nil do return fault.out_of_memory()
	defer delete(second, a)
	path, pe := gostd.quote(normalized, a)
	if pe != nil do return fault.out_of_memory()
	defer delete(path, a)
	text, ae := strings.concatenate({
		"cannot render all scopes: stored paths ", first, " and ", second, " normalize to the same path ", path,
	}, a)
	if ae != nil do return fault.out_of_memory()
	return {kind = .Invalid, code = 1, text = text, allocator = a}
}
