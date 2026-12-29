package main

import "core:fmt"
import "core:io"
import "core:mem"
import "core:mem/virtual"
import "core:os"
import "core:strings"
import "core:time"
import "../../../src/app"
import "../../../src/fault"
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
Measurement :: struct {
	mode: Mode,
	x: ^engine.Exchange_Fixture,
	start: time.Tick,
	elapsed: time.Duration,
	vault_writes: int,
}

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
		elapsed, baseline, ok := benchmark(n, mode)
		if !ok do os.exit(1)
		fmt.printf("%s-%d\t%d\n", label, n, max(i64(elapsed), 1))
		if mode == .Commit do fmt.printf("load-plan-%d\t%d\n", n, max(i64(baseline), 1))
	}
}

benchmark :: proc(n: int, mode: Mode) -> (time.Duration, time.Duration, bool) {
	backing := context.allocator
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != nil do return 0, 0, false
	defer virtual.arena_destroy(&arena)
	a := virtual.arena_allocator(&arena)
	root, root_err := os.make_directory_temp("", "kinko-bench-batch-*", a)
	if root_err != nil do return 0, 0, false
	defer os.remove_all(root)
	dir, de := storage.join_path(root, "data", a)
	config, ce := storage.join_path(root, "config.toml", a)
	if de != nil || ce != nil do return 0, 0, false
	sys := storage.system()
	if !ok(engine.prepare_disk(&sys, dir, backing)) do return 0, 0, false
	items, ae := make([]provider.Mutation, n, a)
	if ae != nil do return 0, 0, false
	value: [1024]byte
	for &b in value do b = 'x'
	for &item, i in items {
		key := fmt.aprintf("VALUE_%d", i, allocator = a)
		if key == "" do return 0, 0, false
		item = {identity = {provider = engine.PROVIDER_ID, machine = engine.MACHINE, scope = model.SCOPE_SHARED, key = key},
			value = string(value[:])}
	}
	if mode != .Pull {
		s: run.Snapshot
		defer run.close_snapshot(&s)
		if !ok(engine.load_disk(&sys, dir, &s, backing)) do return 0, 0, false
		for item in items {
			if vault.put_secret(&s.data, {shared = true}, item.identity.key, item.value) != nil do return 0, 0, false
		}
		_, err := vault.save_vault(&sys, dir, &s.dek, &s.data, backing)
		if !ok(err) do return 0, 0, false
	}
	x := engine.Exchange_Fixture{records = items, sending = measure_send, send_started = mark_send, received = mark_received}
	m := Measurement{mode = mode, x = &x}
	x.data = &m
	sys.data, sys.fault = &m, observe_file
	desc := engine.exchange_descriptor(&x)
	env := session.Env{sys = &sys}
	rt := app.Runtime{opts = {data_dir = dir, config_path = config, data_dir_explicit = true},
		stdout = {stream = {sink, nil}}, stderr = {stream = {sink, nil}}}
	input := fixture.Script{bytes = engine.PASSWORD + "\n"}
	fixture.script_input(&input, &rt.stdin)
	host := run.Host{rt = &rt, env = &env, providers = (cast([^]provider.Descriptor)&desc)[:1], backing = backing, runner = {data = &x}}
	selector, err := sync.make_selector({}, a)
	if !ok(err) do return 0, 0, false
	opts := run.Direction_Options{common = {provider = engine.EXCHANGE_NAME, args = {{"to", "fixture", true}}, selector = selector},
		progress = .None, operation = .Pull if mode == .Pull else .Push}
	context.allocator = a
	if !ok(run.sync_direction(&host, opts)) do return 0, 0, false
	if mode == .Pull do m.elapsed = time.tick_since(m.start)
	if m.vault_writes != int(mode == .Pull) {
		fmt.eprintln("Unexpected number of vault replacements:", m.vault_writes)
		return 0, 0, false
	}
	reference: time.Duration
	if mode == .Commit {
		measured, success := load_and_plan(&sys, dir, backing, &selector, desc.format)
		if !success do return 0, 0, false
		reference = measured
	}
	return m.elapsed, reference, m.elapsed > 0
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
	if step == .Create && m.mode == .Preview && m.start == {} && strings.has_suffix(path, storage.MUTATION_LOCK) {
		m.start = time.tick_now()
	}
	if step == .Rename && strings.has_suffix(path, storage.VAULT_FILE) do m.vault_writes += 1
	return 0
}

measure_send :: proc(data: rawptr, offer: ^provider.Offer, _: mem.Allocator) -> provider.Fault {
	m := cast(^Measurement)data
	items: []provider.Mutation
	start := time.tick_now()
	status, err := offer.commit(offer.data, {m.x, engine.approve_exchange}, &items)
	if m.mode == .Commit do m.elapsed = time.tick_since(start)
	offer.done(offer.data)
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

// Measure the commit target independently, with the fixture password check
// outside the timed interval just as it is for the production commit.
load_and_plan :: proc(sys: ^storage.System, dir: string, backing: mem.Allocator, selector: ^sync.Selector, f: ^model.Format) -> (time.Duration, bool) {
	proof: run.Snapshot
	defer run.close_snapshot(&proof)
	meta, metadata_err := vault.load_meta(sys, dir, backing)
	if !ok(metadata_err) do return 0, false
	proof.meta = meta
	if !ok(vault.unwrap_dek(&proof.meta, engine.PASSWORD, &proof.dek, backing)) do return 0, false

	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != nil do return 0, false
	defer virtual.arena_destroy(&arena)
	a := virtual.arena_allocator(&arena)
	context.allocator = a
	s: run.Snapshot
	defer run.close_snapshot(&s)
	start := time.tick_now()
	err: fault.Error
	s.meta, err = vault.load_meta(sys, dir, backing)
	if !ok(err) do return 0, false
	s.data, err = vault.load_vault(sys, dir, &proof.dek, backing)
	if !ok(err) do return 0, false
	s.config, err = vault.load_config(sys, dir, &proof.dek, backing)
	if !ok(err) do return 0, false
	maps, map_err := sync.resolve_path_maps(s.config.values, nil, a)
	if !ok(map_err) do return 0, false
	hash, hash_err := sync.path_map_digest(maps, a)
	if !ok(hash_err) do return 0, false
	c := model.Context{boundary = {identity = engine.PROVIDER_ID}, machine = s.meta.machine_id,
		path_maps = maps, path_map_digest = hash}
	entries, collect_err := run.collect_local(&s.data, f, a)
	if !ok(collect_err) do return 0, false
	state: model.State
	plan, plan_err := sync.build_plan_from_state({.Push, entries, nil, nil, selector, &c, f}, &state, a)
	elapsed := time.tick_since(start)
	return elapsed, ok(plan_err) && len(plan.actions) == len(entries)
}
