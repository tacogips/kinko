package parity_bws

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import "../../../src/bws"
import "../../../src/fault"
import "../../../src/gostd"
import "../../../src/provider"
import "../../../src/storage"
import fake "../../fixture/fake_bws"

owns_record :: proc(r: provider.Record, existing: []string, prefix, note: string) -> bool {
	for id in existing {
		if r.id == id do return false
	}
	return r.id != "" && strings.has_prefix(r.name, prefix) && r.metadata == note
}

write_manifest :: proc(path, prefix: string, ids: []string, a: mem.Allocator) -> fault.Error {
	// The fixture owns at most one secret at a time, so IDs are already sorted.
	payload := fmt.tprintf("{{\n  \"project_id\": \"fixture-project\",\n  \"run_prefix\": \"%s\",\n  \"secret_ids\": [", prefix)
	tail := "]\n}\n"
	if len(ids) > 0 {
		q, ae := gostd.quote(ids[0], context.temp_allocator)
		if ae != nil do return fault.out_of_memory()
		tail = fmt.tprintf("\n    %s\n  ]\n}\n", q)
	}
	sys := storage.system()
	_, e := storage.replace_file(&sys, path, transmute([]byte)fmt.tprintf("%s%s", payload, tail), a)
	return e
}

@(test)
TestFakeBWSCRUDOwnershipScoped :: proc(t: ^testing.T) {
	a := context.allocator
	dir := test_root(t)
	defer drop_root(dir)
	paths, e := fake.fake_bws_paths(dir, a)
	defer fake.destroy_paths(&paths, a)
	defer fault.destroy(&e)
	if !testing.expect_value(t, e.kind, fault.Kind.None) do return
	e = storage.write_private(nil, paths.state_data, transmute([]byte)string("[" + ROW + "]"), a)
	if !testing.expect_value(t, e.kind, fault.Kind.None) do return
	out := strings.builder_make()
	defer strings.builder_destroy(&out)
	s := fixture_settings(dir, paths.stateful, &out)
	s.options = {{"bws-transport", "cli-legacy", true}, {"allow-secret-argv", "true", true}}
	p, opened := bws.open(&s, .Transfer, a)
	defer fault.destroy(&opened.err)
	if !testing.expect_value(t, opened.err.kind, fault.Kind.None) do return
	defer p.close(p.data)
	testing.expect_value(t, p.boundary.realm, "fixture-project")
	testing.expect_value(t, len(p.boundary.identity), 64)
	initial, read := p.list(p.data, a)
	defer provider.destroy_batch(&initial)
	defer fault.destroy(&read.err)
	if !testing.expect(t, read.err.kind == .None && len(initial.records) == 1) do return
	existing := [?]string{initial.records[0].id}
	random: [16]byte
	system := storage.system()
	if !testing.expect(t, system.random(system.data, random[:])) do return
	hex := "0123456789abcdef"
	encoded: [32]byte
	for b, i in random do encoded[2*i], encoded[2*i + 1] = hex[b >> 4], hex[b & 15]
	prefix := fmt.tprintf("kinko-real-test-%s", string(encoded[:]))
	note := fmt.tprintf(`{{"owner":"kinko-real-bws-test","run_prefix":"%s"}}`, prefix)
	manifest, _ := storage.join_path(dir, "manifest.json", context.temp_allocator)
	e = write_manifest(manifest, prefix, nil, a)
	if !testing.expect_value(t, e.kind, fault.Kind.None) do return
	testing.expect(t, !owns_record(initial.records[0], existing[:], prefix, note))
	created, cf := p.create(p.data, {name = fmt.tprintf("%s-item", prefix), value = "fixture-local", metadata = note}, a)
	defer provider.destroy_batch(&created)
	defer fault.destroy(&cf.err)
	if !testing.expect_value(t, cf.err.text, "") || !testing.expect_value(t, len(created.records), 1) do return
	r := created.records[0]
	if !testing.expect(t, owns_record(r, existing[:], prefix, note)) do return
	e = write_manifest(manifest, prefix, {r.id}, a)
	if !testing.expect_value(t, e.kind, fault.Kind.None) do return
	m := provider.Mutation{id = r.id, name = r.name, value = "fixture-updated", metadata = r.metadata}
	edited, ef := p.update(p.data, m, a)
	defer provider.destroy_batch(&edited)
	defer fault.destroy(&ef.err)
	if !testing.expect(t, ef.err.kind == .None && len(edited.records) == 1) do return
	e = write_manifest(manifest, prefix, {r.id}, a)
	if !testing.expect_value(t, e.kind, fault.Kind.None) do return
	fetched, ff := p.reread(p.data, r.id, a)
	defer provider.destroy_batch(&fetched)
	defer fault.destroy(&ff.err)
	if !testing.expect(t, ff.err.kind == .None && len(fetched.records) == 1) do return
	if !testing.expect(t, owns_record(fetched.records[0], existing[:], prefix, note)) do return
	testing.expect_value(t, fetched.records[0].value, "fixture-updated")
	expect_fault(t, p.remove(p.data, r.id, a), .None, "")
	e = write_manifest(manifest, prefix, nil, a)
	if !testing.expect_value(t, e.kind, fault.Kind.None) do return
	e = storage.remove_file(nil, manifest, a)
	testing.expect_value(t, e.kind, fault.Kind.None)
	remaining, rf := p.list(p.data, a)
	defer provider.destroy_batch(&remaining)
	defer fault.destroy(&rf.err)
	if !testing.expect(t, rf.err.kind == .None && len(remaining.records) == 1) do return
	testing.expect_value(t, remaining.records[0].id, existing[0])
	testing.expect_value(t, strings.to_string(out), bws.ARGV_WARNING)
}
