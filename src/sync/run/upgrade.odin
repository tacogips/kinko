package run

import "core:mem"
import "core:slice"
import "core:strings"
import sync ".."
import "../model"
import "../../fault"
import "../../provider"
import "../../vault"

Upgrade_Mode :: enum u8 { Create, Adopt, Resume, Clear }
Upgrade_Work :: struct {
	action: ^model.Action,
	baseline: ^model.Baseline,
	mode: Upgrade_Mode,
	new_id: string,
}
@(private)
Upgrade_Selection :: struct { entry: model.Digest, work: Upgrade_Work }

@(private)
collision :: proc(name: string, a: mem.Allocator) -> fault.Error {
	return model.quoted_error("metadata-upgrade collision on remote name %s", name, a)
}

@(private)
upgrade_old_id :: proc(base: ^model.Baseline, c: ^model.Context, a: mem.Allocator) -> (model.Identity, fault.Error) {
	id := base.identity
	path, ae := strings.concatenate({"local:", base.local_path}, a)
	if ae != nil do return {}, fault.out_of_memory()
	id.path = path
	id.provider, id.realm, id.machine = c.boundary.identity, c.boundary.realm, c.machine
	return id, {}
}

@(private)
matches_base :: proc(w: ^Work, action: ^model.Action, base: ^model.Baseline, record: ^model.Record) -> bool {
	return record != nil && record.id == base.record_id && record.revision == base.revision &&
		action.intended_value_sha256 == base.value_sha256 && is_intended(w, action, record)
}

@(private)
plan_upgrade :: proc(w: ^Work, records: []model.Record, o: Reconcile_Options, a: mem.Allocator) -> ([]Upgrade_Work, fault.Error) {
	if !w.format.has_metadata do return nil, fault.fixed(1, "provider format does not support metadata upgrades")
	by_id, ae := make(map[string]^model.Record, len(records), a)
	if ae != nil do return nil, fault.out_of_memory()
	defer delete(by_id)
	for &record in records {
		if !w.format.in_boundary(w.ctx, &record) do continue
		if record.id in by_id do return nil, model.quoted_error("duplicate remote secret id %s", record.id, a)
		if _, err := map_insert(&by_id, record.id, &record); err != nil do return nil, fault.out_of_memory()
	}
	actions, action_err := make([dynamic]model.Action, 0, len(w.state.baselines), a)
	if action_err != nil do return nil, fault.out_of_memory()
	rows, row_err := make([dynamic]Upgrade_Selection, 0, len(w.state.baselines), a)
	if row_err != nil do return nil, fault.out_of_memory()
	defer delete(rows)
	u, unfinished := w.state.upgrade.?
	selector := o.selector
	for &base in w.state.baselines {
		id := base.identity
		if base.local_path == "" || !strings.has_prefix(id.path, "logical:") || !sync.includes(&selector, id) do continue
		work := Upgrade_Work{baseline = &base}
		old_id := base.record_id
		if unfinished && (u.new.id == old_id || u.old.id == old_id) {
			if (u.phase == .Created && base.record_id != u.old.id) || (u.phase == .State_Replaced && base.record_id != u.new.id) {
				return nil, fault.fixed(1, "metadata-upgrade checkpoint belongs to a different old/new pair")
			}
			old_id = u.old.id
			work.mode, work.new_id = .Resume, u.new.id
			if u.new.id == base.record_id && by_id[old_id] == nil do work.mode = .Clear
		}
		old := by_id[old_id]
		if old == nil && work.mode != .Clear do return nil, model.quoted_error("metadata-upgrade old secret %s is absent", old_id, a)
		name, metadata, metadata_err := w.format.intended(id, a)
		if metadata_err.kind != .None do return nil, metadata_err
		action := model.Action{
			entry_id = model.entry_id(id), identity = id, kind = .Update, local = true, remote = true, baseline = true,
			pinned = true, needs = {.Read, .Delete, .Write}, reason = "replace format-1 metadata with format-2 metadata",
			intended_name = name, intended_metadata_sha256 = model.sha256_hex(metadata), intended_value_sha256 = base.value_sha256,
		}
		local_scope := vault.find_scope(&w.snapshot.data, {id.profile, base.local_path, false})
		local_ok := false
		if local_scope != nil {
			value, present := local_scope^[id.key]
			local_ok = present && model.sha256_hex(value) == base.value_sha256
		}
		if work.mode == .Clear {
			if !local_ok || !matches_base(w, &action, &base, by_id[work.new_id]) {
				return nil, model.quoted_error("metadata-upgrade value mismatch for secret %s", base.record_id, a)
			}
			action.pin = u.old
		} else {
			if work.mode == .Create && old.name == name && model.sha256_hex(old.metadata) == action.intended_metadata_sha256 do continue
			old_identity, identity_err := upgrade_old_id(&base, w.ctx, a)
			if identity_err.kind != .None do return nil, identity_err
			obs, observed_err := w.format.observe(w.ctx, (cast([^]model.Record)old)[:1], a)
			if observed_err.kind == .Out_Of_Memory do return nil, observed_err
			if observed_err.kind != .None || len(obs) != 1 || obs[0].identity != old_identity {
				fault.destroy(&observed_err)
				return nil, model.quoted_error("metadata-upgrade old secret %s does not exactly match format-1 state", base.record_id, a)
			}
			action.pin = obs[0].pin
			if !local_ok || action.pin.value_sha256 != base.value_sha256 {
				return nil, model.quoted_error("metadata-upgrade value mismatch for secret %s", base.record_id, a)
			}
			look, proposed, _ := look_create(w, &action, records)
			if work.mode == .Resume {
				if by_id[work.new_id] == nil do return nil, fault.fixed(1, "resume exact metadata replacement: secret is absent")
				if invalid := w.format.check_pin(&u.old, old, a); invalid.kind != .None do return nil, invalid
				if look != .Intended || proposed.id != work.new_id do return nil, collision(name, a)
				if invalid := w.format.check_pin(&u.new, proposed, a); invalid.kind != .None {
					fault.destroy(&invalid)
					return nil, collision(name, a)
				}
			} else if look == .Intended {
				new_id, alloc_err := strings.clone(proposed.id, a)
				if alloc_err != nil do return nil, fault.out_of_memory()
				work.mode, work.new_id = .Adopt, new_id
			} else if look != .Absent {
				return nil, collision(name, a)
			}
		}
		if _, err := append(&actions, action); err != nil do return nil, fault.out_of_memory()
		if _, err := append(&rows, Upgrade_Selection{action.entry_id, work}); err != nil do return nil, fault.out_of_memory()
	}
	if len(actions) == 0 do return nil, fault.fixed(1, "effective sync selection is empty for a mutating workflow", .Empty_Selection)
	w.plan.actions = actions[:]
	m := Maintenance{upgrade_metadata = true}
	if err := finish_maintenance(w.plan, w.format, &m, a); err.kind != .None do return nil, err
	slice.sort_by(rows[:], proc(l, r: Upgrade_Selection) -> bool { return model.digest_less(l.entry, r.entry) })
	work, work_err := make([]Upgrade_Work, len(rows), a)
	if work_err != nil do return nil, fault.out_of_memory()
	for &row, i in rows {
		row.work.action = &w.plan.actions[i]
		work[i] = row.work
	}
	for row, i in work {
		if row.mode != .Resume && row.mode != .Clear do continue
		copy(work[1:i+1], work[:i])
		work[0] = row
		break
	}
	return work, {}
}

@(private)
reconcile_upgrade :: proc(h: ^Host, s: ^Snapshot, p: ^provider.Provider, f: ^model.Format, state: ^model.State, c, runtime: ^model.Context, batch: ^provider.Batch, o: Reconcile_Options, a: mem.Allocator) -> fault.Error {
	plan := model.Plan{operation = .Reconcile, provider_identity = c.boundary.identity, selector_digest = o.selector.digest}
	w := Work{host = h, snapshot = s, provider = p, format = f, state = state, ctx = c, plan = &plan}
	work, err := plan_upgrade(&w, batch.records, o, a)
	if err.kind != .None do return err
	provider.destroy_batch(batch)
	if o.yes {
		if apply_err := apply_upgrade(&w, work, runtime, a); apply_err.kind != .None do return apply_err
	}
	return print_plan(&h.rt.stdout, &plan, f, o.yes, o.json, a)
}

@(private)
check_upgrade_old :: proc(w: ^Work, action: ^model.Action, a: mem.Allocator) -> (provider.Batch, fault.Error) {
	batch, problem := raw_one(w.provider, action.pin.id, a)
	if problem.err.kind != .None do return batch, problem.err
	return batch, w.format.check_pin(&action.pin, &batch.records[0], a)
}

@(private)
preflight_upgrade :: proc(w: ^Work, work: []Upgrade_Work, u: ^model.Upgrade, a: mem.Allocator) -> fault.Error {
	for c in ([]model.Capability{.Read, .Delete, .Write}) {
		if err := provider.require(w.provider, {c}, a).err; err.kind != .None do return err
	}
	batch, problem := w.provider.list(w.provider.data, a)
	defer provider.destroy_batch(&batch)
	if problem.err.kind != .None do return problem.err
	for row in work {
		if row.mode == .Clear {
			for record in batch.records {
				if record.id == row.action.pin.id do return model.quoted_error("metadata-upgrade old secret %s is present again", record.id, a)
			}
			replacement, read_err := raw_one(w.provider, row.new_id, a)
			defer provider.destroy_batch(&replacement)
			if read_err.err.kind != .None do return fault.wrap(read_err.err, "resume exact metadata replacement", a)
			if !matches_base(w, row.action, row.baseline, &replacement.records[0]) {
				return model.quoted_error("metadata-upgrade value mismatch for secret %s", row.new_id, a)
			}
			continue
		}
		old, old_err := check_upgrade_old(w, row.action, a)
		defer provider.destroy_batch(&old)
		if old_err.kind != .None do return old_err
		look, record, _ := look_create(w, row.action, batch.records)
		if row.mode == .Create {
			if look != .Absent do return collision(row.action.intended_name, a)
			continue
		}
		if look != .Intended || record.id != row.new_id do return collision(row.action.intended_name, a)
		if row.mode == .Resume {
			if err := w.format.check_pin(&u.new, record, a); err.kind != .None {
				fault.destroy(&err)
				return collision(row.action.intended_name, a)
			}
		}
	}
	return {}
}

@(private)
replacement_record :: proc(w: ^Work, row: Upgrade_Work, old: ^model.Record, u: ^model.Upgrade, a: mem.Allocator) -> (provider.Batch, fault.Error) {
	p := w.provider
	id := row.new_id
	prefix := "resume exact metadata replacement"
	if row.mode == .Create {
		name, metadata, err := w.format.intended(row.action.identity, a)
		if err.kind != .None do return {}, err
		if name != row.action.intended_name || model.sha256_hex(metadata) != row.action.intended_metadata_sha256 {
			return {}, fault.fixed(1, "metadata-upgrade intended metadata changed")
		}
		created, problem := p.create(p.data, {identity = row.action.identity, name = name, metadata = metadata, value = old.value}, a)
		defer provider.destroy_batch(&created)
		if problem.err.kind != .None do return {}, fault.wrap(problem.err, "create metadata replacement", a)
		if len(created.records) != 1 || created.records[0].id == "" {
			return {}, fault.fixed(1, "metadata replacement read-back does not match the exact intended record")
		}
		id = created.records[0].id
		prefix = "read back metadata replacement"
		read, get_err := raw_one(p, id, a)
		if get_err.err.kind != .None do return read, fault.wrap(get_err.err, prefix, a)
		return read, check_replacement(w, row, &read.records[0], u, a)
	}
	read, get_err := raw_one(p, id, a)
	if get_err.err.kind != .None do return read, fault.wrap(get_err.err, prefix, a)
	return read, check_replacement(w, row, &read.records[0], u, a)
}

@(private)
check_replacement :: proc(w: ^Work, row: Upgrade_Work, r: ^model.Record, u: ^model.Upgrade, a: mem.Allocator) -> fault.Error {
	if r.id == row.action.pin.id || !is_intended(w, row.action, r) {
		return fault.fixed(1, "metadata replacement read-back does not match the exact intended record")
	}
	if row.mode == .Resume do return w.format.check_pin(&u.new, r, a)
	return {}
}

@(private)
apply_upgrade :: proc(w: ^Work, work: []Upgrade_Work, runtime: ^model.Context, a: mem.Allocator) -> fault.Error {
	if err := check_maintenance(w.plan, w.format, .Reconcile, a); err.kind != .None do return err
	u, unfinished := w.state.upgrade.?
	if unfinished && work[0].mode != .Resume && work[0].mode != .Clear {
		return fault.fixed(1, "metadata-upgrade checkpoint belongs to a different old/new pair")
	}
	if err := preflight_upgrade(w, work, &u, a); err.kind != .None do return err
	changes, ae := make([dynamic]model.Change, 0, len(work), a)
	if ae != nil do return fault.out_of_memory()
	defer delete(changes)
	reader := Reader{provider = w.provider}
	for row in work {
		if row.mode != .Clear {
			old, old_err := check_upgrade_old(w, row.action, a)
			defer provider.destroy_batch(&old)
			if old_err.kind != .None do return old_err
			replacement, read_err := replacement_record(w, row, &old.records[0], &u, a)
			defer provider.destroy_batch(&replacement)
			if read_err.kind != .None do return read_err
			record := &replacement.records[0]
			if row.mode != .Resume {
				obs, err := w.format.observe(w.ctx, replacement.records, a)
				if err.kind != .None do return err
				if len(obs) != 1 do return fault.fixed(1, "metadata replacement read-back does not match the exact intended record")
				u = {row.action.pin, obs[0].pin, .Created}
				if persist := save_maintenance(w, runtime, changes[:], nil, u, a); persist.kind != .None {
					return fault.wrap(persist, "persist created metadata replacement checkpoint", a)
				}
			}
			if u.phase == .Created {
				c, err := confirmation(.Write_Remote, row.action, record, a)
				if err.kind != .None do return err
				change, change_err := record_change(w, row.action, c, record, a)
				if change_err.kind != .None do return change_err
				change.baseline.local_path = row.baseline.local_path
				if _, append_err := append(&changes, change); append_err != nil do return fault.out_of_memory()
				u.phase = .State_Replaced
				if persist := save_maintenance(w, runtime, changes[:], nil, u, a); persist.kind != .None {
					return fault.wrap(persist, "persist replaced metadata baseline", a)
				}
			}
			immediate, immediate_err := check_upgrade_old(w, row.action, a)
			defer provider.destroy_batch(&immediate)
			if immediate_err.kind != .None do return fault.wrap(immediate_err, "immediate old metadata recheck", a)
			if err := delete_once(&reader, row.action.pin.id, a); err.kind != .None do return err
		}
		if err := save_maintenance(w, runtime, changes[:], nil, nil, a); err.kind != .None {
			return fault.wrap(err, "persist completed metadata upgrade", a)
		}
	}
	return {}
}
