package kinko_sync

import "core:mem"
import "core:slice"
import "core:strings"
import "../fault"
import "../gostd"
import "kernel"
import "model"

RESERVED_KEY :: "KINKO_BWS_ACCESS_TOKEN"
Shared_Mode :: kernel.Shared

Selector_Options :: struct {
	include_profiles, include_paths, include_keys, exclude_profiles, exclude_paths, exclude_keys: []string,
	shared: string,
}

Selector :: struct {
	include_profiles, include_paths, include_keys, exclude_profiles, exclude_paths, exclude_keys: []string,
	mode: Shared_Mode,
	digest: model.Digest,
	is_default: bool,
}

make_selector :: proc(o: Selector_Options, a: mem.Allocator) -> (Selector, fault.Error) {
	s: Selector
	switch o.shared {
	case "", "include": s.mode = .Include
	case "exclude": s.mode = .Exclude
	case "only": s.mode = .Only
	case: return {}, model.quoted_error("unsupported shared selection mode %s", o.shared, a)
	}
	options := [?]struct { input: []string, result: ^[]string, prefix: string, dimension: Dimension }{
		{o.include_profiles, &s.include_profiles, "normalize included profiles", .Profile},
		{o.exclude_profiles, &s.exclude_profiles, "normalize excluded profiles", .Profile},
		{o.include_keys, &s.include_keys, "normalize included keys", .Key},
		{o.exclude_keys, &s.exclude_keys, "normalize excluded keys", .Key},
		{o.include_paths, &s.include_paths, "normalize included paths", .Path},
		{o.exclude_paths, &s.exclude_paths, "normalize excluded paths", .Path},
	}
	s.is_default = s.mode == .Include
	for option in options {
		result, err := normalize_values(option.input, option.dimension, a)
		if err.kind != .None do return {}, fault.wrap(err, option.prefix, a)
		option.result^ = result
		s.is_default = s.is_default && len(result) == 0
	}
	hash: model.Hash_Out
	out := model.hash_output(&hash)
	gostd.json_append_raw(&out, "{")
	fields := [?]struct { name: string, values: []string }{
		{"include_profiles", s.include_profiles}, {"include_paths", s.include_paths}, {"include_keys", s.include_keys},
		{"exclude_profiles", s.exclude_profiles}, {"exclude_paths", s.exclude_paths}, {"exclude_keys", s.exclude_keys},
	}
	for field in fields {
		if len(field.values) == 0 do continue
		model.put_field(&out, field.name)
		gostd.json_append_raw(&out, "[")
		for value, i in field.values {
			if i != 0 do gostd.json_append_raw(&out, ",")
			model.put_json_string(&out, value)
		}
		gostd.json_append_raw(&out, "],")
	}
	model.put_field(&out, "shared")
	modes := [?]string{"include", "exclude", "only"}
	model.put_json_string(&out, modes[s.mode])
	gostd.json_append_raw(&out, "}")
	s.digest = model.hash_result(&hash)
	return s, {}
}

@(private)
Dimension :: enum { Profile, Key, Path }

@(private)
normalize_values :: proc(values: []string, d: Dimension, a: mem.Allocator) -> ([]string, fault.Error) {
	for value in values {
		if d == .Path {
			if err := model.check_path_selector(value, a); err.kind != .None do return nil, err
			continue
		}
		if value == "" || strings.contains(value, "\x00") do return nil, fault.fixed(1, "selector value is empty or contains NUL")
		if strings.has_prefix(value, "glob:") {
			pattern := value[len("glob:"):]
			if pattern == "" || strings.contains(pattern, "/") do return nil, fault.fixed(1, "glob pattern is empty or contains a path separator")
			if _, bad := glob_match(pattern, ""); bad do return nil, model.quoted_error("malformed glob %s: syntax error in pattern", pattern, a)
		} else if d == .Key {
			if err := model.check_key(value, a); err.kind != .None do return nil, model.quoted_wrap(err, "invalid exact key %s", value, a)
		}
	}
	sorted, alloc_err := slice.clone(values, a)
	if alloc_err != nil do return nil, fault.out_of_memory()
	count := 0
	slice.sort(sorted)
	for value in sorted {
		if count > 0 && sorted[count-1] == value do continue
		cloned, err := strings.clone(value, a)
		if err != nil do return nil, fault.out_of_memory()
		sorted[count] = cloned
		count += 1
	}
	return sorted[:count], {}
}

@(private)
matches :: proc(patterns: []string, text: string) -> bool {
	for pattern in patterns {
		if pattern == text && !strings.has_prefix(pattern, "glob:") do return true
		if strings.has_prefix(pattern, "glob:") {
			if yes, _ := glob_match(pattern[len("glob:"):], text); yes do return true
		}
	}
	return false
}

@(private)
has_exact :: proc(values: []string, text: string) -> bool {
	for value in values {
		if value == text do return true
	}
	return false
}

includes :: proc(s: ^Selector, id: model.Identity) -> bool {
	m := kernel.Match{
		shared = id.scope == model.SCOPE_SHARED, reserved = id.key == RESERVED_KEY,
		keys = len(s.include_keys) != 0, key_in = matches(s.include_keys, id.key), key_out = matches(s.exclude_keys, id.key),
	}
	if !m.shared {
		m.profiles = len(s.include_profiles) != 0
		m.profile_in = matches(s.include_profiles, id.profile)
		m.profile_out = matches(s.exclude_profiles, id.profile)
		m.paths = len(s.include_paths) != 0
		m.path_in = has_exact(s.include_paths, id.path)
		m.path_out = has_exact(s.exclude_paths, id.path)
	}
	return kernel.selected(s.mode, m)
}

select :: proc(s: ^Selector, ids: []model.Identity, a: mem.Allocator) -> ([]bool, fault.Error) {
	for id in ids {
		if err := model.check_identity(id, a); err.kind != .None do return nil, fault.wrap(err, "invalid sync identity", a)
	}
	out, alloc_err := make([]bool, len(ids), a)
	if alloc_err != nil do return nil, fault.out_of_memory()
	for id, i in ids do out[i] = includes(s, id)
	return out, {}
}
