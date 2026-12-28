package kinko_sync

import "core:mem"
import "core:strings"
import "../fault"
import "../gostd"
import "model"

Local :: struct { scope: model.Scope, key, value: string }

@(private)
Path_Destination :: struct { profile, path, key: string }

// The path borrows id for physical identities and is owned for logical ones.
@(private)
path_destination :: proc(id: model.Identity, maps: []model.Path_Map, a: mem.Allocator) -> (Path_Destination, bool, fault.Error) {
	if strings.has_prefix(id.path, "logical:") {
		path, err := mapped_local(id.path[len("logical:"):], maps, a)
		return {id.profile, path, id.key}, true, err
	}
	return {id.profile, id.path[len("local:"):], id.key}, false, {}
}

@(private)
check_destinations :: proc(rows: map[model.Digest]Observation, selected: []model.Digest, s: ^Selector, c: ^model.Context, a: mem.Allocator) -> fault.Error {
	// Within the active context, physical identities alone are already unique.
	if len(c.path_maps) == 0 do return {}
	Destination_Row :: struct { id: model.Digest, owned: bool }
	destinations, alloc_err := make(map[Path_Destination]Destination_Row, len(selected), a)
	if alloc_err != nil do return fault.out_of_memory()
	defer {
		for dest, row in destinations {
			if row.owned do delete(dest.path, a)
		}
		delete(destinations)
	}
	for id in selected {
		identity := rows[id].id
		if !active_path(identity, c) do continue
		dest, owned, err := path_destination(identity, c.path_maps, a)
		if err.kind != .None do return err
		if dest.path == "" do continue
		if previous, exists := destinations[dest]; exists {
			if owned do delete(dest.path, a)
			return destination_error(rows[previous.id].id, identity, a)
		}
		if _, err := map_insert(&destinations, dest, {id, owned}); err != nil {
			if owned do delete(dest.path, a)
			return fault.out_of_memory()
		}
	}
	if len(destinations) == 0 || len(selected) == len(rows) do return {}
	// An excluded identity can still occupy a destination of a selected row.
	// Keep the lowest colliding entry ID to make the diagnostic deterministic.
	first, other: model.Digest
	for id, row in rows {
		if !active_path(row.id, c) || includes(s, row.id) do continue
		dest, owned, err := path_destination(row.id, c.path_maps, a)
		if err.kind != .None do return err
		defer if owned do delete(dest.path, a)
		if previous, exists := destinations[dest]; exists && (other == {} || model.digest_less(id, other)) {
			first, other = previous.id, id
		}
	}
	if other != {} do return destination_error(rows[first].id, rows[other].id, a)
	return {}
}

@(private)
active_path :: proc(id: model.Identity, c: ^model.Context) -> bool {
	return id.scope == model.SCOPE_PATH && id.provider == c.boundary.identity && id.realm == c.boundary.realm && id.machine == c.machine
}

@(private)
destination_error :: proc(first, second: model.Identity, a: mem.Allocator) -> fault.Error {
	return model.message(a, "sync paths %q and %q map to the same local destination for profile %q and key %q",
		first.path, second.path, first.profile, first.key)
}

local_scope_of :: proc(id: model.Identity, maps: []model.Path_Map, a: mem.Allocator) -> (model.Scope, fault.Error) {
	if err := model.check_identity(id, a); err.kind != .None do return {}, err
	if id.scope == model.SCOPE_SHARED do return {shared = true}, {}
	if strings.has_prefix(id.path, "logical:") {
		if len(maps) == 0 do return {}, fault.fixed(1, "logical sync path has no materialization mapping")
		path, err := to_local(id.path[len("logical:"):], maps, a)
		if err.kind != .None do return {}, err
		return {profile = id.profile, path = path}, {}
	}
	return {profile = id.profile, path = id.path[len("local:"):]}, {}
}

@(private)
local_identity :: proc(entry: Local, c: ^model.Context, a: mem.Allocator) -> (model.Identity, fault.Error) {
	id := model.Identity{key = entry.key, profile = entry.scope.profile}
	if c != nil {
		id.provider, id.realm, id.machine = c.boundary.identity, c.boundary.realm, c.machine
	}
	if entry.scope.shared {
		if entry.scope.profile != "" || entry.scope.path != "" do return {}, fault.fixed(1, "shared scope must not include profile or path")
		id.scope = model.SCOPE_SHARED
	} else {
		id.scope = model.SCOPE_PATH
		if entry.scope.profile == "" do return {}, fault.fixed(1, "path scope profile is required")
		path := gostd.trim_space(entry.scope.path)
		if strings.has_prefix(path, "-/") do path = path[1:]
		if path == "" do return {}, fault.fixed(1, "path scope path is required")
		clean, alloc_err := gostd.clean_path(path, a)
		if alloc_err != nil do return {}, fault.out_of_memory()
		defer delete(clean, a)
		if c != nil && len(c.path_maps) > 0 {
			if err := model.check_local(clean, a); err.kind != .None do return {}, fault.wrap(err, "local path is invalid", a)
			logical, err := mapped_logical(clean, c.path_maps, a)
			if err.kind != .None do return {}, err
			defer delete(logical, a)
			id.path, err = join_text(a, {"logical:", logical})
			if err.kind != .None do return {}, err
		} else {
			joined, err := join_text(a, {"local:", clean})
			if err.kind != .None do return {}, err
			id.path = joined
		}
	}
	if err := model.check_identity(id, a); err.kind != .None do return {}, err
	return id, {}
}
