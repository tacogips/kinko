package run

import "core:mem"
import "core:slice"
import "core:strings"
import sync ".."
import "../model"
import "../../fault"
import "../../gostd"
import "../../provider"
import "../../vault"

@(private)
RETIRED_WARNING := [1]string{"kinko cannot prove that another machine is retired"}

@(private)
Prune_Proof :: enum u8 { None, Owner, Checkpoint, Baseline }

@(private)
Prune_Record :: struct { revision: string, proof: Prune_Proof, mixed_revisions: bool }

@(private)
Prune_Index :: struct {
	baselines: map[model.Digest]^model.Baseline,
	owners: map[model.Digest]bool,
	records: map[string]Prune_Record,
}

@(private)
index_prune_state :: proc(state: ^model.State, data: ^vault.Vault_Data, index: ^Prune_Index, automatic, empty_scopes: bool, a: mem.Allocator) -> fault.Error {
	ae: mem.Allocator_Error
	capacity := len(state.owners)
	if automatic {
		capacity = max(capacity, len(state.baselines))
		if c, present := state.checkpoint.?; present && c.phase == .Complete {
			capacity = max(capacity, len(c.confirmed))
		}
		paths := 0
		for &base in state.baselines {
			if base.identity.scope == model.SCOPE_PATH do paths += 1
		}
		if paths > 0 {
			index.baselines, ae = make(map[model.Digest]^model.Baseline, paths, a)
			if ae != nil do return fault.out_of_memory()
			for &base in state.baselines {
				if base.identity.scope != model.SCOPE_PATH do continue
				_, slot, inserted, err := map_entry(&index.baselines, base.id)
				if err != nil do return fault.out_of_memory()
				if inserted do slot^ = &base
			}
		}
	}
	if empty_scopes {
		index.owners, ae = make(map[model.Digest]bool, len(state.owners), a)
		if ae != nil do return fault.out_of_memory()
	}
	index.records, ae = make(map[string]Prune_Record, capacity, a)
	if ae != nil do return fault.out_of_memory()
	for &owner in state.owners {
		if empty_scopes {
			if _, err := map_insert(&index.owners, owner.id, true); err != nil do return fault.out_of_memory()
		}
		proof := automatic && locally_absent(data, owner.identity, index.baselines[owner.id])
		if !proof && owner.revision == "" do continue
		_, slot, _, err := map_entry(&index.records, owner.record_id)
		if err != nil do return fault.out_of_memory()
		if owner.revision != "" {
			if slot.revision == "" {
				slot.revision = owner.revision
			} else if slot.revision != owner.revision {
				slot.mixed_revisions = true
			}
		}
		if proof do slot.proof = .Owner
	}
	return {}
}

@(private)
locally_absent :: proc(data: ^vault.Vault_Data, id: model.Identity, base: ^model.Baseline) -> bool {
	ref := vault.Scope_Ref{profile = id.profile, shared = id.scope == model.SCOPE_SHARED}
	if !ref.shared {
		if base != nil do ref.path = base.local_path
		if ref.path == "" && strings.has_prefix(id.path, "local:") do ref.path = id.path[len("local:"):]
		if ref.path == "" do return false
	}
	scope := vault.find_scope(data, ref)
	return scope == nil || id.key not_in scope^
}

@(private)
set_prune_proof :: proc(index: ^Prune_Index, record: string, proof: Prune_Proof) -> fault.Error {
	_, slot, _, err := map_entry(&index.records, record)
	if err != nil do return fault.out_of_memory()
	slot.proof = proof
	return {}
}

@(private)
prune_proofs :: proc(state: ^model.State, data: ^vault.Vault_Data, index: ^Prune_Index) -> fault.Error {
	if c, present := state.checkpoint.?; present && c.phase == .Complete {
		for confirm, i in c.confirmed {
			if confirm.record_id == "" || i >= len(c.actions) || confirm.action_id != c.actions[i].id do continue
			action := &c.actions[i]
			if baseline_after(c.operation, action) != .Record do continue
			if !locally_absent(data, action.identity, index.baselines[action.entry_id]) do continue
			if err := set_prune_proof(index, confirm.record_id, .Checkpoint); err.kind != .None do return err
		}
	}
	for &base in state.baselines {
		if !locally_absent(data, base.identity, &base) do continue
		if err := set_prune_proof(index, base.record_id, .Baseline); err.kind != .None do return err
	}
	return {}
}

@(private)
empty_prune_scopes :: proc(state: ^model.State, data: ^vault.Vault_Data, index: ^Prune_Index, selector: ^sync.Selector, a: mem.Allocator) -> ([]model.Identity, fault.Error) {
	Scope_Entry :: struct { digest: model.Digest, base: ^model.Baseline, path: string }
	ids, ae := make([dynamic]Scope_Entry, 0, len(state.baselines), a)
	if ae != nil do return nil, fault.out_of_memory()
	defer delete(ids)
	for &base in state.baselines {
		if base.identity.scope != model.SCOPE_PATH || base.local_path == "" || base.id not_in index.owners do continue
		values := vault.find_scope(data, {base.identity.profile, base.local_path, false})
		if values == nil || len(values^) != 0 do continue
		id := base.identity
		path, alloc_err := strings.concatenate({"local:", base.local_path}, a)
		if alloc_err != nil do return nil, fault.out_of_memory()
		id.path = path
		if sync.includes(selector, id) {
			if _, append_err := append(&ids, Scope_Entry{model.entry_id(id), &base, path}); append_err != nil do return nil, fault.out_of_memory()
		}
	}
	slice.sort_by(ids[:], proc(l, r: Scope_Entry) -> bool {
		left, right := l.digest, r.digest
		return string(left[:]) < string(right[:])
	})
	result, alloc_err := make([]model.Identity, len(ids), a)
	if alloc_err != nil do return nil, fault.out_of_memory()
	for row, i in ids {
		result[i] = row.base.identity
		result[i].path = row.path
	}
	return result, {}
}

plan_prune :: proc(records: []model.Record, state: ^model.State, data: ^vault.Vault_Data, c: ^model.Context, f: ^model.Format, o: Prune_Options, a: mem.Allocator) -> (model.Plan, Maintenance, fault.Error) {
	ctx := c^
	target := ctx.machine
	if o.machine != "" {
		if !vault.is_valid_machine_id(o.machine) do return {}, {}, fault.fixed(1, "prune machine id is invalid")
		target = o.machine
	}
	if target != ctx.machine && o.ack_retired_machine != target {
		return {}, {}, fault.fixed(1, "cross-machine prune requires an exactly matching retired-machine acknowledgement")
	}
	if o.ack_retired_machine != "" && o.ack_retired_machine != target {
		return {}, {}, fault.fixed(1, "retired-machine acknowledgement does not match the selected machine")
	}
	ctx.machine = target
	exact, ae := make(map[string]bool, len(o.secret_ids), a)
	if ae != nil do return {}, {}, fault.out_of_memory()
	defer delete(exact)
	for id in o.secret_ids {
		if gostd.trim_space(id) == "" do return {}, {}, fault.fixed(1, "prune secret id is empty")
		if id in exact do return {}, {}, model.quoted_error("duplicate prune secret id %s", id, a)
		if _, err := map_insert(&exact, id, false); err != nil do return {}, {}, fault.out_of_memory()
	}
	if f.survey == nil do return {}, {}, fault.fixed(1, "provider format does not support pruning")
	surveyed, survey_err := f.survey(&ctx, records, a)
	if survey_err.kind != .None do return {}, {}, survey_err
	slice.sort_by(surveyed, proc(l, r: model.Surveyed) -> bool {
		if l.what != r.what do return l.what < r.what
		return l.record.id < r.record.id
	})
	for &row in surveyed {
		if row.what == .Good || (row.record.id in exact && o.ack_malformed) do continue
		if row.what == .Malformed {
			return {}, {}, model.quoted_error("malformed machine-prefixed secret %s requires exact id and ack-malformed", row.record.id, a)
		}
		return {}, {}, model.quoted_error("duplicate machine-prefixed secret %s requires exact id and ack-malformed", row.record.id, a)
	}
	current := ""
	if len(state.baselines) != 0 {
		current = state.baselines[0].identity.machine
	} else if len(state.owners) != 0 {
		current = state.owners[0].identity.machine
	}
	index: Prune_Index
	defer {
		delete(index.baselines)
		delete(index.owners)
		delete(index.records)
	}
	automatic := target == current
	if err := index_prune_state(state, data, &index, automatic, o.empty_scopes, a); err.kind != .None do return {}, {}, err
	if automatic {
		if err := prune_proofs(state, data, &index); err.kind != .None do return {}, {}, err
	}
	p := model.Plan{operation = .Prune, provider_identity = ctx.boundary.identity, selector_digest = o.selector.digest}
	m: Maintenance
	if target != current do m.warnings = RETIRED_WARNING[:]
	actions, action_err := make([dynamic]model.Action, 0, len(surveyed), a)
	if action_err != nil do return {}, {}, fault.out_of_memory()
	candidates, candidate_err := make([dynamic]Prune_Candidate, 0, len(surveyed), a)
	if candidate_err != nil do return {}, {}, fault.out_of_memory()
	selector := o.selector
	for &row in surveyed {
		id := row.record.id
		_, explicit := exact[id]
		candidate := Prune_Candidate{secret_id = row.pin.id, pin = row.pin, malformed = row.what != .Good}
		if row.what == .Good {
			if !sync.includes(&selector, row.identity) do continue
			indexed := index.records[id]
			if indexed.proof == .None && !explicit do continue
			mismatch := indexed.revision != "" && (indexed.mixed_revisions || indexed.revision != row.record.revision)
			if mismatch && !explicit do continue
			switch indexed.proof {
			case .None: candidate.reason = "remote deletion explicitly acknowledged by immutable secret id"
			case .Owner: candidate.reason = "confirmed kinko ownership record with no local entry"
			case .Checkpoint: candidate.reason = "completed sync checkpoint with no local entry"
			case .Baseline: candidate.reason = "selected baseline tombstone"
			}
			if mismatch && indexed.proof != .None {
				candidate.reason = "ownership revision mismatch explicitly acknowledged by immutable secret id"
			}
			action_reason, alloc_err := strings.concatenate({"prune pinned remote secret: ", candidate.reason}, a)
			if alloc_err != nil do return {}, {}, fault.out_of_memory()
			if _, append_err := append(&actions, model.Action{
				entry_id = row.id, kind = .Delete, reason = action_reason, identity = row.identity,
				pinned = true, pin = row.pin, needs = {.Delete}, remote = true, remote_delete_allowed = true,
			}); append_err != nil do return {}, {}, fault.out_of_memory()
		} else {
			candidate.reason = "malformed metadata explicitly acknowledged" if row.what == .Malformed else "duplicate metadata explicitly acknowledged"
		}
		if _, append_err := append(&candidates, candidate); append_err != nil do return {}, {}, fault.out_of_memory()
		if explicit {
			slot := &exact[id]
			slot^ = true
		}
	}
	m.prune_candidates = candidates[:]
	p.actions = actions[:]
	missing := ""
	for id, used in exact {
		if !used && (missing == "" || id < missing) do missing = id
	}
	if missing != "" do return {}, {}, model.quoted_error("prune secret id %s is outside the selected machine, project, or selector boundary", missing, a)
	if o.empty_scopes {
		scopes, err := empty_prune_scopes(state, data, &index, &selector, a)
		if err.kind != .None do return {}, {}, err
		m.empty_scopes = scopes
	}
	if len(m.prune_candidates) == 0 && len(m.empty_scopes) == 0 {
		return {}, {}, fault.fixed(1, "effective sync selection is empty for a mutating workflow", .Empty_Selection)
	}
	if err := finish_maintenance(&p, f, &m, a); err.kind != .None do return {}, {}, err
	return p, m, {}
}

delete_once :: proc(r: ^Reader, id: string, a: mem.Allocator) -> fault.Error {
	p := r.provider
	problem := p.remove(p.data, id, a)
	if problem.err.kind == .None || !provider.outcome_unknown(problem) do return problem.err
	batch, checked := raw_one(p, id, a)
	defer provider.destroy_batch(&batch)
	if checked.class == .Not_Found {
		fault.destroy(&checked.err)
		fault.destroy(&problem.err)
		return {}
	}
	if checked.err.kind != .None {
		return join_faults(problem.err, fault.wrap(checked.err, "reconcile ambiguous delete by id", a), a)
	}
	return join_faults(problem.err, fault.fixed(1, "ambiguous delete left the secret present; deletion was not retried"), a)
}

@(private)
apply_prune :: proc(w: ^Work, m: ^Maintenance, runtime: ^model.Context, a: mem.Allocator) -> fault.Error {
	if err := check_maintenance(w.plan, w.format, .Prune, a); err.kind != .None do return err
	if len(m.prune_candidates) != 0 {
		if need := provider.require(w.provider, {.Delete}, a); need.err.kind != .None do return need.err
		if w.format.check_prune_pin == nil do return fault.fixed(1, "provider format does not support pinned pruning")
	}
	for &candidate in m.prune_candidates {
		batch, problem := raw_one(w.provider, candidate.secret_id, a)
		defer provider.destroy_batch(&batch)
		if problem.err.kind != .None do return model.quoted_wrap(problem.err, "preflight prune secret %s", candidate.secret_id, a)
		if invalid := w.format.check_prune_pin(&candidate.pin, candidate.malformed, &batch.records[0], a); invalid.kind != .None do return invalid
	}
	changes, changes_err := make([dynamic]model.Change, 0, len(w.state.baselines), a)
	if changes_err != nil do return fault.out_of_memory()
	defer delete(changes)
	disown, disown_err := make([dynamic]model.Digest, 0, len(w.state.owners), a)
	if disown_err != nil do return fault.out_of_memory()
	defer delete(disown)
	reader := Reader{provider = w.provider}
	for candidate in m.prune_candidates {
		if err := delete_once(&reader, candidate.secret_id, a); err.kind != .None {
			return model.quoted_wrap(err, "delete prune secret %s", candidate.secret_id, a)
		}
		for base in w.state.baselines {
			if base.record_id != candidate.secret_id do continue
			if _, err := append(&changes, model.Change{id = base.id, what = .Drop}); err != nil do return fault.out_of_memory()
		}
		for owner in w.state.owners {
			if owner.record_id != candidate.secret_id do continue
			if _, err := append(&disown, owner.id); err != nil do return fault.out_of_memory()
		}
		if err := save_maintenance(w, runtime, changes[:], disown[:], w.state.upgrade, a); err.kind != .None do return err
	}
	removed := false
	for id in m.empty_scopes {
		if id.scope != model.SCOPE_PATH || !strings.has_prefix(id.path, "local:") do continue
		ref := vault.Scope_Ref{id.profile, id.path[len("local:"):], false}
		values := vault.find_scope(&w.snapshot.data, ref)
		if values == nil || len(values^) != 0 do continue
		removed = vault.remove_scope(&w.snapshot.data, ref) || removed
		if len(w.snapshot.data.profiles[id.profile]) == 0 do vault.remove_profile(&w.snapshot.data, id.profile)
	}
	if removed {
		_, err := save_snapshot_vault(w.host, w.snapshot, a)
		if err.kind != .None do return err
		return save_maintenance(w, runtime, changes[:], disown[:], w.state.upgrade, a)
	}
	return {}
}

sync_prune :: proc(h: ^Host, o: Prune_Options) -> fault.Error {
	a := context.allocator
	s: Snapshot
	defer close_snapshot(&s)
	d, err := maintenance_snapshot(h, o.common, .Prune, false, &s)
	if err.kind != .None do return err
	p, open_err := maintenance_provider(h, o.common, &s, d, .Prune)
	defer close_provider(&p)
	if open_err.kind != .None do return open_err
	batch, problem := p.list(p.data, a)
	defer provider.destroy_batch(&batch)
	if problem.err.kind != .None do return fault.recode(problem.err, 1)
	if s.stored.format != 2 do return fault.fixed(1, "sync prune requires format-2 ownership state")
	runtime, maps_err := context_for(&s, &p, nil, a)
	if maps_err.kind != .None do return maps_err
	state, state_err := d.format.read_state(&s.stored, nil, a)
	if state_err.kind != .None do return state_err
	state.ctx, state.known = runtime, true
	c, infer_err := d.format.state_context(&state, a)
	if infer_err.kind != .None do return infer_err
	plan, m, plan_err := plan_prune(batch.records, &state, &s.data, &c, d.format, o, a)
	if plan_err.kind != .None do return plan_err
	provider.destroy_batch(&batch)
	if o.yes {
		w := Work{host = h, provider = &p, format = d.format, ctx = &c, plan = &plan, state = &state, snapshot = &s}
		if apply_err := apply_prune(&w, &m, &runtime, a); apply_err.kind != .None do return apply_err
	}
	return print_plan(&h.rt.stdout, &plan, d.format, o.yes, o.json, a)
}
