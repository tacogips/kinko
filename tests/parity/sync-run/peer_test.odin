#+test
package parity_sync_run

import "core:strings"
import "core:testing"
import "../../../src/fault"
import "../../../src/provider"
import "../../../src/storage"
import "../../../src/sync"
import "../../../src/sync/model"
import "../../../src/sync/run"
import engine "../../fixture/sync_engine"
import peer "../../fixture/sync_plan"

@(test)
TestPeerTransferRejectsDeletionInPreviewAndExecute :: proc(t: ^testing.T) {
	for remote in ([2]bool{false, true}) {
		s: Test_Run
		defer teardown(&s)
		f := peer.PEER_FORMAT
		// A baseline makes remote deletion otherwise valid. Local deletion needs no state.
		state_key := engine.STATE_KEY if remote else ""
		caps := provider.Capabilities{.Read, .Delete} if remote else provider.Capabilities{.Read}
		if !setup(t, &s, &f, state_key, caps, {}) || !put_local(t, &s, {1, 0, 0}) do return
		s.adapter.reread = nil
		s.remote.identified = remote
		engine.set_remote(&s.remote, 0, 2)
		if remote && !seed_state(t, &s, {3, 0, 0}) do return
		use_engine_descriptor(&s)
		id := model.entry_id(engine.identity(&s.remote, 0))
		rules := [1]sync.Rule{{model.digest_text(&id), .Delete_Remote if remote else .Delete_Local}}
		needed := "provider does not allow remote deletion during sync transfer" if remote else "provider does not allow local deletion during sync transfer"
		o := run.Direction_Options{common = {provider = s.desc.name, selector = s.selector}, operation = .Pull,
			rules = rules[:], yes = true, progress = .None}
		context.allocator = s.a
		for dry_run in ([2]bool{true, false}) {
			authenticate(&s)
			o.dry_run = dry_run
			err := run.sync_direction(&s.host, o)
			defer fault.destroy(&err)
			testing.expect_value(t, err.code, 11)
			testing.expect(t, strings.contains(err.text, needed) || strings.contains(err.cause, needed))
			testing.expect_value(t, strings.to_string(s.bench.stdout), "")
		}

		disk: run.Snapshot
		defer run.close_snapshot(&disk)
		batch: provider.Batch
		defer provider.destroy_batch(&batch)
		work: run.Work
		plan: model.Plan
		state: model.State
		if !prepare(t, &s, &disk, &work, &plan, &state, &batch, .Pull) do return
		if !no_error(t, sync.resolve_conflicts(&plan, &f, .Fail, rules[:], false, s.a)) do return
		if !no_error(t, sync.limit_deletions(&plan, &f, .Auto, true, s.a)) do return
		calls := s.remote.calls
		got := run.execute(&work, s.a)
		defer fault.destroy(&got.err)
		testing.expect_value(t, got.failed, run.Failed.Run)
		testing.expect_value(t, got.err.text, needed)
		testing.expect_value(t, s.remote.calls, calls)

		// The keep policy removes the deletion effect before the transfer check.
		authenticate(&s)
		o.delete_mode = .Keep
		if !no_error(t, run.sync_direction(&s.host, o)) do return
		testing.expect_value(t, s.remote.applied, engine.Calls{})
		vault: run.Snapshot
		defer run.close_snapshot(&vault)
		if !no_error(t, load_disk(&s, &vault)) do return
		testing.expect_value(t, vault.data.shared[engine.KEYS[0]], engine.VALUES[1])
	}
}

@(test)
TestStatelessPeerPullUsesOnlyPlanningBatch :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	f := peer.PEER_FORMAT
	f.open_state, f.read_state, f.write_state = nil, nil, nil
	if !setup(t, &s, &f, "", {.Read}, {}) do return
	s.adapter.reread = nil
	engine.set_remote(&s.remote, 0, 2)
	engine.set_remote(&s.remote, 1, 1)
	engine.set_remote(&s.remote, 2, 3)
	got := run_once(t, &s, .Pull)
	defer fault.destroy(&got.err)
	testing.expectf(t, got.failed == .None, "%s", got.err.text)
	testing.expect_value(t, got.result.created, 3)
	testing.expect_value(t, s.remote.calls, engine.Calls{list = 1})
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	testing.expect_value(t, disk.data.shared[engine.KEYS[0]], engine.VALUES[2])
	testing.expect_value(t, disk.data.shared[engine.KEYS[1]], engine.VALUES[1])
	testing.expect_value(t, disk.data.shared[engine.KEYS[2]], engine.VALUES[3])
	testing.expect_value(t, len(disk.config.values), 0)
	next := run_once(t, &s, .Pull)
	if !no_error(t, next.err) do return
	testing.expect_value(t, next.result.adopted, 3)

	engine.set_remote(&s.remote, 0, 3)
	use_engine_descriptor(&s)
	authenticate(&s)
	id := model.entry_id(engine.identity(&s.remote, 0))
	rules := [1]sync.Rule{{model.digest_text(&id), .Remote}}
	context.allocator = s.a
	if !no_error(t, run.sync_direction(&s.host, {
		common = {provider = s.desc.name, selector = s.selector, json = true},
		operation = .Pull, rules = rules[:], progress = .None,
	})) {
		return
	}
	testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), `"updated":1`))
	run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	testing.expect_value(t, disk.data.shared[engine.KEYS[0]], engine.VALUES[3])
	testing.expect_value(t, len(disk.config.values), 0)
}

@(test)
TestStatelessPeerPushPassesIdentityWithoutSavingState :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	f := peer.PEER_FORMAT
	f.open_state, f.read_state, f.write_state = nil, nil, nil
	if !setup(t, &s, &f, "", {.Read, .Write}, {}) || !put_local(t, &s, {1, 2, 3}) do return
	s.adapter.reread = nil
	refused := resume_once(t, &s, .Require)
	defer fault.destroy(&refused.err)
	testing.expect_value(t, refused.err.text, "sync resume was required but no checkpoint exists")
	testing.expect_value(t, s.remote.calls.create, 0)
	failure := Rename_Failure{storage.CONFIG_FILE, 1, 0}
	s.sys.data, s.sys.fault = &failure, fail_rename
	got := run_once(t, &s)
	if !no_error(t, got.err) do return
	testing.expect_value(t, failure.seen, 0)
	testing.expect_value(t, got.result.created, 3)
	testing.expect_value(t, s.remote.calls, engine.Calls{list = 2, create = 3})
	testing.expect_value(t, s.remote.there, [3]int{1, 2, 3})
}

@(test)
TestStatelessPeerPushNeverRepeatsAnUnclearSend :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	f := peer.PEER_FORMAT
	f.open_state, f.read_state, f.write_state = nil, nil, nil
	if !setup(t, &s, &f, "", {.Read, .Write}, {}) || !put_local(t, &s, {1, 0, 0}) do return
	s.adapter.reread = nil
	s.remote.reply = .Lost
	got := run_once(t, &s)
	defer fault.destroy(&got.err)
	testing.expect_value(t, got.failed, run.Failed.Run)
	testing.expect(t, got.result.partial && strings.contains(got.err.text, "this provider cannot be read again"))
	testing.expect_value(t, s.remote.calls, engine.Calls{list = 1, create = 1})
	testing.expect_value(t, s.remote.there[0], 1)
}

@(test)
TestProviderWithoutRereadStoresBaselinesWithoutCheckpoint :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	f := peer.PEER_FORMAT
	if !setup(t, &s, &f, engine.STATE_KEY, {.Read, .Write}, {}) || !put_local(t, &s, {1, 0, 0}) do return
	s.adapter.reread = nil
	refused := resume_once(t, &s, .Require)
	defer fault.destroy(&refused.err)
	testing.expect_value(t, refused.err.text, "sync resume was required but no checkpoint exists")
	testing.expect_value(t, s.remote.calls.create, 0)
	got := resume_once(t, &s, .Auto)
	defer fault.destroy(&got.err)
	testing.expectf(t, got.failed == .None, "%s", got.err.text)
	testing.expect_value(t, s.remote.calls.create, 1)
	testing.expect_value(t, s.remote.calls.get, 0)
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	state, err := read_state(&s, &disk)
	if !no_error(t, err) || !testing.expect_value(t, len(state.baselines), 1) do return
	testing.expect(t, state.checkpoint == nil)
	testing.expect_value(t, state.baselines[0].value_sha256, model.sha256_hex(engine.VALUES[1]))
}
