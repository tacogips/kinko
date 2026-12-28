package parity_bws

import "core:strings"
import "core:testing"
import "../../../src/bws"
import "../../../src/fault"
import "../../../src/provider"
import "../../../src/storage"
import fake "../../fixture/fake_bws"

@(test)
fake_bws_aliases_routes_and_environment :: proc(t: ^testing.T) {
	a := context.allocator
	root := test_root(t)
	defer drop_root(root)
	paths, e := fake.fake_bws_paths(root, a, "[" + ROW + "]")
	defer fake.destroy_paths(&paths, a)
	defer fault.destroy(&e)
	if !testing.expect_value(t, e.kind, fault.Kind.None) do return
	warnings := strings.builder_make()
	defer strings.builder_destroy(&warnings)
	for c in ([?]struct {path: string, cls: provider.Class, count: int}{
		{paths.success, .None, 0}, {paths.remote, .None, 1}, {paths.garbage, .Bad_Response, 0}, {paths.nonzero, .Transient, 0}, {paths.slow, .Timeout, 0},
	}) {
		s := fixture_settings(root, c.path, &warnings)
		p, f := bws.open(&s, .Transfer, a)
		defer fault.destroy(&f.err)
		if !testing.expect_value(t, f.err.kind, fault.Kind.None) do return
		defer p.close(p.data)
		if c.path == paths.slow do (^bws.Adapter)(p.data).client.timeout = 150_000_000
		batch, le := p.list(p.data, a)
		defer provider.destroy_batch(&batch)
		defer fault.destroy(&le.err)
		testing.expect_value(t, le.class, c.cls)
		testing.expect_value(t, len(batch.records), c.count)
		testing.expect(t, fake.assert_no_fixture_leak(le.err.text))
	}
	bytes, re := storage.read_file(nil, paths.call_log, a)
	defer delete(bytes, a)
	defer fault.destroy(&re)
	testing.expect_value(t, strings.count(string(bytes), "call\n"), 10)
	_, me := storage.lstat(nil, paths.journal, a)
	defer fault.destroy(&me)
	testing.expect_value(t, me.kind, fault.Kind.Not_Exist)
}

@(test)
fake_bws_version_controls_are_isolated :: proc(t: ^testing.T) {
	a := context.allocator
	root := test_root(t)
	defer drop_root(root)
	paths, e := fake.fake_bws_paths(root, a)
	defer fake.destroy_paths(&paths, a)
	defer fault.destroy(&e)
	if !testing.expect_value(t, e.kind, fault.Kind.None) do return
	warnings := strings.builder_make()
	defer strings.builder_destroy(&warnings)
	s := fixture_settings(root, paths.success, &warnings)
	for c in ([?]struct {mode: string, allowed: bool}{
		{"version=bws 2.1.3\n", true}, {"version_stderr=fixture-kinko-token\n", false}, {"version_exit=3\n", false},
	}) {
		e = storage.write_private(nil, paths.mode, transmute([]byte)c.mode, a)
		if !testing.expect_value(t, e.kind, fault.Kind.None) do return
		p, f := bws.open(&s, .Transfer, a)
		defer fault.destroy(&f.err)
		testing.expect_value(t, f.err.kind == .None, c.allowed)
		testing.expect(t, fake.assert_no_fixture_leak(f.err.text))
		if p.close != nil do p.close(p.data)
	}
}

@(test)
fake_bws_line_fixture_matches_array_lookup :: proc(t: ^testing.T) {
	a := context.allocator
	root := test_root(t)
	defer drop_root(root)
	payload := "[\n" + ROW + ",\n" +
		`{"id":"id-ITEM-2","projectId":"fixture-project","key":"SECOND","value":"one\ntwo","note":"escaped \"id\" and {...}","revisionDate":"r2"}` + ",\n" +
		`{"key":"LAST","id":"fallback\u002dID","projectId":"fixture-project","value":"fixture-last","revisionDate":"r3"}` + "\n]"
	paths, e := fake.fake_bws_paths(root, a, payload)
	defer fake.destroy_paths(&paths, a)
	defer fault.destroy(&e)
	if !testing.expect_value(t, e.kind, fault.Kind.None) do return
	warnings := strings.builder_make()
	defer strings.builder_destroy(&warnings)
	s := fixture_settings(root, paths.remote, &warnings)
	p, f := bws.open(&s, .Transfer, a)
	defer fault.destroy(&f.err)
	if !testing.expect_value(t, f.err.kind, fault.Kind.None) do return
	defer p.close(p.data)

	listed, le := p.list(p.data, a)
	defer provider.destroy_batch(&listed)
	defer fault.destroy(&le.err)
	if !testing.expect_value(t, le.err.kind, fault.Kind.None) ||
	   !testing.expect_value(t, len(listed.records), 3) {
		return
	}
	for mode in ([?]string{"", "remote_format=lines\n"}) {
		we := storage.write_private(nil, paths.mode, transmute([]byte)mode, a)
		defer fault.destroy(&we)
		if !testing.expect_value(t, we.kind, fault.Kind.None) do return
		for want in listed.records {
			batch, read_error := p.reread(p.data, want.id, a)
			defer provider.destroy_batch(&batch)
			defer fault.destroy(&read_error.err)
			if !testing.expect_value(t, read_error.err.kind, fault.Kind.None) ||
			   !testing.expect_value(t, len(batch.records), 1) {
				return
			}
			got := batch.records[0]
			testing.expect_value(t, got.id, want.id)
			testing.expect_value(t, got.name, want.name)
			testing.expect_value(t, got.value, want.value)
			testing.expect_value(t, got.metadata, want.metadata)
			testing.expect_value(t, got.revision, want.revision)
		}
		missing, me := p.reread(p.data, "id-ITE", a)
		defer provider.destroy_batch(&missing)
		defer fault.destroy(&me.err)
		testing.expect(t, strings.contains(me.err.text, "fixture secret not found"))
	}

	// A targeted read succeeds when an unrelated line is damaged.
	damaged := "[\n" + ROW + ",\nINVALID\n]"
	we := storage.write_private(nil, paths.remote_data, transmute([]byte)damaged, a)
	defer fault.destroy(&we)
	if !testing.expect_value(t, we.kind, fault.Kind.None) do return
	isolated, read_error := p.reread(p.data, "id-ITEM", a)
	defer provider.destroy_batch(&isolated)
	defer fault.destroy(&read_error.err)
	testing.expect_value(t, read_error.err.kind, fault.Kind.None)
	testing.expect_value(t, len(isolated.records), 1)
}

@(test)
fake_bws_partial_changes_are_journaled :: proc(t: ^testing.T) {
	a := context.allocator
	root := test_root(t)
	defer drop_root(root)
	paths, e := fake.fake_bws_paths(root, a)
	defer fake.destroy_paths(&paths, a)
	defer fault.destroy(&e)
	if !testing.expect_value(t, e.kind, fault.Kind.None) do return
	warnings := strings.builder_make()
	defer strings.builder_destroy(&warnings)
	s := fixture_settings(root, paths.partial, &warnings)
	s.options = {{"bws-transport", "cli-legacy", true}, {"allow-secret-argv", "true", true}}
	p, f := bws.open(&s, .Transfer, a)
	defer fault.destroy(&f.err)
	if !testing.expect_value(t, f.err.kind, fault.Kind.None) do return
	defer p.close(p.data)
	b, first := p.create(p.data, {name = "FIRST", value = "fixture-local", metadata = "{}"}, a)
	provider.destroy_batch(&b)
	expect_fault(t, first, .None, "")
	next, second := p.create(p.data, {name = "SECOND", value = "fixture-second", metadata = "{}"}, a)
	provider.destroy_batch(&next)
	expect_fault(t, second, .Rejected, "bws command failed: fixture provider failure: exit status 4")
	bytes, le := storage.read_file(nil, paths.journal, a)
	defer delete(bytes, a)
	defer fault.destroy(&le)
	testing.expect_value(t, string(bytes), "create FIRST\n")
	testing.expect(t, fake.assert_no_fixture_leak(string(bytes)))
}

@(test)
captured_stderr_cut_does_not_show_partial_token :: proc(t: ^testing.T) {
	a := context.allocator
	root := test_root(t)
	defer drop_root(root)
	paths, e := fake.fake_bws_paths(root, a)
	defer fake.destroy_paths(&paths, a)
	defer fault.destroy(&e)
	if !testing.expect_value(t, e.kind, fault.Kind.None) do return
	prefix :: "status 503 retry-after: 7 "
	mode :: "list_stderr="
	partial := fake.TOKEN[:len(fake.TOKEN) / 2]
	fill := strings.repeat("a", (1 << 20) - len(prefix) - len(partial), context.temp_allocator)
	stderr_mode := strings.concatenate({mode, prefix, fill, fake.TOKEN, "\n"}, context.temp_allocator)
	e = storage.write_private(nil, paths.mode, transmute([]byte)stderr_mode, a)
	if !testing.expect_value(t, e.kind, fault.Kind.None) do return
	warnings := strings.builder_make()
	defer strings.builder_destroy(&warnings)
	s := fixture_settings(root, paths.success, &warnings)
	p, f := bws.open(&s, .Transfer, a)
	defer fault.destroy(&f.err)
	if !testing.expect_value(t, f.err.kind, fault.Kind.None) do return
	defer p.close(p.data)
	batch, le := p.list(p.data, a)
	provider.destroy_batch(&batch)
	testing.expect_value(t, le.retry_after_s, i64(7))
	testing.expect(t, !strings.contains(le.err.text, partial))
	expect_fault(t, le, .Transient, "bws command failed: error output exceeds 1048576 bytes: exit status 4")
}
