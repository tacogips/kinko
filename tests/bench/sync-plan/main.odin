package main

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:time"
import "../../../src/bws/format"
import "../../../src/sync"
import "../../../src/sync/model"

PROVIDER :: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
MACHINE :: "0123456789abcdef"
LOCAL_VALUE :: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
REMOTE_VALUE :: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

main :: proc() {
	sizes := [3]int{10, 1000, 10000}
	for n in sizes {
		if !benchmark(n) do os.exit(1)
	}
}

benchmark :: proc(n: int) -> bool {
	fixture: virtual.Arena
	if virtual.arena_init_growing(&fixture) != nil do return false
	defer virtual.arena_destroy(&fixture)
	a := virtual.arena_allocator(&fixture)
	f := &format.FORMAT
	c := model.Context{boundary = {
		identity = PROVIDER, realm = "fixture",
		attributes = {{format.ENDPOINT, "https://example.invalid"}, {format.PROJECT, "fixture"}, {format.ORGANIZATION, "fixture-org"}},
	}, machine = MACHINE, path_map_digest = model.sha256_hex("null")}
	local, l_err := make([]sync.Local, n, a)
	remote, r_err := make([]model.Record, n/2, a)
	if l_err != nil || r_err != nil do return false
	for &entry, i in local {
		key := fmt.aprintf("VALUE_%d", i, allocator = a)
		profile := fmt.aprintf("profile-%d", i % 50, allocator = a)
		path := "/fixture"
		when ODIN_OS == .Windows do path = "\\??\\c:\\fixture"
		entry = {{profile = profile, path = path}, key, LOCAL_VALUE}
		if i >= len(remote) do continue
		id := model.Identity{provider = PROVIDER, realm = c.boundary.realm, machine = MACHINE, profile = profile, scope = "path", key = key}
		id.path = fmt.aprintf("local:%s", path, allocator = a)
		name, note, err := f.intended(id, a)
		if err.kind != .None {
			fmt.eprintln(err.text)
			return false
		}
		remote[i] = {id = key, name = name, metadata = note, revision = "r1", value = REMOTE_VALUE, attributes = c.boundary.attributes}
	}
	selector, err := sync.make_selector({}, a)
	if err.kind != .None do return false
	in_ := sync.Plan_Input{operation = .Push, local = local, records = remote, selector = &selector, ctx = &c, format = f}
	if _, ok := timed(in_); !ok do return false
	samples: [20]time.Duration
	for &sample in samples {
		elapsed, ok := timed(in_)
		if !ok do return false
		sample = elapsed
	}
	slice.sort(samples[:])
	median := samples[9] + (samples[10] - samples[9]) / 2
	fmt.printf("plan-%d\t%d\n", n, i64(median))
	return true
}

timed :: proc(in_: sync.Plan_Input) -> (time.Duration, bool) {
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != nil do return 0, false
	defer virtual.arena_destroy(&arena)
	a := virtual.arena_allocator(&arena)
	start := time.tick_now()
	p, err := sync.build_plan(in_, a)
	if err.kind == .None do err = sync.resolve_conflicts(&p, in_.format, .Local, nil, false, a)
	if err.kind == .None do err = sync.limit_deletions(&p, in_.format, .Auto, false, a)
	elapsed := time.tick_since(start)
	if err.kind != .None || len(p.actions) != len(in_.local) || len(p.conflicts) != 0 {
		fmt.eprintln(err.text)
		return 0, false
	}
	return elapsed, true
}
