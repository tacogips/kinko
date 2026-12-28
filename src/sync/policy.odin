package kinko_sync

import "core:mem"
import "core:slice"
import "../fault"
import "kernel"
import "model"

Conflict_Policy :: enum u8 { Fail, Local, Remote, Skip }
Rule :: struct { entry_id: string, by: kernel.Resolution }

parse_conflict_policy :: proc(s: string, a: mem.Allocator) -> (Conflict_Policy, fault.Error) {
	switch s {
	case "", "fail": return .Fail, {}
	case "local": return .Local, {}
	case "remote": return .Remote, {}
	case "skip": return .Skip, {}
	case: return {}, model.quoted_error("unsupported conflict policy %s", s, a)
	}
}

parse_resolution :: proc(s: string, a: mem.Allocator) -> (kernel.Resolution, fault.Error) {
	for r in kernel.Resolution {
		if r != .None && s == model.resolution_name(r) do return r, {}
	}
	return {}, model.quoted_error("unsupported conflict resolution %s", s, a)
}

parse_delete_mode :: proc(s: string, a: mem.Allocator) -> (kernel.Delete_Mode, fault.Error) {
	switch s {
	case "", "auto": return .Auto, {}
	case "keep": return .Keep, {}
	case "confirm": return .Confirm, {}
	case: return {}, model.quoted_error("unsupported sync deletion mode %s", s, a)
	}
}

resolve_conflicts :: proc(p: ^model.Plan, f: ^model.Format, policy: Conflict_Policy, rules: []Rule, force: bool, a: mem.Allocator) -> fault.Error {
	if p == nil do return fault.fixed(1, "sync plan is nil")
	if force && (policy != .Fail || len(rules) > 0) do return fault.fixed(1, "force cannot be combined with explicit conflict policy or resolution rules")
	rule_by_id, map_err := make(map[model.Digest]kernel.Resolution, len(p.conflicts), a)
	if map_err != nil do return fault.out_of_memory()
	defer delete(rule_by_id)
	for &conflict in p.conflicts {
		if conflict.entry_id in rule_by_id do return model.message(a, "duplicate conflict entry %s", model.digest_text(&conflict.entry_id))
		if _, err := map_insert(&rule_by_id, conflict.entry_id, .None); err != nil do return fault.out_of_memory()
	}
	remaining := len(p.conflicts)
	for rule in rules {
		id, _ := model.digest_from_text(rule.entry_id)
		prior, exists := rule_by_id[id]
		if !exists do return model.message(a, "resolution rule %s matches no current conflict", rule.entry_id)
		if prior != .None do return model.message(a, "duplicate resolution rule %s", rule.entry_id)
		if model.resolution_name(rule.by) == "" do return model.message(a, "resolution rule %s: unsupported conflict resolution \"\"", rule.entry_id)
		if _, err := map_insert(&rule_by_id, id, rule.by); err != nil do return fault.out_of_memory()
	}
	by: kernel.Resolution
	switch policy {
	case .Fail:
	case .Local: by = .Local
	case .Remote: by = .Remote
	case .Skip: by = .Skip
	}
	if force && len(p.conflicts) > 0 {
		#partial switch p.operation {
		case .Push: by = .Local
		case .Pull: by = .Remote
		case: return model.message(a, "force is not supported for %s", model.operation_name(p.operation))
		}
	}
	working := p^
	alloc_err: mem.Allocator_Error
	working.actions, alloc_err = slice.clone(p.actions, a)
	if alloc_err != nil do return fault.out_of_memory()
	for &action in working.actions {
		explicit, exists := rule_by_id[action.entry_id]
		if !exists do continue
		want := explicit if explicit != .None else by
		if want == .None do continue
		resolved := kernel.resolve(want, action.local, action.remote, action.remote_delete_allowed)
		if resolved.refusal != .None {
			return model.message(a, "resolve conflict %s: %s", model.digest_text(&action.entry_id), refusal_text(resolved.refusal))
		}
		action.kind, action.resolution = resolved.kind, resolved.resolution
		reason, err := join_text(a, {"conflict resolved by ", model.resolution_name(action.resolution)})
		if err.kind != .None do return err
		action.reason = reason
		action.needs = needs_for(p.operation, &action)
		if kernel.effect(model.target_side(p.operation), action.kind, action.resolution) == .Write_Remote && action.intended_value_sha256 == {} {
			if intended := set_intended(&action, f, a); intended.kind != .None do return intended
		}
		remaining -= 1
	}
	working.conflicts, alloc_err = make([]model.Conflict, remaining, a)
	if alloc_err != nil do return fault.out_of_memory()
	index := 0
	for &conflict in p.conflicts {
		if by != .None || rule_by_id[conflict.entry_id] != .None do continue
		working.conflicts[index] = conflict
		index += 1
	}
	_ = model.finish_plan(&working, f, a)
	p^ = working
	return {}
}

limit_deletions :: proc(p: ^model.Plan, f: ^model.Format, mode: kernel.Delete_Mode, yes: bool, a: mem.Allocator) -> fault.Error {
	if p == nil do return fault.fixed(1, "sync plan is nil")
	working := p^
	alloc_err: mem.Allocator_Error
	working.actions, alloc_err = slice.clone(p.actions, a)
	if alloc_err != nil do return fault.out_of_memory()
	deletions := false
	for &action in working.actions {
		if action.kind != .Delete do continue
		deletions = true
		effect := kernel.effect(model.target_side(p.operation), action.kind, action.resolution)
		limited := kernel.limit_deletion(mode, action.kind, effect, action.remote_delete_allowed)
		if limited.refused {
			return model.message(a, "remote deletion %s lacks baseline, ownership, or exact prune acknowledgement", model.digest_text(&action.entry_id))
		}
		if limited.kind != action.kind {
			action.kind = limited.kind
			action.reason = "deletion retained by keep policy"
		}
		action.needs = needs_for(p.operation, &action)
	}
	if mode == .Confirm && deletions && !yes do return fault.fixed(1, "confirm deletion mode requires yes for a plan containing deletions")
	working.conflicts, alloc_err = slice.clone(p.conflicts, a)
	if alloc_err != nil do return fault.out_of_memory()
	_ = model.finish_plan(&working, f, a)
	p^ = working
	return {}
}

@(private)
refusal_text :: proc(refusal: kernel.Refusal) -> string {
	texts := [?]string{
		"", "cannot delete an absent local side", "cannot delete an absent remote side",
		"remote deletion lacks baseline, ownership, or exact prune acknowledgement",
		"local-wins remote deletion lacks ownership proof", "remote resolution has no present side",
	}
	return texts[refusal]
}
