#+vet explicit-allocators
package shell

import "core:mem"
import "core:slice"
import "core:strings"

import "../fault"
import "../gostd"
import "../process"
import "../secret"
import "../secrets"

Exec_Options :: struct { all: bool, env: string, cmd_args: []string }

exec :: proc(h: ^secrets.Host, o: Exec_Options) -> fault.Error {
	if len(o.cmd_args) == 0 do return fault.fixed(1, "exec requires command after flags", .Invalid)
	opened: secrets.Opened_Vault
	defer secrets.close_vault(&opened)
	if err := secrets.open_vault(h, &opened); err.kind != .None do return err
	child_memory: secret.Arena
	secret.arena_init(&child_memory, h.backing)
	defer secret.arena_destroy(&child_memory)
	private_a := secret.arena_allocator(&child_memory)
	entries, ee := secrets.merged_view(&opened.data, h.rt.opts.profile, h.rt.opts.path, private_a)
	if ee != nil do return fault.out_of_memory()
	selected, selection_err := select_exec(entries, o.all, o.env, private_a)
	if selection_err.kind != .None do return selection_err
	a := context.allocator
	for entry in selected {
		if err := secrets.validate_env_key(entry.key, a); err.kind != .None do return err
	}
	// Lookup uses the parent's PATH. Selected values are sent only in the child environment.
	path, lookup_err := process.look_path(o.cmd_args[0], h.rt.env.vars, a)
	if lookup_err.kind != .None do return lookup_err
	defer delete(path, a)
	env, env_err := process.child_env(h.rt.env.vars, selected, private_a)
	if env_err.kind != .None do return env_err
	child, start_err := process.start_child(path, o.cmd_args, env, private_a, a)
	if start_err.kind != .None do return start_err
	// The OS has consumed the environment. Avoid retaining plaintext for the child's lifetime.
	secret.arena_destroy(&child_memory)
	secrets.close_vault(&opened)
	status, wait_err := process.wait_child(child, a)
	if wait_err.kind != .None do return wait_err
	if status.code == 0 do return {}
	return {kind = .Other, code = status.code, text = status.text, allocator = a}
}

// Entries must be sorted by key. The result owns its slice and borrows keys and values from entries.
select_exec :: proc(entries: []secrets.Entry, all: bool, env_list: string, allocator: mem.Allocator) -> ([]process.Env_Pair, fault.Error) {
	request := gostd.trim_space(env_list)
	if all && request != "" do return nil, fault.fixed(1, "exec flags --all and --env cannot be combined", .Invalid)
	if !all && request == "" {
		return nil, fault.fixed(1, "exec requires secret selection: use --all or --env KEY[,KEY...]", .Invalid)
	}
	if all {
		selected, ae := make([]process.Env_Pair, len(entries), allocator)
		if ae != nil do return nil, fault.out_of_memory()
		for entry, i in entries do selected[i] = {entry.key, entry.value}
		return selected, {}
	}
	chosen := make([dynamic]process.Env_Pair, allocator) // safety: this overload only sets the allocator
	defer delete(chosen)
	seen := make(map[string]struct{}, allocator) // safety: this overload only sets the allocator
	defer delete(seen)
	for part in strings.split_iterator(&request, ",") {
		key := gostd.trim_space(part)
		if key == "" || key in seen do continue
		if err := secrets.validate_env_key(key, context.allocator); err.kind != .None do return nil, err
		at, found := find_exec_key(entries, key)
		if !found do return nil, exec_missing_key(key)
		if _, err := map_insert(&seen, key, {}); err != nil do return nil, fault.out_of_memory()
		if _, err := append(&chosen, process.Env_Pair{entries[at].key, entries[at].value}); err != nil do return nil, fault.out_of_memory()
	}
	if len(chosen) == 0 do return nil, fault.fixed(1, "exec --env resolved to no keys", .Invalid)
	slice.sort_by(chosen[:], proc(a, b: process.Env_Pair) -> bool { return a.key < b.key })
	pairs, ae := slice.clone(chosen[:], allocator)
	if ae != nil do return nil, fault.out_of_memory()
	return pairs, {}
}

@(private)
find_exec_key :: proc(entries: []secrets.Entry, key: string) -> (int, bool) {
	first, last := 0, len(entries)
	for first < last {
		middle := first + (last - first) / 2
		if entries[middle].key < key {
			first = middle + 1
		} else {
			last = middle
		}
	}
	return first, first < len(entries) && entries[first].key == key
}

@(private)
exec_missing_key :: proc(key: string) -> fault.Error {
	a := context.allocator
	quoted, qe := gostd.quote(key, a)
	if qe != nil do return fault.out_of_memory()
	defer delete(quoted, a)
	text, ae := strings.concatenate({"secret not found for --env key ", quoted}, a)
	if ae != nil do return fault.out_of_memory()
	return {kind = .Not_Found, code = 1, text = text, allocator = a}
}
