#+vet explicit-allocators
package secrets

import "core:strings"

import "../app"
import "../fault"
import "../gostd"
import "../storage"
import "../vault"

Direction :: enum u8 { Local_To_Local, Local_To_Shared, Shared_To_Local }
Copy_Options :: struct { direction: Direction, key, from_path: string, overwrite: bool }

@(private)
transfer_scopes :: proc(h: ^Host, direction: Direction, from_path := "") -> (source, target: vault.Scope_Ref) {
	local := current_scope(h)
	shared := current_scope(h, true)
	switch direction {
	case .Local_To_Local: return {local.profile, from_path, false}, local
	case .Local_To_Shared: return local, shared
	case .Shared_To_Local: return shared, local
	}
	return {}, {}
}

@(private)
transfer_missing :: proc() -> fault.Error {
	return fault.fixed(1, "secret not found in source scope", .Not_Found)
}

@(private)
transfer_conflict :: proc() -> fault.Error {
	return fault.fixed(1, "destination secret already exists (use --overwrite)", .Exist)
}

copy :: proc(h: ^Host, o: Copy_Options) -> fault.Error {
	if o.key == "" do return fault.fixed(1, "copy requires a key or *", .Invalid)
	allocator := context.allocator
	if o.key != "*" {
		if err := validate_env_key(o.key, allocator); err.kind != .None do return err
	}
	from_path: string
	defer delete(from_path, allocator)
	if o.direction == .Local_To_Local {
		if gostd.trim_space(o.from_path) == "" do return fault.fixed(1, "copy local-to-local requires --from-path", .Invalid)
		path := app.normalize_path_input(o.from_path)
		if !gostd.is_abs_path(path) && h.rt.env.cwd_err != "" {
			return fault.wrap(fault.fail(1, h.rt.env.cwd_err, allocator = allocator), "resolve --from-path", allocator)
		}
		absolute_err: gostd.Abs_Error
		from_path, absolute_err = gostd.abs_path(h.rt.env.cwd, path, allocator)
		if absolute_err == .Out_Of_Memory do return fault.out_of_memory()
		if absolute_err != .None do return fault.fixed(1, "resolve --from-path: invalid argument", .Invalid)
	} else if o.from_path != "" {
		return fault.fixed(1, "copy --from-path is only valid with local-to-local", .Invalid)
	}

	lock: storage.Lock
	if err := mutation_lock(h, &lock); err.kind != .None do return err
	defer storage.release_lock(&lock)
	opened: Opened_Vault
	defer close_vault(&opened)
	if err := open_vault(h, &opened); err.kind != .None do return err
	source, target := transfer_scopes(h, o.direction, from_path)
	if o.direction == .Local_To_Local && source.path == target.path {
		return fault.fixed(1, "copy local-to-local source and destination paths must differ", .Invalid)
	}
	one: [1]Entry
	entries: []Entry
	if o.key == "*" {
		selection_err: fault.Error
		entries, selection_err = copy_all_entries(&opened.data, source)
		if selection_err.kind != .None do return selection_err
	} else {
		value, found := scope_value(&opened.data, source, o.key)
		if !found do return transfer_missing()
		one[0] = {o.key, value}
		entries = one[:]
	}
	defer if o.key == "*" do delete(entries, allocator)
	if !o.overwrite {
		if err := check_copy_conflicts(&opened.data, target, entries); err.kind != .None do return err
	}

	success, alloc_err := strings.builder_make(allocator)
	if alloc_err != nil do return fault.out_of_memory()
	defer strings.builder_destroy(&success)
	if append_key_list(&success, entries) != nil do return fault.out_of_memory()
	from, from_err := scope_title(source, allocator)
	if from_err != nil do return fault.out_of_memory()
	defer delete(from, allocator)
	to, to_err := scope_title(target, allocator)
	if to_err != nil do return fault.out_of_memory()
	defer delete(to, allocator)
	if append_text(&success, " copied from ", from, " to ", to, "\n") != nil do return fault.out_of_memory()

	for entry in entries {
		if vault.put_secret(&opened.data, target, entry.key, entry.value) != nil do return fault.out_of_memory()
	}
	if err := save_vault(h, &opened); err.kind != .None do return err
	return app.write(&h.rt.stdout, success.buf[:])
}

@(private)
copy_all_entries :: proc(data: ^vault.Vault_Data, source: vault.Scope_Ref) -> ([]Entry, fault.Error) {
	entries, err := scope_view(vault.find_scope(data, source), context.allocator)
	if err != nil do return nil, fault.out_of_memory()
	if len(entries) == 0 do return nil, fault.fixed(1, "no secrets found in source scope", .Not_Found)
	return entries, {}
}

@(private)
check_copy_conflicts :: proc(data: ^vault.Vault_Data, target: vault.Scope_Ref, entries: []Entry) -> fault.Error {
	allocator := context.allocator
	conflicts, err := strings.builder_make(allocator)
	if err != nil do return fault.out_of_memory()
	defer strings.builder_destroy(&conflicts)
	count := 0
	for entry in entries {
		if _, exists := scope_value(data, target, entry.key); !exists do continue
		if count > 0 && append_text(&conflicts, ",") != nil do return fault.out_of_memory()
		if append_text(&conflicts, entry.key) != nil do return fault.out_of_memory()
		count += 1
	}
	if count == 0 do return {}
	if count == 1 do return transfer_conflict()
	message, alloc_err := strings.concatenate({"destination secrets already exist: ", strings.to_string(conflicts), " (use --overwrite)"}, allocator)
	if alloc_err != nil do return fault.out_of_memory()
	return {kind = .Exist, code = 1, text = message, allocator = allocator}
}
