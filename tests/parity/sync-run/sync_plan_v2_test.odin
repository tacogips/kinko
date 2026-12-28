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
TestValidatePinnedSyncPlanDetectsRevisionAndMembershipChanges :: proc(t: ^testing.T) {
	for project_change in ([?]bool{false, true}) {
		s: Test_Run
		defer teardown(&s)
		if !setup(t, &s) do return
		engine.set_remote(&s.remote, 1, 1)
		disk: run.Snapshot
		defer run.close_snapshot(&disk)
		batch: provider.Batch
		defer provider.destroy_batch(&batch)
		work: run.Work
		plan: model.Plan
		state: model.State
		if !prepare(t, &s, &disk, &work, &plan, &state, &batch, .Pull) do return
		s.remote.changed_revision = !project_change
		s.remote.changed_project = project_change
		got := run.execute(&work, s.a)
		defer fault.destroy(&got.err)
		testing.expect_value(t, got.failed, run.Failed.Run)
		testing.expect(t, strings.contains(got.err.text, "pinned precondition changed"))
		testing.expect_value(t, s.remote.calls.get, 1)
		testing.expect_value(t, len(disk.data.shared), 0)
	}
}
