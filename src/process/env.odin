package process

import "core:mem"
import "core:slice"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"

import "../fault"

@(private)
env_name :: proc(entry: string) -> (name: string, assignment: bool) {
	n := strings.index_byte(entry, '=')
	if n == 0 {
		// Drive working directories have names such as =C:.
		n = 1 + strings.index_byte(entry[1:], '=')
	}
	if n < 0 do return "", false
	return entry[:n], true
}

@(private)
lower_equal :: proc(a, b: string) -> bool {
	left, right := a, b
	for len(left) > 0 && len(right) > 0 {
		l, ln := utf8.decode_rune_in_string(left)
		r, rn := utf8.decode_rune_in_string(right)
		if unicode.to_lower(l) != unicode.to_lower(r) do return false
		left = left[ln:]
		right = right[rn:]
	}
	return len(left) == len(right)
}

@(private)
names_equal :: proc(a, b: string, windows: bool) -> bool {
	return lower_equal(a, b) if windows else a == b
}

// Borrows the value from inherited. An empty value can still be present.
@(private)
env_value :: proc(inherited: []string, key: string, windows: bool) -> (string, bool) {
	for entry in inherited {
		name, assigned := env_name(entry)
		if assigned && names_equal(name, key, windows) do return entry[len(name) + 1:], true
	}
	return "", false
}

@(private)
Env_Entry :: struct {
	key, entry, value: string,
	selected: bool,
}

// Store the folded name in the unused part of the shared Windows name buffer.
@(private)
fold_env_name :: proc(name: string, space: ^[]byte) -> string {
	remaining := name
	written := 0
	for len(remaining) > 0 {
		r, n := utf8.decode_rune_in_string(remaining)
		encoded, length := utf8.encode_rune(unicode.to_lower(r))
		copy(space^[written:written + length], encoded[:length])
		written += length
		remaining = remaining[n:]
	}
	folded := string(space^[:written])
	space^ = space^[written:]
	return folded
}

@(private)
env_key_less :: proc(a, b: Env_Entry) -> bool { return a.key < b.key }

// Returns a slice and strings owned by secret. Inputs remain borrowed.
merge_env :: proc(inherited: []string, selected: []Env_Pair, windows: bool, secret: mem.Allocator) -> ([]string, fault.Error) {
	name_bytes := 0
	for entry in inherited {
		if has_nul(entry) do return nil, fault.fixed(1, "exec: environment variable contains NUL", .Invalid)
		if windows {
			key, _ := env_name(entry)
			if len(key) > max(int) / 3 - name_bytes do return nil, fault.out_of_memory()
			name_bytes += len(key)
		}
	}
	for pair in selected {
		if has_nul(pair.key) || has_nul(pair.value) do return nil, fault.fixed(1, "exec: environment variable contains NUL", .Invalid)
		if windows {
			if len(pair.key) > max(int) / 3 - name_bytes do return nil, fault.out_of_memory()
			name_bytes += len(pair.key)
		}
	}
	if len(inherited) >= max(int) - len(selected) do return nil, fault.out_of_memory()
	count := len(inherited) + len(selected)
	entries, entries_err := make([]Env_Entry, count + 1, secret)
	if entries_err != nil do return nil, fault.out_of_memory()
	defer delete(entries, secret)
	folded_space: []byte
	if windows && name_bytes > 0 {
		// U+FFFD can expand each invalid UTF-8 byte to three bytes.
		folded, fold_err := make([]byte, 3 * name_bytes, secret)
		if fold_err != nil do return nil, fault.out_of_memory()
		folded_space = folded
	}
	defer {
		wipe(folded_space)
		delete(folded_space, secret)
	}
	unused := folded_space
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
		if windows do key = fold_env_name(key, &unused)
		_, _, inserted, err := map_entry(&seen, key)
		if err != nil do return nil, fault.out_of_memory()
		additions[i].selected = inserted
		kept += int(inserted)
	}
	for entry, i in inherited {
		if entry == "" do continue
		key, assigned := env_name(entry)
		if assigned {
			if windows do key = fold_env_name(key, &unused)
			_, _, inserted, err := map_entry(&seen, key)
			if err != nil do return nil, fault.out_of_memory()
			if !inserted do continue
		}
		entries[i].entry = entry
		kept += 1
	}
	if windows && !("systemroot" in seen) {
		entries[count] = {entry = "SYSTEMROOT="}
		count += 1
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
	for item in entries[:count] {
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
	return merge_env(inherited, selected, ODIN_OS == .Windows, secret)
}
