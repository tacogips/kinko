#+test
package parity_sync_run

import "core:mem"
import "core:strings"
import "core:testing"
import "../../../src/bws"
import "../../../src/fault"
import "../../../src/process"
import "../../../src/provider"
import "../../../src/secret"
import "../../../src/storage"
import "../../../src/sync/model"
import "../../../src/sync/run"
import "../../fixture"
import engine "../../fixture/sync_engine"

Checkpoint_Write_Watch :: struct { caller: mem.Allocator, calls: int, used_caller: bool }

@(thread_local)
checkpoint_write_watch: Checkpoint_Write_Watch

watch_checkpoint_write :: proc(s: ^model.Stored, e: ^model.Edit, a: mem.Allocator) -> (string, fault.Error) {
	checkpoint_write_watch.calls += 1
	checkpoint_write_watch.used_caller |= a == checkpoint_write_watch.caller
	if e.checkpoint.phase == .Complete {
		return "", fault.fail(1, "fixture rejected the completed checkpoint", "fixture serialization diagnostic", allocator = a)
	}
	return bws.DESCRIPTOR.format.write_state(s, e, a)
}

@(test)
TestCheckpointSaveScratchDoesNotOwnReturnedError :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	f := bws.DESCRIPTOR.format^
	f.write_state = watch_checkpoint_write
	if !setup(t, &s, &f) || !put_local(t, &s, {1, 2, 3}) do return
	checkpoint_write_watch = {caller = s.a}
	defer checkpoint_write_watch = {}
	got := run_once(t, &s)
	defer fault.destroy(&got.err)
	testing.expect_value(t, checkpoint_write_watch.calls, 5)
	testing.expect(t, !checkpoint_write_watch.used_caller)
	testing.expect_value(t, got.failed, run.Failed.State)
	testing.expect(t, got.err.allocator == s.a)
	testing.expect_value(t, got.err.text, "persist completed checkpoint: fixture rejected the completed checkpoint")
	testing.expect_value(t, got.err.cause, "fixture serialization diagnostic")
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	state, err := read_state(&s, &disk)
	if !no_error(t, err) do return
	c, present := state.checkpoint.?
	testing.expect(t, present && c.phase == .Executing && len(c.confirmed) == 3)
}

@(test)
TestPlanPruneCandidateRetainsIDAfterPlanningBatchIsDestroyed :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	engine.set_remote(&s.remote, 0, 1)
	batch, problem := s.adapter.list(s.adapter.data, s.a)
	defer provider.destroy_batch(&batch)
	if !no_error(t, problem.err) || !testing.expect_value(t, len(batch.records), 1) do return
	batch_id, clone_err := strings.clone(batch.records[0].id, secret.arena_allocator(&batch.arena))
	if !testing.expect(t, clone_err == nil) do return
	batch.records[0].id = batch_id
	state: model.State
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	o := run.Prune_Options{common = {selector = s.selector}, secret_ids = {engine.IDS[0]}}
	_, maintenance, err := run.plan_prune(batch.records, &state, &disk.data, &s.remote.ctx, s.desc.format, o, s.a)
	if !no_error(t, err) || !testing.expect_value(t, len(maintenance.prune_candidates), 1) do return
	candidate := maintenance.prune_candidates[0]
	// Check ownership first so a failing test does not read freed memory.
	if !testing.expect(t, raw_data(candidate.secret_id) != raw_data(batch_id)) do return
	provider.destroy_batch(&batch)
	testing.expect_value(t, candidate.secret_id, engine.IDS[0])
}

Planning_Batch_Watch :: struct {
	runner: process.Runner,
	inner: provider.Provider,
	tracking: mem.Tracking_Allocator,
	wiping: fixture.Wiping,
	planning_records: rawptr,
	checked, released: bool,
}

watch_planning_batch :: proc(s: ^Test_Run, watch: ^Planning_Batch_Watch, needles: [][]byte) {
	context.allocator = s.host.backing
	mem.tracking_allocator_init(&watch.tracking, fixture.wiping_allocator(&watch.wiping, needles))
	watch.runner = s.host.runner
	s.host.runner.data = watch
	s.desc.open = open_watched_provider
}

open_watched_provider :: proc(s: ^provider.Settings, purpose: provider.Purpose, a: mem.Allocator) -> (provider.Provider, provider.Fault) {
	watch := cast(^Planning_Batch_Watch)s.runner.data
	settings := s^
	settings.runner = watch.runner
	settings.backing = mem.tracking_allocator(&watch.tracking)
	inner, problem := bws.DESCRIPTOR.open(&settings, purpose, a)
	if problem.err.kind != .None do return {}, problem
	watch.inner = inner
	wrapped := inner
	wrapped.data = watch
	wrapped.list = proc(data: rawptr, a: mem.Allocator) -> (provider.Batch, provider.Fault) {
		w := cast(^Planning_Batch_Watch)data
		check_planning_batch_release(w)
		batch, problem := w.inner.list(w.inner.data, a)
		if w.planning_records == nil do w.planning_records = raw_data(batch.records)
		return batch, problem
	}
	wrapped.reread = proc(data: rawptr, id: string, a: mem.Allocator) -> (provider.Batch, provider.Fault) {
		w := cast(^Planning_Batch_Watch)data
		check_planning_batch_release(w)
		return w.inner.reread(w.inner.data, id, a)
	}
	wrapped.create = proc(data: rawptr, m: provider.Mutation, a: mem.Allocator) -> (provider.Batch, provider.Fault) {
		w := cast(^Planning_Batch_Watch)data
		return w.inner.create(w.inner.data, m, a)
	}
	wrapped.update = nil
	wrapped.remove = proc(data: rawptr, id: string, a: mem.Allocator) -> provider.Fault {
		w := cast(^Planning_Batch_Watch)data
		return w.inner.remove(w.inner.data, id, a)
	}
	wrapped.close = proc(data: rawptr) {
		w := cast(^Planning_Batch_Watch)data
		w.inner.close(w.inner.data)
	}
	return wrapped, {}
}

check_planning_batch_release :: proc(w: ^Planning_Batch_Watch) {
	if w.checked || w.planning_records == nil do return
	w.checked = true
	w.released = w.planning_records not_in w.tracking.allocation_map && !w.wiping.failed
}

expect_planning_batch_released :: proc(t: ^testing.T, w: ^Planning_Batch_Watch) {
	testing.expect(t, w.checked)
	testing.expectf(t, w.released, "planning batch must be wiped and freed before apply calls the provider")
	testing.expect(t, !w.wiping.failed && w.wiping.blocks == nil)
	testing.expect_value(t, len(w.tracking.allocation_map), 0)
}

tracked_backing :: proc(s: ^Test_Run, tracking: ^mem.Tracking_Allocator) {
	mem.tracking_allocator_init(tracking, context.allocator)
	s.host.backing = mem.tracking_allocator(tracking)
	s.remote.backing = s.host.backing
}

@(test)
TestMaintenanceProviderAndConfigErrorsBelongToCommand :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 0, 0}) do return
	tracking: mem.Tracking_Allocator
	tracked_backing(&s, &tracking)
	defer mem.tracking_allocator_destroy(&tracking)
	engine.set_remote(&s.remote, 0, 1)
	if !seed_state(t, &s, {1, 0, 0}) do return
	use_engine_descriptor(&s)
	context.allocator = s.a
	s.remote.read_fault = {err = fault.fail(1, "fixture list failed", "", .Invalid, s.a), class = .Rejected}
	common := run.Common{provider = s.desc.name, selector = s.selector}
	for prune in ([2]bool{false, true}) {
		s.remote.fail_reads = 1
		authenticate(&s)
		err := run.sync_prune(&s.host, {common = common, yes = true}) if prune else run.sync_reconcile(&s.host, {common = common, yes = true})
		// The caller discards the command arena without individually destroying its returned error.
		testing.expect_value(t, err.text, "fixture list failed")
		testing.expect(t, err.allocator == s.a)
		testing.expect_value(t, len(tracking.allocation_map), 0)
	}
	failure := Rename_Failure{storage.CONFIG_FILE, 1, 0}
	s.sys.data, s.sys.fault = &failure, fail_rename
	authenticate(&s)
	err := run.sync_reconcile(&s.host, {common = common, yes = true})
	testing.expect(t, err.kind != .None && err.allocator == s.a)
	testing.expect_value(t, failure.seen, 1)
	testing.expect_value(t, len(tracking.allocation_map), 0)
}

@(test)
TestExecuteVaultSaveErrorBelongsToCommand :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	tracking: mem.Tracking_Allocator
	tracked_backing(&s, &tracking)
	defer mem.tracking_allocator_destroy(&tracking)
	engine.set_remote(&s.remote, 0, 1)
	failure := Rename_Failure{storage.VAULT_FILE, 1, 0}
	s.sys.data, s.sys.fault = &failure, fail_rename
	out := run_once(t, &s, .Pull)
	testing.expect_value(t, out.failed, run.Failed.Vault)
	testing.expect(t, out.err.allocator == s.a)
	testing.expect_value(t, failure.seen, 1)
	testing.expect_value(t, len(tracking.allocation_map), 0)
}

@(test)
TestDeleteOnceReconcilesWithoutMovingSecretsIntoCommandAllocator :: proc(t: ^testing.T) {
	for reply in ([3]engine.Reply{.Dropped, .Lost, .Refused}) {
		s: Test_Run
		defer teardown(&s)
		if !setup(t, &s) do return
		needles := [1][]byte{transmute([]byte)engine.VALUES[1]}
		wiping: fixture.Wiping
		s.remote.backing = fixture.wiping_allocator(&wiping, needles[:])
		commands: mem.Tracking_Allocator
		mem.tracking_allocator_init(&commands, context.allocator)
		defer mem.tracking_allocator_destroy(&commands)
		command := mem.tracking_allocator(&commands)
		engine.set_remote(&s.remote, 0, 1)
		s.remote.reply = reply
		reader := run.Reader{provider = &s.adapter}
		err := run.delete_once(&reader, engine.IDS[0], command)
		defer fault.destroy(&err)
		testing.expect_value(t, s.remote.calls.remove, 1)
		testing.expect_value(t, s.remote.calls.get, int(reply != .Refused))
		testing.expect_value(t, s.remote.applied.remove, int(reply == .Lost))
		testing.expect_value(t, err.kind == .None, reply == .Lost)
		if reply == .Dropped {
			testing.expect(t, strings.contains(err.text, "ambiguous delete left the secret present"))
			testing.expect_value(t, commands.total_allocation_count, 1)
			testing.expect(t, wiping.freed > 0)
		}
		testing.expect(t, !wiping.failed && wiping.blocks == nil)
	}
}

@(test)
TestRetryReadWipesMalformedRereadBatch :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	needles := [2][]byte{transmute([]byte)engine.VALUES[1], transmute([]byte)engine.VALUES[2]}
	wiping: fixture.Wiping
	s.remote.backing = fixture.wiping_allocator(&wiping, needles[:])
	engine.set_remote(&s.remote, 0, 1)
	engine.set_remote(&s.remote, 1, 2)
	p := provider.Provider{
		data = &s.adapter,
		reread = proc(data: rawptr, _: string, a: mem.Allocator) -> (provider.Batch, provider.Fault) {
			wrapped := cast(^provider.Provider)data
			return wrapped.list(wrapped.data, a)
		},
	}
	reader := run.Reader{provider = &p, sys = &s.sys, policy = run.DEFAULT_RETRY}
	batch, err := run.read_one(&reader, engine.IDS[0], s.a)
	defer provider.destroy_batch(&batch)
	defer fault.destroy(&err.err)
	testing.expect_value(t, err.class, provider.Class.Bad_Response)
	testing.expect_value(t, len(batch.records), 0)
	testing.expect(t, wiping.freed > 0 && wiping.blocks == nil && !wiping.failed)
}

Allocation_Failure :: struct { inner: mem.Allocator, at, attempts: int, failed: bool }

fail_allocation :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	f := cast(^Allocation_Failure)data
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.attempts += 1
		if f.at == f.attempts {
			f.failed = true
			return nil, .Out_Of_Memory
		}
	}
	return f.inner.procedure(f.inner.data, mode, size, alignment, old, old_size, loc)
}

@(test)
TestExecuteAllocationFailureSweepLeavesOnlyRecoverableState :: proc(t: ^testing.T) {
	for op in ([2]model.Operation{.Push, .Pull}) {
		for at in 1..=512 {
			s: Test_Run
			defer teardown(&s)
			if !setup(t, &s) do return
			needles := [1][]byte{transmute([]byte)engine.VALUES[1]}
			wiping: fixture.Wiping
			s.host.backing = fixture.wiping_allocator(&wiping, needles[:])
			s.remote.backing = s.host.backing
			if op == .Pull {
				engine.set_remote(&s.remote, 0, 1)
			} else if !put_local(t, &s, {1, 0, 0}) {
				return
			}

			hit := run_allocation_failure(t, &s, op, at)
			testing.expect(t, wiping.freed > 0 && !wiping.failed && wiping.blocks == nil)
			// A new invocation must finish, including after an already-applied write.
			repeated := run_once(t, &s, op)
			if !no_error(t, repeated.err) do return
			testing.expect(t, !wiping.failed && wiping.blocks == nil)
			testing.expect_value(t, s.remote.copies[0], 1)
			testing.expect_value(t, s.remote.applied.create, int(op == .Push))
			if !hit {
				testing.expect(t, at > 1)
				break
			}
			testing.expect(t, at < 512)
		}
	}
}

run_allocation_failure :: proc(t: ^testing.T, s: ^Test_Run, op: model.Operation, at: int) -> bool {
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	work: run.Work
	p: model.Plan
	state: model.State
	batch: provider.Batch
	defer provider.destroy_batch(&batch)
	if !prepare(t, s, &disk, &work, &p, &state, &batch, op) do return false
	failure := Allocation_Failure{inner = s.a, at = at}
	out := run.execute(&work, {fail_allocation, &failure})
	defer fault.destroy(&out.err)
	testing.expectf(t, (out.failed != .None) == failure.failed, "%v allocation %d: %v", op, at, out.failed)
	return failure.failed
}
