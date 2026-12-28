package run

import "core:mem"
import "core:mem/virtual"
import "core:slice"
import "durable"
import "../model"
import "../kernel"
import sync ".."
import "../../fault"
import "../../vault"

@(private)
matches_scope :: proc(c: ^model.Checkpoint, p: ^model.Plan) -> bool {
	return c.operation == p.operation && c.provider_identity == p.provider_identity && c.selector_digest == p.selector_digest
}

@(private)
start_run :: proc(w: ^Work, checkpointed: bool, a: mem.Allocator) -> (durable.Start, model.Checkpoint, fault.Error) {
	stored := durable.Stored.None
	c: model.Checkpoint
	same, continues := false, false
	if checkpointed {
		if value, exists := w.state.checkpoint.?; exists {
			c = value
			stored = durable.Stored(u8(c.phase) + 1)
			if matches_scope(&c, w.plan) {
				if c.plan_digest == w.plan.digest {
					before, now: Output_Buffer
					l, r := buffer_output(&before, a), buffer_output(&now, a)
					defer delete(before.bytes)
					defer delete(now.bytes)
					for &action in c.actions do model.put_action(&l, w.format, &action)
					for &action in w.plan.actions do model.put_action(&r, w.format, &action)
					if before.err != nil || now.err != nil do return .Other_Plan, {}, fault.out_of_memory()
					same = string(before.bytes[:]) == string(now.bytes[:])
				}
				if !same && c.phase != .Complete {
					pending, ae := make(map[model.Digest]bool, len(c.actions) - len(c.confirmed), a)
					if ae != nil do return .Other_Plan, {}, fault.out_of_memory()
					defer delete(pending)
					for old in c.actions[len(c.confirmed):] {
						_, slot, _, entry_error := map_entry(&pending, old.id)
						if entry_error != nil do return .Other_Plan, {}, fault.out_of_memory()
						slot^ = true
					}
					continues = true
					for &action in w.plan.actions {
						if action_effect(w.plan, &action) != .None && !pending[action.id] {
							continues = false
							break
						}
					}
				}
			}
		}
	}
	start := durable.choose_start(stored, w.resume, same, continues)
	switch start {
	case .Fresh, .Same_Plan, .Continue: return start, c, {}
	case .No_Checkpoint: return start, {}, fault.fixed(1, "sync resume was required but no checkpoint exists")
	case .Superseded: return start, {}, fault.fixed(1, "sync resume was required but the existing checkpoint belongs to a completed run that does not match the current pinned plan")
	case .Must_Reset: return start, {}, fault.fixed(1, "an existing sync checkpoint must be reset before --resume=never")
	case .Other_Plan: return start, {}, fault.fixed(1, "validate sync resume checkpoint: sync checkpoint does not match the current pinned plan")
	}
	return start, {}, fault.fixed(1, "invalid sync resume decision")
}

drop_settled :: proc(rules: []sync.Rule, p: ^model.Plan, stored: Maybe(model.Checkpoint), a: mem.Allocator) -> ([]sync.Rule, fault.Error) {
	if len(rules) == 0 do return rules, {}
	result, ae := make([]sync.Rule, len(rules), a)
	if ae != nil do return nil, fault.out_of_memory()
	c, present := stored.?
	unfinished := present && c.phase != .Complete && matches_scope(&c, p)
	count := 0
	for rule in rules {
		i, found := slice.binary_search_by(p.actions, rule.entry_id, proc(action: model.Action, id: string) -> slice.Ordering {
			copy := action.entry_id
			key := model.digest_text(&copy)
			if key == id do return .Equal
			return .Less if key < id else .Greater
		})
		settled := unfinished && !found
		if found && p.actions[i].kind != .Conflict {
			action := p.actions[i]
			settled = ((rule.by == .Local || rule.by == .Remote) && (action.kind == .Adopt || action.kind == .Unchanged)) ||
				(rule.by != .Skip && !action.local && !action.remote)
			if !settled && unfinished {
				for &old in c.actions {
					if model.digest_text(&old.entry_id) != rule.entry_id do continue
					resolved := kernel.resolve(rule.by, old.local, old.remote, old.remote_delete_allowed)
					settled = resolved.refusal == .None && resolved.resolution == old.resolution
					break
				}
			}
		}
		if !settled {
			result[count] = rule
			count += 1
		}
	}
	return result[:count], {}
}

write_run_state :: proc(w: ^Work, changes: []model.Change, phase: model.Phase, confirmed: []model.Confirmed) -> fault.Error {
	if w.snapshot.state_key == "" do return {}
	checkpoint := model.Checkpoint{
		operation = w.plan.operation, provider_identity = w.plan.provider_identity,
		selector_digest = w.plan.selector_digest, plan_digest = w.plan.digest, actions = w.plan.actions,
		phase = phase, confirmed = confirmed,
	}
	edit := model.Edit{ctx = w.ctx, changes = changes}
	if .Reread in w.provider.capabilities do edit.checkpoint = &checkpoint
	if upgrade, present := w.state.upgrade.?; present {
		u := upgrade
		edit.upgrade = &u
		return save_edit(w.host, w.snapshot, w.format, &edit, context.allocator)
	}
	return save_edit(w.host, w.snapshot, w.format, &edit, context.allocator)
}

@(private)
save_edit :: proc(h: ^Host, s: ^Snapshot, f: ^model.Format, edit: ^model.Edit, a: mem.Allocator) -> fault.Error {
	// The config save consumes the encoding synchronously. Only its error can escape.
	scratch: virtual.Arena
	if virtual.arena_init_growing(&scratch) != nil do return fault.out_of_memory()
	defer virtual.arena_destroy(&scratch)
	temp := virtual.arena_allocator(&scratch)
	context.allocator, context.temp_allocator = temp, temp
	text, err := f.write_state(&s.stored, edit, temp)
	if err.kind == .None do err = save_entry(h, s, s.state_key, text, temp)
	if err.kind == .None do return {}
	defer fault.destroy(&err)
	return fault.fail(err.code, err.text, err.cause, err.kind, a)
}

@(private)
scope_ref :: proc(s: model.Scope) -> vault.Scope_Ref {
	return {s.profile, s.path, s.shared}
}

@(private)
local_value :: proc(w: ^Work, action: ^model.Action, a: mem.Allocator) -> (string, bool, fault.Error) {
	place, err := sync.local_scope_of(action.identity, w.ctx.path_maps, a)
	if err.kind != .None do return "", false, err
	scope := vault.find_scope(&w.snapshot.data, scope_ref(place))
	if scope == nil do return "", false, {}
	value, present := scope^[action.identity.key]
	return value, present, {}
}

parse_resume :: proc(s: string, a: mem.Allocator) -> (durable.Resume, fault.Error) {
	switch s {
	case "auto": return .Auto, {}
	case "require": return .Require, {}
	case "never": return .Never, {}
	}
	return .Auto, model.quoted_error("unsupported sync resume mode %s", s, a)
}
