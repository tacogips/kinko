package run

import "core:mem"
import "../model"
import sync ".."
import "../../fault"
import "../../provider"

@(private)
KEEP_ADOPT :: "adopt exact local and remote match"

plan_reconcile :: proc(input: sync.Plan_Input, a: mem.Allocator) -> (model.Plan, fault.Error) {
	return plan_reconcile_with_state(input, nil, a)
}

@(private)
plan_reconcile_with_state :: proc(input: sync.Plan_Input, state: ^model.State, a: mem.Allocator) -> (model.Plan, fault.Error) {
	p: model.Plan
	err: fault.Error
	if state == nil {
		p, err = sync.build_plan(input, a)
	} else {
		p, err = sync.build_plan_from_state(input, state, a)
	}
	if err.kind != .None do return {}, err
	conflicts, ae := make([dynamic]model.Conflict, 0, len(p.actions), a)
	if ae != nil do return {}, fault.out_of_memory()
	for &action in p.actions {
		if action.kind == .Adopt || action.kind == .Unchanged {
			action.kind = .Adopt
			action.reason = KEEP_ADOPT
			action.needs = {.Read}
			continue
		}
		action.kind = .Conflict
		if action.reason == "" do action.reason = "local and remote do not match exactly"
		if _, append_err := append(&conflicts, model.Conflict{
			action.entry_id, action.reason, action.local, action.remote, action.baseline, action.remote_delete_allowed,
		}); append_err != nil do return {}, fault.out_of_memory()
	}
	p.conflicts = conflicts[:]
	m: Maintenance
	if finish_err := finish_maintenance(&p, input.format, &m, a); finish_err.kind != .None do return {}, finish_err
	return p, {}
}

sync_reconcile :: proc(h: ^Host, o: Reconcile_Options) -> fault.Error {
	a := context.allocator
	s: Snapshot
	defer close_snapshot(&s)
	d, err := maintenance_snapshot(h, o.common, .Reconcile, false, &s)
	if err.kind != .None do return err
	p, open_err := maintenance_provider(h, o.common, &s, d, .Reconcile)
	defer close_provider(&p)
	if open_err.kind != .None do return open_err
	batch, problem := p.list(p.data, a)
	defer provider.destroy_batch(&batch)
	if problem.err.kind != .None do return fault.recode(problem.err, 1)
	local, collect_err := collect_local(&s.data, d.format, a)
	if collect_err.kind != .None do return collect_err
	if s.stored.format != 2 {
		return model.message(a, "%s sync state format %d is not format 2", d.label, s.stored.format)
	}
	runtime, maps_err := context_for(&s, &p, nil, a)
	if maps_err.kind != .None do return maps_err
	state, state_err := d.format.read_state(&s.stored, nil, a)
	if state_err.kind != .None do return state_err
	if o.upgrade_metadata {
		state.ctx, state.known = runtime, true
		c, infer_err := d.format.state_context(&state, a)
		if infer_err.kind != .None do return infer_err
		return reconcile_upgrade(h, &s, &p, d.format, &state, &c, &runtime, &batch, o, a)
	}
	c, infer_err := d.format.infer_context(&runtime, batch.records, &s.stored, a)
	if infer_err.kind != .None do return infer_err
	if len(c.path_maps) == 0 do c.path_map_digest = {}
	selector := o.selector
	plan, plan_err := plan_reconcile_with_state({.Reconcile, local, batch.records, nil, &selector, &c, d.format}, &state, a)
	if plan_err.kind != .None do return plan_err
	provider.destroy_batch(&batch)
	applied := o.yes && len(plan.conflicts) == 0
	if applied {
		work := Work{host = h, provider = &p, format = d.format, ctx = &c, plan = &plan, state = &state, snapshot = &s}
		if apply_err := apply_reconcile(&work, &runtime, a); apply_err.kind != .None do return apply_err
	}
	return print_plan(&h.rt.stdout, &plan, d.format, applied, o.json, a)
}

@(private)
apply_reconcile :: proc(w: ^Work, runtime: ^model.Context, a: mem.Allocator) -> fault.Error {
	if err := check_maintenance(w.plan, w.format, .Reconcile, a); err.kind != .None do return err
	if err := require_actions(w, a); err.kind != .None do return err
	changes, ae := make([]model.Change, len(w.plan.actions), a)
	if ae != nil do return fault.out_of_memory()
	defer delete(changes, a)
	for &action, i in w.plan.actions {
		if action.kind != .Adopt || !action.pinned {
			return fault.fixed(1, "reconcile state adoption contains a non-exact action")
		}
		batch, problem := raw_one(w.provider, action.pin.id, a)
		defer provider.destroy_batch(&batch)
		if problem.err.kind != .None do return fault.wrap(problem.err, "revalidate reconcile secret", a)
		if err := w.format.check_pin(&action.pin, &batch.records[0], a); err.kind != .None do return err
		c, confirm_err := confirmation(.None, &action, nil, a)
		if confirm_err.kind != .None do return confirm_err
		change, change_err := record_change(w, &action, c, nil, a)
		if change_err.kind != .None do return change_err
		change.owner = nil
		for base in w.state.baselines {
			if base.id != action.entry_id || base.local_path == "" do continue
			change.baseline.local_path = base.local_path
			break
		}
		changes[i] = change
	}
	return save_maintenance(w, runtime, changes, nil, w.state.upgrade, a)
}

@(private)
save_maintenance :: proc(w: ^Work, runtime: ^model.Context, changes: []model.Change, disown: []model.Digest, upgrade: Maybe(model.Upgrade), a: mem.Allocator) -> fault.Error {
	edit := model.Edit{ctx = runtime, changes = changes, disown = disown}
	if value, present := upgrade.?; present {
		u := value
		edit.upgrade = &u
		return save_edit(w.host, w.snapshot, w.format, &edit, a)
	}
	return save_edit(w.host, w.snapshot, w.format, &edit, a)
}
