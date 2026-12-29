package run

import "core:mem"
import "core:strings"
import sync ".."
import "../model"
import "../../app"
import "../../fault"
import "../../provider"
import "../../vault"

@(private)
MACHINE_POLICY :: "Vault machine id is missing or invalid; run 'kinko migration --yes'."

@(private)
initial_machine :: proc(h: ^Host, before_login: ^vault.Meta = nil) -> (string, fault.Error) {
	meta, err := vault.load_meta(h.env.sys, h.rt.opts.data_dir, h.backing)
	if err.kind != .None do return "", load_error(err, "Vault metadata could not be loaded for sync.")
	defer vault.destroy_meta(&meta)
	id, ae := strings.clone(meta.machine_id, context.allocator)
	if ae != nil do return "", fault.out_of_memory()
	if before_login != nil {
		before_login^ = meta
		meta = {}
	}
	return id, {}
}

sync_direction :: proc(h: ^Host, o: Direction_Options) -> fault.Error {
	o := o
	a := context.allocator
	if o.operation != .Push && o.operation != .Pull {
		return fault.fixed(11, "Sync direction must be push or pull.")
	}
	leaf := provider.Leaf.Push if o.operation == .Push else provider.Leaf.Pull
	d: ^provider.Descriptor
	err: fault.Error
	if o.provider != "" {
		d, err = choose(h, o.common, leaf, nil, direction = &o)
		if err.kind != .None do return err
	}
	before_login: vault.Meta
	defer vault.destroy_meta(&before_login)
	initial := &before_login if d == nil || d.exchange else nil
	machine, meta_err := initial_machine(h, initial)
	if meta_err.kind != .None do return meta_err
	defer delete(machine, a)
	if !vault.is_valid_machine_id(machine) do return fault.fixed(11, MACHINE_POLICY)
	s: Snapshot
	defer close_snapshot(&s)
	if err = lock_snapshot(h, &s); err.kind != .None do return err
	if !vault.is_valid_machine_id(s.meta.machine_id) do return fault.fixed(11, MACHINE_POLICY)
	if err = load_snapshot(h, MAINTENANCE_TEXTS, &s); err.kind != .None do return err
	if d == nil {
		d, err = choose(h, o.common, leaf, &s, direction = &o)
		if err.kind != .None do return err
	}
	if d.exchange {
		// The password check precedes locking. A password rotation in that
		// interval can leave the DEK unchanged while invalidating the login.
		if s.meta.machine_id != before_login.machine_id || s.meta.wrapped_dek_pass_b64 != before_login.wrapped_dek_pass_b64 {
			return fault.fixed(10, "The vault password or identity changed while opening. Try again.")
		}
		vault.destroy_meta(&before_login)
		p, open_err := open_provider(h, o.common, &s, d, .Transfer, leaf)
		defer close_provider(&p)
		if open_err.kind != .None do return open_err
		if o.operation == .Push do return push_batch(h, &o, d, &p, &s, a)
		return pull_batch(h, &o, d, &p, &s, a)
	}
	vault.destroy_meta(&before_login)
	if d.state_key != "" {
		if err = open_state(&s, d, d.state_key); err.kind != .None do return err
	}
	p, open_err := open_provider(h, o.common, &s, d, .Transfer, leaf)
	defer close_provider(&p)
	if open_err.kind != .None do return open_err
	if d.state_key == "" {
		if err = open_state(&s, d, p.state_key); err.kind != .None do return err
	}
	c, context_err := context_for(&s, &p, o.path_maps, a)
	if context_err.kind != .None do return context_err
	local, collect_err := collect_local(&s.data, d.format, a)
	if collect_err.kind != .None do return collect_err
	batch, problem := p.list(p.data, a)
	defer provider.destroy_batch(&batch)
	if problem.err.kind != .None do return provider_error(problem.err, {"Could not list ", d.label, " secrets."}, a)
	state: model.State
	if s.stored.format != 0 {
		if d.format.read_state == nil {
			return command_error(fault.fixed(1, "provider has no sync state format"), 11, "Could not build the completion sync plan.", a)
		}
		state, err = d.format.read_state(&s.stored, &c, a)
		if err.kind != .None do return command_error(err, 11, "Could not build the completion sync plan.", a)
		if state.notice != "" {
			app.write_quiet(&h.rt.stderr, transmute([]byte)state.notice)
			app.write_quiet(&h.rt.stderr, transmute([]byte)string("\n"))
		}
	}
	selector := o.selector
	pinned, plan_err := sync.build_plan_from_state({o.operation, local, batch.records, nil, &selector, &c, d.format}, &state, a)
	if plan_err.kind != .None do return command_error(plan_err, 11, "Could not build the completion sync plan.", a)
	if .Reread in p.capabilities do provider.destroy_batch(&batch)
	checkpoint := state.checkpoint if .Reread in p.capabilities && s.state_key != "" else nil
	rules, rules_err := drop_settled(o.rules, &pinned, checkpoint, a)
	if rules_err.kind != .None do return rules_err
	if err = sync.resolve_conflicts(&pinned, d.format, o.policy, rules, o.force, a); err.kind != .None {
		return command_error(err, 11, "Invalid sync conflict resolution.", a)
	}
	if err = sync.limit_deletions(&pinned, d.format, o.delete_mode, o.yes, a); err.kind != .None {
		return command_error(err, 11, "Invalid sync deletion policy.", a)
	}
	if err = check_transfer_policy(&pinned, &p); err.kind != .None {
		return command_error(err, 11, "Invalid sync deletion policy.", a)
	}
	if o.dry_run || len(pinned.conflicts) > 0 {
		result, result_err := make_result(&pinned, len(pinned.actions), true, a)
		if result_err.kind != .None do return result_err
		if err = print_summary(&h.rt.stdout, &result, o.json, a); err.kind != .None {
			return command_error(err, 13, "Could not write completion sync preview.", a)
		}
		if len(pinned.conflicts) > 0 do return fault.fixed(15, "Synchronization has unresolved conflicts.")
		return {}
	}
	work := Work{
		host = h, provider = &p, format = d.format, ctx = &c, plan = &pinned, snapshot = &s, state = &state,
		records = batch.records, retry = o.retry, resume = o.resume, progress = {o.progress, &h.rt.stderr},
	}
	outcome := execute(&work, a)
	return direction_result(h, &o, d, outcome, a)
}

@(private)
direction_result :: proc(h: ^Host, o: ^Direction_Options, d: ^provider.Descriptor, outcome: Outcome, a: mem.Allocator) -> fault.Error {
	outcome := outcome
	err: fault.Error
	if outcome.show {
		err = print_summary(&h.rt.stdout, &outcome.result, o.json, a)
		if outcome.failed == .None do return err
		fault.destroy(&err)
	}
	if outcome.err.kind == .Out_Of_Memory do return outcome.err
	switch outcome.failed {
	case .None: return {}
	case .Run: return provider_error(outcome.err, {d.label, " completion sync did not complete."}, a)
	case .Vault: return command_error(outcome.err, 13, "Could not save the synchronized vault.", a)
	case .State: return command_error(outcome.err, 13, "Could not save encrypted completion sync state.", a)
	}
	return outcome.err
}
