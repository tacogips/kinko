#+test
package parity_sync_run

import "core:strings"
import "core:testing"
import "../../../src/fault"
import "../../../src/provider"
import "../../../src/sync/model"
import "../../../src/sync/run"
import engine "../../fixture/sync_engine"

@(test)
TestExecuteSyncPlanV2AdoptsAmbiguousCreateWithoutBlindRetry :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 0, 0}) do return
	s.remote.reply = .Lost
	got := run_once(t, &s)
	defer fault.destroy(&got.err)
	testing.expect_value(t, got.failed, run.Failed.None)
	testing.expect_value(t, got.result.created, 1)
	testing.expect_value(t, s.remote.calls.create, 1)
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	state, err := read_state(&s, &disk)
	if !no_error(t, err) || !testing.expect_value(t, len(state.baselines), 1) do return
	checkpoint, present := state.checkpoint.?
	testing.expect(t, present && checkpoint.phase == .Complete && len(checkpoint.confirmed) == 1)
	testing.expect_value(t, model.attribute(state.baselines[0].boundary.attributes, "organization_id"), "fixture-org")
	testing.expect(t, !strings.contains(disk.stored.text, engine.VALUES[1]))
}

@(test)
TestExecuteSyncPlanV2PullPreflightFailureLeavesVaultByteEquivalent :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	engine.set_remote(&s.remote, 0, 2)
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	batch: provider.Batch
	defer provider.destroy_batch(&batch)
	p: model.Plan
	w: run.Work
	state: model.State
	if !prepare(t, &s, &disk, &w, &p, &state, &batch, .Pull) do return
	s.remote.changed_revision = true
	got := run.execute(&w, s.a)
	defer fault.destroy(&got.err)
	testing.expect_value(t, got.failed, run.Failed.Run)
	testing.expect(t, strings.contains(got.err.text, "pinned precondition changed"))
	testing.expect_value(t, len(disk.data.shared), 0)
	testing.expect_value(t, s.remote.calls.get, 1)
}

@(test)
TestExecuteSyncPlanV2CreateRecordsRemoteOrganizationWithoutPreconditionOrContext :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 0, 0}) do return
	testing.expect_value(t, model.attribute(s.remote.ctx.boundary.attributes, "organization_id"), "")
	got := run_once(t, &s)
	if !no_error(t, got.err) do return
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	state, err := read_state(&s, &disk)
	if !no_error(t, err) || !testing.expect_value(t, len(state.baselines), 1) do return
	testing.expect_value(t, model.attribute(state.baselines[0].boundary.attributes, "organization_id"), "fixture-org")
	testing.expect_value(t, state.baselines[0].record_id, engine.IDS[0])
	c, found := state.checkpoint.?
	if !testing.expect(t, found && len(c.actions) == 1) do return
	testing.expect(t, !c.actions[0].pinned)
}

@(test)
TestUpdateV2StateForConfirmedActionCreateFallsBackToRemoteOrganization :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 2, 0}) do return
	engine.set_remote(&s.remote, 1, 1)
	if !seed_state(t, &s, {0, 1, 0}) do return
	got := run_once(t, &s)
	if !no_error(t, got.err) do return
	testing.expect_value(t, got.result.created, 1)
	testing.expect_value(t, got.result.updated, 1)
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	state, err := read_state(&s, &disk)
	if !no_error(t, err) || !testing.expect_value(t, len(state.baselines), 2) do return
	for base in state.baselines {
		testing.expect_value(t, model.attribute(base.boundary.attributes, "organization_id"), "fixture-org")
	}
}
