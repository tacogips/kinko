#+vet explicit-allocators
package secrets

import "core:crypto"
import "core:mem"
import "core:slice"

import "../app"
import "../fault"
import "../secret"
import "../session"
import "../storage"
import "../vault"

Host :: struct {
	rt: ^app.Runtime,
	env: ^session.Env,
	path_explicit, profile_explicit: bool,
	backing: mem.Allocator,
}

Entry :: struct { key, value: string }

// The caller owns the slice. Entries borrow the scope until mutation or destruction.
scope_view :: proc(scope: ^vault.Scope, allocator: mem.Allocator) -> (result: []Entry, err: mem.Allocator_Error) {
	if scope == nil || len(scope^) == 0 do return nil, nil
	entries := make([]Entry, len(scope^), allocator) or_return
	i := 0
	for key, value in scope^ {
		entries[i] = {key, value}
		i += 1
	}
	slice.sort_by(entries, entry_less)
	return entries, nil
}

@(private)
entry_less :: proc(a, b: Entry) -> bool { return a.key < b.key }

// The caller owns the slice. Entries borrow data until mutation or destruction.
merged_view :: proc(data: ^vault.Vault_Data, profile, path: string, allocator: mem.Allocator) -> (result: []Entry, err: mem.Allocator_Error) {
	local: vault.Scope
	if scope := vault.find_scope(data, {profile, path, false}); scope != nil do local = scope^
	count := len(local)
	for key in data.shared {
		if key not_in local do count += 1
	}
	if count == 0 do return nil, nil
	entries := make([]Entry, count, allocator) or_return
	i := 0
	for key, value in local {
		entries[i] = {key, value}
		i += 1
	}
	for key, value in data.shared {
		if key in local do continue
		entries[i] = {key, value}
		i += 1
	}
	slice.sort_by(entries, entry_less)
	return entries, nil
}

// The result borrows data until mutation or destruction.
lookup :: proc(data: ^vault.Vault_Data, profile, path, key: string) -> (value: string, found: bool) {
	if scope := vault.find_scope(data, {profile, path, false}); scope != nil {
		if local_value, exists := scope^[key]; exists do return local_value, true
	}
	return data.shared[key]
}

// The caller owns the slice. Names borrow data until mutation or destruction.
stored_profiles :: proc(data: ^vault.Vault_Data, allocator: mem.Allocator) -> (result: []string, err: mem.Allocator_Error) {
	return sorted_keys(data.profiles, allocator)
}

@(private)
sorted_keys :: proc(values: $M/map[string]$V, allocator: mem.Allocator) -> (result: []string, err: mem.Allocator_Error) {
	names := make([]string, len(values), allocator) or_return
	i := 0
	for key in values {
		names[i] = key
		i += 1
	}
	slice.sort(names)
	return names, nil
}

current_scope :: proc(h: ^Host, shared := false) -> vault.Scope_Ref {
	return {h.rt.opts.profile, h.rt.opts.path, shared}
}

// Keep at a fixed address while open. Vault data owns its keys and values.
// The arena is for command scratch, such as prune's report.
Opened_Vault :: struct {
	data: vault.Vault_Data,
	dek: vault.Dek,
	arena: secret.Arena,
}

// The caller registers close_vault before calling, including on failure.
open_vault :: proc(h: ^Host, opened: ^Opened_Vault) -> fault.Error {
	if _, err := session.load_dek(h.env, h.rt.opts.data_dir, &opened.dek); err.kind != .None {
		return fault.recode(err, 1)
	}
	return load_vault(h, opened)
}

@(private)
load_vault :: proc(h: ^Host, opened: ^Opened_Vault) -> fault.Error {
	secret.arena_init(&opened.arena, h.backing)
	// The codec wipes the decrypted buffer and owned secret strings before
	// freeing them. Use reclaimable backing so scratch is released here.
	data, err := vault.load_vault(h.env.sys, h.rt.opts.data_dir, &opened.dek, h.backing)
	if err.kind != .None do return command_error(err)
	opened.data = data
	return {}
}

close_vault :: proc(opened: ^Opened_Vault) {
	vault.destroy_vault(&opened.data)
	crypto.zero_explicit(&opened.dek, size_of(vault.Dek))
	secret.arena_destroy(&opened.arena)
}

save_vault :: proc(h: ^Host, opened: ^Opened_Vault) -> fault.Error {
	// The codec wipes serialization plaintext before releasing it.
	_, err := vault.save_vault(h.env.sys, h.rt.opts.data_dir, &opened.dek, &opened.data, h.backing)
	return command_error(err)
}

// Move a diagnostic out of a short-lived allocator.
command_error :: proc(source: fault.Error) -> fault.Error {
	err := source
	defer fault.destroy(&err)
	if err.allocator.procedure == nil {
		return {kind = err.kind, code = err.code, text = err.text, cause = err.cause}
	}
	return fault.fail(err.code, err.text, err.cause, err.kind, context.allocator)
}

acquire_lock :: proc(h: ^Host, lock: ^storage.Lock) -> fault.Error {
	return storage.acquire_mutation_lock(h.env.sys, h.rt.opts.data_dir, lock, context.allocator)
}

@(private)
mutation_lock :: proc(h: ^Host, lock: ^storage.Lock) -> fault.Error {
	err := acquire_lock(h, lock)
	if err.kind == .None do return {}
	fault.destroy(&err)
	return fault.fixed(12, "Vault mutation in progress.", .Lock_Conflict)
}
