#+test
package parity_sync_run

import "core:strings"
import "core:mem"
import "core:testing"
import "../../../src/bws"
import "../../../src/fault"
import "../../../src/sync/model"
import "../../../src/sync/run"
import engine "../../fixture/sync_engine"
import "../../../src/gostd"
import "../../../src/storage"
import "../../../src/vault"
import fake "../../fixture/fake_bws"

@(thread_local)
direction_state_reads: int

count_direction_state_reads :: proc(s: ^model.Stored, c: ^model.Context, a: mem.Allocator) -> (model.State, fault.Error) {
	direction_state_reads += 1
	return bws.DESCRIPTOR.format.read_state(s, c, a)
}

@(test)
TestDirectionReusesDecodedStateForPreviewAndApply :: proc(t: ^testing.T) {
	for operation in ([2]model.Operation{.Push, .Pull}) {
		s: Test_Run
		defer teardown(&s)
		f := bws.DESCRIPTOR.format^
		f.read_state = count_direction_state_reads
		if !setup(t, &s, &f) || !put_local(t, &s, {1, 0, 0}) do return
		engine.set_remote(&s.remote, 0, 1)
		if !seed_state(t, &s, {1, 0, 0}) do return
		use_engine_descriptor(&s)
		context.allocator = s.a
		original: run.Snapshot
		defer run.close_snapshot(&original)
		if !no_error(t, load_disk(&s, &original)) do return
		o := run.Direction_Options{
			common = {provider = s.desc.name, selector = s.selector, json = true}, operation = operation,
			progress = .None, dry_run = true,
		}
		authenticate(&s)
		direction_state_reads = 0
		if !no_error(t, run.sync_direction(&s.host, o)) do return
		testing.expect_value(t, direction_state_reads, 1)
		preview, ae := strings.clone(strings.to_string(s.bench.stdout), s.a)
		if !testing.expect(t, ae == nil) do return
		after: run.Snapshot
		defer run.close_snapshot(&after)
		if !no_error(t, load_disk(&s, &after)) do return
		testing.expect_value(t, after.stored.text, original.stored.text)
		run.close_snapshot(&after)

		o.dry_run = false
		authenticate(&s)
		direction_state_reads = 0
		if !no_error(t, run.sync_direction(&s.host, o)) do return
		testing.expect_value(t, direction_state_reads, 1)
		testing.expect_value(t, strings.to_string(s.bench.stdout), preview)
		if !no_error(t, load_disk(&s, &after)) do return
		state, err := read_state(&s, &after)
		if !no_error(t, err) do return
		c, complete := state.checkpoint.?
		testing.expect(t, complete && c.phase == .Complete)
		testing.expect_value(t, len(state.baselines), 1)
		testing.expect_value(t, after.data.shared[engine.KEYS[0]], engine.VALUES[1])
		testing.expect_value(t, s.remote.applied, engine.Calls{})
	}
}

@(test)
TestExecuteSyncDirectionV2PushCreatesThroughCLILegacyTransport :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 0, 0}) do return
	paths, err := fake.fake_bws_paths(s.bench.root, s.a)
	defer fake.destroy_paths(&paths, s.a)
	if !no_error(t, err) || !bind_fake(t, &s, paths.stateful) do return
	context.allocator = s.a
	authenticate(&s)
	options := run.Direction_Options{
		common = {provider = "bws", args = LEGACY_ARGS[:], selector = s.selector, json = true},
		operation = .Push, progress = .None, dry_run = true,
	}
	if !no_error(t, run.sync_direction(&s.host, options)) do return
	testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), `"created":1`))
	_, absent := storage.stat(&s.sys, paths.journal, s.a)
	testing.expect_value(t, absent.kind, fault.Kind.Not_Exist)
	fault.destroy(&absent)
	authenticate(&s)
	options.dry_run = false
	if !no_error(t, run.sync_direction(&s.host, options)) do return
	testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), `"created":1`))
	testing.expect(t, !strings.contains(strings.to_string(s.bench.stdout), engine.VALUES[1]))
	testing.expect(t, !strings.contains(strings.to_string(s.bench.stderr), engine.VALUES[1]))
	authenticate(&s)
	if !no_error(t, run.sync_direction(&s.host, options)) do return
	testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), `"unchanged":1`))
	authenticate(&s)
	common := options.common
	common.args = READ_ARGS[:]
	if !no_error(t, run.sync_status(&s.host, {common, true})) do return
	testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), `"drift":[]`))
	authenticate(&s)
	if !no_error(t, run.sync_reconcile(&s.host, {common = common, yes = true})) do return
	testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), `"applied":true`))
	authenticate(&s)
	if !no_error(t, run.sync_reset(&s.host, {common = common, checkpoint = true, yes = true})) do return
	testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), `"reset_checkpoint_unscoped":true`))
}

@(test)
TestExecuteSyncDirectionV2PullMaterializesLogicalPathMap :: proc(t: ^testing.T) {
	mapped_pull(t, false)
}

@(test)
TestMappedPullCannotOverwriteThroughAnAlternateIdentity :: proc(t: ^testing.T) {
	mapped_pull(t, true)
}

mapped_pull :: proc(t: ^testing.T, alias: bool) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	path, join_err := storage.join_path(s.bench.rt.env.cwd, "project", s.a)
	if !testing.expect(t, join_err == nil) do return
	id := engine.identity(&s.remote, 0)
	id.scope, id.profile, id.path = "path", "dev", "logical:work/project"
	if alias {
		physical, e := strings.concatenate({"local:", path}, s.a)
		if !testing.expect(t, e == nil) do return
		id.path = physical
		disk: run.Snapshot
		defer run.close_snapshot(&disk)
		if !no_error(t, load_disk(&s, &disk)) do return
		if !testing.expect(t, vault.put_secret(&disk.data, {profile = id.profile, path = path}, id.key, engine.VALUES[1]) == nil) do return
		_, err := vault.save_vault(&s.sys, s.bench.rt.opts.data_dir, &disk.dek, &disk.data, s.host.backing)
		if !no_error(t, err) do return
	}
	name, note, enc_err := s.desc.format.intended(id, s.a)
	if !no_error(t, enc_err) do return
	quoted_note, ae := gostd.quote(note, s.a)
	if !testing.expect(t, ae == nil) do return
	payload, alloc_err := strings.concatenate({
		`[{"id":"remote-id","organizationId":"","projectId":"fixture-project","key":"`, name,
		`","value":"fixture-value-two","note":`, quoted_note, `,"revisionDate":"revision-two"}]`,
	}, s.a)
	if !testing.expect(t, alloc_err == nil) do return
	paths, err := fake.fake_bws_paths(s.bench.root, s.a, payload)
	defer fake.destroy_paths(&paths, s.a)
	if !no_error(t, err) || !bind_fake(t, &s, paths.remote) do return
	context.allocator = s.a
	maps := [1]model.Path_Map{{"work", s.bench.rt.env.cwd}}
	options := run.Direction_Options{
		common = {provider = "bws", args = READ_ARGS[:], selector = s.selector, json = true},
		operation = .Pull, path_maps = maps[:], progress = .None,
	}
	if alias {
		for dry_run in ([2]bool{true, false}) {
			authenticate(&s)
			options.dry_run = dry_run
			rejection := run.sync_direction(&s.host, options)
			defer fault.destroy(&rejection)
			testing.expect_value(t, rejection.code, 11)
			testing.expect(t, strings.contains(rejection.cause, "map to the same local destination"))
			testing.expect_value(t, strings.to_string(s.bench.stdout), "")
		}
		disk: run.Snapshot
		defer run.close_snapshot(&disk)
		if !no_error(t, load_disk(&s, &disk)) do return
		testing.expect_value(t, disk.data.profiles["dev"][path][id.key], engine.VALUES[1])
		testing.expect_value(t, disk.stored.format, 0)
		return
	}
	authenticate(&s)
	if !no_error(t, run.sync_direction(&s.host, options)) do return
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	testing.expect_value(t, disk.data.profiles["dev"][path][id.key], engine.VALUES[2])
	state, state_err := s.desc.format.read_state(&disk.stored, nil, s.a)
	if !no_error(t, state_err) || !testing.expect_value(t, len(state.baselines), 1) do return
	testing.expect_value(t, state.baselines[0].local_path, path)
	testing.expect_value(t, state.baselines[0].identity.path, "logical:work/project")
}

@(test)
TestExecuteSyncDirectionV2DryRunUsesPlannerWithoutSecretLeakage :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 0, 0}) do return
	paths, err := fake.fake_bws_paths(s.bench.root, s.a)
	defer fake.destroy_paths(&paths, s.a)
	if !no_error(t, err) || !bind_fake(t, &s, paths.stateful) do return
	context.allocator = s.a
	authenticate(&s)
	if !no_error(t, run.sync_direction(&s.host, {
		common = {provider = "bws", args = READ_ARGS[:], selector = s.selector, json = true},
		operation = .Push, dry_run = true,
	})) {
		return
	}
	text := strings.to_string(s.bench.stdout)
	testing.expect(t, strings.contains(text, `"created":1`))
	testing.expect(t, !strings.contains(text, engine.VALUES[1]))
	_, absent := storage.stat(&s.sys, paths.journal, s.a)
	defer fault.destroy(&absent)
	testing.expect_value(t, absent.kind, fault.Kind.Not_Exist)
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	testing.expect_value(t, disk.stored.format, 0)
}

@(test)
TestPrintSyncV2PreviewConflictExitDataIsValueFree :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 0, 0}) do return
	paths, err := fake.fake_bws_paths(s.bench.root, s.a, REMOTE_ROW)
	defer fake.destroy_paths(&paths, s.a)
	if !no_error(t, err) || !bind_fake(t, &s, paths.remote) do return
	context.allocator = s.a
	authenticate(&s)
	got := run.sync_direction(&s.host, {
		common = {provider = "bws", args = READ_ARGS[:], selector = s.selector, json = true},
		operation = .Pull, progress = .None,
	})
	defer fault.destroy(&got)
	testing.expect_value(t, got.code, 15)
	text := strings.to_string(s.bench.stdout)
	testing.expect(t, strings.contains(text, `"conflicts":["`))
	testing.expect(t, strings.contains(text, `"action":"conflict"`))
	testing.expect(t, !strings.contains(text, engine.VALUES[1]) && !strings.contains(text, engine.VALUES[2]))
}

@(test)
TestExecuteSyncDirectionV2CompletedCheckpointFromDifferentPlanDoesNotBlockNextRun :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 0, 0}) do return
	paths, err := fake.fake_bws_paths(s.bench.root, s.a)
	defer fake.destroy_paths(&paths, s.a)
	if !no_error(t, err) || !bind_fake(t, &s, paths.stateful) do return
	context.allocator = s.a
	o := run.Direction_Options{
		common = {provider = "bws", args = LEGACY_ARGS[:], selector = s.selector, json = true},
		operation = .Push, progress = .None,
	}
	authenticate(&s)
	if !no_error(t, run.sync_direction(&s.host, o)) do return
	if !put_local(t, &s, {2, 0, 0}) do return
	authenticate(&s)
	if !no_error(t, run.sync_direction(&s.host, o)) do return
	testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), `"updated":1`))
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	state, state_err := s.desc.format.read_state(&disk.stored, nil, s.a)
	if !no_error(t, state_err) || !testing.expect_value(t, len(state.baselines), 1) do return
	testing.expect_value(t, state.baselines[0].value_sha256, model.sha256_hex(engine.VALUES[2]))
	checkpoint, ok := state.checkpoint.?
	testing.expect(t, ok && checkpoint.phase == .Complete)
}

@(test)
TestExecuteSyncDirectionV2PushPersistsCheckpointAndFormat2State :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 2, 0}) do return
	got := run_once(t, &s)
	if !no_error(t, got.err) do return
	testing.expect_value(t, got.result.created, 2)
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	testing.expect_value(t, disk.stored.format, 2)
	state, err := read_state(&s, &disk)
	if !no_error(t, err) do return
	testing.expect_value(t, len(state.baselines), 2)
	testing.expect_value(t, len(state.owners), 2)
	c, present := state.checkpoint.?
	testing.expect(t, present && c.phase == .Complete && len(c.confirmed) == 2)
	if present {
		for confirmed, i in c.confirmed {
			testing.expect_value(t, confirmed.action_id, c.actions[i].id)
			testing.expect(t, confirmed.record_id != "" && confirmed.revision != "")
		}
	}
	for value in engine.VALUES[1:] do testing.expect(t, !strings.contains(disk.stored.text, value))
}
