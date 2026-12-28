#+vet explicit-allocators
package secrets

import "core:crypto"
import "core:mem"
import "core:strconv"
import "core:strings"

import "../app"
import "../fault"
import "../gostd"
import "../input"
import "../secret"
import "../storage"
import "../vault"
import "keys"

Set_Options :: struct { assignments: []string, shared: bool }
Set_Key_Options :: struct { operands: []string, value: string, value_given, shared: bool }
Delete_Options :: struct { operands: []string, shared, all, yes: bool }

@(private)
Assignments :: struct {
	order: [dynamic]string,
	values: map[string]string,
}

@(private)
SET_LINE_LIMIT :: 4 * 1024 * 1024

set :: proc(h: ^Host, o: Set_Options) -> fault.Error {
	arena: secret.Arena
	secret.arena_init(&arena, h.backing)
	defer secret.arena_destroy(&arena)
	a := secret.arena_allocator(&arena)
	parsed := Assignments{
		order = make([dynamic]string, a), // safety: this overload only sets the allocator
		values = make(map[string]string, a), // safety: this overload only sets the allocator
	}
	if len(o.assignments) > 0 {
		for raw in o.assignments {
			if err := add_assignment(&parsed, raw, a); err.kind != .None do return err
		}
	} else {
		if app.is_terminal(h.rt.stdin.file) {
			return fault.fixed(1, "set requires at least one KEY=VALUE argument when stdin is interactive", .Invalid)
		}
		if err := read_assignments(&h.rt.stdin, &parsed, a); err.kind != .None do return err
		if len(parsed.order) == 0 do return fault.fixed(1, "set requires KEY=VALUE input", .Invalid)
	}
	return store_assignments(h, o.shared, parsed.order[:], parsed.values)
}

set_key :: proc(h: ^Host, o: Set_Key_Options) -> fault.Error {
	if len(o.operands) != 1 do return fault.fixed(1, "set-key requires a key", .Invalid)
	key := o.operands[0]
	if strings.index_byte(key, '=') >= 0 {
		return fault.fixed(1, "set-key expects key only (without '=')", .Invalid)
	}
	if err := validate_env_key(key, context.allocator); err.kind != .None do return err
	arena: secret.Arena
	secret.arena_init(&arena, h.backing)
	defer secret.arena_destroy(&arena)
	a := secret.arena_allocator(&arena)
	value := o.value
	if !o.value_given {
		line: secret.Secret
		secret.init(&line, a)
		defer secret.destroy(&line)
		reader := input.Line_Reader{input = &h.rt.stdin}
		defer input.line_reader_destroy(&reader)
		read_err := input.read_line(&reader, &line)
		if read_err.kind != .None && read_err.kind != .End_Of_Input do return read_err
		value = gostd.trim_space(secret.view(&line))
		if value == "" do return fault.fixed(1, "set-key requires --value or stdin value", .Invalid)
		return store_one(h, o.shared, key, value, a)
	}
	return store_one(h, o.shared, key, strings.trim_right(value, "\r"), a)
}

@(private)
store_one :: proc(h: ^Host, shared: bool, key, value: string, a: mem.Allocator) -> fault.Error {
	names := [1]string{key}
	values := make(map[string]string, a) // safety: this overload only sets the allocator
	if _, err := map_insert(&values, key, value); err != nil do return fault.out_of_memory()
	return store_assignments(h, shared, names[:], values)
}

@(private)
add_assignment :: proc(parsed: ^Assignments, raw: string, a: mem.Allocator) -> fault.Error {
	i := strings.index_byte(raw, '=')
	if i <= 0 do return fault.fixed(1, "invalid assignment (expected KEY=VALUE)", .Invalid)
	key := gostd.trim_space(raw[:i])
	if !keys.is_env_key(key) do return fault.fixed(1, "invalid environment key in assignment", .Invalid)
	value := strings.trim_right(raw[i+1:], "\r")
	if key not_in parsed.values {
		owned_key, alloc_err := strings.clone(key, a)
		if alloc_err != nil do return fault.out_of_memory()
		key = owned_key
		if _, err := append(&parsed.order, key); err != nil do return fault.out_of_memory()
	}
	owned_value, alloc_err := strings.clone(value, a)
	if alloc_err != nil do return fault.out_of_memory()
	if entry := &parsed.values[key]; entry != nil {
		delete(entry^, a)
		entry^ = owned_value
	} else if _, err := map_insert(&parsed.values, key, owned_value); err != nil {
		return fault.out_of_memory()
	}
	return {}
}

@(private)
read_assignments :: proc(src: ^app.Input, parsed: ^Assignments, a: mem.Allocator) -> fault.Error {
	buffer: [4096]byte
	defer crypto.zero_explicit(&buffer, size_of(buffer))
	line: secret.Secret
	secret.init(&line, a)
	defer secret.destroy(&line)
	number := 1
	for {
		n, err := app.read(src, buffer[:min(len(buffer), SET_LINE_LIMIT - line.used)])
		if n == 0 && err.kind != .None do return err
		rest := buffer[:n]
		for len(rest) != 0 {
			lf := strings.index_byte(string(rest), '\n')
			size := lf if lf >= 0 else len(rest)
			if size >= SET_LINE_LIMIT - line.used {
				fault.destroy(&err)
				return set_line_error(number, fault.fixed(1, "bufio.Scanner: token too long"), true)
			}
			if secret.add(&line, rest[:size]) != nil {
				fault.destroy(&err)
				return fault.out_of_memory()
			}
			if lf < 0 do break
			if line_err := finish_assignment(parsed, &line, number, a); line_err.kind != .None {
				fault.destroy(&err)
				return line_err
			}
			number += 1
			rest = rest[lf+1:]
		}
		if err.kind != .None do return err
		if n == 0 do return finish_assignment(parsed, &line, number, a)
	}
}

@(private)
finish_assignment :: proc(parsed: ^Assignments, line: ^secret.Secret, number: int, a: mem.Allocator) -> fault.Error {
	raw := gostd.trim_space(secret.view(line))
	err: fault.Error
	if raw != "" do err = add_assignment(parsed, raw, a)
	if line.used > 0 do crypto.zero_explicit(raw_data(line.data), line.used)
	line.used = 0
	if err.kind != .None do return set_line_error(number, err, false)
	return {}
}

@(private)
set_line_error :: proc(number: int, err: fault.Error, too_long: bool) -> fault.Error {
	a := context.allocator
	buf: [32]byte
	n := strconv.write_int(buf[:], i64(number), 10)
	text, alloc_err := strings.concatenate({
		"set: input line exceeds maximum size of 4194304 bytes (line " if too_long else "invalid assignment at line ",
		n, ")" if too_long else "",
	}, a)
	if alloc_err != nil {
		owned := err
		fault.destroy(&owned)
		return fault.out_of_memory()
	}
	defer delete(text, a)
	return fault.wrap(err, text, a)
}

@(private)
store_assignments :: proc(h: ^Host, shared: bool, order: []string, values: map[string]string) -> fault.Error {
	a := context.allocator
	names, join_err := strings.join(order, ",", a)
	if join_err != nil do return fault.out_of_memory()
	defer delete(names, a)
	success, alloc_err := strings.concatenate({names, " set\n"}, a)
	if alloc_err != nil do return fault.out_of_memory()
	defer delete(success, a)

	lock: storage.Lock
	if err := mutation_lock(h, &lock); err.kind != .None do return err
	defer storage.release_lock(&lock)
	opened: Opened_Vault
	defer close_vault(&opened)
	if err := open_vault(h, &opened); err.kind != .None do return err
	ref := current_scope(h, shared)
	for key in order {
		if vault.put_secret(&opened.data, ref, key, values[key]) != nil do return fault.out_of_memory()
	}
	if err := save_vault(h, &opened); err.kind != .None do return err
	app.write_quiet(&h.rt.stdout, transmute([]byte)success)
	return {}
}

delete_secret :: proc(h: ^Host, o: Delete_Options) -> fault.Error {
	if o.all && len(o.operands) != 0 do return fault.fixed(1, "delete --all cannot be combined with a key", .Invalid)
	if !o.all && len(o.operands) != 1 do return fault.fixed(1, "delete requires a key or --all", .Invalid)
	key := "" if o.all else o.operands[0]
	ref := current_scope(h, o.shared)
	reader: input.Line_Reader
	defer input.line_reader_destroy(&reader)
	answers := input.answers(&h.rt.stdin, &reader)
	if o.all && o.yes {
		if err := verify_delete_password(h, &answers); err.kind != .None do return err
	}

	a := context.allocator
	preview_text, ae := strings.builder_make(a)
	if ae != nil do return fault.out_of_memory()
	defer strings.builder_destroy(&preview_text)
	list_end := 0
	{
		preview: Opened_Vault
		defer close_vault(&preview)
		if err := open_vault(h, &preview); err.kind != .None do return delete_load_error(err)
		if !o.all {
			if err := validate_env_key(key, a); err.kind != .None do return err
		}
		if err := check_delete(&preview.data, ref, key, o.all, false); err.kind != .None do return err
		if !o.yes {
			list_end, ae = render_delete_preview(&preview_text, &preview.data, ref, key, o.all)
			if ae != nil do return fault.out_of_memory()
		}
	}
	if !o.yes {
		if list_end != 0 {
			if err := app.write(&h.rt.stderr, preview_text.buf[:list_end]); err.kind != .None do return err
		}
		yes, err := input.confirm_answer(&answers, &h.rt.stderr, string(preview_text.buf[list_end:]))
		if err.kind != .None do return err
		if !yes {
			app.write_quiet(&h.rt.stdout, transmute([]byte)string("aborted\n"))
			return {}
		}
	}
	if o.all && !o.yes {
		if err := verify_delete_password(h, &answers); err.kind != .None do return err
	}

	lock: storage.Lock
	if err := mutation_lock(h, &lock); err.kind != .None do return err
	defer storage.release_lock(&lock)
	opened: Opened_Vault
	defer close_vault(&opened)
	if err := open_vault(h, &opened); err.kind != .None do return delete_load_error(err)
	if err := check_delete(&opened.data, ref, key, o.all, true); err.kind != .None do return err
	if o.all {
		vault.remove_scope(&opened.data, ref)
	} else {
		vault.remove_secret(&opened.data, ref, key)
	}
	if err := save_vault(h, &opened); err.kind != .None {
		fault.destroy(&err)
		return fault.fixed(13, "Failed to save vault.")
	}
	success := "deleted all\n" if o.all else "deleted\n"
	app.write_quiet(&h.rt.stdout, transmute([]byte)success)
	return {}
}

@(private)
delete_load_error :: proc(source: fault.Error) -> fault.Error {
	err := source
	fault.destroy(&err)
	return fault.fixed(13, "Failed to load vault.")
}

@(private)
verify_delete_password :: proc(h: ^Host, answers: ^input.Answers) -> fault.Error {
	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(vault.Dek))
	return fault.recode(verify_password(h, answers, &dek), 10)
}

@(private)
check_delete :: proc(data: ^vault.Vault_Data, ref: vault.Scope_Ref, key: string, all, recheck: bool) -> fault.Error {
	if all {
		scope := vault.find_scope(data, ref)
		if scope != nil && len(scope^) != 0 do return {}
		if recheck do return fault.fixed(1, "delete aborted: scope was emptied concurrently since confirmation, please retry")
		if ref.shared do return fault.fixed(1, "no secrets found in shared scope", .Not_Found)
		return fault.fixed(1, "no secrets found in current profile/path scope", .Not_Found)
	}
	if _, found := scope_value(data, ref, key); found do return {}
	err := fault.fixed(1, "secret not found", .Not_Found)
	if !ref.shared && key in data.shared {
		a := context.allocator
		q, qe := gostd.quote(key, a)
		if qe != nil do return fault.out_of_memory()
		defer delete(q, a)
		msg, ae := strings.concatenate({
			"secret not found in current profile/path scope; key ", q, " exists in shared scope (use --shared)",
		}, a)
		if ae != nil do return fault.out_of_memory()
		err = {kind = .Not_Found, code = 1, text = msg, allocator = a}
	}
	if recheck do return fault.wrap(err, "key no longer exists (deleted concurrently), delete aborted", context.allocator)
	return err
}

@(private)
render_delete_preview :: proc(out: ^strings.Builder, data: ^vault.Vault_Data, ref: vault.Scope_Ref, key: string, all: bool) -> (list_end: int, err: mem.Allocator_Error) {
	a := out.buf.allocator
	if !all {
		quoted := gostd.quote(key, a) or_return
		defer delete(quoted, a)
		return 0, append_text(out, "Delete key ", quoted, "? [y/N]: ")
	}
	entries := scope_view(vault.find_scope(data, ref), a) or_return
	defer delete(entries, a)
	title := scope_title(ref, a) or_return
	defer delete(title, a)
	append_text(out, "Delete target keys:\n") or_return
	for entry in entries {
		append_text(out, "- ", entry.key, "\n") or_return
	}
	buf: [32]byte
	end := len(out.buf)
	return end, append_text(out, "Delete all ", strconv.write_int(buf[:], i64(len(entries)), 10), " keys in ", title, "? [y/N]: ")
}
