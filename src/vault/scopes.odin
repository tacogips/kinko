package vault

import "core:mem"
import "core:strings"

Scope :: map[string]string
Profiles :: map[string]map[string]Scope
Vault_Data :: struct { profiles: Profiles, shared: Scope, allocator: mem.Allocator }
Config :: struct { values: map[string]string, allocator: mem.Allocator }
Scope_Ref :: struct { profile, path: string, shared: bool }

@(private)
destroy_scope :: proc(scope: ^Scope, a: mem.Allocator) {
	for key, value in scope^ {
		wipe_string(key)
		wipe_string(value)
		delete(key, a)
		delete(value, a)
	}
	delete(scope^)
	scope^ = nil
}

@(private)
destroy_paths :: proc(paths: ^map[string]Scope, a: mem.Allocator) {
	for key, scope in paths^ {
		owned := scope
		destroy_scope(&owned, a)
		wipe_string(key)
		delete(key, a)
	}
	delete(paths^)
	paths^ = nil
}

@(private)
destroy_profiles :: proc(profiles: ^Profiles, a: mem.Allocator) {
	for key, paths in profiles^ {
		owned := paths
		destroy_paths(&owned, a)
		wipe_string(key)
		delete(key, a)
	}
	delete(profiles^)
	profiles^ = nil
}

destroy_vault :: proc(data: ^Vault_Data) {
	destroy_profiles(&data.profiles, data.allocator)
	destroy_scope(&data.shared, data.allocator)
	data^ = {}
}

destroy_config :: proc(config: ^Config) {
	destroy_scope(&config.values, config.allocator)
	config^ = {}
}

@(private)
discard_text :: proc(text: string, a: mem.Allocator) {
	wipe_string(text)
	delete(text, a)
}

@(private)
reserve_entries :: proc(m: ^$M/map[string]$V, count: int, a: mem.Allocator) -> mem.Allocator_Error {
	// Map capacity is measured in buckets. Leave room for Odin's 75% load
	// factor so filling the object cannot grow the table near the end.
	entries := len(m^) + count
	capacity := entries + (entries+2)/3
	if m^ == nil {
		m^ = make(M, capacity, a) or_return
		return nil
	}
	return reserve(m, capacity)
}

@(private)
owned_entry :: proc(m: ^$M/map[string]$V, key: string, a: mem.Allocator) -> (entry: ^V, err: mem.Allocator_Error) {
	if _, found := m^[key]; found do return &m^[key], nil
	owned := strings.clone(key, a) or_return
	ok := false
	defer { if !ok { discard_text(owned, a) } }
	if m^ == nil {
		local := make(M, 1, a) or_return
		_, slot, _, ae := map_entry(&local, owned)
		if ae != nil {
			delete(local)
			return nil, ae
		}
		m^ = local
		ok = true
		return slot, nil
	}
	_, slot, _, ae := map_entry(m, owned)
	if ae != nil do return nil, ae
	ok = true
	return slot, nil
}

@(private)
take_entry :: proc(m: ^$M/map[string]$V, key: string, a: mem.Allocator) -> (V, bool) {
	if _, found := m^[key]; !found do return {}, false
	stored, value := delete_key(m, key)
	discard_text(stored, a)
	return value, true
}

@(private)
put_value :: proc(m: ^Scope, key, value: string, a: mem.Allocator) -> mem.Allocator_Error {
	owned := strings.clone(value, a) or_return
	slot, ae := owned_entry(m, key, a)
	if ae != nil {
		discard_text(owned, a)
		return ae
	}
	discard_text(slot^, a)
	slot^ = owned
	return nil
}

find_scope :: proc(data: ^Vault_Data, ref: Scope_Ref) -> ^Scope {
	if ref.shared {
		return &data.shared if data.shared != nil else nil
	}
	paths, present := data.profiles[ref.profile]
	if !present do return nil
	if _, found := paths[ref.path]; !found do return nil
	return &paths[ref.path]
}

@(private)
install_scope :: proc(data: ^Vault_Data, ref: Scope_Ref, scope: Scope) -> (result: ^Scope, err: mem.Allocator_Error) {
	if ref.shared {
		data.shared = scope
		return &data.shared, nil
	}
	a := data.allocator
	if _, found := data.profiles[ref.profile]; found {
		paths := &data.profiles[ref.profile]
		slot := owned_entry(paths, ref.path, a) or_return
		slot^ = scope
		return slot, nil
	}
	paths: map[string]Scope
	slot := owned_entry(&paths, ref.path, a) or_return
	profile, ae := owned_entry(&data.profiles, ref.profile, a)
	if ae != nil {
		destroy_paths(&paths, a)
		return nil, ae
	}
	slot^ = scope
	profile^ = paths
	return slot, nil
}

ensure_scope :: proc(data: ^Vault_Data, ref: Scope_Ref) -> (scope: ^Scope, err: mem.Allocator_Error) {
	if slot := find_scope(data, ref); slot != nil do return slot, nil
	created := make(Scope, 1, data.allocator) or_return
	slot, ae := install_scope(data, ref, created)
	if ae != nil {
		delete(created)
		return nil, ae
	}
	return slot, nil
}

put_secret :: proc(data: ^Vault_Data, ref: Scope_Ref, key, value: string) -> mem.Allocator_Error {
	a := data.allocator
	if slot := find_scope(data, ref); slot != nil do return put_value(slot, key, value, a)
	created: Scope
	put_value(&created, key, value, a) or_return
	_, ae := install_scope(data, ref, created)
	if ae != nil do destroy_scope(&created, a)
	return ae
}

remove_secret :: proc(data: ^Vault_Data, ref: Scope_Ref, key: string) -> bool {
	slot := find_scope(data, ref)
	if slot == nil do return false
	value, found := take_entry(slot, key, data.allocator)
	if found do discard_text(value, data.allocator)
	return found
}

remove_scope :: proc(data: ^Vault_Data, ref: Scope_Ref) -> bool {
	if ref.shared {
		removed := len(data.shared) != 0
		destroy_scope(&data.shared, data.allocator)
		return removed
	}
	if _, found := data.profiles[ref.profile]; !found do return false
	paths := &data.profiles[ref.profile]
	scope, removed := take_entry(paths, ref.path, data.allocator)
	if removed do destroy_scope(&scope, data.allocator)
	return removed
}

remove_profile :: proc(data: ^Vault_Data, profile: string) -> bool {
	paths, removed := take_entry(&data.profiles, profile, data.allocator)
	if removed do destroy_paths(&paths, data.allocator)
	return removed
}

put_config :: proc(config: ^Config, key, value: string) -> mem.Allocator_Error {
	return put_value(&config.values, key, value, config.allocator)
}

remove_config :: proc(config: ^Config, key: string) -> bool {
	value, removed := take_entry(&config.values, key, config.allocator)
	if removed do discard_text(value, config.allocator)
	return removed
}
