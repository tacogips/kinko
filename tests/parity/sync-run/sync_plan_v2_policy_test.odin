#+test
package parity_sync_run

import "core:testing"
import "../../../src/fault"
import "../../../src/provider"
import "../../../src/sync/model"
import "../../../src/sync/run"
import engine "../../fixture/sync_engine"

@(test)
TestValidatePinnedSyncPlanCapabilityFailurePrecedesProviderRead :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s, caps = {.Read, .Reread}) || !put_local(t, &s, {1, 0, 0}) do return
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	batch: provider.Batch
	defer provider.destroy_batch(&batch)
	p: model.Plan
	w: run.Work
	state: model.State
	if !prepare(t, &s, &disk, &w, &p, &state, &batch) do return
	s.remote.calls = {}
	got := run.execute(&w, s.a)
	defer fault.destroy(&got.err)
	testing.expect_value(t, s.remote.calls, engine.Calls{})
	testing.expect_value(t, got.err.text, "sync provider capability unavailable: value-safe-mutation")
}

@(test)
TestValidatePinnedSyncPlanDeleteNeedsDeleteCapabilityOnly :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s, caps = {.Delete, .Reread}) do return
	engine.set_remote(&s.remote, 0, 1)
	if !seed_state(t, &s, {1, 0, 0}) do return
	got := run_once(t, &s)
	defer fault.destroy(&got.err)
	testing.expectf(t, got.failed == .None, "%s", got.err.text)
	testing.expect_value(t, got.result.deleted, 1)
	testing.expect_value(t, s.remote.calls.remove, 1)
}

@(test)
TestApplySyncPruneAcknowledgementsExactAndAtomic :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	engine.set_remote(&s.remote, 0, 1)
	engine.set_remote(&s.remote, 1, 2)
	batch, problem := s.adapter.list(s.adapter.data, s.host.backing)
	defer provider.destroy_batch(&batch)
	if !no_error(t, problem.err) do return
	state: model.State
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	o := run.Prune_Options{common = {selector = s.selector}, secret_ids = {engine.IDS[0]}}
	p, first, err := run.plan_prune(batch.records, &state, &disk.data, &s.remote.ctx, s.desc.format, o, s.a)
	if !no_error(t, err) || !testing.expect_value(t, len(first.prune_candidates), 1) do return
	for ids in ([?][]string{{engine.IDS[0], "unexpected-id"}, {engine.IDS[0], engine.IDS[0]}}) {
		bad := o
		bad.secret_ids = ids
		_, _, invalid := run.plan_prune(batch.records, &state, &disk.data, &s.remote.ctx, s.desc.format, bad, s.a)
		defer fault.destroy(&invalid)
		testing.expect(t, invalid.kind != .None)
	}
	retry, details, again := run.plan_prune(batch.records, &state, &disk.data, &s.remote.ctx, s.desc.format, o, s.a)
	if !no_error(t, again) || !testing.expect_value(t, len(details.prune_candidates), 1) do return
	testing.expect_value(t, p.digest, retry.digest)
	testing.expect_value(t, first.prune_candidates[0].secret_id, details.prune_candidates[0].secret_id)
	testing.expect_value(t, s.remote.there, [3]int{1, 2, 0})
	testing.expect_value(t, s.remote.calls.remove, 0)
}
