package run

import "core:mem"
import "durable"
import "../model"
import "../../fault"
import "../../provider"

@(private)
remote_kind :: proc(action: ^model.Action) -> durable.Change {
	#partial switch action.kind {
	case .Create: return .Create
	case .Update: return .Update
	case .Delete: return .Delete
	case: panic("expected remote change")
	}
}

@(private)
has_entry :: proc(w: ^Work, action: ^model.Action, r: ^model.Record, a: mem.Allocator) -> (bool, fault.Error) {
	// The format may allocate to decode identity, but values stay borrowed.
	rows, err := w.format.observe(w.ctx, (cast([^]model.Record)r)[:1], a)
	if err.kind == .Out_Of_Memory do return false, err
	defer fault.destroy(&err)
	return err.kind == .None && len(rows) == 1 && rows[0].id == action.entry_id, {}
}

is_intended :: proc(w: ^Work, action: ^model.Action, r: ^model.Record) -> bool {
	if r == nil || !w.format.in_boundary(w.ctx, r) do return false
	if .Reread in w.provider.capabilities && (r.id == "" || r.revision == "") do return false
	if model.sha256_hex(r.value) != action.intended_value_sha256 do return false
	if w.format.has_metadata {
		return r.name == action.intended_name && model.sha256_hex(r.metadata) == action.intended_metadata_sha256
	}
	matches, err := has_entry(w, action, r, context.allocator)
	defer fault.destroy(&err)
	return matches
}

look_create :: proc(w: ^Work, action: ^model.Action, records: []model.Record) -> (durable.Look, ^model.Record, int) {
	look, record, exact, err := inspect_create(w, action, records)
	defer fault.destroy(&err)
	return look, record, exact
}

@(private)
inspect_create :: proc(w: ^Work, action: ^model.Action, records: []model.Record) -> (durable.Look, ^model.Record, int, fault.Error) {
	candidates, exact := 0, 0
	found: ^model.Record
	for &r in records {
		if !w.format.in_boundary(w.ctx, &r) do continue
		is_candidate := r.name == action.intended_name
		if !w.format.has_metadata {
			err: fault.Error
			is_candidate, err = has_entry(w, action, &r, context.allocator)
			if err.kind != .None do return .Unknown, nil, 0, err
		}
		if !is_candidate do continue
		candidates += 1
		id_ok := .Reread not_in w.provider.capabilities || (r.id != "" && r.revision != "")
		intended := is_intended(w, action, &r) if w.format.has_metadata else id_ok && model.sha256_hex(r.value) == action.intended_value_sha256
		if intended {
			found = &r
			exact += 1
		}
	}
	look, record, matches := create_look(candidates, exact, found)
	return look, record, matches, {}
}

@(private)
create_look :: proc(candidates, exact: int, found: ^model.Record) -> (durable.Look, ^model.Record, int) {
	if candidates == 0 do return .Absent, nil, 0
	if candidates == 1 && exact == 1 do return .Intended, found, exact
	return .Other, nil, exact
}

look_pinned :: proc(w: ^Work, action: ^model.Action, r: ^model.Record) -> durable.Look {
	if r == nil do return .Absent
	if !action.pinned do return .Other
	err := w.format.check_pin(&action.pin, r, context.allocator)
	defer fault.destroy(&err)
	if err.kind == .None do return .Pinned
	if action.kind == .Update && r.id == action.pin.id && is_intended(w, action, r) do return .Intended
	return .Other
}

@(private)
make_mutation :: proc(w: ^Work, action: ^model.Action, same: bool, a: mem.Allocator, just_planned := false) -> (provider.Mutation, fault.Error) {
	value, present, err := local_value(w, action, a)
	if err.kind != .None do return {}, err
	if !present || (!just_planned && model.sha256_hex(value) != action.intended_value_sha256) {
		if same do return {}, fault.fixed(1, "local value changed since the checkpoint was created")
		return {}, fault.fixed(1, "local value changed after planning")
	}
	m := provider.Mutation{identity = action.identity, value = value}
	if action.kind == .Update do m.id = action.pin.id
	if w.format.has_metadata {
		m.name, m.metadata, err = w.format.intended(action.identity, a)
		if err.kind != .None do return {}, err
		if m.name != action.intended_name || model.sha256_hex(m.metadata) != action.intended_metadata_sha256 {
			return {}, fault.fixed(1, "intended remote metadata changed after planning")
		}
	}
	return m, {}
}

@(private)
intended_error :: proc(w: ^Work, action: ^model.Action, r: ^model.Record) -> fault.Error {
	if !is_intended(w, action, r) do return fault.fixed(1, "remote mutation result does not match the pinned intended content")
	if action.kind == .Update && r.id != action.pin.id do return fault.fixed(1, "remote update result changed immutable identity")
	return {}
}

@(private)
remote_records :: proc(w: ^Work, r: ^Reader, action: ^model.Action, sent: u8, cached: ^model.Record, a: mem.Allocator) -> (provider.Batch, durable.Look, ^model.Record, int, fault.Error) {
	if .Reread not_in w.provider.capabilities {
		if sent > 0 do return {}, .Unknown, nil, 0, fault.fixed(1, "the result is unknown and this provider cannot be read again")
		return {}, look_pinned(w, action, cached), cached, 0, {}
	}
	if action.kind == .Create {
		batch, problem := read_list(r, a)
		if problem.err.kind != .None {
			prefix := "recheck create target" if sent == 0 else "list secrets while reconciling create"
			return batch, .Unknown, nil, 0, fault.wrap(problem.err, prefix)
		}
		if sent == 0 {
			for &record in batch.records {
				if !w.format.in_boundary(w.ctx, &record) {
					return batch, .Other, nil, 0, fault.fixed(1, "create recheck crossed the pinned project boundary")
				}
			}
		}
		look, record, exact, err := inspect_create(w, action, batch.records)
		return batch, look, record, exact, err
	}
	batch, problem := read_one(r, action.pin.id, a)
	if problem.class == .Not_Found {
		fault.destroy(&problem.err)
		return batch, .Absent, nil, 0, {}
	}
	if problem.err.kind != .None {
		prefix := "recheck remote mutation target"
		if sent > 0 do prefix = "get secret while reconciling delete" if action.kind == .Delete else "get secret while reconciling update"
		return batch, .Unknown, nil, 0, fault.wrap(problem.err, prefix)
	}
	record := &batch.records[0]
	return batch, look_pinned(w, action, record), record, 0, {}
}

@(private)
stop_reason :: proc(w: ^Work, action: ^model.Action, look: durable.Look, record: ^model.Record, exact: int, sent: u8, a: mem.Allocator) -> fault.Error {
	if sent == 0 {
		if action.kind == .Create do return fault.fixed(1, "create target is no longer absent")
		if look == .Absent do return fault.fixed(1, "recheck remote mutation target: secret is absent")
		if record == nil do return fault.fixed(1, "remote mutation is missing its pinned precondition")
		return w.format.check_pin(&action.pin, record, a)
	}
	if (action.kind == .Create && look == .Absent) || (action.kind != .Create && look == .Pinned) {
		return fault.fixed(1, "mutation outcome remained ambiguous after one conditional retry")
	}
	switch remote_kind(action) {
	case .Create:
		if exact > 1 do return fault.fixed(1, "ambiguous create reconciliation found multiple exact matches")
		return fault.fixed(1, "ambiguous create reconciliation found changed remote content")
	case .Update: return fault.fixed(1, "ambiguous update reconciliation found changed remote content")
	case .Delete: return fault.fixed(1, "ambiguous delete reconciliation found changed remote content")
	}
	return fault.fixed(1, "invalid remote mutation")
}

@(private)
join_faults :: proc(first, second: fault.Error, a: mem.Allocator) -> fault.Error {
	if first.kind == .None do return second
	if second.kind == .None do return first
	l, r := first, second
	defer fault.destroy(&l)
	defer fault.destroy(&r)
	return provider.message(first.code, {first.text, "\n", second.text}, a)
}
