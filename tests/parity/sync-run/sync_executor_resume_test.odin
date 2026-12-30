#+test
package parity_sync_run

import "core:io"
import "core:strings"
import "core:testing"
import "../../../src/app"
import "../../../src/fault"
import "../../../src/provider"
import "../../../src/sync/model"
import "../../../src/sync/run"
import engine "../../fixture/sync_engine"
import "../../../src/storage"
import "../../../src/vault"
import "../../../src/sync/run/durable"

@(test)
TestSelectExecutionCheckpointModes :: proc(t: ^testing.T) {
	for row in ([?]struct { c: durable.Stored, m: durable.Resume, same, continues: bool, expected: durable.Start }{
		{.None, .Require, false, false, .No_Checkpoint},
		{.None, .Auto, false, false, .Fresh},
		{.Complete, .Auto, false, false, .Fresh},
		{.Complete, .Never, false, false, .Fresh},
		{.Complete, .Require, false, false, .Superseded},
		{.Complete, .Auto, true, false, .Same_Plan},
		{.Complete, .Never, true, false, .Must_Reset},
		{.Executing, .Auto, false, false, .Other_Plan},
		{.Executing, .Auto, false, true, .Continue},
		{.Executing, .Require, false, true, .Continue},
		{.Prepared, .Never, true, true, .Must_Reset},
	}) {
		testing.expect_value(t, durable.choose_start(row.c, row.m, row.same, row.continues), row.expected)
	}
}

@(test)
TestExecuteSyncPlanV2PersistenceFailureBeforeMutationFailsClosed :: proc(t: ^testing.T) {
	for at in 1..=3 {
		s: Test_Run
		defer teardown(&s)
		if !setup(t, &s) || !put_local(t, &s, {1, 0, 0}) do return
		failure := Rename_Failure{storage.CONFIG_FILE, at, 0}
		s.sys.data, s.sys.fault = &failure, fail_rename
		got := run_once(t, &s)
		defer fault.destroy(&got.err)
		testing.expect_value(t, failure.seen, at)
		testing.expect_value(t, s.remote.calls.create, int(at > 1))
		testing.expect_value(t, got.result.partial, at > 1)
		testing.expect_value(t, got.failed, run.Failed.State if at == 3 else run.Failed.Run)
		disk: run.Snapshot
		defer run.close_snapshot(&disk)
		if !no_error(t, load_disk(&s, &disk)) do return
		testing.expect_value(t, disk.stored.format, 2 if at > 1 else 0)
		if at > 1 {
			state, err := read_state(&s, &disk)
			if !no_error(t, err) do return
			c, exists := state.checkpoint.?
			testing.expect(t, exists && c.phase == .Executing && len(c.confirmed) == at-2)
		}
	}
}

@(test)
TestPersistSyncCheckpointEncryptsAndDoesNotMutateConfigOnFailure :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 0, 0}) do return
	first := run_once(t, &s)
	if !no_error(t, first.err) do return
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	original := disk.config.values[s.desc.state_key]
	if !testing.expect(t, original != "") do return
	failure := Rename_Failure{storage.CONFIG_FILE, 1, 0}
	s.sys.data, s.sys.fault = &failure, fail_rename
	err := run.save_entry(&s.host, &disk, s.desc.state_key, "new config text", s.a)
	defer fault.destroy(&err)
	testing.expect(t, err.kind != .None)
	testing.expect_value(t, disk.config.values[s.desc.state_key], original)
	next: run.Snapshot
	defer run.close_snapshot(&next)
	if !no_error(t, load_disk(&s, &next)) do return
	testing.expect_value(t, next.config.values[s.desc.state_key], original)
	testing.expect(t, !strings.contains(original, engine.VALUES[1]))
}

@(test)
TestExecuteSyncPlanV2AmbiguousMutationsAllowAtMostOneConditionalRetry :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 0, 0}) do return
	s.remote.reply = .Dropped
	got := run_once(t, &s)
	defer fault.destroy(&got.err)
	testing.expect_value(t, got.failed, run.Failed.None)
	testing.expect_value(t, s.remote.calls.create, 2)
	testing.expect_value(t, s.remote.copies, [3]int{1, 0, 0})
}

@(test)
TestExecuteSyncPlanV2PersistsBeforeMutationAndResumesCrashAfterAction :: proc(t: ^testing.T) {
	// A separate vault for each cut keeps the order of durable steps observable.
	for cut in 1..=6 {
		s: Test_Run
		defer teardown(&s)
		if !setup(t, &s) || !put_local(t, &s, {1, 1, 0}) do return
		left := cut
		s.host.hook = {&left, proc(data: rawptr, _: durable.Do) -> bool {
			left := cast(^int)data
			left^ -= 1
			return left^ != 0
		}}
		first := run_once(t, &s)
		defer fault.destroy(&first.err)
		testing.expect_value(t, first.err.text, "sync execution interrupted")
		testing.expect(t, !first.show)
		if cut <= 2 do testing.expect_value(t, s.remote.calls.create, 0)
		s.host.hook = {}
		final := run_once(t, &s)
		defer fault.destroy(&final.err)
		testing.expectf(t, final.failed == .None, "cut %d: %s", cut, final.err.text)
		testing.expect_value(t, s.remote.calls.create, 2)
		testing.expect_value(t, s.remote.copies, [3]int{1, 1, 0})
	}
}

@(test)
TestAppliedUpdateAndDeleteWithLostAnswersAreNeverRepeated :: proc(t: ^testing.T) {
	for deleting in ([?]bool{false, true}) {
		s: Test_Run
		defer teardown(&s)
		value := 0 if deleting else 2
		if !setup(t, &s) || !put_local(t, &s, {value, 0, 0}) || !seed_state(t, &s, {1, 0, 0}) do return
		engine.set_remote(&s.remote, 0, 1)
		s.remote.reply = .Lost
		got := run_once(t, &s)
		defer fault.destroy(&got.err)
		testing.expectf(t, got.failed == .None, "%s", got.err.text)
		testing.expect_value(t, got.result.updated, int(!deleting))
		testing.expect_value(t, got.result.deleted, int(deleting))
		testing.expect_value(t, s.remote.calls.update, int(!deleting))
		testing.expect_value(t, s.remote.calls.remove, int(deleting))
		testing.expect_value(t, s.remote.there[0], value)
	}
}

@(test)
TestExecuteSyncPlanV2ResumeReloadsLocalValuesAndRemotePreconditions :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 0, 0}) do return
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	batch: provider.Batch
	defer provider.destroy_batch(&batch)
	p: model.Plan
	w: run.Work
	state: model.State
	if !prepare(t, &s, &disk, &w, &p, &state, &batch) do return
	if !no_error(t, engine.set_local(&disk.data, 0, 2)) do return
	got := run.execute(&w, s.a)
	defer fault.destroy(&got.err)
	testing.expect_value(t, got.failed, run.Failed.Run)
	testing.expect_value(t, got.err.text, "local value changed after planning")
	testing.expect_value(t, s.remote.calls.create, 0)
	after: run.Snapshot
	defer run.close_snapshot(&after)
	if !no_error(t, load_disk(&s, &after)) do return
	testing.expect_value(t, after.stored.format, 0)
	testing.expect_value(t, after.data.shared[engine.KEYS[0]], engine.VALUES[1])
}

@(test)
TestExecuteChecksLocalValueAgainAtSend :: proc(t: ^testing.T) {
	for resume in ([?]bool{false, true}) {
		s: Test_Run
		defer teardown(&s)
		if !setup(t, &s) || !put_local(t, &s, {1, 0, 0}) do return
		if resume {
			s.host.hook = {before = proc(_: rawptr, step: durable.Do) -> bool { return step != .Send }}
			first := run_once(t, &s)
			defer fault.destroy(&first.err)
			if !testing.expect_value(t, first.err.text, "sync execution interrupted") do return
		}

		disk: run.Snapshot
		defer run.close_snapshot(&disk)
		batch: provider.Batch
		defer provider.destroy_batch(&batch)
		p: model.Plan
		w: run.Work
		state: model.State
		if !prepare(t, &s, &disk, &w, &p, &state, &batch) do return
		if resume {
			checkpoint, exists := state.checkpoint.?
			if !testing.expect(t, exists && checkpoint.phase == .Executing && checkpoint.plan_digest == p.digest) do return
			w.resume = .Require
		}

		edit := Send_Edit{t = t, vault = &disk.data}
		s.host.hook = {&edit, change_value_before_send}
		got := run.execute(&w, s.a)
		defer fault.destroy(&got.err)
		testing.expect_value(t, edit.calls, 1)
		testing.expect_value(t, got.failed, run.Failed.Run)
		want := "local value changed since the checkpoint was created" if resume else "local value changed after planning"
		testing.expectf(t, strings.has_suffix(got.err.text, want), "expected %s, got %s", want, got.err.text)
		testing.expect_value(t, s.remote.calls.create, 0)
	}
}

Send_Edit :: struct {
	t: ^testing.T,
	vault: ^vault.Vault_Data,
	calls: int,
}

change_value_before_send :: proc(data: rawptr, step: durable.Do) -> bool {
	if step != .Send do return true
	edit := cast(^Send_Edit)data
	edit.calls += 1
	return no_error(edit.t, engine.set_local(edit.vault, 0, 2))
}

@(test)
TestExecuteSyncPlanV2PullDeletionsRemainAtomicInMemory :: proc(t: ^testing.T) {
	pull_interruption_case(t, false)
	pull_interruption_case(t, true)
}

pull_interruption_case :: proc(t: ^testing.T, progress_fails: bool) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 0, 0}) || !seed_state(t, &s, {1, 0, 0}) do return
	engine.set_remote(&s.remote, 1, 2)
	{
		disk: run.Snapshot
		defer run.close_snapshot(&disk)
		batch: provider.Batch
		defer provider.destroy_batch(&batch)
		p: model.Plan
		w: run.Work
		state: model.State
		if !prepare(t, &s, &disk, &w, &p, &state, &batch, .Pull) do return
		remaining := 1
		out := app.Output{stream = {progress_write, &remaining}, name = "progress"}
		if progress_fails {
			remaining = 4
			w.progress = {.Plain, &out}
		} else {
			s.host.hook = {&remaining, proc(data: rawptr, step: durable.Do) -> bool {
				if step != .Save_Vault do return true
				(cast(^int)data)^ -= 1
				return false
			}}
		}
		got := run.execute(&w, s.a)
		defer fault.destroy(&got.err)
		testing.expect_value(t, remaining, 0)
		testing.expect_value(t, got.failed, run.Failed.Run)
		if progress_fails {
			testing.expect(t, strings.contains(got.err.text, "write progress"))
			testing.expect_value(t, got.result.created, 0)
			testing.expect_value(t, got.result.deleted, 0)
			testing.expect(t, !got.result.partial)
		} else {
			testing.expect_value(t, got.err.text, "sync execution interrupted")
		}
	}
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	testing.expect_value(t, disk.data.shared[engine.KEYS[0]], engine.VALUES[1])
	testing.expect(t, engine.KEYS[1] not_in disk.data.shared)
}

progress_write :: proc(data: rawptr, mode: io.Stream_Mode, bytes: []byte, offset: i64, whence: io.Seek_From) -> (i64, io.Error) {
	if mode == .Query do return i64(io.Stream_Mode_Set{.Write, .Query}), nil
	if mode != .Write do return 0, .Unsupported
	remaining := cast(^int)data
	remaining^ -= 1
	if remaining^ == 0 do return 0, .Unexpected_EOF
	return i64(len(bytes)), nil
}

completed_checkpoint_fixture :: proc(t: ^testing.T, s: ^Test_Run) -> bool {
	if !setup(t, s) || !put_local(t, s, {1, 0, 0}) do return false
	first := run_once(t, s)
	return no_error(t, first.err)
}

@(test)
TestSelectExecutionCheckpointCompletedDifferentPlanResumeAutoStartsFresh :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !completed_checkpoint_fixture(t, &s) || !put_local(t, &s, {2, 0, 0}) do return
	got := resume_once(t, &s, .Auto)
	defer fault.destroy(&got.err)
	testing.expectf(t, got.failed == .None, "%s", got.err.text)
	testing.expect_value(t, got.result.updated, 1)
	testing.expect_value(t, s.remote.there[0], 2)
}

@(test)
TestSelectExecutionCheckpointCompletedDifferentPlanResumeNeverStartsFresh :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !completed_checkpoint_fixture(t, &s) || !put_local(t, &s, {1, 1, 0}) do return
	got := resume_once(t, &s, .Never)
	defer fault.destroy(&got.err)
	testing.expectf(t, got.failed == .None, "%s", got.err.text)
	testing.expect_value(t, got.result.created, 1)
	testing.expect_value(t, got.result.unchanged, 1)
}

@(test)
TestSelectExecutionCheckpointCompletedDifferentPlanResumeRequireErrors :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !completed_checkpoint_fixture(t, &s) || !put_local(t, &s, {2, 0, 0}) do return
	got := resume_once(t, &s, .Require)
	defer fault.destroy(&got.err)
	testing.expect_value(t, got.failed, run.Failed.Run)
	testing.expect(t, strings.contains(got.err.text, "existing checkpoint belongs to a completed run"))
	testing.expect_value(t, s.remote.there[0], 1)
	testing.expect_value(t, s.remote.calls.update, 0)
}

@(test)
TestSelectExecutionCheckpointCompletedSamePlanResumes :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !completed_checkpoint_fixture(t, &s) do return
	settled := run_once(t, &s)
	if !no_error(t, settled.err) do return
	got := resume_once(t, &s, .Require)
	defer fault.destroy(&got.err)
	testing.expectf(t, got.failed == .None, "%s", got.err.text)
	testing.expect_value(t, got.result.unchanged, 1)
	testing.expect_value(t, s.remote.calls.create, 1)
}

@(test)
TestSelectExecutionCheckpointInFlightDifferentPlanRefusesResume :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 0, 0}) do return
	s.host.hook = {before = proc(_: rawptr, step: durable.Do) -> bool { return step != .Send }}
	first := run_once(t, &s)
	defer fault.destroy(&first.err)
	testing.expect_value(t, first.err.text, "sync execution interrupted")
	s.host.hook = {}
	if !put_local(t, &s, {2, 0, 0}) do return
	got := resume_once(t, &s, .Auto)
	defer fault.destroy(&got.err)
	testing.expect_value(t, got.failed, run.Failed.Run)
	testing.expect_value(t, got.err.text, "validate sync resume checkpoint: sync checkpoint does not match the current pinned plan")
	testing.expect_value(t, s.remote.calls.create + s.remote.calls.update, 0)
}
