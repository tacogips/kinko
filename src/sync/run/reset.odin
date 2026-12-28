package run

import "core:mem"
import "core:strings"
import sync ".."
import "../model"
import "../../fault"
import "../../provider"

@(private)
RESET_WARNINGS := [1]string{"resetting sync history can make a future run unable to distinguish resurrection from deletion"}

plan_reset :: proc(stored: ^model.Stored, f: ^model.Format, o: Reset_Options, a: mem.Allocator) -> (model.Plan, Maintenance, fault.Error) {
	state: model.State
	if stored.format != 0 {
		var_err: fault.Error
		state, var_err = f.read_state(stored, nil, a)
		if var_err.kind != .None do return {}, {}, var_err
	}
	m := Maintenance{
		reset_baseline = o.baseline || !o.checkpoint,
		reset_checkpoint = o.checkpoint || !o.baseline,
		warnings = RESET_WARNINGS[:],
	}
	m.reset_checkpoint_unscoped = m.reset_checkpoint && o.selector.is_default
	p := model.Plan{operation = .Reset, selector_digest = o.selector.digest}
	if stored.format == 2 {
		if len(state.baselines) > 0 {
			p.provider_identity = state.baselines[0].boundary.identity
		} else if len(state.owners) > 0 {
			p.provider_identity = state.owners[0].provider_identity
		}
	}
	if p.provider_identity == "" {
		id := model.sha256_hex("kinko.sync.maintenance.local")
		identity, ae := strings.clone(model.digest_text(&id), a)
		if ae != nil do return {}, {}, fault.out_of_memory()
		p.provider_identity = identity
	}
	if m.reset_baseline {
		identities, ae := make([]model.Identity, len(state.baselines), a)
		if ae != nil do return {}, {}, fault.out_of_memory()
		defer delete(identities, a)
		for base, i in state.baselines do identities[i] = base.identity
		selector := o.selector
		selected, err := sync.select(&selector, identities, a)
		if err.kind != .None do return {}, {}, err
		defer delete(selected, a)
		actions, alloc_err := make([dynamic]model.Action, 0, len(identities), a)
		if alloc_err != nil do return {}, {}, fault.out_of_memory()
		for &base, i in state.baselines {
			if !selected[i] do continue
			action := model.Action{
				entry_id = model.entry_id(base.identity), identity = base.identity, kind = .Delete,
				baseline = true, reason = "reset selected baseline", intended_name = base.stored_key,
			}
			if _, append_err := append(&actions, action); append_err != nil do return {}, {}, fault.out_of_memory()
		}
		p.actions = actions[:]
	}
	if c, present := state.checkpoint.?; m.reset_checkpoint && present && c.selector_digest != p.selector_digest && !m.reset_checkpoint_unscoped {
		return {}, {}, fault.fixed(1, "checkpoint selector digest does not match the requested selector")
	}
	if len(p.actions) == 0 && !m.reset_checkpoint {
		return {}, {}, fault.fixed(1, "effective sync selection is empty for a mutating workflow", .Empty_Selection)
	}
	if err := finish_maintenance(&p, f, &m, a); err.kind != .None do return {}, {}, err
	return p, m, {}
}

sync_reset :: proc(h: ^Host, o: Reset_Options) -> fault.Error {
	a := context.allocator
	s: Snapshot
	defer close_snapshot(&s)
	d, err := maintenance_snapshot(h, o.common, .Reset, true, &s)
	if err.kind != .None do return err
	p, m, plan_err := plan_reset(&s.stored, d.format, o, a)
	if plan_err.kind != .None do return plan_err
	if o.yes {
		if check := check_maintenance(&p, d.format, .Reset, a); check.kind != .None do return check
		if s.stored.format == 0 do return provider.message(1, {d.label, " sync state is unavailable for reset"}, a)
		entries: Maybe([]string)
		if m.reset_baseline {
			keys, ae := make([]string, len(p.actions), a)
			if ae != nil do return fault.out_of_memory()
			defer delete(keys, a)
			for action, i in p.actions do keys[i] = action.intended_name
			entries = keys
			if save_err := apply_reset(h, &s, d.format, entries, m.reset_checkpoint, a); save_err.kind != .None do return save_err
		} else {
			if save_err := apply_reset(h, &s, d.format, nil, m.reset_checkpoint, a); save_err.kind != .None do return save_err
		}
	}
	return print_plan(&h.rt.stdout, &p, d.format, o.yes, o.json, a)
}

@(private)
apply_reset :: proc(h: ^Host, s: ^Snapshot, format: ^model.Format, entries: Maybe([]string), checkpoint: bool, a: mem.Allocator) -> fault.Error {
	text, err := format.forget(&s.stored, entries, checkpoint, a)
	if err.kind != .None do return err
	defer delete(text, a)
	return fault.wrap(save_entry(h, s, s.state_key, text, a), "persist encrypted sync reset", a)
}
