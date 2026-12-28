#+test
package parity_sync_run

import "core:encoding/json"
import "core:strings"
import "core:testing"
import "../../../src/fault"
import "../../../src/storage"
import "../../../src/provider"
import "../../../src/sync/model"
import "../../../src/sync/run"
import engine "../../fixture/sync_engine"
import fake "../../fixture/fake_bws"
import "../../../src/sync"
import "../../../src/sync/run/durable"

@(test)
TestApplyPushPlanInvalidMutationResponseHealsThroughAdopt :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 0, 0}) do return
	s.remote.reply = .Unusable
	first := run_once(t, &s)
	defer fault.destroy(&first.err)
	testing.expect_value(t, first.failed, run.Failed.Run)
	testing.expect(t, first.result.partial)
	testing.expect_value(t, first.result.created, 0)
	second := run_once(t, &s)
	defer fault.destroy(&second.err)
	testing.expect_value(t, second.failed, run.Failed.None)
	testing.expect_value(t, second.result.adopted, 1)
	testing.expect_value(t, s.remote.calls.create, 1)
}

@(test)
TestApplyPushPlanFirstProviderFailureIsNotPartial :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 0, 0}) do return
	s.remote.reply = .Refused
	got := run_once(t, &s)
	defer fault.destroy(&got.err)
	testing.expect_value(t, got.failed, run.Failed.Run)
	testing.expect(t, !got.result.partial)
	testing.expect_value(t, len(got.result.actions), 0)
	testing.expect_value(t, s.remote.there, [3]int{})
}

@(test)
TestApplyPushPlanDeleteFailuresTrackExactAppliedPrefix :: proc(t: ^testing.T) {
	for successful in 0..=1 {
		s: Test_Run
		defer teardown(&s)
		if !setup(t, &s) || !seed_state(t, &s, {1, 1, 0}) do return
		engine.set_remote(&s.remote, 0, 1)
		engine.set_remote(&s.remote, 1, 1)
		Failure :: struct { remote: ^engine.Remote, after, sends: int }
		probe := Failure{&s.remote, successful, 0}
		s.host.hook = {&probe, proc(data: rawptr, step: durable.Do) -> bool {
			p := cast(^Failure)data
			if step == .Send {
				if p.sends == p.after do p.remote.reply = .Refused
				p.sends += 1
			}
			return true
		}}
		got := run_once(t, &s)
		defer fault.destroy(&got.err)
		testing.expect(t, got.failed == .Run && got.result.partial)
		testing.expect_value(t, got.result.deleted, successful)
		testing.expect_value(t, s.remote.calls.remove, successful + 1)
		disk: run.Snapshot
		defer run.close_snapshot(&disk)
		if !no_error(t, load_disk(&s, &disk)) do return
		state, err := read_state(&s, &disk)
		if !no_error(t, err) do return
		c, present := state.checkpoint.?
		testing.expect(t, present && c.phase == .Executing && len(c.confirmed) == successful)
		testing.expect_value(t, len(state.baselines), 2 - successful)
	}
}

@(test)
TestApplyPushPlanConflictMakesNoProviderOrStateMutation :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 1, 0}) do return
	engine.set_remote(&s.remote, 0, 2)
	engine.set_remote(&s.remote, 1, 3)
	before := s.remote.there
	got := run_once(t, &s)
	defer fault.destroy(&got.err)
	testing.expect_value(t, got.failed, run.Failed.Run)
	testing.expect(t, strings.contains(got.err.text, "refuses a plan containing unresolved conflicts"))
	testing.expect_value(t, len(got.result.conflicts), 2)
	testing.expect_value(t, s.remote.there, before)
	testing.expect_value(t, s.remote.calls, engine.Calls{list = 1})
	after: run.Snapshot
	defer run.close_snapshot(&after)
	if !no_error(t, load_disk(&s, &after)) do return
	testing.expect_value(t, after.stored.format, 0)
}

@(test)
TestApplyPullPlanConflictIsAtomicAndForceResolves :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 0, 0}) do return
	engine.set_remote(&s.remote, 0, 2)
	engine.set_remote(&s.remote, 1, 3)
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	batch: provider.Batch
	defer provider.destroy_batch(&batch)
	work: run.Work
	p: model.Plan
	state: model.State
	if !prepare(t, &s, &disk, &work, &p, &state, &batch, .Pull) do return
	blocked := run.execute(&work, s.a)
	defer fault.destroy(&blocked.err)
	testing.expect_value(t, blocked.failed, run.Failed.Run)
	testing.expect_value(t, disk.data.shared[engine.KEYS[0]], engine.VALUES[1])
	testing.expect(t, engine.KEYS[1] not_in disk.data.shared)
	if !no_error(t, sync.resolve_conflicts(&p, s.desc.format, .Fail, nil, true, s.a)) do return
	forced := run.execute(&work, s.a)
	defer fault.destroy(&forced.err)
	testing.expectf(t, forced.failed == .None, "%s", forced.err.text)
	testing.expect_value(t, forced.result.updated, 1)
	testing.expect_value(t, forced.result.created, 1)
	testing.expect_value(t, disk.data.shared[engine.KEYS[0]], engine.VALUES[2])
	testing.expect_value(t, disk.data.shared[engine.KEYS[1]], engine.VALUES[3])
}

@(test)
TestApplyPushPlanPartialStateTracksOnlySuccessfulPrefix :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 2, 0}) do return
	Fail_Second :: struct { remote: ^engine.Remote, count: int }
	data := Fail_Second{&s.remote, 0}
	s.host.hook = {&data, proc(ctx: rawptr, step: durable.Do) -> bool {
		data := cast(^Fail_Second)ctx
		if step == .Send {
			data.count += 1
			if data.count == 2 do data.remote.reply = .Refused
		}
		return true
	}}
	first := run_once(t, &s)
	defer fault.destroy(&first.err)
	testing.expect(t, first.failed == .Run && first.result.partial)
	testing.expect_value(t, first.result.created, 1)
	snapshot: run.Snapshot
	defer run.close_snapshot(&snapshot)
	if !no_error(t, load_disk(&s, &snapshot)) do return
	state, err := read_state(&s, &snapshot)
	if !no_error(t, err) || !testing.expect_value(t, len(state.baselines), 1) do return
	testing.expect_value(t, state.baselines[0].identity.key, engine.KEYS[0])
	c, ok := state.checkpoint.?
	testing.expect(t, ok && c.phase == .Executing && len(c.confirmed) == 1)
	s.host.hook = {}
	second := run_once(t, &s)
	defer fault.destroy(&second.err)
	testing.expectf(t, second.failed == .None, "%s", second.err.text)
	testing.expect_value(t, second.result.created, 1)
	testing.expect_value(t, s.remote.copies, [3]int{1, 1, 0})
}

@(test)
TestApplyPushPlanDoesNotPersistMismatchedMutationResponses :: proc(t: ^testing.T) {
	for update in ([?]bool{false, true}) {
		s: Test_Run
		defer teardown(&s)
		if !setup(t, &s) || !put_local(t, &s, {2, 0, 0}) do return
		if update {
			engine.set_remote(&s.remote, 0, 1)
			if !seed_state(t, &s, {1, 0, 0}) do return
		}
		s.remote.reply = .Wrong_ID if update else .Wrong_Value
		got := run_once(t, &s)
		defer fault.destroy(&got.err)
		testing.expect(t, got.failed == .Run && got.result.partial)
		testing.expect_value(t, len(got.result.actions), 0)
		testing.expect(t, strings.contains(got.err.text,
			"remote update result changed immutable identity" if update else "remote mutation result does not match the pinned intended content"))
		disk: run.Snapshot
		defer run.close_snapshot(&disk)
		if !no_error(t, load_disk(&s, &disk)) do return
		state, err := read_state(&s, &disk)
		if !no_error(t, err) do return
		testing.expect_value(t, len(state.baselines), int(update))
		if update {
			testing.expect_value(t, state.baselines[0].record_id, engine.IDS[0])
			testing.expect_value(t, state.baselines[0].value_sha256, model.sha256_hex(engine.VALUES[1]))
		}
		c, exists := state.checkpoint.?
		testing.expect(t, exists && c.phase == .Executing && len(c.confirmed) == 0)
	}
}

@(test)
TestApplyPushPlanDeletesIndividuallyAndDropsState :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 2, 0}) do return
	first := run_once(t, &s)
	if !no_error(t, first.err) || !put_local(t, &s, {}) do return
	got := run_once(t, &s)
	defer fault.destroy(&got.err)
	testing.expectf(t, got.failed == .None, "%s", got.err.text)
	testing.expect_value(t, s.remote.calls.remove, 2)
	testing.expect_value(t, got.result.deleted, 2)
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	state, err := read_state(&s, &disk)
	if !no_error(t, err) do return
	testing.expect_value(t, len(state.baselines), 0)
	testing.expect_value(t, len(state.owners), 0)
}

@(test)
TestApplyPushPlanReportsEveryConflictDeterministicallyWithoutMutation :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 1, 0}) do return
	engine.set_remote(&s.remote, 0, 2)
	engine.set_remote(&s.remote, 1, 3)
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	batch: provider.Batch
	defer provider.destroy_batch(&batch)
	work: run.Work
	p: model.Plan
	state: model.State
	if !prepare(t, &s, &disk, &work, &p, &state, &batch) do return
	reverse := [2]model.Record{batch.records[1], batch.records[0]}
	local, local_err := run.collect_local(&disk.data, s.desc.format, s.a)
	if !no_error(t, local_err) do return
	again, err := sync.build_plan({.Push, local, reverse[:], &disk.stored, &s.selector, &s.remote.ctx, s.desc.format}, s.a)
	if !no_error(t, err) do return
	testing.expect_value(t, again.digest, p.digest)
	got := run.execute(&work, s.a)
	defer fault.destroy(&got.err)
	testing.expect_value(t, got.failed, run.Failed.Run)
	if !testing.expect_value(t, len(got.result.conflicts), 2) do return
	testing.expect(t, got.result.conflicts[0] < got.result.conflicts[1])
	testing.expect_value(t, s.remote.calls, engine.Calls{list = 1})
}

@(test)
TestApplyPullPlanCreatesContainersAndPropagatesDeletion :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	id := engine.identity(&s.remote, 0)
	path, ae := strings.concatenate({"local:", s.bench.rt.env.cwd}, s.a)
	if !testing.expect(t, ae == nil) do return
	id.path, id.profile, id.scope = path, "dev", model.SCOPE_PATH
	name, note, intended_err := s.desc.format.intended(id, s.a)
	if !no_error(t, intended_err) do return
	rows := [1]Fake_Row{{id = "path-record", projectId = "fixture-project", key = name, value = engine.VALUES[2], note = note, revisionDate = "r1"}}
	payload, enc_err := json.marshal(rows, allocator = s.a)
	if !testing.expect(t, enc_err == nil) do return
	paths, err := fake.fake_bws_paths(s.bench.root, s.a, string(payload))
	defer fake.destroy_paths(&paths, s.a)
	if !no_error(t, err) || !bind_fake(t, &s, paths.remote) do return
	context.allocator = s.a
	authenticate(&s)
	o := run.Direction_Options{
		common = {provider = "bws", args = READ_ARGS[:], selector = s.selector, json = true},
		operation = .Pull, progress = .None,
	}
	if !no_error(t, run.sync_direction(&s.host, o)) do return
	before: run.Snapshot
	defer run.close_snapshot(&before)
	if !no_error(t, load_disk(&s, &before)) do return
	testing.expect_value(t, before.data.profiles[id.profile][s.bench.rt.env.cwd][id.key], engine.VALUES[2])
	_, drop_err := storage.replace_file(&s.sys, paths.remote_data, transmute([]byte)string("[]"), s.a)
	if !no_error(t, drop_err) do return
	authenticate(&s)
	if !no_error(t, run.sync_direction(&s.host, o)) do return
	testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), `"deleted":1`))
	after: run.Snapshot
	defer run.close_snapshot(&after)
	if !no_error(t, load_disk(&s, &after)) do return
	testing.expect(t, id.key not_in after.data.profiles[id.profile][s.bench.rt.env.cwd])
}
