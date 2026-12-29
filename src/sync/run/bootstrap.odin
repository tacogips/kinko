package run

import "core:mem"
import "core:slice"
import "core:strings"
import sync ".."
import "../kernel"
import "../model"
import "../../fault"
import "../../gostd"
import "../../provider"
import "../../vault"

Bootstrap_Target :: struct { entry_id: model.Digest, present: bool, value_sha256: model.Digest }
Bootstrap_Plan :: struct {
	source, target, provider_identity: string,
	selector_digest, path_map_digest, digest: model.Digest,
	read_set: []model.Pin,
	target_read_set: []Bootstrap_Target,
	actions: []model.Action,
	conflicts: []model.Conflict,
}

plan_bootstrap :: proc(data: ^vault.Vault_Data, records: []model.Record, c: ^model.Context, f: ^model.Format, o: Bootstrap_Options, a: mem.Allocator) -> (Bootstrap_Plan, fault.Error) {
	if !vault.is_valid_machine_id(o.from_machine) || !vault.is_valid_machine_id(c.machine) {
		return {}, fault.fixed(1, "bootstrap source and target machine ids must be valid")
	}
	if o.from_machine == c.machine do return {}, fault.fixed(1, "bootstrap source and target machine ids must differ")
	if err := f.check_context(c, a); err.kind != .None do return {}, err
	if !o.merge {
		local, err := collect_local(data, f, a)
		if err.kind != .None do return {}, err
		if len(local) != 0 do return {}, fault.fixed(1, "bootstrap target contains user secret entries; --merge is required")
	}
	if err := sync.check_path_maps(c.path_maps, a); err.kind != .None do return {}, err
	map_digest, map_err := sync.path_map_digest(c.path_maps, a)
	if map_err.kind != .None do return {}, map_err
	source := c^
	source.machine = o.from_machine
	observed, err := f.observe(&source, records, a)
	if err.kind != .None do return {}, err
	ids, ae := make([]model.Identity, len(observed), a)
	if ae != nil do return {}, fault.out_of_memory()
	defer delete(ids, a)
	for row, i in observed do ids[i] = row.identity
	selector := o.selector
	selected, select_err := sync.select(&selector, ids, a)
	if select_err.kind != .None do return {}, select_err
	defer delete(selected, a)
	count := 0
	for yes in selected { if yes do count += 1 }
	if count == 0 do return {}, fault.fixed(1, "effective bootstrap selection is empty", .Empty_Selection)
	p := Bootstrap_Plan{
		source = source.machine, target = c.machine, provider_identity = c.boundary.identity,
		selector_digest = selector.digest, path_map_digest = map_digest,
	}
	p.actions, ae = make([]model.Action, count, a)
	if ae != nil do return {}, fault.out_of_memory()
	p.read_set, ae = make([]model.Pin, count, a)
	if ae != nil do return {}, fault.out_of_memory()
	p.target_read_set, ae = make([]Bootstrap_Target, count, a)
	if ae != nil do return {}, fault.out_of_memory()
	targets, target_err := make(map[model.Digest]bool, count, a)
	if target_err != nil do return {}, fault.out_of_memory()
	defer delete(targets)
	j := 0
	for row, i in observed {
		if !selected[i] do continue
		id := row.identity
		id.machine = c.machine
		scope, scope_err := sync.local_scope_of(id, c.path_maps, a)
		if scope_err.kind != .None do return {}, fault.wrap(scope_err, "materialize bootstrap identity", a)
		if id.scope == model.SCOPE_PATH && strings.has_prefix(id.path, "logical:") {
			id.path, ae = strings.concatenate({"local:", scope.path}, a)
			if ae != nil do return {}, fault.out_of_memory()
		}
		entry := model.entry_id(id)
		if entry in targets do return {}, fault.fixed(1, "selected bootstrap sources collide after target path mapping")
		if _, insert_err := map_insert(&targets, entry, true); insert_err != nil do return {}, fault.out_of_memory()
		pin := target_pin(data, scope_ref(scope), id.key, entry)
		action := model.Action{entry_id = entry, identity = id, pinned = true, pin = row.pin, needs = {.Read}, local = pin.present, remote = true}
		if !pin.present {
			action.kind, action.reason = .Create, "missing from bootstrap target"
		} else if pin.value_sha256 == row.pin.value_sha256 {
			action.kind, action.reason = .Unchanged, "source and target hashes match"
		} else {
			action.kind, action.reason = .Conflict, "source and target hashes differ"
		}
		p.actions[j], p.read_set[j], p.target_read_set[j] = action, row.pin, pin
		j += 1
	}
	slice.sort_by(p.actions, proc(l, r: model.Action) -> bool { return model.digest_less(l.entry_id, r.entry_id) })
	slice.sort_by(p.read_set, proc(l, r: model.Pin) -> bool { return l.id < r.id })
	slice.sort_by(p.target_read_set, proc(l, r: Bootstrap_Target) -> bool { return model.digest_less(l.entry_id, r.entry_id) })
	if conflict_err := resolve_bootstrap(&p, o.policy, o.rules, a); conflict_err.kind != .None do return {}, conflict_err
	hash: model.Hash_Out
	for &action in p.actions {
		out := model.hash_output(&hash)
		model.put_action(&out, f, &action)
		action.id = model.hash_result(&hash)
	}
	p.digest = bootstrap_digest(&p, f)
	return p, {}
}

@(private)
target_pin :: proc(data: ^vault.Vault_Data, scope: vault.Scope_Ref, key: string, entry: model.Digest) -> Bootstrap_Target {
	pin := Bootstrap_Target{entry_id = entry}
	if values := vault.find_scope(data, scope); values != nil {
		if value, exists := values^[key]; exists {
			pin.present = true
			pin.value_sha256 = model.sha256_hex(value)
		}
	}
	return pin
}

@(private)
resolve_bootstrap :: proc(p: ^Bootstrap_Plan, policy: sync.Conflict_Policy, rules: []sync.Rule, a: mem.Allocator) -> fault.Error {
	by_id, ae := make(map[string]kernel.Resolution, len(rules), a)
	if ae != nil do return fault.out_of_memory()
	defer delete(by_id)
	ordered, clone_err := slice.clone(rules, a)
	if clone_err != nil do return fault.out_of_memory()
	defer delete(ordered, a)
	slice.sort_by(ordered, proc(l, r: sync.Rule) -> bool { return l.entry_id < r.entry_id })
	for rule in ordered {
		found := false
		for &action in p.actions {
			if action.kind == .Conflict && model.digest_text(&action.entry_id) == rule.entry_id {
				found = true
				break
			}
		}
		if !found do return model.message(a, "bootstrap resolution %s matches no current conflict", rule.entry_id)
		if rule.by != .Local && rule.by != .Remote && rule.by != .Skip {
			return model.message(a, "bootstrap conflict %s has unsupported resolution %q", rule.entry_id, model.resolution_name(rule.by))
		}
		if rule.entry_id in by_id do return model.message(a, "duplicate resolution for sync entry %s", rule.entry_id)
		if _, err := map_insert(&by_id, rule.entry_id, rule.by); err != nil do return fault.out_of_memory()
	}
	remaining, remaining_err := make([dynamic]model.Conflict, 0, len(p.actions), a)
	if remaining_err != nil do return fault.out_of_memory()
	for &action in p.actions {
		if action.kind != .Conflict do continue
		rule, explicit := by_id[model.digest_text(&action.entry_id)]
		if !explicit {
			switch policy {
			case .Fail: rule = .None
			case .Local: rule = .Local
			case .Remote: rule = .Remote
			case .Skip: rule = .Skip
			}
		}
		action.resolution = rule
		if rule == .Remote {
			action.kind = .Update
		} else if rule == .Local || rule == .Skip {
			action.kind = .Ignore
		} else if _, err := append(&remaining, model.Conflict{action.entry_id, action.reason, true, true, false, false}); err != nil {
			return fault.out_of_memory()
		}
	}
	p.conflicts = remaining[:]
	return {}
}

@(private)
bootstrap_digest :: proc(p: ^Bootstrap_Plan, f: ^model.Format) -> model.Digest {
	hash: model.Hash_Out
	out := model.hash_output(&hash)
	gostd.json_append_raw(&out, "{\"format\":1")
	model.put_string(&out, "source_machine_id", p.source)
	model.put_string(&out, "target_machine_id", p.target)
	model.put_string(&out, "provider_identity", p.provider_identity)
	model.put_string(&out, "selector_digest", model.digest_text(&p.selector_digest))
	model.put_string(&out, "path_map_digest", model.digest_text(&p.path_map_digest))
	model.put_string(&out, "plan_digest", "")
	gostd.json_append_raw(&out, ",\"read_set\":[")
	for &pin, i in p.read_set {
		if i > 0 do gostd.json_append_raw(&out, ",")
		f.put_pin(&out, &pin)
	}
	gostd.json_append_raw(&out, "],\"target_read_set\":[")
	for &pin, i in p.target_read_set {
		if i > 0 do gostd.json_append_raw(&out, ",")
		gostd.json_append_raw(&out, "{\"entry_id\":")
		model.put_json_string(&out, model.digest_text(&pin.entry_id))
		model.put_bool(&out, "present", pin.present)
		model.put_string(&out, "value_sha256", model.digest_text(&pin.value_sha256), true)
		gostd.json_append_raw(&out, "}")
	}
	gostd.json_append_raw(&out, "],\"actions\":[")
	for &action, i in p.actions {
		if i > 0 do gostd.json_append_raw(&out, ",")
		model.put_action(&out, f, &action)
	}
	gostd.json_append_raw(&out, "],\"conflicts\":[")
	for &conflict, i in p.conflicts {
		if i > 0 do gostd.json_append_raw(&out, ",")
		gostd.json_append_raw(&out, "{\"entry_id\":")
		model.put_json_string(&out, model.digest_text(&conflict.entry_id))
		model.put_string(&out, "reason", conflict.reason)
		model.put_bool(&out, "local_present", conflict.local)
		model.put_bool(&out, "remote_present", conflict.remote)
		gostd.json_append_raw(&out, "}")
	}
	gostd.json_append_raw(&out, "]}")
	return model.hash_result(&hash)
}

@(private)
same_bootstrap_pin :: proc(l, r: ^model.Pin) -> bool {
	return l.boundary.identity == r.boundary.identity && l.boundary.realm == r.boundary.realm &&
		slice.equal(l.boundary.attributes, r.boundary.attributes) && l.machine == r.machine &&
		l.id == r.id && l.name == r.name && l.revision == r.revision &&
		l.metadata_sha256 == r.metadata_sha256 && l.value_sha256 == r.value_sha256
}

check_bootstrap :: proc(p: ^Bootstrap_Plan, f: ^model.Format, a: mem.Allocator) -> fault.Error {
	if p == nil || !vault.is_valid_machine_id(p.source) || !vault.is_valid_machine_id(p.target) ||
	   p.source == p.target || !model.is_lower_hex(p.provider_identity, 64) ||
	   !model.is_lower_hex(model.digest_text(&p.selector_digest), 64) ||
	   !model.is_lower_hex(model.digest_text(&p.path_map_digest), 64) ||
	   !model.is_lower_hex(model.digest_text(&p.digest), 64) {
		return fault.fixed(1, "bootstrap plan has invalid identity or digest pins")
	}
	if p.digest != bootstrap_digest(p, f) do return fault.fixed(1, "bootstrap plan digest does not match its contents")
	if len(p.actions) != len(p.target_read_set) || len(p.actions) != len(p.read_set) {
		return fault.fixed(1, "bootstrap plan read sets do not cover every action")
	}
	read_set, ae := make(map[string]^model.Pin, len(p.read_set), a)
	if ae != nil do return fault.out_of_memory()
	defer delete(read_set)
	for &pin, i in p.read_set {
		if pin.id == "" do return fault.fixed(1, "bootstrap source read set contains an empty id")
		if i > 0 && p.read_set[i-1].id > pin.id do return fault.fixed(1, "bootstrap plan collections are not in canonical order")
		if pin.id in read_set do return fault.fixed(1, "bootstrap source read set contains a duplicate id")
		if _, err := map_insert(&read_set, pin.id, &pin); err != nil do return fault.out_of_memory()
	}
	hash: model.Hash_Out
	for &action, i in p.actions {
		target := &p.target_read_set[i]
		if i > 0 {
			if model.digest_less(action.entry_id, p.actions[i-1].entry_id) ||
			   model.digest_less(target.entry_id, p.target_read_set[i-1].entry_id) {
				return fault.fixed(1, "bootstrap plan collections are not in canonical order")
			}
			if target.entry_id == p.target_read_set[i-1].entry_id {
				return fault.fixed(1, "bootstrap target read set contains a duplicate identity")
			}
		}
		copy := action
		copy.id = {}
		out := model.hash_output(&hash)
		model.put_action(&out, f, &copy)
		if model.hash_result(&hash) != action.id do return fault.fixed(1, "bootstrap action digest does not match its contents")
		if !action.pinned do return fault.fixed(1, "bootstrap action lacks a source precondition")
		source := read_set[action.pin.id]
		if source == nil || !same_bootstrap_pin(source, &action.pin) {
			return fault.fixed(1, "bootstrap action differs from its source read-set pin")
		}
		if action.entry_id != target.entry_id do return fault.fixed(1, "bootstrap action lacks a target read-set pin")
		if action.identity.machine != p.target || action.pin.machine != p.source ||
		   action.pin.boundary.identity != p.provider_identity {
			return fault.fixed(1, "bootstrap action crosses a pinned identity boundary")
		}
		if action.identity.provider != p.provider_identity || action.identity.realm != action.pin.boundary.realm ||
		   action.entry_id != model.entry_id(action.identity) {
			return fault.fixed(1, "bootstrap action has invalid target identity pins")
		}
		if err := model.check_identity(action.identity, a); err.kind != .None do return fault.wrap(err, "bootstrap target identity is invalid", a)
		if action.kind == .Delete do return fault.fixed(1, "bootstrap plan must never contain a deletion")
	}
	return {}
}

apply_bootstrap :: proc(_: ^Host, s: ^Snapshot, p: ^Bootstrap_Plan, r: ^Reader, f: ^model.Format, a: mem.Allocator) -> fault.Error {
	if invalid := check_bootstrap(p, f, a); invalid.kind != .None do return invalid
	if len(p.conflicts) != 0 do return fault.fixed(1, "bootstrap plan contains unresolved conflicts")
	if s.meta.machine_id != p.target || r.provider.boundary.identity != p.provider_identity {
		return fault.fixed(1, "bootstrap action crosses a pinned identity boundary")
	}
	if problem := provider.require(r.provider, {.Read}, a); problem.err.kind != .None do return problem.err
	if r.provider.reread == nil do return fault.fixed(11, "sync provider capability unavailable: reread")
	stages, ae := make([]Staged, len(p.actions), a)
	if ae != nil do return fault.out_of_memory()
	defer delete(stages, a)
	for &action, i in p.actions {
		if action.kind != .Create && action.kind != .Update && action.kind != .Unchanged && action.kind != .Ignore {
			return model.message(a, "unsupported bootstrap action kind %d", int(action.kind))
		}
		place, err := sync.local_scope_of(action.identity, nil, a)
		if err.kind != .None do return err
		stages[i].scope = scope_ref(place)
		actual := target_pin(&s.data, stages[i].scope, action.identity.key, action.entry_id)
		if actual != p.target_read_set[i] do return fault.fixed(1, "bootstrap target changed after preview")
	}
	batches, batch_err := make([]provider.Batch, len(p.actions), a)
	if batch_err != nil do return fault.out_of_memory()
	defer {
		for &batch in batches do provider.destroy_batch(&batch)
		delete(batches, a)
	}
	for &action, i in p.actions {
		problem: provider.Fault
		batches[i], problem = read_one(r, action.pin.id, a)
		if problem.err.kind != .None do return fault.wrap(problem.err, "re-get bootstrap source secret", a)
		record := &batches[i].records[0]
		if err := f.check_pin(&action.pin, record, a); err.kind != .None do return err
		stages[i].value = record.value
	}
	for action, i in p.actions {
		if action.kind != .Create && action.kind != .Update do continue
		if vault.put_secret(&s.data, stages[i].scope, action.identity.key, stages[i].value) != nil do return fault.out_of_memory()
	}
	return {}
}

sync_bootstrap :: proc(h: ^Host, o: Bootstrap_Options) -> fault.Error {
	a := context.allocator
	d: ^provider.Descriptor
	err: fault.Error
	if o.provider != "" {
		d, err = choose(h, o.common, .Bootstrap, nil)
		if err.kind != .None do return err
	}
	machine, meta_err := initial_machine(h)
	if meta_err.kind != .None do return meta_err
	defer delete(machine, a)
	s: Snapshot
	defer close_snapshot(&s)
	if err = lock_snapshot(h, &s); err.kind != .None do return err
	if s.meta.machine_id != machine || !vault.is_valid_machine_id(s.meta.machine_id) {
		return fault.fixed(11, "Vault machine identity changed before bootstrap planning.")
	}
	if err = load_snapshot(h, {"Vault data could not be loaded for bootstrap.", "Encrypted config could not be loaded for bootstrap."}, &s); err.kind != .None do return err
	if d == nil {
		d, err = choose(h, o.common, .Bootstrap, &s)
		if err.kind != .None do return err
	}
	p, open_err := open_provider(h, o.common, &s, d, .Bootstrap, .Bootstrap)
	defer close_provider(&p)
	if open_err.kind != .None do return open_err
	c, maps_err := context_for(&s, &p, o.path_maps, a)
	if maps_err.kind != .None do return maps_err
	reader := Reader{provider = &p, sys = h.env.sys, policy = DEFAULT_RETRY}
	batch, problem := read_list(&reader, a)
	defer provider.destroy_batch(&batch)
	if problem.err.kind != .None do return provider_error(problem.err, {"Could not list ", d.label, " secrets for bootstrap."}, a)
	plan, plan_err := plan_bootstrap(&s.data, batch.records, &c, d.format, o, a)
	if plan_err.kind != .None do return plan_err
	provider.destroy_batch(&batch)
	if !o.yes || len(plan.conflicts) != 0 {
		if err = print_bootstrap(&h.rt.stdout, &plan, false, o.json, a); err.kind != .None {
			return command_error(err, 13, "Could not write bootstrap preview.", a)
		}
		if len(plan.conflicts) != 0 do return fault.fixed(11, "Bootstrap has unresolved conflicts.")
		return {}
	}
	if err = apply_bootstrap(h, &s, &plan, &reader, d.format, a); err.kind != .None do return err
	if _, save_err := vault.save_vault(h.env.sys, h.rt.opts.data_dir, &s.dek, &s.data, h.backing); save_err.kind != .None {
		return command_error(save_err, 13, "Could not atomically save the bootstrapped vault.", a)
	}
	if err = bootstrap_provenance(h, &s, &plan, a); err.kind != .None {
		return command_error(err, 13, "Vault was bootstrapped but provenance could not be saved.", a)
	}
	return print_bootstrap(&h.rt.stdout, &plan, true, o.json, a)
}
