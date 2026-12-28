#+test
package parity_sync_run

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import "../../../src/fault"
import "../../../src/provider"
import "../../../src/storage"
import "../../../src/sync"
import "../../../src/sync/kernel"
import "../../../src/sync/model"
import "../../../src/sync/run"
import "../../../src/vault"
import engine "../../fixture/sync_engine"
import fake "../../fixture/fake_bws"

@(test)
TestCompletedPushPruneProofRequiresSynchronization :: proc(t: ^testing.T) {
	for skip in ([2]bool{false, true}) {
		s: Test_Run
		defer teardown(&s)
		local := [3]int{1, 0, 3 if skip else 0}
		if !setup(t, &s) || !put_local(t, &s, local) do return
		use_engine_descriptor(&s)
		for i in 0..<3 do engine.set_remote(&s.remote, i, 1)
		if !skip && !seed_state(t, &s, {0, 0, 1}) do return
		id := model.entry_id(engine.identity(&s.remote, 2))
		skip_rule := [1]sync.Rule{{model.digest_text(&id), .Skip}}
		context.allocator = s.a
		authenticate(&s)
		common := run.Common{provider = s.desc.name, selector = s.selector, json = true}
		if !no_error(t, run.sync_direction(&s.host, {
			common = common, operation = .Push, delete_mode = .Auto if skip else .Keep,
			rules = skip_rule[:] if skip else nil, progress = .None,
		})) {
			return
		}
		if !put_local(t, &s, {}) do return

		disk: run.Snapshot
		defer run.close_snapshot(&disk)
		if !no_error(t, load_disk(&s, &disk)) do return
		state, read_err := read_state(&s, &disk)
		if !no_error(t, read_err) do return
		c, present := state.checkpoint.?
		if !testing.expect(t, present && c.phase == .Complete && len(c.confirmed) == 3) do return
		for action in c.actions {
			i := entry_number(action.identity.key)
			testing.expect_value(t, action.kind, kernel.Kind.Adopt if i == 0 else kernel.Kind.Ignore)
		}
		batch, problem := s.adapter.list(s.adapter.data, s.a)
		defer provider.destroy_batch(&batch)
		if !no_error(t, problem.err) do return
		options := run.Prune_Options{common = common}
		_, plan, err := run.plan_prune(batch.records, &state, &disk.data, &s.remote.ctx, s.desc.format, options, s.a)
		if !no_error(t, err) || !testing.expect_value(t, len(plan.prune_candidates), 1 if skip else 2) do return
		for candidate in plan.prune_candidates do testing.expect(t, candidate.secret_id != engine.IDS[1])

		// Isolate the checkpoint proof from the independent baseline and owner proofs.
		marker := [1]model.Baseline{{identity = {machine = engine.MACHINE}}}
		state.baselines, state.owners = marker[:], nil
		_, plan, err = run.plan_prune(batch.records, &state, &disk.data, &s.remote.ctx, s.desc.format, options, s.a)
		if !no_error(t, err) || !testing.expect_value(t, len(plan.prune_candidates), 1) do return
		testing.expect_value(t, plan.prune_candidates[0].secret_id, engine.IDS[0])
		testing.expect_value(t, plan.prune_candidates[0].reason, "completed sync checkpoint with no local entry")

		options.secret_ids = {engine.IDS[1], engine.IDS[2]}
		_, plan, err = run.plan_prune(batch.records, &state, &disk.data, &s.remote.ctx, s.desc.format, options, s.a)
		if !no_error(t, err) || !testing.expect_value(t, len(plan.prune_candidates), 3) do return
		for candidate in plan.prune_candidates {
			if candidate.secret_id != engine.IDS[0] {
				testing.expect_value(t, candidate.reason, "remote deletion explicitly acknowledged by immutable secret id")
			}
		}
	}
}

@(test)
TestPruneKeepsUnrelatedOwnerOrBaselineAndBothCheckpoints :: proc(t: ^testing.T) {
	for prune_owner in ([2]bool{false, true}) {
		s: Test_Run
		defer teardown(&s)
		if !setup(t, &s) || !put_local(t, &s, {0, 0, 3}) do return
		use_engine_descriptor(&s)
		disk: run.Snapshot
		defer run.close_snapshot(&disk)
		work: run.Work
		p: model.Plan
		state: model.State
		batch: provider.Batch
		defer provider.destroy_batch(&batch)
		if !prepare(t, &s, &disk, &work, &p, &state, &batch) do return

		// The interrupted push covers a different entry than the prune.
		checkpoint := checkpoint_for(&p, .Executing, nil)
		ctx := &s.remote.ctx
		id := engine.identity(&s.remote, 0)
		entry := model.entry_id(id)
		engine.set_remote(&s.remote, 0, 1)
		records, list_err := s.adapter.list(s.adapter.data, s.a)
		defer provider.destroy_batch(&records)
		if !no_error(t, list_err.err) do return
		observed, observe_err := s.desc.format.observe(ctx, records.records, s.a)
		if !no_error(t, observe_err) || !testing.expect_value(t, len(observed), 1) do return
		pin := observed[0].pin
		other := pin
		other.id, other.name, other.revision = "other-record", "other-name", "other-revision"
		base, owner := pin, other
		if prune_owner do base, owner = other, pin
		upgrade := model.Upgrade{old = pin, new = other, phase = .Created}
		changes := [1]model.Change{{
			id = entry, what = .Record,
			baseline = {id = entry, identity = id, record_id = base.id, name = base.name,
				revision = base.revision, value_sha256 = base.value_sha256, boundary = base.boundary},
			owner = model.Owner{id = entry, identity = id, provider_identity = id.provider, record_id = owner.id, revision = owner.revision},
		}}
		edit := model.Edit{ctx = ctx, changes = changes[:], checkpoint = &checkpoint, upgrade = &upgrade}
		content, write_err := s.desc.format.write_state(&disk.stored, &edit, s.a)
		if !no_error(t, write_err) || !no_error(t, run.save_entry(&s.host, &disk, disk.state_key, content, s.a)) do return
		context.allocator = s.a
		authenticate(&s)
		opts := run.Prune_Options{common = {provider = s.desc.name, selector = s.selector},
			secret_ids = {engine.IDS[0]}, yes = true}
		if !no_error(t, run.sync_prune(&s.host, opts)) do return
		testing.expect_value(t, s.remote.applied.remove, 1)
		after: run.Snapshot
		defer run.close_snapshot(&after)
		if !no_error(t, load_disk(&s, &after)) do return
		saved, read_err := read_state(&s, &after)
		if !no_error(t, read_err) do return
		if prune_owner {
			if testing.expect_value(t, len(saved.baselines), 1) do testing.expect_value(t, saved.baselines[0].record_id, other.id)
			testing.expect_value(t, len(saved.owners), 0)
		} else {
			testing.expect_value(t, len(saved.baselines), 0)
			if testing.expect_value(t, len(saved.owners), 1) do testing.expect_value(t, saved.owners[0].record_id, other.id)
		}
		if c, present := saved.checkpoint.?; testing.expect(t, present) {
			testing.expect_value(t, c.phase, model.Phase.Executing)
			testing.expect_value(t, c.plan_digest, checkpoint.plan_digest)
		}
		if u, present := saved.upgrade.?; testing.expect(t, present) {
			testing.expect_value(t, u.phase, upgrade.phase)
			testing.expect_value(t, u.old.id, upgrade.old.id)
			testing.expect_value(t, u.new.id, upgrade.new.id)
		}
	}
}

Prune_Save_Failure :: struct {
	step: storage.Step,
	at, current: int,
	fired: bool,
}

fail_prune_save :: proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
	f := cast(^Prune_Save_Failure)data
	base := path[strings.last_index_any(path, `/\`)+1:]
	staged := strings.has_prefix(base, storage.CONFIG_FILE + ".") || strings.has_prefix(base, storage.VAULT_FILE + ".")
	target := base == storage.CONFIG_FILE || base == storage.VAULT_FILE
	if staged && step == .Create do f.current += 1
	if f.fired || f.current != f.at || step != f.step do return 0
	if !staged && !target && step != .Open_Dir && step != .Sync_Dir do return 0
	f.fired = true
	return 5
}

@(test)
TestPruneStopsAtEachFailedSaveAndCanFinishRemainingWork :: proc(t: ^testing.T) {
	// Prune saves after each deletion, then replaces the vault and saves state
	// after removing the empty scope. Sweep each replacement of both files.
	for at in 1..=4 {
		for step in ([?]storage.Step{.Create, .Chmod, .Write, .Sync_File, .Close, .Rename}) {
			prune_save_failure(t, at, step)
		}
		when ODIN_OS != .Windows {
			prune_save_failure(t, at, .Open_Dir)
			prune_save_failure(t, at, .Sync_Dir)
		}
	}
}

prune_save_failure :: proc(t: ^testing.T, at: int, step: storage.Step) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !seed_state(t, &s, {1, 2, 0}) do return
	use_engine_descriptor(&s)
	engine.set_remote(&s.remote, 0, 1)
	engine.set_remote(&s.remote, 1, 2)
	tracking: mem.Tracking_Allocator
	tracked_backing(&s, &tracking)
	defer mem.tracking_allocator_destroy(&tracking)
	scope := vault.Scope_Ref{"dev", s.bench.rt.env.cwd, false}
	if !seed_prunable_scope(t, &s, scope) do return

	failure := Prune_Save_Failure{step = step, at = at}
	s.sys.data, s.sys.fault = &failure, fail_prune_save
	context.allocator = s.a
	authenticate(&s)
	options := run.Prune_Options{common = {provider = s.desc.name, selector = s.selector}, empty_scopes = true, yes = true}
	err := run.sync_prune(&s.host, options)
	if !testing.expectf(t, failure.fired && err.kind != .None && err.allocator == s.a,
		"prune save %d, %v: %s", at, step, err.text) {
		return
	}
	testing.expect_value(t, len(tracking.allocation_map), 0)
	testing.expect_value(t, s.remote.applied.remove, min(at, 2))
	s.sys.fault = nil
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	saved, read_err := read_state(&s, &disk)
	if !no_error(t, read_err) do return
	replaced := step == .Open_Dir || step == .Sync_Dir
	testing.expect_value(t, len(saved.baselines), 3-min(at-1+int(replaced), 2))
	scope_removed := at == 4 || (at == 3 && replaced)
	testing.expect_value(t, vault.find_scope(&disk.data, scope) == nil, scope_removed)
	run.close_snapshot(&disk)

	authenticate(&s)
	if scope_removed {
		// The vault was already replaced and there is no remaining candidate.
		done := run.sync_prune(&s.host, options)
		defer fault.destroy(&done)
		testing.expect_value(t, done.kind, fault.Kind.Empty_Selection)
	} else if !no_error(t, run.sync_prune(&s.host, options)) {
		return
	}
	testing.expect_value(t, s.remote.applied.remove, 2)
	testing.expect_value(t, s.remote.calls.remove, 2)
	if !no_error(t, load_disk(&s, &disk)) do return
	testing.expect(t, vault.find_scope(&disk.data, scope) == nil)
}

seed_prunable_scope :: proc(t: ^testing.T, s: ^Test_Run, scope: vault.Scope_Ref) -> bool {
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(s, &disk)) do return false
	_, ae := vault.ensure_scope(&disk.data, scope)
	if !testing.expect(t, ae == nil) do return false
	_, save := vault.save_vault(&s.sys, s.bench.rt.opts.data_dir, &disk.dek, &disk.data, s.host.backing)
	if !no_error(t, save) do return false

	c := &s.remote.ctx
	id := model.Identity{provider = c.boundary.identity, realm = c.boundary.realm, machine = c.machine,
		profile = scope.profile, scope = model.SCOPE_PATH, key = "EMPTY"}
	id.path, ae = strings.concatenate({"local:", scope.path}, s.a)
	if !testing.expect(t, ae == nil) do return false
	name, _, intended := s.desc.format.intended(id, s.a)
	if !no_error(t, intended) do return false
	entry := model.entry_id(id)
	change := model.Change{id = entry, what = .Record,
		baseline = {id = entry, identity = id, record_id = "missing", name = name, revision = "prior",
			value_sha256 = model.sha256_hex(engine.VALUES[1]), local_path = scope.path, boundary = c.boundary},
		owner = model.Owner{id = entry, identity = id, provider_identity = c.boundary.identity, record_id = "missing", revision = "prior"},
	}
	content, write_err := s.desc.format.write_state(&disk.stored, &model.Edit{ctx = c, changes = {change}}, s.a)
	return no_error(t, write_err) && no_error(t, run.save_entry(&s.host, &disk, disk.state_key, content, s.a))
}

@(test)
TestPushOfOneNewEntryWithThousandUnchangedUsesThreeListsAndThreeSaves :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	paths, path_err := fake.fake_bws_paths(s.bench.root, s.a)
	defer fake.destroy_paths(&paths, s.a)
	if !no_error(t, path_err) || !bind_fake(t, &s, paths.stateful) do return
	context.allocator = s.a
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return

	Row :: struct {
		id, key, value, note: string,
		project: string `json:"projectId"`,
		revision: string `json:"revisionDate"`,
	}
	rows, ae := make([]Row, 1000, s.a)
	if !testing.expect(t, ae == nil) do return
	for &row, i in rows {
		key := fmt.aprintf("UNCHANGED_%d", i, allocator = s.a)
		id := engine.identity(&s.remote, 0)
		id.key = key
		name, note, err := s.desc.format.intended(id, s.a)
		if !no_error(t, err) do return
		row = {key, name, engine.VALUES[1], note, "fixture-project", "initial"}
		if !testing.expect(t, vault.put_secret(&disk.data, {shared = true}, key, row.value) == nil) do return
	}
	payload, encode := json.marshal(rows, allocator = s.a)
	if !testing.expect(t, encode == nil) || !no_error(t, storage.write_private(&s.sys, paths.state_data, payload, s.a)) do return
	_, save := vault.save_vault(&s.sys, s.bench.rt.opts.data_dir, &disk.dek, &disk.data, s.host.backing)
	if !no_error(t, save) do return
	run.close_snapshot(&disk)

	common := run.Common{provider = s.desc.name, args = LEGACY_ARGS[:], selector = s.selector, json = true}
	authenticate(&s)
	if !no_error(t, run.sync_direction(&s.host, {common = common, operation = .Pull, progress = .None})) do return
	if !put_local(t, &s, {2, 0, 0}) do return
	calls: Upgrade_Calls
	defer s.host.runner = {}
	s.host.runner = {&calls, count_upgrade_calls}
	writes := Rename_Failure{storage.CONFIG_FILE, 0, 0}
	s.sys.data, s.sys.fault = &writes, fail_rename
	authenticate(&s)
	if !no_error(t, run.sync_direction(&s.host, {common = common, operation = .Push, progress = .None})) do return
	summary := strings.to_string(s.bench.stdout)
	testing.expect(t, strings.contains(summary, `"unchanged":1000`) && strings.contains(summary, `"created":1`))
	testing.expect_value(t, calls.list, 3)
	testing.expect_value(t, calls.create, 1)
	testing.expect_value(t, writes.seen, 3)
}

@(test)
TestReconcileFillsMissingBaselineLocalPathFromConfiguredMap :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	paths, path_err := fake.fake_bws_paths(s.bench.root, s.a)
	defer fake.destroy_paths(&paths, s.a)
	if !no_error(t, path_err) || !bind_fake(t, &s, paths.stateful) do return
	context.allocator = s.a
	settings := provider.Settings{env = s.bench.rt.env, options = LEGACY_ARGS[:], runner = s.host.runner,
		stderr = s.bench.rt.stderr, backing = s.host.backing}
	p, problem := s.desc.open(&settings, .Maintain, s.a)
	if !no_error(t, problem.err) do return
	defer p.close(p.data)
	dir := s.bench.rt.env.cwd
	maps := [1]model.Path_Map{{"work", dir}}
	maps_json, encode_err := json.marshal(maps[:], allocator = s.a)
	if !testing.expect(t, encode_err == nil) do return
	digest, digest_err := sync.path_map_digest(maps[:], s.a)
	if !no_error(t, digest_err) do return
	c := model.Context{machine = engine.MACHINE, boundary = p.boundary, path_maps = maps[:], path_map_digest = digest}
	id := model.Identity{provider = c.boundary.identity, realm = c.boundary.realm, machine = c.machine,
		profile = "dev", scope = model.SCOPE_PATH, path = "logical:work", key = "MAPPED"}
	name, note, intended := s.desc.format.intended(id, s.a)
	if !no_error(t, intended) do return
	batch, created := p.create(p.data, {identity = id, name = name, metadata = note, value = engine.VALUES[1]}, s.a)
	defer provider.destroy_batch(&batch)
	if !no_error(t, created.err) || !testing.expect_value(t, len(batch.records), 1) do return
	rows, observe_err := s.desc.format.observe(&c, batch.records, s.a)
	if !no_error(t, observe_err) || !testing.expect_value(t, len(rows), 1) do return

	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	if !testing.expect(t, vault.put_secret(&disk.data, {"dev", dir, false}, id.key, engine.VALUES[1]) == nil) do return
	_, vault_err := vault.save_vault(&s.sys, s.bench.rt.opts.data_dir, &disk.dek, &disk.data, s.host.backing)
	if !no_error(t, vault_err) || !no_error(t, run.save_entry(&s.host, &disk, sync.PATH_MAP_KEY, string(maps_json), s.a)) do return
	run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	pin := rows[0].pin
	change := model.Change{id = rows[0].id, what = .Record, baseline = {
		id = rows[0].id, identity = id, boundary = pin.boundary, record_id = pin.id,
		name = pin.name, revision = pin.revision, value_sha256 = pin.value_sha256,
	}}
	blob, write_err := s.desc.format.write_state(&disk.stored, &model.Edit{ctx = &c, changes = {change}}, s.a)
	if !no_error(t, write_err) || !no_error(t, run.save_entry(&s.host, &disk, disk.state_key, blob, s.a)) do return
	run.close_snapshot(&disk)
	authenticate(&s)
	common := run.Common{provider = s.desc.name, selector = s.selector, args = READ_ARGS[:]}
	if !no_error(t, run.sync_reconcile(&s.host, {common = common, yes = true})) do return
	if !no_error(t, load_disk(&s, &disk)) do return
	stored, read_err := s.desc.format.read_state(&disk.stored, &c, s.a)
	if !no_error(t, read_err) || !testing.expect_value(t, len(stored.baselines), 1) do return
	testing.expect_value(t, stored.baselines[0].local_path, dir)
}
