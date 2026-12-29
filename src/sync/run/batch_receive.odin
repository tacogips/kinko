package run

import "core:mem"
import "core:strings"
import "one_shot"
import sync ".."
import "../model"
import "../../app"
import "../../fault"
import "../../provider"

@(private)
pull_batch :: proc(h: ^Host, o: ^Direction_Options, d: ^provider.Descriptor, p: ^provider.Provider, s: ^Snapshot, a: mem.Allocator) -> fault.Error {
	access: Access
	defer drop_access(&access)
	if err := keep_access(s, &access, a); err.kind != .None do return err
	close_snapshot(s)

	progress := Progress{o.progress, &h.rt.stderr}
	if err := transfer_event(&progress, "pull", "started"); err.kind != .None do return err
	batch, problem := p.exchange.receive(p.data, a)
	defer provider.destroy_batch(&batch)
	if problem.err.kind != .None do return problem.err
	hint := true
	defer if hint {
		app.write_quiet(&h.rt.stderr, transmute([]byte)string("The send is used up. Ask for a new ticket to pull again.\n"))
	}
	if err := transfer_event(&progress, "pull", "confirmed"); err.kind != .None do return err
	reopened, err := reopen_snapshot(h, &access, RECEIVE_TRIES, s, a)
	drop_access(&access)
	switch reopened {
	case .Open:
	case .Busy: return fault.fixed(12, "The vault is busy. Nothing was changed.")
	case .Other_Access: return fault.fixed(10, "The vault password or identity changed while waiting. Nothing was changed.")
	case .Failed: return err
	}

	c, plan, plan_err := batch_plan(s, p, d.format, o, batch.records, a)
	if plan_err.kind == .Empty_Selection {
		fault.destroy(&plan_err)
		return empty_batch()
	}
	if plan_err.kind != .None do return command_error(plan_err, 11, "Could not build the completion sync plan.", a)
	if err = retain_received(&plan, d.format, a); err.kind != .None do return err
	rules, rules_err := drop_settled(o.rules, &plan, nil, a)
	if rules_err.kind != .None do return rules_err
	if err = sync.resolve_conflicts(&plan, d.format, o.policy, rules, o.force, a); err.kind != .None {
		return command_error(err, 11, "Invalid sync conflict resolution.", a)
	}

	got := one_shot.Got{complete = true, locked = s.lock.held, same_access = reopened == .Open,
		conflicts = len(plan.conflicts) > 0, dry_run = o.dry_run}
	for &action in plan.actions {
		#partial switch action_effect(&plan, &action) {
		case .Write_Local:
			place, scope_err := sync.local_scope_of(action.identity, c.path_maps, a)
			if scope_err.kind != .None {
				if scope_err.kind == .Out_Of_Memory do return scope_err
				if strings.has_prefix(action.identity.path, "logical:") {
					fault.destroy(&scope_err)
					return fault.fixed(11, "The sender uses path anchors. Add --map-path ANCHOR=ROOT.")
				}
				return fault.recode(scope_err, 11)
			}
			if strings.has_prefix(action.identity.path, "logical:") do delete(place.path, a)
		case .Write_Remote: got.writes_back = true
		case .Delete_Local, .Delete_Remote: got.deletes = true
		}
	}

	turn := one_shot.next_turn(got)
	switch turn {
	case .Refuse: return fault.fixed(16, "The received secrets cannot be applied. Nothing was changed.")
	case .Conflict, .Preview:
		result, result_err := make_result(&plan, len(plan.actions), true, a)
		if result_err.kind != .None do return result_err
		if err = print_summary(&h.rt.stdout, &result, o.json, a); err.kind != .None {
			return command_error(err, 13, "Could not write completion sync preview.", a)
		}
		if turn == .Conflict do return fault.fixed(15, "Synchronization has unresolved conflicts.")
		return {}
	case .Apply:
		state: model.State
		work := Work{host = h, provider = p, format = d.format, ctx = &c, plan = &plan, snapshot = s,
			state = &state, records = batch.records, progress = progress}
		outcome := execute(&work, a)
		hint = outcome.failed != .None && outcome.result.created + outcome.result.updated == 0
		return direction_result(h, o, d, outcome, a)
	}
	return fault.fixed(16, "The received secrets cannot be applied. Nothing was changed.")
}

@(private)
empty_batch :: proc() -> fault.Error {
	return fault.fixed(11, "None of the received secrets is selected. Nothing was changed.", .Empty_Selection)
}

@(private)
retain_received :: proc(p: ^model.Plan, f: ^model.Format, a: mem.Allocator) -> fault.Error {
	count := 0
	for action in p.actions {
		if !action.remote do continue
		p.actions[count] = action
		count += 1
	}
	if count == 0 do return empty_batch()
	p.actions = p.actions[:count]
	return model.finish_plan(p, f, a)
}
