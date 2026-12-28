#+test
package parity_sync_run

import "core:strings"
import "core:testing"
import "../../../src/fault"
import "../../../src/provider"
import "../../../src/sync/model"
import "../../../src/sync/run"
import engine "../../fixture/sync_engine"
import "core:encoding/json"
import "../../../src/storage"
import "../../../src/sync"
import "../../../src/vault"
import fake "../../fixture/fake_bws"
import "core:mem"
import "../../../src/process"

@(test)
TestSyncPruneExactAcknowledgementDeletesOneRemoteRecord :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 0, 0}) do return
	paths, err := fake.fake_bws_paths(s.bench.root, s.a)
	defer fake.destroy_paths(&paths, s.a)
	if !no_error(t, err) || !bind_fake(t, &s, paths.stateful) do return
	context.allocator = s.a
	authenticate(&s)
	common := run.Common{provider = "bws", args = LEGACY_ARGS[:], selector = s.selector, json = true}
	if !no_error(t, run.sync_direction(&s.host, {common = common, operation = .Push, progress = .None})) do return
	name, _, intended_err := s.desc.format.intended(engine.identity(&s.remote, 0), s.a)
	if !no_error(t, intended_err) do return
	id, ae := strings.concatenate({"id-", name}, s.a)
	if !testing.expect(t, ae == nil) do return
	o := run.Prune_Options{common = common, secret_ids = {id}}
	authenticate(&s)
	if !no_error(t, run.sync_prune(&s.host, o)) do return
	testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), `"applied":false`))
	needles := [1][]byte{transmute([]byte)engine.VALUES[1]}
	watch: Planning_Batch_Watch
	watch_planning_batch(&s, &watch, needles[:])
	defer mem.tracking_allocator_destroy(&watch.tracking)
	authenticate(&s)
	o.yes = true
	if !no_error(t, run.sync_prune(&s.host, o)) do return
	expect_planning_batch_released(t, &watch)
	testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), `"applied":true`))
	remote, re := storage.read_file(&s.sys, paths.state_data, s.a)
	if !no_error(t, re) do return
	testing.expect_value(t, string(remote), "[]")
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	state, state_err := s.desc.format.read_state(&disk.stored, nil, s.a)
	if !no_error(t, state_err) do return
	testing.expect_value(t, len(state.baselines), 0)
	testing.expect_value(t, len(state.owners), 0)
	testing.expect_value(t, disk.data.shared[engine.KEYS[0]], engine.VALUES[1])
	c, present := state.checkpoint.?
	testing.expect(t, present && c.phase == .Complete)
}

@(test)
TestSyncPruneExactIDCannotCrossProjectOrSelectorBoundary :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	engine.set_remote(&s.remote, 0, 1)
	batch, problem := s.adapter.list(s.adapter.data, s.host.backing)
	defer provider.destroy_batch(&batch)
	if !no_error(t, problem.err) do return
	state: model.State
	disk: vault.Vault_Data
	o := run.Prune_Options{common = {selector = s.selector}, secret_ids = {engine.IDS[0]}}
	p, m, err := run.plan_prune(batch.records, &state, &disk, &s.remote.ctx, s.desc.format, o, s.a)
	if !no_error(t, err) || !testing.expect_value(t, len(m.prune_candidates), 1) do return
	testing.expect_value(t, m.prune_candidates[0].secret_id, engine.IDS[0])
	untouched := p.digest
	for ids in ([?][]string{{"unknown-id"}, {engine.IDS[0], engine.IDS[0]}}) {
		o.secret_ids = ids
		_, _, bad := run.plan_prune(batch.records, &state, &disk, &s.remote.ctx, s.desc.format, o, s.a)
		defer fault.destroy(&bad)
		testing.expect(t, bad.kind != .None)
		testing.expect_value(t, p.digest, untouched)
	}
	o.secret_ids = {engine.IDS[0]}
	outside := batch.records[0]
	outside.attributes = {{"project_id", "wrong-realm"}}
	one := [1]model.Record{outside}
	_, _, cross := run.plan_prune(one[:], &state, &disk, &s.remote.ctx, s.desc.format, o, s.a)
	defer fault.destroy(&cross)
	testing.expect(t, strings.contains(cross.text, "outside the selected machine"))
	var_err: fault.Error
	o.selector, var_err = sync.make_selector({exclude_keys = {engine.KEYS[0]}}, s.a)
	if !no_error(t, var_err) do return
	_, _, excluded := run.plan_prune(batch.records, &state, &disk, &s.remote.ctx, s.desc.format, o, s.a)
	defer fault.destroy(&excluded)
	testing.expect(t, strings.contains(excluded.text, "outside the selected machine"))
}

@(test)
TestSyncPruneOwnershipRevisionAndMalformedGates :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	engine.set_remote(&s.remote, 0, 1)
	batch, problem := s.adapter.list(s.adapter.data, s.host.backing)
	defer provider.destroy_batch(&batch)
	if !no_error(t, problem.err) do return
	id := engine.identity(&s.remote, 0)
	owner := [2]model.Owner{{
		id = model.entry_id(id), identity = id, provider_identity = id.provider,
		record_id = engine.IDS[0], revision = "older-revision",
	}, {
		id = model.entry_id(id), identity = id, provider_identity = id.provider,
		record_id = engine.IDS[0], revision = engine.REVISIONS[1], stored_key = "historical-owner-key",
	}}
	state := model.State{owners = owner[:]}
	disk: vault.Vault_Data
	o := run.Prune_Options{common = {selector = s.selector}}
	for _ in 0..<2 {
		_, _, stale := run.plan_prune(batch.records, &state, &disk, &s.remote.ctx, s.desc.format, o, s.a)
		defer fault.destroy(&stale)
		testing.expect_value(t, stale.kind, fault.Kind.Empty_Selection)
		owner[0], owner[1] = owner[1], owner[0]
	}
	o.secret_ids = {engine.IDS[0]}
	if _, m, err := run.plan_prune(batch.records, &state, &disk, &s.remote.ctx, s.desc.format, o, s.a); no_error(t, err) {
		testing.expect_value(t, m.prune_candidates[0].reason, "ownership revision mismatch explicitly acknowledged by immutable secret id")
	}
	batch.records[0].metadata = "{}"
	_, _, malformed := run.plan_prune(batch.records, &state, &disk, &s.remote.ctx, s.desc.format, o, s.a)
	defer fault.destroy(&malformed)
	testing.expect(t, strings.contains(malformed.text, "requires exact id and ack-malformed"))
	o.ack_malformed = true
	_, plan, err := run.plan_prune(batch.records, &state, &disk, &s.remote.ctx, s.desc.format, o, s.a)
	if !no_error(t, err) || !testing.expect_value(t, len(plan.prune_candidates), 1) do return
	testing.expect(t, plan.prune_candidates[0].malformed)
	testing.expect_value(t, model.attribute(plan.prune_candidates[0].pin.boundary.attributes, "organization_id"), "fixture-org")
}

@(test)
TestSyncPruneAutomaticallyUsesOwnershipOnlyAfterLocalRemoval :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	engine.set_remote(&s.remote, 0, 1)
	batch, problem := s.adapter.list(s.adapter.data, s.host.backing)
	defer provider.destroy_batch(&batch)
	if !no_error(t, problem.err) do return
	id := engine.identity(&s.remote, 0)
	owner := [1]model.Owner{{
		id = model.entry_id(id), identity = id, provider_identity = id.provider,
		record_id = engine.IDS[0], revision = engine.REVISIONS[1],
	}}
	state := model.State{owners = owner[:]}
	disk := vault.Vault_Data{allocator = s.host.backing}
	defer vault.destroy_vault(&disk)
	if !no_error(t, engine.set_local(&disk, 0, 1)) do return
	o := run.Prune_Options{common = {selector = s.selector}}
	_, _, live_err := run.plan_prune(batch.records, &state, &disk, &s.remote.ctx, s.desc.format, o, s.a)
	defer fault.destroy(&live_err)
	testing.expect_value(t, live_err.kind, fault.Kind.Empty_Selection)
	if !no_error(t, engine.set_local(&disk, 0, 0)) do return
	_, m, err := run.plan_prune(batch.records, &state, &disk, &s.remote.ctx, s.desc.format, o, s.a)
	if !no_error(t, err) || !testing.expect_value(t, len(m.prune_candidates), 1) do return
	testing.expect_value(t, m.prune_candidates[0].reason, "confirmed kinko ownership record with no local entry")
	o.machine = "fedcba9876543210"
	_, _, retired := run.plan_prune(batch.records, &state, &disk, &s.remote.ctx, s.desc.format, o, s.a)
	defer fault.destroy(&retired)
	testing.expect(t, strings.contains(retired.text, "exactly matching retired-machine acknowledgement"))
}

@(test)
TestSyncMetadataUpgradePersistsEveryIrreversiblePhase :: proc(t: ^testing.T) {
	metadata_upgrade_case(t, 1)
}

@(test)
TestSyncMetadataUpgradeResumesExactCreatedAndStateReplacedPair :: proc(t: ^testing.T) {
	metadata_upgrade_case(t, 2)
	metadata_upgrade_case(t, 3)
}

@(test)
TestSyncMetadataUpgradeCreatesReadsBackReplacesStateAndDeletesOld :: proc(t: ^testing.T) {
	metadata_upgrade_case(t, 0)
}

@(test)
TestSyncMetadataUpgradeResumesEverySaveWithTwoEntries :: proc(t: ^testing.T) {
	for at in 1..=6 do metadata_upgrade_case(t, at, 2)
	for at in 1..=3 do metadata_upgrade_case(t, at, 2, true)
}

@(test)
TestSyncMetadataUpgradeClearsAfterPushUpdatesReplacement :: proc(t: ^testing.T) {
	metadata_upgrade_case(t, 3, push_replacement = true)
}

Upgrade_Calls :: struct {
	old_id: string,
	create, get_old, get_new, remove, list: int,
}

count_upgrade_calls :: proc(data: rawptr, r: process.Request, secret, a: mem.Allocator) -> process.Result {
	calls := cast(^Upgrade_Calls)data
	if len(r.argv) >= 4 && r.argv[1] == "secret" {
		switch r.argv[2] {
		case "create": calls.create += 1
		case "list": calls.list += 1
		case "get":
			calls.get_old += int(r.argv[3] == calls.old_id)
			calls.get_new += int(r.argv[3] != calls.old_id)
		case "delete": calls.remove += 1
		}
	}
	return process.run_captured(nil, r, secret, a)
}

metadata_upgrade_case :: proc(t: ^testing.T, at: int, count := 1, select_later := false, push_replacement := false) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	paths, path_err := fake.fake_bws_paths(s.bench.root, s.a)
	defer fake.destroy_paths(&paths, s.a)
	if !no_error(t, path_err) || !bind_fake(t, &s, paths.stateful) do return
	context.allocator = s.a
	settings := provider.Settings{env = s.bench.rt.env, options = LEGACY_ARGS[:], runner = s.host.runner, stderr = s.bench.rt.stderr, backing = s.host.backing}
	p, problem := s.desc.open(&settings, .Maintain, s.a)
	if !no_error(t, problem.err) do return
	defer p.close(p.data)
	ctx := model.Context{boundary = p.boundary, machine = engine.MACHINE}
	base_dir := s.bench.rt.env.cwd
	old_path, ae := strings.concatenate({"local:", base_dir}, s.a)
	if !testing.expect(t, ae == nil) do return
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	keys := [2]string{"UPGRADE", "UPGRADE_OTHER"}
	changes: [2]model.Change
	batches: [2]provider.Batch
	defer for &batch in batches do provider.destroy_batch(&batch)
	for key, i in keys[:count] {
		value := engine.VALUES[i+1]
		old := model.Identity{provider = ctx.boundary.identity, realm = ctx.boundary.realm, machine = ctx.machine,
			profile = "dev", scope = model.SCOPE_PATH, path = old_path, key = key}
		name, note, intended_err := s.desc.format.intended(old, s.a)
		if !no_error(t, intended_err) do return
		create_err: provider.Fault
		batches[i], create_err = p.create(p.data, {identity = old, name = name, metadata = note, value = value}, s.host.backing)
		if !no_error(t, create_err.err) do return
		obs, obs_err := s.desc.format.observe(&ctx, batches[i].records, s.a)
		if !no_error(t, obs_err) || !testing.expect_value(t, len(obs), 1) do return
		if !testing.expect(t, vault.put_secret(&disk.data, {"dev", base_dir, false}, key, value) == nil) do return
		replacement := old
		replacement.path = "logical:work"
		entry := model.entry_id(replacement)
		pin := obs[0].pin
		changes[i] = {id = entry, what = .Record, baseline = {
			id = entry, identity = replacement, boundary = pin.boundary, record_id = pin.id,
			name = pin.name, revision = pin.revision, value_sha256 = pin.value_sha256, local_path = base_dir,
		}}
	}
	_, save_err := vault.save_vault(&s.sys, s.bench.rt.opts.data_dir, &disk.dek, &disk.data, s.host.backing)
	if !no_error(t, save_err) do return
	text, state_err := s.desc.format.write_state(&disk.stored, &model.Edit{ctx = &ctx, changes = changes[:count]}, s.a)
	if !no_error(t, state_err) do return
	if !no_error(t, run.save_entry(&s.host, &disk, s.desc.state_key, text, s.a)) do return
	failure := Rename_Failure{storage.CONFIG_FILE, at, 0}
	s.sys.data, s.sys.fault = &failure, fail_rename
	o := run.Reconcile_Options{common = {provider = "bws", args = LEGACY_ARGS[:], selector = s.selector}, upgrade_metadata = true, yes = true}
	later := int(model.digest_less(changes[0].id, changes[1].id))
	if select_later {
		select_err: fault.Error
		o.selector, select_err = sync.make_selector({include_keys = {keys[later]}}, s.a)
		if !no_error(t, select_err) do return
	}
	authenticate(&s)
	first := run.sync_reconcile(&s.host, o)
	if at == 0 {
		if !no_error(t, first) do return
		testing.expect_value(t, failure.seen, 3*count)
	} else {
		defer fault.destroy(&first)
		if !testing.expectf(t, first.kind != .None && failure.seen == at, "failure %d: %s", at, first.text) do return
		interrupted: run.Snapshot
		defer run.close_snapshot(&interrupted)
		if !no_error(t, load_disk(&s, &interrupted)) do return
		saved, read_err := s.desc.format.read_state(&interrupted.stored, &ctx, s.a)
		if !no_error(t, read_err) do return
		checkpoint, present := saved.upgrade.?
		phase := (at-1) % 3
		testing.expect_value(t, present, phase != 0)
		if present {
			testing.expect_value(t, checkpoint.phase, model.Upgrade_Phase.Created if phase == 1 else model.Upgrade_Phase.State_Replaced)
		}
		s.sys.fault = nil
		calls := Upgrade_Calls{old_id = changes[0].baseline.record_id}
		s.host.runner = {&calls, count_upgrade_calls}
		defer s.host.runner = process.RUNNER
		if select_later && present {
			other, selector_err := sync.make_selector({include_keys = {keys[1-later]}}, s.a)
			if !no_error(t, selector_err) do return
			o.selector = other
			authenticate(&s)
			refused := run.sync_reconcile(&s.host, o)
			defer fault.destroy(&refused)
			testing.expect_value(t, refused.text, "metadata-upgrade checkpoint belongs to a different old/new pair")
			testing.expect_value(t, calls.create + calls.remove, 0)
		}
		if push_replacement {
			if !testing.expect(t, vault.put_secret(&interrupted.data, {"dev", base_dir, false}, keys[0], engine.VALUES[3]) == nil) do return
			_, vault_err := vault.save_vault(&s.sys, s.bench.rt.opts.data_dir, &interrupted.dek, &interrupted.data, s.host.backing)
			if !no_error(t, vault_err) do return
			authenticate(&s)
			maps := [1]model.Path_Map{{"work", base_dir}}
			push := run.Direction_Options{common = o.common, operation = .Push, path_maps = maps[:], progress = .None}
			if !no_error(t, run.sync_direction(&s.host, push)) do return
			calls = {old_id = changes[0].baseline.record_id}
		}
		o.selector = s.selector
		if count == 1 && at == 1 {
			// The first save failed after creating the replacement. The next plan adopts it.
			needles := [1][]byte{transmute([]byte)engine.VALUES[1]}
			watch: Planning_Batch_Watch
			watch_planning_batch(&s, &watch, needles[:])
			defer mem.tracking_allocator_destroy(&watch.tracking)
			authenticate(&s)
			if !no_error(t, run.sync_reconcile(&s.host, o)) do return
			expect_planning_batch_released(t, &watch)
			testing.expect_value(t, calls.create, 0)
			testing.expect_value(t, calls.get_old, 3)
			testing.expect_value(t, calls.get_new, 1)
			testing.expect_value(t, calls.remove, 1)
		} else {
			authenticate(&s)
			if !no_error(t, run.sync_reconcile(&s.host, o)) do return
		}
		if count == 1 && at == 3 {
			testing.expect_value(t, calls.create + calls.get_old + calls.remove, 0)
			testing.expect_value(t, calls.get_new, 1)
		}
	}
	final, list_err := p.list(p.data, s.host.backing)
	defer provider.destroy_batch(&final)
	if !no_error(t, list_err.err) || !testing.expect_value(t, len(final.records), count) do return
	observed, observe_err := s.desc.format.observe(&ctx, final.records, s.a)
	if !no_error(t, observe_err) || !testing.expect_value(t, len(observed), count) do return
	after: run.Snapshot
	defer run.close_snapshot(&after)
	if !no_error(t, load_disk(&s, &after)) do return
	state, read_err := s.desc.format.read_state(&after.stored, &ctx, s.a)
	if !no_error(t, read_err) || !testing.expect_value(t, len(state.baselines), count) do return
	testing.expect(t, state.upgrade == nil)
	for &row, i in changes[:count] {
		found := false
		for &record in observed {
			if record.id != row.id do continue
			testing.expect_value(t, record.record.value, engine.VALUES[3 if push_replacement else i+1])
			testing.expect(t, record.record.id != row.baseline.record_id)
			for base in state.baselines {
				if base.id != row.id do continue
				found = true
				testing.expect_value(t, base.record_id, record.record.id)
				break
			}
			break
		}
		testing.expectf(t, found, "missing upgraded entry %s", row.baseline.identity.key)
	}
}

@(test)
TestSyncResetCheckpointDigestGate :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 0, 0}) do return
	selected, select_err := sync.make_selector({include_keys = {engine.KEYS[0]}}, s.a)
	if !no_error(t, select_err) do return
	default_selector := s.selector
	s.selector = selected
	out := run_once(t, &s)
	if !no_error(t, out.err) do return
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	mismatch, mismatch_err := sync.make_selector({include_keys = {engine.KEYS[1]}}, s.a)
	if !no_error(t, mismatch_err) do return
	_, _, bad := run.plan_reset(&disk.stored, s.desc.format, {common = {selector = mismatch}, checkpoint = true}, s.a)
	defer fault.destroy(&bad)
	testing.expect_value(t, bad.text, "checkpoint selector digest does not match the requested selector")
	s.selector = default_selector
	context.allocator = s.a
	authenticate(&s)
	err := run.sync_reset(&s.host, {
		common = {provider = "bws", selector = s.selector, json = true}, checkpoint = true, yes = true,
	})
	if !no_error(t, err) do return
	testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), `"reset_checkpoint_unscoped":true`))
	after: run.Snapshot
	defer run.close_snapshot(&after)
	if !no_error(t, load_disk(&s, &after)) do return
	state, state_err := read_state(&s, &after)
	if !no_error(t, state_err) do return
	testing.expect(t, state.checkpoint == nil)
	testing.expect_value(t, len(state.baselines), 1)
	testing.expect_value(t, len(state.owners), 1)
}

@(test)
TestSyncStatusOfflineDoesNotRequireProviderSnapshot :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 0, 0}) do return
	out := run_once(t, &s)
	if !no_error(t, out.err) do return
	s.desc.open = proc(_: ^provider.Settings, _: provider.Purpose, _: mem.Allocator) -> (provider.Provider, provider.Fault) {
		return {}, {err = fault.fixed(1, "provider must not be opened"), class = .Rejected}
	}
	context.allocator = s.a
	authenticate(&s)
	err := run.sync_status(&s.host, {common = {selector = s.selector, json = true}})
	if !no_error(t, err) do return
	text := strings.to_string(s.bench.stdout)
	testing.expect(t, strings.contains(text, `"online":false`))
	testing.expect(t, strings.contains(text, `"formats":[2]`))
	testing.expect(t, strings.contains(text, `"checkpoint_health":"complete"`))
	testing.expect(t, strings.contains(text, `"drift":[]`))
}

@(test)
TestSyncOfflineMaintenanceIgnoresFlagsWithoutProvider :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 0, 0}) do return
	got := run_once(t, &s)
	if !no_error(t, got.err) do return

	providers := [?]provider.Descriptor{
		s.desc,
		{name = "peer", flags = {"to"}, leaves = {.Status, .Reset}},
	}
	s.host.providers = providers[:]
	args := [?]provider.Option{{name = "to", changed = true}}
	common := run.Common{args = args[:], selector = s.selector, json = true}
	context.allocator = s.a

	explicit := common
	explicit.provider = "bws"
	status_error := run.sync_status(&s.host, {common = explicit})
	defer fault.destroy(&status_error)
	testing.expect_value(t, status_error.code, 11)
	testing.expect_value(t, status_error.text, "--to does not apply to --provider=bws.")
	reset_error := run.sync_reset(&s.host, {common = explicit, checkpoint = true, yes = true})
	defer fault.destroy(&reset_error)
	testing.expect_value(t, reset_error.code, 11)
	testing.expect_value(t, reset_error.text, "--to does not apply to --provider=bws.")

	authenticate(&s)
	if no_error(t, run.sync_status(&s.host, {common = common})) {
		testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), `"online":false`))
		testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), `"formats":[2]`))
	}

	authenticate(&s)
	if !no_error(t, run.sync_reset(&s.host, {common = common, checkpoint = true, yes = true})) do return
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	state, err := read_state(&s, &disk)
	if !no_error(t, err) do return
	testing.expect(t, state.checkpoint == nil)
	testing.expect_value(t, len(state.baselines), 1)
}

@(test)
TestSyncPruneRemovesOnlySelectedEmptySyncScope :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	paths, err := fake.fake_bws_paths(s.bench.root, s.a)
	defer fake.destroy_paths(&paths, s.a)
	if !no_error(t, err) || !bind_fake(t, &s, paths.stateful) do return
	context.allocator = s.a
	dir := s.bench.rt.opts.data_dir
	scope := vault.Scope_Ref{"dev", s.bench.rt.env.cwd, false}
	unowned := vault.Scope_Ref{"other", s.bench.rt.env.cwd, false}
	before: run.Snapshot
	defer run.close_snapshot(&before)
	if !no_error(t, load_disk(&s, &before)) do return
	if !testing.expect(t, vault.put_secret(&before.data, scope, "CLEANUP", engine.VALUES[1]) == nil) do return
	if _, ae := vault.ensure_scope(&before.data, unowned); !testing.expect(t, ae == nil) do return
	_, write_err := vault.save_vault(&s.sys, dir, &before.dek, &before.data, s.host.backing)
	if !no_error(t, write_err) do return
	authenticate(&s)
	common := run.Common{provider = "bws", args = LEGACY_ARGS[:], selector = s.selector, json = true}
	if !no_error(t, run.sync_direction(&s.host, {common = common, operation = .Push, progress = .None})) do return
	if !testing.expect(t, vault.remove_secret(&before.data, scope, "CLEANUP")) do return
	_, write_err = vault.save_vault(&s.sys, dir, &before.dek, &before.data, s.host.backing)
	if !no_error(t, write_err) do return
	authenticate(&s)
	if !no_error(t, run.sync_prune(&s.host, {common = common, empty_scopes = true, yes = true})) do return
	after: run.Snapshot
	defer run.close_snapshot(&after)
	if !no_error(t, load_disk(&s, &after)) do return
	testing.expect(t, "dev" not_in after.data.profiles)
	testing.expect(t, vault.find_scope(&after.data, unowned) != nil)
}

@(test)
TestMaintenancePlanMatchesGoDigest :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	Vector :: struct { operation, provider_identity, selector_digest, maintenance, plan_digest: string }
	vector: Vector
	if e := json.unmarshal(#load("../../vectors/sync-run/plan.json"), &vector, allocator = s.a); !testing.expect(t, e == nil) do return
	selector, valid := model.digest_from_text(vector.selector_digest)
	if !testing.expect(t, valid) do return
	plan := model.Plan{operation = .Reset, provider_identity = vector.provider_identity, selector_digest = selector, maintenance = vector.maintenance}
	if !no_error(t, model.finish_plan(&plan, s.desc.format, s.a)) do return
	testing.expect_value(t, model.digest_text(&plan.digest), vector.plan_digest)
}

@(test)
TestSyncPruneDuplicateRecordsRequireEveryExactIDAndPreflightBeforeDelete :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	engine.set_remote(&s.remote, 0, 1)
	b, problem := s.adapter.list(s.adapter.data, s.host.backing)
	defer provider.destroy_batch(&b)
	if !no_error(t, problem.err) do return
	pair := [2]model.Record{b.records[0], b.records[0]}
	pair[1].id = "alternate-id"
	state: model.State
	disk: vault.Vault_Data
	o := run.Prune_Options{
		common = {selector = s.selector}, secret_ids = {pair[0].id}, ack_malformed = true,
	}
	_, _, missing := run.plan_prune(pair[:], &state, &disk, &s.remote.ctx, s.desc.format, o, s.a)
	defer fault.destroy(&missing)
	testing.expect(t, strings.contains(missing.text, "duplicate machine-prefixed secret"))
	testing.expect(t, strings.contains(missing.text, pair[1].id))
	o.secret_ids = {pair[0].id, pair[1].id}
	plan, details, err := run.plan_prune(pair[:], &state, &disk, &s.remote.ctx, s.desc.format, o, s.a)
	if !no_error(t, err) || !testing.expect_value(t, len(details.prune_candidates), 2) do return
	testing.expect_value(t, len(plan.actions), 0)
	testing.expect_value(t, details.prune_candidates[0].secret_id, "alternate-id")
	for candidate in details.prune_candidates {
		testing.expect(t, candidate.malformed)
		testing.expect_value(t, model.attribute(candidate.pin.boundary.attributes, "organization_id"), "fixture-org")
	}
	testing.expect_value(t, s.remote.calls.remove, 0)
}

@(test)
TestSyncPruneUsesLocalMaterializationForLogicalOwnedEntry :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	id := engine.identity(&s.remote, 0)
	id.scope, id.path, id.profile = "path", "logical:work/project", "dev"
	entry := model.entry_id(id)
	name, note, intend_err := s.desc.format.intended(id, s.a)
	if !no_error(t, intend_err) do return
	row := [1]model.Record{{
		id = engine.IDS[0], name = name, metadata = note, revision = engine.REVISIONS[1], value = engine.VALUES[1],
		attributes = {{"project_id", engine.REALM}, {"organization_id", "fixture-org"}},
	}}
	owners := [1]model.Owner{{
		id = entry, identity = id, provider_identity = id.provider, record_id = row[0].id, revision = row[0].revision,
	}}
	state := model.State{owners = owners[:]}
	disk := vault.Vault_Data{allocator = s.host.backing}
	defer vault.destroy_vault(&disk)
	o := run.Prune_Options{common = {selector = s.selector}}
	_, _, unmapped := run.plan_prune(row[:], &state, &disk, &s.remote.ctx, s.desc.format, o, s.a)
	defer fault.destroy(&unmapped)
	testing.expect_value(t, unmapped.kind, fault.Kind.Empty_Selection)
	baselines := [1]model.Baseline{{
		id = entry, stored_key = "historical-baseline-key", identity = id,
		record_id = row[0].id, revision = row[0].revision, local_path = s.bench.rt.env.cwd,
	}}
	state.baselines = baselines[:]
	_, m, err := run.plan_prune(row[:], &state, &disk, &s.remote.ctx, s.desc.format, o, s.a)
	if !no_error(t, err) || !testing.expect_value(t, len(m.prune_candidates), 1) do return
	testing.expect_value(t, m.prune_candidates[0].reason, "selected baseline tombstone")
	if !testing.expect(t, vault.put_secret(&disk, {"dev", s.bench.rt.env.cwd, false}, id.key, engine.VALUES[1]) == nil) do return
	_, _, still_live := run.plan_prune(row[:], &state, &disk, &s.remote.ctx, s.desc.format, o, s.a)
	defer fault.destroy(&still_live)
	testing.expect_value(t, still_live.kind, fault.Kind.Empty_Selection)
}

@(test)
TestSyncStatusOnlineReportsPinnedProviderDrift :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 0, 0}) do return
	paths, err := fake.fake_bws_paths(s.bench.root, s.a, REMOTE_ROW)
	defer fake.destroy_paths(&paths, s.a)
	if !no_error(t, err) || !bind_fake(t, &s, paths.remote) do return
	context.allocator = s.a
	authenticate(&s)
	if !no_error(t, run.sync_status(&s.host, {
		common = {provider = "bws", args = READ_ARGS[:], selector = s.selector, json = true}, online = true,
	})) {
		return
	}
	text := strings.to_string(s.bench.stdout)
	testing.expect(t, strings.contains(text, `"online":true`))
	testing.expect(t, strings.contains(text, `"action":"conflict"`))
	testing.expect(t, !strings.contains(text, engine.VALUES[1]) && !strings.contains(text, engine.VALUES[2]))
}

@(test)
TestSyncResetPreviewAndApplyPreserveUnselectedRawStateAndOwnership :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 2, 0}) do return
	got := run_once(t, &s)
	if !no_error(t, got.err) do return
	before: run.Snapshot
	defer run.close_snapshot(&before)
	if !no_error(t, load_disk(&s, &before)) do return
	text, ae := strings.concatenate({`{"future_state":{"opaque":"A\u003cb"},`, before.stored.text[1:]}, s.a)
	if !testing.expect(t, ae == nil) do return
	if !no_error(t, run.save_entry(&s.host, &before, s.desc.state_key, text, s.a)) do return
	selector, selector_err := sync.make_selector({include_keys = {engine.KEYS[0]}}, s.a)
	if !no_error(t, selector_err) do return
	o := run.Reset_Options{common = {provider = "bws", selector = selector, json = true}, baseline = true}
	context.allocator = s.a
	authenticate(&s)
	if !no_error(t, run.sync_reset(&s.host, o)) do return
	preview: run.Snapshot
	defer run.close_snapshot(&preview)
	if !no_error(t, load_disk(&s, &preview)) do return
	testing.expect_value(t, preview.stored.text, text)
	testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), `"applied":false`))
	authenticate(&s)
	o.yes = true
	if !no_error(t, run.sync_reset(&s.host, o)) do return
	after: run.Snapshot
	defer run.close_snapshot(&after)
	if !no_error(t, load_disk(&s, &after)) do return
	testing.expect(t, strings.contains(after.stored.text, `"future_state":{"opaque":"A\u003cb"}`))
	state, state_err := read_state(&s, &after)
	if !no_error(t, state_err) || !testing.expect_value(t, len(state.baselines), 1) do return
	testing.expect_value(t, state.baselines[0].identity.key, engine.KEYS[1])
	testing.expect_value(t, len(state.owners), 2)
	testing.expect(t, state.checkpoint != nil)
}

@(test)
TestSyncResetUnscopedCheckpointApplyAcceptsAnyCheckpointSelector :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 0, 0}) do return
	all := s.selector
	selected, selector_err := sync.make_selector({include_keys = {engine.KEYS[0]}}, s.a)
	if !no_error(t, selector_err) do return
	s.selector = selected
	out := run_once(t, &s)
	if !no_error(t, out.err) do return
	context.allocator = s.a
	authenticate(&s)
	reset := run.Reset_Options{common = {selector = all}, checkpoint = true, yes = true}
	if !no_error(t, run.sync_reset(&s.host, reset)) do return
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	state, err := read_state(&s, &disk)
	if !no_error(t, err) do return
	testing.expect(t, state.checkpoint == nil)
	testing.expect_value(t, len(state.baselines), 1)
	testing.expect_value(t, len(state.owners), 1)
}

@(test)
TestSyncReconcileAdoptsOnlyExactMatchAndRevalidates :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {2, 0, 0}) do return
	paths, err := fake.fake_bws_paths(s.bench.root, s.a, REMOTE_ROW)
	defer fake.destroy_paths(&paths, s.a)
	if !no_error(t, err) || !bind_fake(t, &s, paths.remote) do return
	context.allocator = s.a
	settings := provider.Settings{env = s.bench.rt.env, options = READ_ARGS[:], runner = s.host.runner, backing = s.host.backing, stderr = s.bench.rt.stderr}
	p, problem := s.desc.open(&settings, .Maintain, s.a)
	if !no_error(t, problem.err) do return
	defer p.close(p.data)
	ctx := model.Context{boundary = p.boundary, machine = engine.MACHINE}
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	text, state_err := s.desc.format.write_state(&disk.stored, &model.Edit{ctx = &ctx}, s.a)
	if !no_error(t, state_err) || !no_error(t, run.save_entry(&s.host, &disk, s.desc.state_key, text, s.a)) do return
	authenticate(&s)
	o := run.Reconcile_Options{common = {provider = "bws", args = READ_ARGS[:], selector = s.selector, json = true}, yes = true}
	if !no_error(t, run.sync_reconcile(&s.host, o)) do return
	testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), `"applied":true`))
	after: run.Snapshot
	defer run.close_snapshot(&after)
	if !no_error(t, load_disk(&s, &after)) do return
	state, read_err := s.desc.format.read_state(&after.stored, &ctx, s.a)
	if !no_error(t, read_err) do return
	testing.expect_value(t, len(state.baselines), 1)
	testing.expect_value(t, len(state.owners), 0)
	if !put_local(t, &s, {3, 0, 0}) do return
	authenticate(&s)
	if !no_error(t, run.sync_reconcile(&s.host, o)) do return
	testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), `"applied":false`))
	finally: run.Snapshot
	defer run.close_snapshot(&finally)
	if !no_error(t, load_disk(&s, &finally)) do return
	testing.expect_value(t, finally.stored.text, after.stored.text)
}

@(test)
TestSyncPruneDoesNotDeleteLiveOwnedEntryWithoutExactID :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 0, 0}) do return
	got := run_once(t, &s)
	if !no_error(t, got.err) do return
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	state, err := read_state(&s, &disk)
	if !no_error(t, err) do return
	batch, problem := s.adapter.list(s.adapter.data, s.host.backing)
	defer provider.destroy_batch(&batch)
	if !no_error(t, problem.err) do return
	o := run.Prune_Options{common = {selector = s.selector}}
	_, _, automatic := run.plan_prune(batch.records, &state, &disk.data, &s.remote.ctx, s.desc.format, o, s.a)
	defer fault.destroy(&automatic)
	testing.expect_value(t, automatic.kind, fault.Kind.Empty_Selection)
	o.secret_ids = {engine.IDS[0]}
	_, m, explicit := run.plan_prune(batch.records, &state, &disk.data, &s.remote.ctx, s.desc.format, o, s.a)
	if !no_error(t, explicit) || !testing.expect_value(t, len(m.prune_candidates), 1) do return
	testing.expect_value(t, m.prune_candidates[0].reason, "remote deletion explicitly acknowledged by immutable secret id")
}

@(test)
TestSyncPruneRetiredMachineRequiresExactAcknowledgement :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	current := s.remote.ctx
	s.remote.ctx.machine = SOURCE_MACHINE
	engine.set_remote(&s.remote, 0, 1)
	batch, problem := s.adapter.list(s.adapter.data, s.host.backing)
	defer provider.destroy_batch(&batch)
	if !no_error(t, problem.err) do return
	state: model.State
	data: vault.Vault_Data
	o := run.Prune_Options{common = {selector = s.selector}, machine = SOURCE_MACHINE, secret_ids = {engine.IDS[0]}}
	for ack in ([?]string{"", engine.MACHINE}) {
		o.ack_retired_machine = ack
		_, _, blocked := run.plan_prune(batch.records, &state, &data, &current, s.desc.format, o, s.a)
		defer fault.destroy(&blocked)
		testing.expect_value(t, blocked.text, "cross-machine prune requires an exactly matching retired-machine acknowledgement")
	}
	o.ack_retired_machine = SOURCE_MACHINE
	_, m, err := run.plan_prune(batch.records, &state, &data, &current, s.desc.format, o, s.a)
	if !no_error(t, err) || !testing.expect_value(t, len(m.prune_candidates), 1) do return
	testing.expect_value(t, m.prune_candidates[0].pin.machine, SOURCE_MACHINE)
	testing.expect_value(t, len(m.warnings), 1)
}
