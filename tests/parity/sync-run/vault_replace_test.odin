#+test
package parity_sync_run

import "core:testing"
import "../../../src/fault"
import "../../../src/provider"
import "../../../src/storage"
import "../../../src/sync/model"
import "../../../src/sync/run"
import engine "../../fixture/sync_engine"

Replace_Failure :: struct { step: storage.Step, seen: bool }

fail_replace_step :: proc(data: rawptr, step: storage.Step, _: string) -> storage.Os_Code {
	f := cast(^Replace_Failure)data
	if f.seen || step != f.step do return 0
	f.seen = true
	return 5
}

@(test)
TestPullReportsOnlyDurableEffectsAtEveryVaultReplacementFailure :: proc(t: ^testing.T) {
	for step in ([?]storage.Step{.Create, .Chmod, .Write, .Sync_File, .Close, .Rename}) {
		pull_replacement_failure(t, step, false)
	}
	when ODIN_OS != .Windows {
		pull_replacement_failure(t, .Open_Dir, true)
		pull_replacement_failure(t, .Sync_Dir, true)
	}
}

pull_replacement_failure :: proc(t: ^testing.T, step: storage.Step, replaced: bool) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 2, 0}) || !seed_state(t, &s, {1, 0, 0}) do return
	for value, i in ([3]int{1, 2, 3}) do engine.set_remote(&s.remote, i, value)
	{
		disk: run.Snapshot
		defer run.close_snapshot(&disk)
		batch: provider.Batch
		defer provider.destroy_batch(&batch)
		w: run.Work
		p: model.Plan
		state: model.State
		if !prepare(t, &s, &disk, &w, &p, &state, &batch, .Pull) do return
		failure := Replace_Failure{step, false}
		s.sys.data, s.sys.fault = &failure, fail_replace_step
		got := run.execute(&w, s.a)
		s.sys.data, s.sys.fault = nil, nil
		defer fault.destroy(&got.err)
		testing.expectf(t, failure.seen, "replacement did not attempt %v", step)
		testing.expect_value(t, got.failed, run.Failed.Vault)
		testing.expect_value(t, got.show, replaced)
		testing.expect_value(t, got.result.created, int(replaced))
		if replaced {
			testing.expect(t, got.result.partial)
			testing.expect_value(t, got.result.adopted, 1)
			testing.expect_value(t, got.result.unchanged, 1)
		}
	}
	after: run.Snapshot
	defer run.close_snapshot(&after)
	if !no_error(t, load_disk(&s, &after)) do return
	for i in 0..<2 do testing.expect_value(t, after.data.shared[engine.KEYS[i]], engine.VALUES[i+1])
	testing.expect_value(t, engine.KEYS[2] in after.data.shared, replaced)
	got := run_once(t, &s, .Pull)
	if !no_error(t, got.err) do return
	testing.expect_value(t, got.result.created, int(!replaced))
	again := run_once(t, &s, .Pull)
	if !no_error(t, again.err) do return
	testing.expect_value(t, again.result.unchanged, 3)
}
