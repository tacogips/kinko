package run

import "core:mem"
import "durable"
import "../model"
import "../../fault"
import provider_api "../../provider"
import "../../storage"
import "../../vault"

Work :: struct {
	host: ^Host,
	provider: ^provider_api.Provider,
	format: ^model.Format,
	ctx: ^model.Context,
	plan: ^model.Plan,
	snapshot: ^Snapshot,
	state: ^model.State,
	records: []model.Record,
	retry: durable.Policy,
	resume: durable.Resume,
	progress: Progress,
}
Failed :: enum u8 { None, Run, Vault, State }
Outcome :: struct { result: Result, show: bool, failed: Failed, err: fault.Error }

@(private)
Execution :: struct {
	reader: Reader,
	cached: map[model.Digest]^model.Record,
	batches: []provider_api.Batch,
	staged: []Staged,
	changes: []model.Change,
	confirmed: []model.Confirmed,
	at: int,
	sent: u8,
	unclear: fault.Error,
	local_staged, vault_saved, vault_replaced, opened, unsaved: bool,
	prefix_remote, uncertain, remote_started: bool,
}

@(private)
add_confirmation :: proc(w: ^Work, x: ^Execution, action: ^model.Action, c: model.Confirmed, record: ^model.Record, a: mem.Allocator) -> fault.Error {
	change: model.Change
	if w.snapshot.state_key != "" {
		err: fault.Error
		change, err = record_change(w, action, c, record, a)
		if err.kind != .None do return err
	}
	x.changes[x.at] = change
	x.confirmed[x.at] = c
	x.at += 1
	return {}
}

@(private)
report :: proc(w: ^Work, x: ^Execution, failed: Failed, err: fault.Error, a: mem.Allocator) -> Outcome {
	r, alloc_err := result_after(w, x.at, x.vault_replaced, a)
	if alloc_err.kind != .None {
		old := err
		fault.destroy(&old)
		return {failed = .Run, err = alloc_err}
	}
	r.partial = failed != .None && (len(r.actions) != 0 || x.uncertain)
	show := failed != .Vault || x.vault_replaced || x.prefix_remote
	return {r, show, failed, err}
}

result_after :: proc(w: ^Work, confirmed: int, vault_replaced: bool, a: mem.Allocator) -> (Result, fault.Error) {
	return make_result(w.plan, confirmed, vault_replaced, a)
}

execute :: proc(w: ^Work, a: mem.Allocator) -> Outcome {
	context.allocator = a
	x: Execution
	if err := model.check_plan(w.plan, w.format, a); err.kind != .None {
		return report(w, &x, .Run, fault.wrap(err, "validate executable sync plan", a), a)
	}
	if len(w.plan.conflicts) > 0 {
		return report(w, &x, .Run, fault.fixed(1, "sync executor refuses a plan containing unresolved conflicts"), a)
	}
	if err := require_actions(w, a); err.kind != .None do return report(w, &x, .Run, err, a)
	op := model.operation_name(w.plan.operation)
	if err := emit(&w.progress, op, "preflight", {}, {}, "started"); err.kind != .None do return report(w, &x, .Run, err, a)
	checkpointed := w.snapshot.state_key != "" && .Reread in w.provider.capabilities
	start, c, start_err := start_run(w, checkpointed, a)
	if start_err.kind != .None do return report(w, &x, .Run, start_err, a)

	n := len(w.plan.actions)
	ae: mem.Allocator_Error
	x.changes, ae = make([]model.Change, n, a)
	if ae != nil do return report(w, &x, .Run, fault.out_of_memory(), a)
	defer delete(x.changes, a)
	x.confirmed, ae = make([]model.Confirmed, n, a)
	if ae != nil do return report(w, &x, .Run, fault.out_of_memory(), a)
	defer delete(x.confirmed, a)
	x.staged, ae = make([]Staged, n, a)
	if ae != nil do return report(w, &x, .Run, fault.out_of_memory(), a)
	defer delete(x.staged, a)
	x.batches, ae = make([]provider_api.Batch, n, a)
	if ae != nil do return report(w, &x, .Run, fault.out_of_memory(), a)
	defer {
		for &batch in x.batches do provider_api.destroy_batch(&batch)
		delete(x.batches, a)
		delete(x.cached)
		fault.destroy(&x.unclear)
	}
	policy := w.retry
	if policy == {} do policy = DEFAULT_RETRY
	if !durable.valid_policy(policy) do return report(w, &x, .Run, fault.fixed(1, "sync retry policy is invalid"), a)
	x.reader = {w.provider, w.host.env.sys, policy, {}}
	same := start == .Same_Plan
	x.opened = !checkpointed || (same && c.phase != .Prepared)
	confirmed_count := 0
	if same {
		x.sent = 1
		confirmed_count = len(c.confirmed)
		if err := prepare_confirmed(w, &x, &c, a); err.kind != .None do return report(w, &x, .Run, err, a)
	}
	if err := preflight(w, &x, same, confirmed_count, a); err.kind != .None do return report(w, &x, .Run, err, a)
	copy(x.confirmed[:confirmed_count], c.confirmed)
	x.at = confirmed_count
	for &action in w.plan.actions[:x.at] {
		effect := action_effect(w.plan, &action)
		x.prefix_remote = x.prefix_remote || effect == .Write_Remote || effect == .Delete_Remote
		if err := emit(&w.progress, op, "resume", action.id, action.entry_id, "confirmed"); err.kind != .None {
			return report(w, &x, .Run, err, a)
		}
	}
	for {
		action: ^model.Action
		if x.at < n do action = &w.plan.actions[x.at]
		remote := false
		if action != nil {
			effect := action_effect(w.plan, action)
			remote = effect == .Write_Remote || effect == .Delete_Remote
		}
		step := durable.next_do({action != nil, remote, x.local_staged, x.vault_saved, x.opened, x.unsaved})
		if w.host.hook.before != nil && !w.host.hook.before(w.host.hook.data, step) {
			return {failed = .Run, err = fault.fixed(1, "sync execution interrupted")}
		}
		switch step {
		case .Save_State:
			err := write_run_state(w, x.changes[:x.at], .Executing, x.confirmed[:x.at])
			if err.kind != .None {
				prefix := "persist checkpoint after confirmed action" if x.unsaved else "persist checkpoint before remote mutation"
				return report(w, &x, .Run, fault.wrap(err, prefix, a), a)
			}
			if x.unsaved {
				last := &w.plan.actions[x.at - 1]
				if write_err := emit(&w.progress, op, "execute", last.id, last.entry_id, "confirmed"); write_err.kind != .None {
					return report(w, &x, .Run, write_err, a)
				}
			}
			x.opened = true
			x.unsaved = false
		case .Save_Vault:
			outcome, err := save_staged(w, &x, a)
			x.vault_replaced = outcome != .Not_Replaced
			if err.kind != .None do return report(w, &x, .Vault, err, a)
			x.vault_saved = true
		case .Take:
			if err := take_action(w, &x, action, op, a); err.kind != .None do return report(w, &x, .Run, err, a)
		case .Send:
			if !x.remote_started {
				if err := emit(&w.progress, op, "execute", action.id, action.entry_id, "started"); err.kind != .None {
					return report(w, &x, .Run, err, a)
				}
				x.remote_started = true
			}
			if err := send_action(w, &x, action, same, a); err.kind != .None {
				return report(w, &x, .Run, fault.wrap(err, action_label(action, a), a), a)
			}
		case .Finish:
			err := write_run_state(w, x.changes[:x.at], .Complete, x.confirmed[:x.at])
			if err.kind != .None do return report(w, &x, .State, fault.wrap(err, "persist completed checkpoint", a), a)
			if write_err := emit(&w.progress, op, "complete", {}, {}, "confirmed"); write_err.kind != .None {
				return report(w, &x, .Run, write_err, a)
			}
			return report(w, &x, .None, {}, a)
		}
	}
}

@(private)
action_label :: proc(action: ^model.Action, a: mem.Allocator) -> string {
	label := provider_api.message(1, {"execute sync action ", model.digest_text(&action.id)}, a)
	return label.text
}

@(private)
save_staged :: proc(w: ^Work, x: ^Execution, a: mem.Allocator) -> (storage.Replace_Outcome, fault.Error) {
	for &action, i in w.plan.actions {
		#partial switch action_effect(w.plan, &action) {
		case .Write_Local:
			if vault.put_secret(&w.snapshot.data, x.staged[i].scope, action.identity.key, x.staged[i].value) != nil {
				return .Not_Replaced, fault.out_of_memory()
			}
		case .Delete_Local:
			vault.remove_secret(&w.snapshot.data, x.staged[i].scope, action.identity.key)
		}
	}
	return save_snapshot_vault(w.host, w.snapshot, a)
}

@(private)
take_action :: proc(w: ^Work, x: ^Execution, action: ^model.Action, op: string, a: mem.Allocator) -> fault.Error {
	if err := emit(&w.progress, op, "execute", action.id, action.entry_id, "started"); err.kind != .None do return err
	c, invalid := confirmation(action_effect(w.plan, action), action, nil, a)
	if invalid.kind != .None do return invalid
	if err := add_confirmation(w, x, action, c, nil, a); err.kind != .None do return err
	return emit(&w.progress, op, "execute", action.id, action.entry_id, "confirmed")
}

@(private)
send_action :: proc(w: ^Work, x: ^Execution, action: ^model.Action, same: bool, a: mem.Allocator) -> fault.Error {
	read, look, record, exact, read_err := remote_records(w, &x.reader, action, x.sent, x.cached[action.entry_id], a)
	defer provider_api.destroy_batch(&read)
	if read_err.kind != .None do return merge_unclear(x, read_err, a)
	kind := remote_kind(action)
	switch durable.next_move(kind, look, x.sent) {
	case .Stop: return merge_unclear(x, stop_reason(w, action, look, record, exact, x.sent, a), a)
	case .Confirm: return confirm_remote(w, x, action, record, a)
	case .Send:
		p := w.provider
		batch: provider_api.Batch
		problem: provider_api.Fault
		if kind == .Delete {
			problem = p.remove(p.data, action.pin.id, a)
		} else {
			mutation, err := make_mutation(w, action, same, a)
			if err.kind != .None do return err
			if kind == .Create {
				batch, problem = p.create(p.data, mutation, a)
			} else {
				batch, problem = p.update(p.data, mutation, a)
			}
		}
		defer provider_api.destroy_batch(&batch)
		if problem.err.kind != .None {
			if provider_api.outcome_unknown(problem) {
				x.uncertain = true
				x.sent += 1
				x.unclear = join_faults(x.unclear, problem.err, a)
				return {}
			}
			x.uncertain = x.uncertain || kind == .Delete
			return merge_unclear(x, problem.err, a)
		}
		if kind != .Delete {
			record = nil
			if len(batch.records) == 1 do record = &batch.records[0]
			if err := intended_error(w, action, record); err.kind != .None {
				x.uncertain = true
				return merge_unclear(x, err, a)
			}
		}
		return confirm_remote(w, x, action, record, a)
	}
	return fault.fixed(1, "invalid remote action decision")
}

@(private)
merge_unclear :: proc(x: ^Execution, err: fault.Error, a: mem.Allocator) -> fault.Error {
	previous := x.unclear
	x.unclear = {}
	return join_faults(previous, err, a)
}

@(private)
confirm_remote :: proc(w: ^Work, x: ^Execution, action: ^model.Action, record: ^model.Record, a: mem.Allocator) -> fault.Error {
	x.uncertain = true
	c, invalid := confirmation(action_effect(w.plan, action), action, record, a)
	if invalid.kind != .None do return invalid
	if err := add_confirmation(w, x, action, c, record, a); err.kind != .None do return err
	fault.destroy(&x.unclear)
	x.uncertain = false
	x.sent = 0
	x.remote_started = false
	x.unsaved = true
	return {}
}
