package run

import "core:mem"
import "durable"
import "../model"
import sync ".."
import "../../fault"
import "../../provider"
import "../../vault"

@(private)
Staged :: struct { scope: vault.Scope_Ref, value: string }

@(private)
check_transfer_policy :: proc(p: ^model.Plan, remote: ^provider.Provider) -> fault.Error {
	for &action in p.actions {
		#partial switch action_effect(p, &action) {
		case .Delete_Local:
			if !provider.allows_deletion(remote, .Local) {
				return fault.fixed(1, "provider does not allow local deletion during sync transfer")
			}
		case .Delete_Remote:
			if !provider.allows_deletion(remote, .Remote) {
				return fault.fixed(1, "provider does not allow remote deletion during sync transfer")
			}
		}
	}
	return {}
}

@(private)
require_actions :: proc(w: ^Work, a: mem.Allocator) -> fault.Error {
	if err := check_transfer_policy(w.plan, w.provider); err.kind != .None do return err
	needed: provider.Capabilities
	for action in w.plan.actions do needed += action.needs
	for capability in ([]model.Capability{.Delete, .Read, .Write}) {
		if capability in needed {
			if problem := provider.require(w.provider, {capability}, a); problem.err.kind != .None do return problem.err
		}
	}
	return {}
}

@(private)
prepare_confirmed :: proc(w: ^Work, x: ^Execution, c: ^model.Checkpoint, a: mem.Allocator) -> fault.Error {
	for &action, i in w.plan.actions[:len(c.confirmed)] {
		effect := action_effect(w.plan, &action)
		entry := c.confirmed[i]
		record: ^model.Record
		batch: provider.Batch
		defer provider.destroy_batch(&batch)
		if effect == .Write_Remote || effect == .Delete_Remote {
			problem: provider.Fault
			batch, problem = read_one(&x.reader, entry.record_id, a)
			if effect == .Delete_Remote {
				if problem.class != .Not_Found {
					if problem.err.kind != .None do return fault.wrap(problem.err, "reload confirmed deleted secret", a)
					return fault.fixed(1, "confirmed deleted secret is present during resume")
				}
				fault.destroy(&problem.err)
			} else {
				if problem.err.kind != .None do return fault.wrap(problem.err, "reload confirmed mutated secret", a)
				record = &batch.records[0]
				if err := intended_error(w, &action, record); err.kind != .None do return err
				if entry.record_id != record.id do return fault.fixed(1, "confirmed secret identity changed during resume")
				if entry.revision != record.revision do return fault.fixed(1, "confirmed secret revision changed during resume")
			}
		}
		// Prepare the change while the record is live. The prefix becomes visible
		// only after every preflight check passes.
		change, err := record_change(w, &action, entry, record, a)
		if err.kind != .None do return err
		x.changes[i] = change
	}
	return {}
}

@(private)
preflight_remote :: proc(w: ^Work, x: ^Execution, same: bool, confirmed_count: int, a: mem.Allocator) -> fault.Error {
	first := -1
	for &action, i in w.plan.actions {
		if i < confirmed_count do continue
		effect := action_effect(w.plan, &action)
		if effect == .Write_Remote || effect == .Delete_Remote {
			first = i
			break
		}
	}
	if first < 0 do return {}
	reread := .Reread in w.provider.capabilities
	batch: provider.Batch
	defer provider.destroy_batch(&batch)
	by_id: map[string]^model.Record
	duplicates: map[string]bool
	by_name: map[string]int
	next_name: []int
	defer delete(by_id)
	defer delete(duplicates)
	defer delete(by_name)
	defer delete(next_name, a)
	outside := false
	if reread {
		problem: provider.Fault
		batch, problem = read_list(&x.reader, a)
		if problem.err.kind != .None do return fault.wrap(problem.err, "preflight create list", a)
		ae: mem.Allocator_Error
		by_id, ae = make(map[string]^model.Record, len(batch.records), a)
		if ae != nil do return fault.out_of_memory()
		duplicates, ae = make(map[string]bool, len(batch.records), a)
		if ae != nil do return fault.out_of_memory()
		if w.format.has_metadata {
			by_name, ae = make(map[string]int, len(batch.records), a)
			if ae != nil do return fault.out_of_memory()
			next_name, ae = make([]int, len(batch.records), a)
			if ae != nil do return fault.out_of_memory()
		}
		for &record, i in batch.records {
			bound := w.format.in_boundary(w.ctx, &record)
			outside = outside || !bound
			if bound && w.format.has_metadata {
				_, head, _, name_err := map_entry(&by_name, record.name)
				if name_err != nil do return fault.out_of_memory()
				next_name[i], head^ = head^, i + 1
			}
			_, slot, inserted, entry_err := map_entry(&by_id, record.id)
			if entry_err != nil do return fault.out_of_memory()
			if !inserted {
				_, duplicate, _, dup_err := map_entry(&duplicates, record.id)
				if dup_err != nil do return fault.out_of_memory()
				duplicate^ = true
			}
			slot^ = &record
		}
	}
	for &action, i in w.plan.actions {
		if i < first do continue
		effect := action_effect(w.plan, &action)
		if effect != .Write_Remote && effect != .Delete_Remote do continue
		maybe_sent := same && i == first
		record: ^model.Record
		look: durable.Look
		exact := 0
		if !reread {
			record = x.cached[action.entry_id]
			look = look_pinned(w, &action, record)
		} else if action.kind == .Create {
			if outside && !maybe_sent do return fault.fixed(1, "preflight create list crossed the pinned project boundary")
			if w.format.has_metadata {
				candidates := 0
				for index := by_name[action.intended_name]; index != 0; index = next_name[index - 1] {
					candidates += 1
					candidate := &batch.records[index - 1]
					if is_intended(w, &action, candidate) {
						record = candidate
						exact += 1
					}
				}
				look, record, exact = create_look(candidates, exact, record)
			} else {
				inspect_err: fault.Error
				look, record, exact, inspect_err = inspect_create(w, &action, batch.records)
				if inspect_err.kind != .None do return inspect_err
			}
		} else {
			record = by_id[action.pin.id]
			look = look_pinned(w, &action, record)
			if duplicates[action.pin.id] {
				look = .Other
				record = nil
			}
		}
		sent := u8(1) if maybe_sent else u8(0)
		if durable.next_move(remote_kind(&action), look, sent) != .Stop do continue
		if maybe_sent {
			return fault.wrap(stop_reason(w, &action, look, record, exact, sent, a), "reconcile unconfirmed resume action", a)
		}
		if action.kind == .Create do return fault.fixed(1, "preflight create name is no longer absent")
		if duplicates[action.pin.id] do return model.quoted_error("preflight secret %s: duplicate record id", action.pin.id, a)
		if record == nil do return model.quoted_error("preflight secret %s: secret is absent", action.pin.id, a)
		return w.format.check_pin(&action.pin, record, a)
	}
	return {}
}

@(private)
preflight :: proc(w: ^Work, x: ^Execution, same: bool, confirmed_count: int, a: mem.Allocator) -> fault.Error {
	reread := .Reread in w.provider.capabilities
	if !reread {
		observed, err := w.format.observe(w.ctx, w.records, a)
		if err.kind != .None do return fault.wrap(err, "preflight records", a)
		ae: mem.Allocator_Error
		x.cached, ae = make(map[model.Digest]^model.Record, len(observed), a)
		if ae != nil do return fault.out_of_memory()
		for row in observed {
			_, record, _, entry_err := map_entry(&x.cached, row.id)
			if entry_err != nil do return fault.out_of_memory()
			record^ = row.record
		}
	}
	if err := preflight_remote(w, x, same, confirmed_count, a); err.kind != .None do return err
	for &action in w.plan.actions {
		if action_effect(w.plan, &action) == .Write_Remote {
			if _, err := make_mutation(w, &action, same, a); err.kind != .None do return err
		}
	}
	for &action, i in w.plan.actions {
		effect := action_effect(w.plan, &action)
		if effect != .Write_Local && effect != .Delete_Local do continue
		place, err := sync.local_scope_of(action.identity, w.ctx.path_maps, a)
		if err.kind != .None do return err
		x.staged[i].scope = scope_ref(place)
		x.local_staged = true
		if effect == .Delete_Local do continue
		record := x.cached[action.entry_id]
		if reread {
			problem: provider.Fault
			x.batches[i], problem = read_one(&x.reader, action.pin.id, a)
			if problem.err.kind != .None do return model.quoted_wrap(problem.err, "preflight secret %s", action.pin.id, a)
			record = &x.batches[i].records[0]
		}
		if record == nil do return model.message(a, "preflight record for action %s is absent", model.digest_text(&action.id))
		if invalid := w.format.check_pin(&action.pin, record, a); invalid.kind != .None do return invalid
		x.staged[i].value = record.value
	}
	return {}
}
