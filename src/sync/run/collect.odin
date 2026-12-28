package run

import "core:mem"
import "core:slice"
import sync ".."
import "../model"
import "../../app"
import "../../fault"
import "../../gostd"
import "../../vault"

// Values borrow data. Normalized path labels belong to the command allocator.
collect_local :: proc(data: ^vault.Vault_Data, f: ^model.Format, a: mem.Allocator) -> ([]sync.Local, fault.Error) {
	scope_count, entry_count := 1, len(data.shared)
	for _, paths in data.profiles {
		scope_count += len(paths)
		for _, values in paths do entry_count += len(values)
	}
	scopes, ae := make([]model.Scope, scope_count, a)
	if ae != nil do return nil, fault.out_of_memory()
	defer delete(scopes, a)
	entries, ee := make([]sync.Local, entry_count, a)
	if ee != nil do return nil, fault.out_of_memory()
	i, j := 0, 0
	for profile, paths in data.profiles {
		for path, values in paths {
			normalized, pe := gostd.clean_path(app.normalize_path_input(path), a)
			if pe != nil do return nil, fault.out_of_memory()
			if profile == "" || !gostd.is_abs_path(normalized) do return nil, fault.fixed(11, "A stored path scope is invalid for sync.")
			ref := model.Scope{profile, normalized, false}
			scopes[i] = ref
			i += 1
			for key, value in values {
				if key == sync.RESERVED_KEY do continue
				entries[j] = {ref, key, value}
				j += 1
			}
		}
	}
	scopes[i].shared = true
	for key, value in data.shared {
		if key == sync.RESERVED_KEY do continue
		entries[j] = {scopes[i], key, value}
		j += 1
	}
	if f.check_scopes != nil {
		slice.sort_by(scopes[:i], proc(l, r: model.Scope) -> bool {
			return l.profile < r.profile || (l.profile == r.profile && l.path < r.path)
		})
		if err := f.check_scopes(scopes, a); err.kind != .None do return nil, err
	}
	slice.sort_by(entries[:j], proc(l, r: sync.Local) -> bool {
		if l.scope.shared != r.scope.shared do return !l.scope.shared
		if l.scope.profile != r.scope.profile do return l.scope.profile < r.scope.profile
		if l.scope.path != r.scope.path do return l.scope.path < r.scope.path
		return l.key < r.key
	})
	return entries[:j], {}
}
