package parity_sync_run

import "core:mem"
import "core:mem/virtual"
import "core:strings"
import "core:testing"
import "../../../src/bws"
import "../../../src/fault"
import "../../../src/process"
import "../../../src/provider"
import "../../../src/session"
import "../../../src/storage"
import "../../../src/sync"
import "../../../src/sync/model"
import "../../../src/sync/run"
import "../../../src/sync/run/durable"
import "../../../src/vault"
import "../../fixture"
import engine "../../fixture/sync_engine"

Test_Run :: struct {
	bench: fixture.Bench,
	sys: storage.System,
	env: session.Env,
	host: run.Host,
	desc: provider.Descriptor,
	remote: engine.Remote,
	adapter: provider.Provider,
	selector: sync.Selector,
	arena: virtual.Arena,
	a: mem.Allocator,
	input: fixture.Script,
}

no_error :: proc(t: ^testing.T, err: fault.Error) -> bool {
	f := err
	defer fault.destroy(&f)
	return testing.expectf(t, err.kind == .None, "%s (%s)", err.text, err.cause)
}

setup :: proc(t: ^testing.T, s: ^Test_Run, f: ^model.Format = bws.DESCRIPTOR.format, state_key := bws.DESCRIPTOR.state_key, caps := provider.Capabilities{.Read, .Reread, .Write, .Delete}, policy := provider.Transfer_Policy{.Local, .Remote}) -> bool {
	fixture.make_runtime(t, &s.bench)
	if !testing.expect(t, virtual.arena_init_growing(&s.arena) == nil) do return false
	s.a = virtual.arena_allocator(&s.arena)
	s.sys = storage.system()
	s.env = {sys = &s.sys}
	s.desc = bws.DESCRIPTOR
	s.desc.format = f
	s.desc.state_key = state_key
	s.host = {rt = &s.bench.rt, env = &s.env, providers = (cast([^]provider.Descriptor)&s.desc)[:1],
		runner = process.RUNNER, backing = context.allocator}
	s.adapter = engine.bind(&s.remote, f, state_key, caps, s.host.backing, policy)
	var_err: fault.Error
	s.selector, var_err = sync.make_selector({}, s.a)
	if !no_error(t, var_err) do return false
	return no_error(t, engine.prepare_disk(&s.sys, s.bench.rt.opts.data_dir, context.allocator))
}

teardown :: proc(s: ^Test_Run) {
	virtual.arena_destroy(&s.arena)
}

authenticate :: proc(s: ^Test_Run, password := engine.PASSWORD) {
	line, ae := strings.concatenate({password, "\n"}, s.a)
	assert(ae == nil)
	s.input = {bytes = line}
	fixture.script_input(&s.input, &s.bench.rt.stdin)
	strings.builder_reset(&s.bench.stdout)
	strings.builder_reset(&s.bench.stderr)
}

load_disk :: proc(s: ^Test_Run, disk: ^run.Snapshot) -> fault.Error {
	if err := engine.load_disk(&s.sys, s.bench.rt.opts.data_dir, disk, s.host.backing); err.kind != .None do return err
	context.allocator = s.a
	return run.open_state(disk, &s.desc, s.desc.state_key)
}

read_state :: proc(s: ^Test_Run, disk: ^run.Snapshot) -> (model.State, fault.Error) {
	if disk.stored.format == 0 do return {}, {}
	return s.desc.format.read_state(&disk.stored, &s.remote.ctx, s.a)
}

put_local :: proc(t: ^testing.T, s: ^Test_Run, values: [3]int) -> bool {
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(s, &disk)) do return false
	for value, i in values {
		if !no_error(t, engine.set_local(&disk.data, i, value)) do return false
	}
	_, err := vault.save_vault(&s.sys, s.bench.rt.opts.data_dir, &disk.dek, &disk.data, s.host.backing)
	return no_error(t, err)
}

plan :: proc(s: ^Test_Run, disk: ^run.Snapshot, op: model.Operation) -> (model.Plan, provider.Batch, fault.Error) {
	local, collect_err := run.collect_local(&disk.data, s.desc.format, s.a)
	if collect_err.kind != .None do return {}, {}, collect_err
	batch, p_err := s.adapter.list(s.adapter.data, s.host.backing)
	if p_err.err.kind != .None do return {}, batch, p_err.err
	p, e := sync.build_plan({op, local, batch.records, &disk.stored, &s.selector, &s.remote.ctx, s.desc.format}, s.a)
	return p, batch, e
}

prepare :: proc(t: ^testing.T, s: ^Test_Run, disk: ^run.Snapshot, work: ^run.Work, p: ^model.Plan, state: ^model.State, batch: ^provider.Batch, op := model.Operation.Push) -> bool {
	if !no_error(t, load_disk(s, disk)) do return false
	state_err: fault.Error
	state^, state_err = read_state(s, disk)
	if !no_error(t, state_err) do return false
	var_err: fault.Error
	p^, batch^, var_err = plan(s, disk, op)
	if !no_error(t, var_err) do return false
	work^ = {
		host = &s.host, provider = &s.adapter, format = s.desc.format, ctx = &s.remote.ctx,
		plan = p, snapshot = disk, state = state, records = batch.records, progress = {mode = .None},
	}
	return true
}

seed_state :: proc(t: ^testing.T, s: ^Test_Run, values: [3]int) -> bool {
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(s, &disk)) do return false
	return no_error(t, engine.seed_state(&s.host, &s.remote, &disk, s.desc.state_key, values, s.a))
}

run_once :: proc(t: ^testing.T, s: ^Test_Run, op := model.Operation.Push) -> run.Outcome {
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	batch: provider.Batch
	defer provider.destroy_batch(&batch)
	work: run.Work
	p: model.Plan
	state: model.State
	if !prepare(t, s, &disk, &work, &p, &state, &batch, op) {
		return {failed = .Run, err = fault.fixed(1, "fixture could not build a plan")}
	}
	return run.execute(&work, s.a)
}

resume_once :: proc(t: ^testing.T, s: ^Test_Run, mode: durable.Resume) -> run.Outcome {
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	batch: provider.Batch
	defer provider.destroy_batch(&batch)
	work: run.Work
	p: model.Plan
	state: model.State
	if !prepare(t, s, &disk, &work, &p, &state, &batch) {
		return {failed = .Run, err = fault.fixed(1, "fixture could not build a plan")}
	}
	work.resume = mode
	return run.execute(&work, s.a)
}
