package main

import "core:fmt"
import "core:io"
import "core:mem"
import "core:mem/virtual"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:time"
import "../../../src/app"
import "../../../src/fault"
import "../../../src/gostd"
import "../../../src/provider"
import "../../../src/session"
import "../../../src/storage"
import "../../../src/sync"
import "../../../src/sync/model"
import "../../../src/sync/run"
import "../../../src/vault"
import "../../fixture"
import engine "../../fixture/sync_engine"

Mode :: enum { Preview, Commit, Pull }
Window :: enum { Off, Commit, Baseline }
Vault_File :: enum { Meta, Vault, Config }
Work_Count :: struct {
	opens: [Vault_File]int,
	identities: int,
}
Measurement :: struct {
	mode: Mode,
	window: Window,
	x: ^engine.Exchange_Fixture,
	start: time.Tick,
	elapsed: time.Duration,
	vault_writes: int,
	commit, baseline: Work_Count,
	lock_timestamp: i64,
	lock_create, meta_open, vault_open, approve_start, approve_end, plan_end, commit_end, done: time.Tick,
	commit_cpu: time.Duration,
}
Timings :: struct {
	elapsed, baseline, cpu, baseline_cpu: time.Duration,
	lock, access, load, approve, plan, items, held, durable_file: time.Duration,
}

// Format.put_identity carries no context. This program measures one command at
// a time on the main thread. The pointer borrows benchmark's local measurement.
active: ^Measurement

main :: proc() {
	mode: Mode
	label := os.get_env("KINKO_BENCH_ONE_SHOT", context.allocator)
	defer delete(label)
	switch label {
	case "push-preview": mode = .Preview
	case "push-commit": mode = .Commit
	case "pull-apply": mode = .Pull
	case: os.exit(2)
	}
	for n in ([3]int{10, 1000, 10000}) {
		timings: Timings
		if !benchmark(n, mode, &timings) do os.exit(1)
		print_timing(label, n, timings.elapsed)
		if mode == .Commit do print_commit(n, &timings)
	}
}

print_timing :: proc(label: string, n: int, ns: time.Duration) {
	fmt.printf("%s-%d\t%d\n", label, n, max(i64(ns), 1))
}

print_commit :: proc(n: int, m: ^Timings) {
	for row in ([?]struct { label: string, ns: time.Duration }{
		{"load-plan", m.baseline},
		{"commit-lock", m.lock},
		{"commit-access", m.access},
		{"commit-load", m.load},
		{"commit-approve", m.approve},
		{"commit-plan", m.plan},
		{"commit-items", m.items},
		{"commit-fixed", m.lock + m.access},
		{"commit-work", m.load + m.plan},
		{"lock-held", m.held},
		{"durable-file", m.durable_file},
		{"commit-cpu", m.cpu},
		{"load-plan-cpu", m.baseline_cpu},
	}) {
		print_timing(row.label, n, row.ns)
	}
}

benchmark :: proc(n: int, mode: Mode, timings: ^Timings) -> bool {
	backing := context.allocator
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != nil do return false
	defer virtual.arena_destroy(&arena)
	a := virtual.arena_allocator(&arena)
	root, root_err := os.make_directory_temp("", "kinko-bench-batch-*", a)
	if root_err != nil do return false
	defer os.remove_all(root)
	dir, de := storage.join_path(root, "data", a)
	config, ce := storage.join_path(root, "config.toml", a)
	if de != nil || ce != nil do return false
	sys := storage.system()
	if !ok(engine.prepare_disk(&sys, dir, backing)) do return false
	items, ae := make([]provider.Mutation, n, a)
	if ae != nil do return false
	value: [1024]byte
	for &b in value do b = 'x'
	for &item, i in items {
		key := fmt.aprintf("VALUE_%d", i, allocator = a)
		if key == "" do return false
		item = {identity = {provider = engine.PROVIDER_ID, machine = engine.MACHINE, scope = model.SCOPE_SHARED, key = key},
			value = string(value[:])}
	}
	if mode != .Pull {
		s: run.Snapshot
		defer run.close_snapshot(&s)
		if !ok(engine.load_disk(&sys, dir, &s, backing)) do return false
		for item in items {
			if vault.put_secret(&s.data, {shared = true}, item.identity.key, item.value) != nil do return false
		}
		_, err := vault.save_vault(&sys, dir, &s.dek, &s.data, backing)
		if !ok(err) do return false
	}
	x := engine.Exchange_Fixture{records = items, sending = measure_send, send_started = mark_send, received = mark_received}
	m := Measurement{mode = mode, x = &x}
	x.data = &m
	sys.data, sys.fault = &m, observe_file
	desc := engine.exchange_descriptor(&x)
	format := desc.format^
	if mode == .Commit {
		format.put_identity = observe_identity
		desc.format = &format
		sys.now_unix_ns = observe_time
		active = &m
	}
	defer active = nil
	env := session.Env{sys = &sys}
	rt := app.Runtime{opts = {data_dir = dir, config_path = config, data_dir_explicit = true},
		stdout = {stream = {sink, nil}}, stderr = {stream = {sink, nil}}}
	input := fixture.Script{bytes = engine.PASSWORD + "\n"}
	fixture.script_input(&input, &rt.stdin)
	host := run.Host{rt = &rt, env = &env, providers = (cast([^]provider.Descriptor)&desc)[:1], backing = backing, runner = {data = &x}}
	selector, err := sync.make_selector({}, a)
	if !ok(err) do return false
	opts := run.Direction_Options{common = {provider = engine.EXCHANGE_NAME, args = {{"to", "fixture", true}}, selector = selector},
		progress = .None, operation = .Pull if mode == .Pull else .Push}
	context.allocator = a
	if !ok(run.sync_direction(&host, opts)) do return false
	if mode == .Pull do m.elapsed = time.tick_since(m.start)
	if m.vault_writes != int(mode == .Pull) {
		fmt.eprintln("Unexpected number of vault replacements:", m.vault_writes)
		return false
	}
	if m.elapsed <= 0 do return false
	if mode == .Commit {
		return measure_controls(&m, &sys, dir, backing, a, &selector, desc.format, timings)
	}
	timings^ = {elapsed = m.elapsed}
	return true
}

ok :: proc(err: fault.Error) -> bool {
	source := err
	defer fault.destroy(&source)
	if err.kind == .None do return true
	fmt.eprintln(err.text, err.cause)
	return false
}

sink :: proc(_: rawptr, mode: io.Stream_Mode, bytes: []byte, _: i64, _: io.Seek_From) -> (i64, io.Error) {
	if mode == .Query do return i64(io.Stream_Mode_Set{.Write, .Query}), nil
	if mode == .Write do return i64(len(bytes)), nil
	return 0, .Unsupported
}

observe_file :: proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
	m := cast(^Measurement)data
	if step == .Create && strings.has_suffix(path, "/" + storage.MUTATION_LOCK) {
		if m.mode == .Preview && m.start == {} do m.start = time.tick_now()
		if m.window == .Commit && m.lock_create == {} do m.lock_create = time.tick_now()
	}
	if step == .Rename && strings.has_suffix(path, "/" + storage.VAULT_FILE) do m.vault_writes += 1
	if m.window == .Off || step != .Open do return 0
	name := path[strings.last_index_byte(path, '/') + 1:]
	switch name {
	case storage.META_FILE:
		if m.window == .Commit && m.commit.opens[.Meta] == 0 do m.meta_open = time.tick_now()
		count_work(m).opens[.Meta] += 1
	case storage.VAULT_FILE:
		if m.window == .Commit && m.commit.opens[.Vault] == 0 do m.vault_open = time.tick_now()
		count_work(m).opens[.Vault] += 1
	case storage.CONFIG_FILE:
		count_work(m).opens[.Config] += 1
	}
	return 0
}

count_work :: proc(m: ^Measurement) -> ^Work_Count {
	return &m.commit if m.window == .Commit else &m.baseline
}

observe_time :: proc(data: rawptr) -> i64 {
	m := cast(^Measurement)data
	now := time.to_unix_nanoseconds(time.now())
	if m.window == .Commit && m.lock_timestamp == 0 do m.lock_timestamp = now
	return now
}

observe_identity :: proc(out: ^gostd.Json_Out, id: ^model.Identity) {
	m := active
	m.x.format.put_identity(out, id)
	if m.window == .Off do return
	count_work(m).identities += 1
	if m.window == .Commit do m.plan_end = time.tick_now()
}

measure_approve :: proc(data: rawptr, view: provider.Private) -> (bool, fault.Error) {
	m := cast(^Measurement)data
	m.approve_start = time.tick_now()
	allowed, err := engine.approve_exchange(m.x, view)
	m.approve_end = time.tick_now()
	return allowed, err
}

thread_cpu :: proc() -> time.Duration {
	stamp: posix.timespec
	if posix.clock_gettime(.THREAD_CPUTIME_ID, &stamp) != .OK do return -1
	return time.Duration(stamp.tv_sec) * time.Second + time.Duration(stamp.tv_nsec)
}

measure_send :: proc(data: rawptr, offer: ^provider.Offer, _: mem.Allocator) -> provider.Fault {
	m := cast(^Measurement)data
	items: []provider.Mutation
	approve := provider.Approve{m.x, engine.approve_exchange}
	cpu: time.Duration
	if m.mode == .Commit {
		approve = {m, measure_approve}
		m.window = .Commit
		cpu = thread_cpu()
	}
	m.start = time.tick_now()
	status, err := offer.commit(offer.data, approve, &items)
	if m.mode == .Commit {
		m.commit_end = time.tick_now()
		m.elapsed = time.tick_diff(m.start, m.commit_end)
		end := thread_cpu()
		if cpu >= 0 && end >= cpu do m.commit_cpu = end - cpu
		m.window = .Off
	}
	offer.done(offer.data)
	if m.mode == .Commit do m.done = time.tick_now()
	if err.kind != .None do return {err, .Rejected, 0}
	if status != .Same do return {fault.fixed(1, "benchmark send refused"), .Rejected, 0}
	return {}
}

mark_received :: proc(data: rawptr) {
	m := cast(^Measurement)data
	m.start = time.tick_now()
}

mark_send :: proc(data: rawptr) {
	m := cast(^Measurement)data
	if m.mode == .Preview && m.start != {} do m.elapsed = time.tick_since(m.start)
}

measure_controls :: proc(m: ^Measurement, sys: ^storage.System, dir: string, backing, a: mem.Allocator,
	selector: ^sync.Selector, f: ^model.Format, timings: ^Timings) -> bool {
	reference, cpu, success := load_and_plan(m, sys, dir, backing, selector, f)
	if !success do return false
	if m.commit.opens != ([Vault_File]int{.Meta = 1, .Vault = 1, .Config = 1}) || m.baseline != m.commit || m.commit.identities <= 0 {
		fmt.eprintln("unexpected commit and load-plan counts (metadata, vault, config, identities):", m.commit, m.baseline)
		return false
	}
	if m.lock_create == {} || m.meta_open == {} || m.vault_open == {} || m.approve_start == {} ||
		m.approve_end == {} || m.plan_end == {} || m.commit_end == {} || m.done == {} ||
		m.lock_timestamp == 0 || m.commit_cpu <= 0 || cpu <= 0 {
		fmt.eprintln("missing commit phase or thread CPU time")
		return false
	}
	durable_file, durable_ok := measure_durable_file(m, dir, a)
	if !durable_ok do return false
	timings^ = {
		elapsed = m.elapsed, baseline = reference, cpu = m.commit_cpu, baseline_cpu = cpu,
		lock = time.tick_diff(m.start, m.meta_open),
		access = time.tick_diff(m.meta_open, m.vault_open),
		load = time.tick_diff(m.vault_open, m.approve_start),
		approve = time.tick_diff(m.approve_start, m.approve_end),
		plan = time.tick_diff(m.approve_end, m.plan_end),
		items = time.tick_diff(m.plan_end, m.commit_end),
		held = time.tick_diff(m.lock_create, m.done),
		durable_file = durable_file,
	}
	return true
}

measure_durable_file :: proc(m: ^Measurement, dir: string, a: mem.Allocator) -> (time.Duration, bool) {
	path, ae := storage.vault_path(dir, ".durable-file", a)
	if ae != nil do return 0, false
	defer delete(path, a)
	sys := storage.system()
	// Recreate the measured lock's exact payload from its timestamp and the
	// same process and host, without reading a file while holding the lock.
	sys.data = m
	sys.now_unix_ns = proc(data: rawptr) -> i64 { return (cast(^Measurement)data).lock_timestamp }
	attempt: storage.Lock_Attempt
	if !ok(storage.begin_lock_attempt(&sys, path, &attempt, 0, a)) do return 0, false
	defer storage.destroy_lock_attempt(&attempt)
	file: storage.File
	start := time.tick_now()
	if !ok(storage.create_new(&sys, path, &file, a)) do return 0, false
	err := storage.file_write(&sys, &file, attempt.payload, a)
	if err.kind == .None do err = storage.file_sync(&sys, &file, a)
	elapsed := time.tick_since(start)
	closed := ok(storage.file_close(&sys, &file, a))
	removed := ok(storage.remove_file(&sys, path, a))
	return elapsed, ok(err) && closed && removed
}

// Measure the commit target independently, with the fixture password check
// outside the timed interval just as it is for the production commit.
load_and_plan :: proc(m: ^Measurement, sys: ^storage.System, dir: string, backing: mem.Allocator, selector: ^sync.Selector, f: ^model.Format) -> (time.Duration, time.Duration, bool) {
	proof: run.Snapshot
	defer run.close_snapshot(&proof)
	meta, metadata_err := vault.load_meta(sys, dir, backing)
	if !ok(metadata_err) do return 0, 0, false
	proof.meta = meta
	if !ok(vault.unwrap_dek(&proof.meta, engine.PASSWORD, &proof.dek, backing)) do return 0, 0, false

	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != nil do return 0, 0, false
	defer virtual.arena_destroy(&arena)
	a := virtual.arena_allocator(&arena)
	context.allocator = a
	s: run.Snapshot
	defer run.close_snapshot(&s)
	m.window = .Baseline
	defer m.window = .Off
	start_cpu := thread_cpu()
	start := time.tick_now()
	err: fault.Error
	s.meta, err = vault.load_meta(sys, dir, backing)
	if !ok(err) do return 0, 0, false
	s.data, err = vault.load_vault(sys, dir, &proof.dek, backing)
	if !ok(err) do return 0, 0, false
	s.config, err = vault.load_config(sys, dir, &proof.dek, backing)
	if !ok(err) do return 0, 0, false
	maps, map_err := sync.resolve_path_maps(s.config.values, nil, a)
	if !ok(map_err) do return 0, 0, false
	hash, hash_err := sync.path_map_digest(maps, a)
	if !ok(hash_err) do return 0, 0, false
	c := model.Context{boundary = {identity = engine.PROVIDER_ID}, machine = s.meta.machine_id,
		path_maps = maps, path_map_digest = hash}
	entries, collect_err := run.collect_local(&s.data, f, a)
	if !ok(collect_err) do return 0, 0, false
	state: model.State
	plan, plan_err := sync.build_plan_from_state({.Push, entries, nil, nil, selector, &c, f}, &state, a)
	elapsed := time.tick_since(start)
	end_cpu := thread_cpu()
	return elapsed, end_cpu - start_cpu, ok(plan_err) && len(plan.actions) == len(entries) &&
		start_cpu >= 0 && end_cpu >= start_cpu
}
