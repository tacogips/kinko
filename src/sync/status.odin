package kinko_sync

import "core:mem"
import "core:slice"
import "core:strings"
import "../fault"
import "../gostd"
import "kernel"
import "model"

Status :: struct {
	online: bool,
	provider_identity: string,
	selector_digest: model.Digest,
	formats: []int,
	path_maps: []model.Path_Map,
	baseline_health, checkpoint_health: string,
	drift: []Item,
}

Item :: struct { action, profile, scope, path, key, reason: string }

@(private)
Status_Row :: struct { key: string, item: Item }

Status_Input :: struct {
	using plan: Plan_Input,
	online, has_records: bool,
	path_maps: []model.Path_Map,
}

build_status :: proc(in_: Status_Input, a: mem.Allocator) -> (Status, fault.Error) {
	result := Status{online = in_.online, selector_digest = in_.selector.digest, baseline_health = "absent", checkpoint_health = "absent"}
	alloc_err: mem.Allocator_Error
	result.path_maps, alloc_err = make([]model.Path_Map, len(in_.path_maps), a)
	if alloc_err != nil do return {}, fault.out_of_memory()
	for m, i in in_.path_maps {
		result.path_maps[i].anchor, alloc_err = strings.clone(m.anchor, a)
		if alloc_err != nil do return {}, fault.out_of_memory()
		result.path_maps[i].root, alloc_err = strings.clone(m.root, a)
		if alloc_err != nil do return {}, fault.out_of_memory()
	}

	ctx := in_.ctx if in_.online else nil
	state, err := planning_state(in_.stored, ctx, in_.format, a)
	if err.kind != .None do return {}, err
	identity := ""
	if in_.stored != nil && in_.stored.format != 0 {
		result.formats, alloc_err = make([]int, 1, a)
		if alloc_err != nil do return {}, fault.out_of_memory()
		result.formats[0] = in_.stored.format
		result.baseline_health = "healthy"
		if in_.stored.format == 2 {
			if len(state.baselines) > 0 {
				identity = state.baselines[0].boundary.identity
			} else if len(state.owners) > 0 {
				identity = state.owners[0].provider_identity
			}
		}
	}
	local_digest := model.sha256_hex("kinko.sync.maintenance.local")
	if identity == "" do identity = model.digest_text(&local_digest)
	result.provider_identity, alloc_err = strings.clone(identity, a)
	if alloc_err != nil do return {}, fault.out_of_memory()
	if checkpoint, present := state.checkpoint.?; present do result.checkpoint_health = model.phase_name(checkpoint.phase)

	if !in_.online {
		for &base in state.baselines {
			if invalid := model.check_identity(base.identity, a); invalid.kind != .None {
				return {}, fault.wrap(invalid, "invalid sync identity", a)
			}
		}
		for &local in in_.local {
			if _, invalid := local_identity(local, nil, a); invalid.kind != .None do return {}, invalid
		}
		return result, {}
	}
	if !in_.has_records do return {}, fault.fixed(1, "online sync status requires a pinned provider snapshot")
	input := in_.plan
	input.operation = .Reconcile
	plan, plan_err := build_plan_from_state(input, &state, a)
	if plan_err.kind == .Empty_Selection do return result, {}
	if plan_err.kind != .None do return {}, plan_err
	result.provider_identity = plan.provider_identity
	count := 0
	for action in plan.actions {
		if action.kind != .Unchanged && action.kind != .Adopt do count += 1
	}
	rows, rows_err := make([]Status_Row, count, a)
	if rows_err != nil do return {}, fault.out_of_memory()
	defer delete(rows, a)
	index := 0
	for action in plan.actions {
		if action.kind == .Unchanged || action.kind == .Adopt do continue
		id := action.identity
		key, key_err := join_text(a, {id.scope, id.profile, id.path, id.key})
		if key_err.kind != .None do return {}, key_err
		rows[index] = {key, {kind_name(action.kind), id.profile, id.scope, id.path, id.key, action.reason}}
		index += 1
	}
	slice.sort_by(rows, proc(l, r: Status_Row) -> bool { return l.key < r.key })
	result.drift, alloc_err = make([]Item, count, a)
	if alloc_err != nil do return {}, fault.out_of_memory()
	for row, i in rows {
		result.drift[i] = row.item
		delete(row.key, a)
	}
	return result, {}
}

put_status :: proc(out: ^gostd.Json_Out, s: ^Status) {
	gostd.json_append_raw(out, "{\"online\":")
	gostd.json_append_raw(out, "true" if s.online else "false")
	model.put_string(out, "provider_identity", s.provider_identity, true, false)
	model.put_string(out, "selector_digest", model.digest_text(&s.selector_digest), html = false)
	gostd.json_append_raw(out, ",\"formats\":[")
	for f, i in s.formats {
		if i > 0 do gostd.json_append_raw(out, ",")
		model.put_integer(out, f)
	}
	gostd.json_append_raw(out, "],\"path_maps\":")
	if len(s.path_maps) == 0 {
		gostd.json_append_raw(out, "null")
	} else {
		gostd.json_append_raw(out, "[")
		for m, i in s.path_maps {
			if i > 0 do gostd.json_append_raw(out, ",")
			gostd.json_append_raw(out, "{\"anchor\":")
			model.put_json_string(out, m.anchor, false)
			model.put_string(out, "root", m.root, html = false)
			gostd.json_append_raw(out, "}")
		}
		gostd.json_append_raw(out, "]")
	}
	model.put_string(out, "baseline_health", s.baseline_health, html = false)
	model.put_string(out, "checkpoint_health", s.checkpoint_health, html = false)
	gostd.json_append_raw(out, ",\"drift\":[")
	for item, i in s.drift {
		if i > 0 do gostd.json_append_raw(out, ",")
		gostd.json_append_raw(out, "{\"action\":")
		model.put_json_string(out, item.action, false)
		model.put_string(out, "profile", item.profile, true, false)
		model.put_string(out, "scope", item.scope, html = false)
		model.put_string(out, "path", item.path, true, false)
		model.put_string(out, "key", item.key, html = false)
		model.put_string(out, "reason", item.reason, true, false)
		gostd.json_append_raw(out, "}")
	}
	gostd.json_append_raw(out, "]}")
}

kind_name :: proc(k: kernel.Kind) -> string {
	names := [?]string{"create", "update", "delete", "adopt", "unchanged", "conflict", "ignore"}
	if int(k) >= len(names) do return "unknown"
	return names[k]
}
