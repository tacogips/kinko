package kinko_sync

import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import "../fault"
import "../gostd"
import "kernel"
import "model"

Plan_Input :: struct {
	operation: model.Operation,
	local: []Local,
	records: []model.Record,
	stored: ^model.Stored,
	selector: ^Selector,
	ctx: ^model.Context,
	format: ^model.Format,
}

@(private)
Observation :: struct {
	id: model.Identity,
	local: ^Local,
	remote: ^model.Observed,
	base: ^model.Baseline,
	owner: ^model.Owner,
}

build_plan :: proc(in_: Plan_Input, a: mem.Allocator) -> (model.Plan, fault.Error) {
	return plan_with_state(in_, nil, a)
}

// Use state decoded by in_.format for in_.ctx, or an empty state when no state
// is stored. The plan borrows the state only during the call and ignores in_.stored.
build_plan_from_state :: proc(in_: Plan_Input, state: ^model.State, a: mem.Allocator) -> (model.Plan, fault.Error) {
	assert(state != nil)
	return plan_with_state(in_, state, a)
}

@(private)
plan_with_state :: proc(in_: Plan_Input, decoded: ^model.State, a: mem.Allocator) -> (model.Plan, fault.Error) {
	f := in_.format
	if err := f.check_context(in_.ctx, a); err.kind != .None do return {}, err
	if operation := model.operation_name(in_.operation); operation == "" do return {}, fault.fixed(1, "unsupported sync operation")
	c, err := model.clone_context(in_.ctx^, a)
	if err.kind != .None do return {}, err
	if invalid := check_path_maps(c.path_maps, a); invalid.kind != .None do return {}, invalid
	rows, map_err := make(map[model.Digest]Observation, len(in_.local), a)
	if map_err != nil do return {}, fault.out_of_memory()
	defer delete(rows)
	for &local, i in in_.local {
		id, local_err := local_identity(local, &c, a)
		if local_err.kind != .None do return {}, fault.wrap(local_err, fmt.tprintf("local entry %d", i), a)
		entry := model.entry_id(id)
		if entry in rows do return {}, model.message(a, "duplicate local sync identity %s", model.digest_text(&entry))
		if _, insert_err := map_insert(&rows, entry, {id = id, local = &local}); insert_err != nil do return {}, fault.out_of_memory()
	}
	observed, observe_err := f.observe(&c, in_.records, a)
	if observe_err.kind != .None do return {}, observe_err
	for &remote in observed {
		row := rows[remote.id]
		assert(row.id.key == "" || row.id == remote.identity)
		row.id, row.remote = remote.identity, &remote
		if _, insert_err := map_insert(&rows, remote.id, row); insert_err != nil do return {}, fault.out_of_memory()
	}
	stored_state: model.State
	state := decoded
	if state == nil {
		state_err: fault.Error
		stored_state, state_err = planning_state(in_.stored, &c, f, a)
		if state_err.kind != .None do return {}, state_err
		state = &stored_state
	}
	if invalid := check_owners(state.owners, &c, a); invalid.kind != .None do return {}, invalid
	for &baseline in state.baselines {
		row := rows[baseline.id]
		assert(row.id.key == "" || row.id == baseline.identity)
		row.id, row.base = baseline.identity, &baseline
		if _, insert_err := map_insert(&rows, baseline.id, row); insert_err != nil do return {}, fault.out_of_memory()
	}
	for &owner in state.owners {
		row := rows[owner.id]
		assert(row.id.key == "" || row.id == owner.identity)
		row.id, row.owner = owner.identity, &owner
		if _, insert_err := map_insert(&rows, owner.id, row); insert_err != nil do return {}, fault.out_of_memory()
	}
	selected: [dynamic]model.Digest
	selected.allocator = a
	defer delete(selected)
	for id, row in rows {
		if !includes(in_.selector, row.id) do continue
		if _, append_err := append(&selected, id); append_err != nil do return {}, fault.out_of_memory()
	}
	if len(selected) == 0 do return {}, fault.fixed(1, "effective sync selection is empty for a mutating workflow", .Empty_Selection)
	slice.sort_by(selected[:], model.digest_less)
	if invalid := check_destinations(rows, selected[:], in_.selector, &c, a); invalid.kind != .None do return {}, invalid
	result := model.Plan{
		operation = in_.operation, provider_identity = c.boundary.identity,
		selector_digest = in_.selector.digest, path_map_digest = c.path_map_digest,
	}
	alloc_err: mem.Allocator_Error
	result.actions, alloc_err = make([]model.Action, len(selected), a)
	if alloc_err != nil do return {}, fault.out_of_memory()
	conflicts := 0
	for id, i in selected {
		action, action_err := make_action(in_.operation, id, rows[id], &c, f, a)
		if action_err.kind != .None do return {}, action_err
		result.actions[i] = action
		if action.kind == .Conflict do conflicts += 1
	}
	result.conflicts, alloc_err = make([]model.Conflict, conflicts, a)
	if alloc_err != nil do return {}, fault.out_of_memory()
	count := 0
	for action in result.actions {
		if action.kind != .Conflict do continue
		result.conflicts[count] = {action.entry_id, action.reason, action.local, action.remote, action.baseline, action.remote_delete_allowed}
		count += 1
	}
	_ = model.finish_plan(&result, f, a)
	return result, {}
}

@(private)
planning_state :: proc(stored: ^model.Stored, c: ^model.Context, f: ^model.Format, a: mem.Allocator) -> (model.State, fault.Error) {
	if stored == nil || stored.format == 0 do return {}, {}
	if f.read_state == nil do return {}, fault.fixed(1, "provider has no sync state format")
	return f.read_state(stored, c, a)
}

@(private)
check_owners :: proc(owners: []model.Owner, c: ^model.Context, a: mem.Allocator) -> fault.Error {
	for &owner in owners {
		if !model.is_lower_hex(owner.stored_key, 64) || model.digest_text(&owner.id) != owner.stored_key {
			return model.quoted_error("ownership record %s has an invalid entry identity", owner.stored_key, a)
		}
		if err := model.check_identity(owner.identity, a); err.kind != .None {
			return fault.wrap(err, fmt.tprintf("ownership record %s", owner.stored_key), a)
		}
		id := owner.identity
		if owner.provider_identity != c.boundary.identity || id.provider != c.boundary.identity || id.realm != c.boundary.realm || id.machine != c.machine {
			return model.message(a, "ownership record %s crosses the pinned provider boundary", owner.stored_key)
		}
		if gostd.trim_space(owner.record_id) == "" || gostd.trim_space(owner.revision) == "" {
			return model.message(a, "ownership record %s lacks a secret id or confirmed revision", owner.stored_key)
		}
	}
	return {}
}

@(private)
make_action :: proc(op: model.Operation, id: model.Digest, row: Observation, c: ^model.Context, f: ^model.Format, a: mem.Allocator) -> (model.Action, fault.Error) {
	// A matching local entry is already mapped. A logical row without one
	// still needs a current destination before it can be reported as drift.
	if op == .Reconcile && row.local == nil && strings.has_prefix(row.id.path, "logical:") {
		scope, err := local_scope_of(row.id, c.path_maps, a)
		if err.kind != .None do return {}, err
		delete(scope.path, a)
	}
	identity, err := model.clone_identity(row.id, a, c)
	if err.kind != .None do return {}, err
	action := model.Action{
		entry_id = id, identity = identity, local = row.local != nil,
		remote = row.remote != nil, pinned = row.remote != nil, baseline = row.base != nil,
	}
	if action.local do action.local_sha256 = model.sha256_hex(row.local.value)
	if action.remote do action.pin = row.remote.pin
	seen := kernel.Seen{
		has_local = action.local, has_remote = action.remote, has_base = action.baseline,
		same_value = action.local && action.remote && action.local_sha256 == action.pin.value_sha256,
	}
	if action.baseline {
		seen.local_as_base = action.local && action.local_sha256 == row.base.value_sha256
		seen.same_revision = action.remote && action.pin.revision == row.base.revision
		action.remote_delete_allowed = row.base.record_id != "" && (!action.remote || action.pin.id == row.base.record_id)
	}
	if row.owner != nil && action.remote && row.owner.record_id == action.pin.id && row.owner.revision == action.pin.revision {
		action.remote_delete_allowed = true
	}
	verdict := kernel.classify(model.target_side(op), seen)
	action.kind, action.reason = verdict.kind, reason_text(verdict.reason)
	if action.local && model.target_side(op) == .Remote {
		if intended_err := set_intended(&action, f, a); intended_err.kind != .None do return {}, intended_err
	}
	action.needs = needs_for(op, &action)
	return action, {}
}

@(private)
set_intended :: proc(action: ^model.Action, f: ^model.Format, a: mem.Allocator) -> fault.Error {
	action.intended_value_sha256 = action.local_sha256
	if f.has_metadata {
		name, note, err := f.intended(action.identity, a)
		if err.kind == .Out_Of_Memory do return err
		if err.kind == .None {
			action.intended_name = name
			action.intended_metadata_sha256 = model.sha256_hex(note)
		} else {
			fault.destroy(&err)
		}
	}
	return {}
}

@(private)
needs_for :: proc(op: model.Operation, action: ^model.Action) -> bit_set[model.Capability; u8] {
	#partial switch kernel.effect(model.target_side(op), action.kind, action.resolution) {
	case .Delete_Remote: return {.Delete}
	case .Write_Remote: return {.Read, .Write}
	case: return {.Read}
	}
}

@(private)
reason_text :: proc(reason: kernel.Reason) -> string {
	texts := [?]string{
		"",
		"remote secret was deleted after the last sync",
		"local and remote values differ without a sync baseline",
		"remote secret changed after the last sync",
		"remote secret changed after the local deletion",
		"local secret was deleted after the last sync",
		"local secret changed after the last sync",
		"local secret changed after the remote deletion",
	}
	return texts[reason]
}
