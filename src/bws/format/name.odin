package format

import "core:mem"
import "core:slice"
import "core:strings"
import "../../fault"
import "../../gostd"
import "../../sync/model"

MACHINE_ID_LEN :: 16
RESERVED_KEY :: "KINKO_BWS_ACCESS_TOKEN"

scope_hash :: proc(format: int, profile, scope, path: string) -> [8]u8 {
	hash, _ := checked_scope_hash(format, profile, scope, path)
	return hash
}

@(private)
checked_scope_hash :: proc(format: int, profile, scope, path: string) -> ([8]u8, mem.Allocator_Error) {
	tag := "kinko.scope.v2" if format == 2 else "kinko.scope.v1"
	if format == 1 && scope == model.SCOPE_PATH && profile != "" {
		trimmed := gostd.trim_space(path)
		if strings.has_prefix(trimmed, "-/") do trimmed = trimmed[1:]
		if gostd.is_abs_path(trimmed) {
			cleaned, err := gostd.clean_path(trimmed, context.temp_allocator)
			if err == nil {
				defer delete(cleaned, context.temp_allocator)
				return scope_hash_raw(tag, profile, scope, cleaned), nil
			}
			return scope_hash_raw(tag, profile, scope, path), err
		}
	}
	return scope_hash_raw(tag, profile, scope, path), nil
}

@(private)
scope_hash_raw :: proc(tag, profile, scope, path: string) -> [8]u8 {
	full := model.sha256_parts({tag, profile, scope, path})
	out: [8]u8
	copy(out[:], full[:8])
	return out
}

// The caller's arena owns the returned name. An empty name means allocation failed.
build_name :: proc(format: int, id: model.Identity, a: mem.Allocator) -> string {
	path := id.path
	if strings.has_prefix(path, "local:") do path = path[len("local:"):]
	if strings.has_prefix(path, "logical:") do path = path[len("logical:"):]
	tag := "kinko.scope.v2" if format == 2 else "kinko.scope.v1"
	hash := scope_hash_raw(tag, id.profile, id.scope, path)
	name, err := strings.concatenate({id.machine, "_", string(hash[:]), "_", id.key}, a)
	return name if err == nil else ""
}

@(private)
machine_name :: proc(machine, name: string) -> bool {
	return len(name) > len(machine) && strings.has_prefix(name, machine) && name[len(machine)] == '_'
}

// Both results borrow name.
parse_name :: proc(machine, name: string) -> (hash, key: string, ok: bool) {
	if !model.is_lower_hex(machine, MACHINE_ID_LEN) || !machine_name(machine, name) do return "", "", false
	tail := name[len(machine)+1:]
	if len(tail) < 10 || tail[8] != '_' || !model.is_lower_hex(tail[:8], 8) do return "", "", false
	for i in 9..<len(tail) {
		b := tail[i]
		if !((b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z') || b == '_' || (i > 9 && b >= '0' && b <= '9')) {
			return "", "", false
		}
	}
	return tail[:8], tail[9:], true
}

check_scopes :: proc(scopes: []model.Scope, a: mem.Allocator) -> fault.Error {
	return check_scopes_with_hash(scopes, a, scope_hash, work_for(a).scratch)
}

Scope_Hasher :: proc(int, string, string, string) -> [8]u8

check_scopes_with_hash :: proc(scopes: []model.Scope, a: mem.Allocator, hasher: Scope_Hasher, scratch: mem.Allocator) -> fault.Error {
	sorted, alloc_err := slice.clone(scopes, scratch)
	if alloc_err != nil do return fault.out_of_memory()
	defer delete(sorted, scratch)
	slice.sort_by(sorted, proc(l, r: model.Scope) -> bool {
		if l.shared != r.shared do return !l.shared
		if l.profile != r.profile do return l.profile < r.profile
		return l.path < r.path
	})
	seen, map_err := make(map[[8]u8]model.Scope, len(scopes), scratch)
	if map_err != nil do return fault.out_of_memory()
	defer {
		for _, scope in seen do delete(scope.path, scratch)
		delete(seen)
	}
	for raw in sorted {
		scope_name := model.SCOPE_SHARED if raw.shared else model.SCOPE_PATH
		scope, err := normalize_scope(raw, scratch)
		if err.kind != .None {
			if err.kind == .Out_Of_Memory do return err
			out := fault.fail(fault.EXIT_POLICY, "Invalid sync scope.", err.text, allocator = a)
			fault.destroy(&err)
			return out
		}
		owned_by_map := false
		defer if !owned_by_map do delete(scope.path, scratch)
		hash: [8]u8
		{
			context.temp_allocator = scratch
			if hasher == scope_hash {
				hash_err: mem.Allocator_Error
				hash, hash_err = checked_scope_hash(1, scope.profile, scope_name, scope.path)
				if hash_err != nil do return fault.out_of_memory()
			} else {
				hash = hasher(1, scope.profile, scope_name, scope.path)
			}
		}
		if prior, exists := seen[hash]; exists {
			if prior == scope do continue
			text := model.message(a, "Scope hash collision %s between %s and %s.", string(hash[:]), scope_ref(prior), scope_ref(scope))
			return fault.recode(text, 11)
		}
		if _, insert_err := map_insert(&seen, hash, scope); insert_err != nil do return fault.out_of_memory()
		owned_by_map = true
	}
	return {}
}

@(private)
scope_ref :: proc(s: model.Scope) -> string {
	if s.shared do return "shared"
	return scope_ref_text(s.profile, s.path)
}

@(private)
normalize_scope :: proc(raw: model.Scope, a: mem.Allocator) -> (model.Scope, fault.Error) {
	if raw.shared {
		if raw.profile != "" || raw.path != "" do return {}, fault.fixed(1, "shared scope must not include profile or path")
		return raw, {}
	}
	if raw.profile == "" do return {}, fault.fixed(1, "path scope profile is required")
	path := gostd.trim_space(raw.path)
	if strings.has_prefix(path, "-/") do path = path[1:]
	if path == "" do return {}, fault.fixed(1, "path scope path is required")
	if !gostd.is_abs_path(path) do return {}, fault.fixed(1, "path must be absolute")
	clean, err := gostd.clean_path(path, a)
	if err != nil do return {}, fault.out_of_memory()
	return {profile = raw.profile, path = clean}, {}
}
