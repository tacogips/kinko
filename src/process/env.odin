package process

import "core:mem"
import "core:slice"
import "core:strings"

import "../fault"

@(private)
env_name :: proc(entry: string) -> (name: string, assignment: bool) {
	n := strings.index_byte(entry, '=')
	if n == 0 {
		// Go permits a leading '=' in an environment name.
		n = 1 + strings.index_byte(entry[1:], '=')
	}
	if n < 0 do return "", false
	return entry[:n], true
}

// Borrows the value from inherited. An empty value can still be present.
@(private)
env_value :: proc(inherited: []string, key: string) -> (string, bool) {
	for entry in inherited {
		name, assigned := env_name(entry)
		if assigned && name == key do return entry[len(name) + 1:], true
	}
	return "", false
}

@(private)
Env_Entry :: struct {
	key, entry, value: string,
	selected: bool,
}

@(private)
env_key_less :: proc(a, b: Env_Entry) -> bool { return a.key < b.key }

// Returns a slice and strings owned by secret. Inputs remain borrowed.
merge_env :: proc(inherited: []string, selected: []Env_Pair, secret: mem.Allocator) -> ([]string, fault.Error) {
	for entry in inherited {
		if has_nul(entry) do return nil, fault.fixed(1, "exec: environment variable contains NUL", .Invalid)
	}
	for pair in selected {
		if has_nul(pair.key) || has_nul(pair.value) do return nil, fault.fixed(1, "exec: environment variable contains NUL", .Invalid)
	}
	if len(inherited) > max(int) - len(selected) do return nil, fault.out_of_memory()
	count := len(inherited) + len(selected)
	entries, entries_err := make([]Env_Entry, count, secret)
	if entries_err != nil do return nil, fault.out_of_memory()
	defer delete(entries, secret)
	seen, map_err := make(map[string]struct{}, count, secret)
	if map_err != nil do return nil, fault.out_of_memory()
	defer delete(seen)

	additions := entries[len(inherited):count]
	for pair, i in selected {
		additions[i] = {key = pair.key, value = pair.value, selected = true}
	}
	if !slice.is_sorted_by(additions, env_key_less) do slice.stable_sort_by(additions, env_key_less)

	// The last selected assignment in sorted order wins. Then keep the
	// first inherited assignment for any name the selected entries did not set.
	kept := 0
	for i := len(additions) - 1; i >= 0; i -= 1 {
		key := additions[i].key
		_, _, inserted, err := map_entry(&seen, key)
		if err != nil do return nil, fault.out_of_memory()
		additions[i].selected = inserted
		kept += int(inserted)
	}
	for entry, i in inherited {
		if entry == "" do continue
		key, assigned := env_name(entry)
		if assigned {
			_, _, inserted, err := map_entry(&seen, key)
			if err != nil do return nil, fault.out_of_memory()
			if !inserted do continue
		}
		entries[i].entry = entry
		kept += 1
	}
	out, err := make([]string, kept, secret)
	if err != nil do return nil, fault.out_of_memory()
	written := 0
	published := false
	defer if !published {
		for entry in out[:written] {
			wipe(transmute([]byte)entry)
			delete(entry, secret)
		}
		delete(out, secret)
	}
	for item in entries {
		entry: string
		if item.selected {
			entry, err = strings.concatenate({item.key, "=", item.value}, secret)
		} else if item.entry != "" {
			entry, err = strings.clone(item.entry, secret)
		} else {
			continue
		}
		if err != nil do return nil, fault.out_of_memory()
		out[written] = entry
		written += 1
	}
	published = true
	return out, {}
}

child_env :: proc(inherited: []string, selected: []Env_Pair, secret: mem.Allocator) -> ([]string, fault.Error) {
	return merge_env(inherited, selected, secret)
}
