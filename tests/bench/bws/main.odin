package main

import "core:fmt"
import "core:mem"
import "core:os"
import "core:time"
import "../../../src/bws"
import "../../../src/fault"
import "../../../src/process"
import "../../../src/provider"
import "../../../src/secret"
import fake "../../fixture/fake_bws"

Bench :: struct { fixture: []byte, client: bws.Client, urls: []string }
Bench_Proc :: proc(b: ^Bench, a: mem.Allocator) -> bool
RECORDS :: 20_000
FIXTURE_BYTES :: 22_777_781

main :: proc() {
	if !run(context.allocator) do os.exit(1)
}

run :: proc(a: mem.Allocator) -> bool {
	fixture, ae := make([]byte, FIXTURE_BYTES, a)
	if ae != nil do return false
	defer delete(fixture, a)
	fixture[0] = '['
	offset := 1
	value: [1024]byte
	for &b in value do b = 'x'
	for i in 0..<RECORDS {
		if i > 0 {
			fixture[offset] = ','
			offset += 1
		}
		row := fmt.bprintf(fixture[offset:], `{{"id":"%d","organizationId":"org","projectId":"project","key":"K%d","value":"%s","note":"","revisionDate":"r1"}}`, i, i, string(value[:]))
		offset += len(row)
	}
	if offset != len(fixture) - 1 do return false
	fixture[offset] = ']'
	bench := Bench{fixture = fixture}
	mode := os.get_env("KINKO_BENCH_BWS_DECODE_ONLY", a)
	defer delete(mode, a)
	if !measure("decode-20000", &bench, decode, a) do return false
	if mode == "1" do return true

	root, re := os.make_directory_temp("", "kinko-bws-bench-*", a)
	if re != nil do return false
	defer delete(root, a)
	defer os.remove_all(root)
	return run_client(root, &bench, a)
}

run_client :: proc(root: string, bench: ^Bench, a: mem.Allocator) -> bool {
	paths, e := fake.fake_bws_paths(root, a)
	defer fake.destroy_paths(&paths, a)
	defer fault.destroy(&e)
	if e.kind != .None do return false
	env := [?]string{fmt.tprintf("TMPDIR=%s", root), "BWS_PROFILE=ignored"}
	urls, ae := make([]string, 10_000, a)
	if ae != nil do return false
	defer delete(urls, a)
	for &url, i in urls do url = fmt.tprintf("https://Endpoint-%d.Example:443/a%%20b/", i)
	client := bws.Client{path = paths.success, token = fake.TOKEN, timeout = bws.CALL_TIMEOUT_NS, stdout_limit = bws.STDOUT_LIMIT,
		env = {vars = env[:]}, endpoints = {"https://vault.bitwarden.com", "https://api.bitwarden.com", "https://identity.bitwarden.com"}}
	client.runner = process.RUNNER
	bench.client = client
	bench.urls = urls
	return measure("capture-1000", bench, capture, a) &&
		measure("identity-10000", bench, identities, a)
}

measure :: proc(name: string, b: ^Bench, work: Bench_Proc, a: mem.Allocator) -> bool {
	// bench.py owns the warm-up and measured repetitions. Each result
	// excludes fixture creation and process startup of this benchmark.
	start := time.tick_now()
	if !work(b, a) do return false
	fmt.printf("%s\t%d\n", name, i64(time.tick_since(start)))
	return true
}

decode :: proc(b: ^Bench, a: mem.Allocator) -> bool {
	scratch: secret.Arena
	secret.arena_init(&scratch, a)
	defer secret.arena_destroy(&scratch)
	rows, e := bws.decode_records(b.fixture, .List, "project", "", {}, secret.arena_allocator(&scratch), a)
	defer fault.destroy(&e.err)
	if e.err.kind != .None do fmt.eprintln(e.err.text)
	return e.err.kind == .None && len(rows) == RECORDS && len(rows[0].value) == 1024 && rows[RECORDS - 1].id == "19999"
}

capture :: proc(b: ^Bench, a: mem.Allocator) -> bool {
	adapter := bws.Adapter{client = b.client, project = "fixture-project", backing = a}
	p := bws.adapter_provider(&adapter, {})
	for _ in 0..<1000 {
		batch, e := p.list(p.data, a)
		provider.destroy_batch(&batch)
		ok := e.err.kind == .None
		if !ok do fmt.eprintln(e.err.text)
		fault.destroy(&e.err)
		if !ok do return false
	}
	return true
}

identities :: proc(b: ^Bench, a: mem.Allocator) -> bool {
	for url in b.urls {
		c, e := bws.resolve_config({server_url = url}, nil, {}, a)
		ok := e.kind == .None && c.identity != {}
		bws.destroy_config(&c, a)
		fault.destroy(&e)
		if !ok do return false
	}
	return true
}
