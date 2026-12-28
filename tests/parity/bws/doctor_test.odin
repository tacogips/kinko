package parity_bws

import "core:mem"
import "core:strings"
import "core:testing"
import "../../../src/app"
import "../../../src/bws"
import "../../../src/fault"
import "../../../src/provider"
import "../../../src/secret"
import "../../../src/storage"
import fake "../../fixture/fake_bws"

@(test)
TestDoctorBWSErrorTaxonomyAndRedaction :: proc(t: ^testing.T) {
	for row in ([?]struct { input, expected: string }{
		{"no access token and TLS", "missing-credentials"},
		{"AUTHENTICATION refused", "rejected-or-expired-token"},
		{"x509: certificate expired", "tls-or-clock-failure"},
		{"status 404", "project-not-found-or-unassigned"},
		{"permission denied", "read-forbidden"},
		{"other reason", "provider-failure"},
	}) {
		e := fault.Error{kind = .Other, text = row.input}
		testing.expect_value(t, bws.classify_doctor_error(e), row.expected)
	}
	a := context.allocator
	dir := test_root(t)
	defer drop_root(dir)
	paths, e := fake.fake_bws_paths(dir, a)
	defer fake.destroy_paths(&paths, a)
	defer fault.destroy(&e)
	if !testing.expect_value(t, e.kind, fault.Kind.None) do return
	e = storage.write_private(nil, paths.mode, transmute([]byte)string("empty_token=version\nprojects_stderr=status 401 fixture-kinko-token\n"), a)
	if !testing.expect_value(t, e.kind, fault.Kind.None) do return
	stdout, stderr := strings.builder_make(), strings.builder_make()
	defer strings.builder_destroy(&stdout)
	defer strings.builder_destroy(&stderr)
	settings := fixture_settings(dir, paths.success, &stderr)
	snapshot := provider.Doctor_Snapshot{}
	host := provider.Doctor_Host{data = &snapshot, open = snapshot_open, close = snapshot_close, path_map_count = no_maps,
		env = settings.env, runner = settings.runner, stdout = {stream = strings.to_stream(&stdout)}, stderr = settings.stderr, backing = a}
	f := bws.doctor(&host, {provider = "bws", online = true, json = true}, a)
	defer fault.destroy(&f)
	testing.expect_value(t, f.text, "BWS online diagnostic failed: rejected-or-expired-token.")
	testing.expect_value(t, f.code, 16)
	testing.expect(t, fake.assert_no_fixture_leak(f.cause))
	testing.expect(t, fake.assert_no_fixture_leak(strings.to_string(stdout)))
	testing.expect(t, strings.contains(strings.to_string(stdout), `{"name":"online-auth","status":"failed","detail":"rejected-or-expired-token"}`))
}

snapshot_open :: proc(data: rawptr) -> (^provider.Doctor_Snapshot, fault.Error) { return (^provider.Doctor_Snapshot)(data), {} }
snapshot_close :: proc(_: rawptr, _: ^provider.Doctor_Snapshot) {}
no_maps :: proc(_: ^provider.Doctor_Snapshot) -> (int, fault.Error) { return 0, {} }

@(test)
TestDoctorBWSOutputGolden :: proc(t: ^testing.T) {
	out := strings.builder_make()
	defer strings.builder_destroy(&out)
	stream := app.Output{stream = strings.to_stream(&out)}
	checks := [?]provider.Check{{"config", "ok", "profile=default", ""}, {"write-canary", "failed", "delete <failed>", "some-id"}}
	a := context.allocator
	e := bws.print_doctor(&stream, checks[:], false, a)
	defer fault.destroy(&e)
	testing.expect_value(t, e.kind, fault.Kind.None)
	testing.expect_value(t, strings.to_string(out), "ok config: profile=default\nfailed write-canary: delete <failed> cleanup-id=some-id\n")
	strings.builder_reset(&out)
	e = bws.print_doctor(&stream, checks[:], true, a)
	testing.expect_value(t, e.kind, fault.Kind.None)
	testing.expect_value(t, strings.to_string(out), `{"checks":[{"name":"config","status":"ok","detail":"profile=default"},{"name":"write-canary","status":"failed","detail":"delete \u003cfailed\u003e","cleanup_id":"some-id"}]}` + "\n")
}

Canary :: struct { failed_step, calls: int, random_seen: bool, allocator: mem.Allocator }

canary_random :: proc(data: rawptr, bytes: []byte) -> bool {
	p := (^Canary)(data)
	p.random_seen = true
	for &b, i in bytes do b = byte(i)
	return p.failed_step != 1
}

canary_create :: proc(data: rawptr, m: provider.Mutation, _: mem.Allocator) -> (provider.Batch, provider.Fault) {
	s := (^Canary)(data)
	s.calls += 1
	if s.failed_step == 2 || m.name != "kinko_doctor_0001020304050607" || m.value != "08090a0b0c0d0e0f" {
		return {}, {err = fault.fixed(1, "create failed"), class = .Rejected}
	}
	result: provider.Batch
	secret.arena_init(&result.arena, s.allocator)
	a := secret.arena_allocator(&result.arena)
	rows, re := make([]provider.Record, 1, a)
	id, ie := strings.clone("ephemeral-id", a)
	if re != nil || ie != nil {
		provider.destroy_batch(&result)
		return {}, {err = fault.out_of_memory(), class = .Rejected}
	}
	rows[0].id = id
	result.records = rows
	return result, {}
}

canary_read :: proc(data: rawptr, id: string, _: mem.Allocator) -> (provider.Batch, provider.Fault) {
	s := (^Canary)(data)
	s.calls += 1
	if s.failed_step == 3 || id != "ephemeral-id" do return {}, {err = fault.fixed(1, "read failed"), class = .Rejected}
	return {}, {}
}

canary_delete :: proc(data: rawptr, id: string, _: mem.Allocator) -> provider.Fault {
	s := (^Canary)(data)
	s.calls += 1
	if s.failed_step == 4 || id != "ephemeral-id" do return {err = fault.fixed(1, "delete failed"), class = .Rejected}
	return {}
}

@(test)
TestDoctorBWSWriteCanaryReportsCleanupIDWithoutValue :: proc(t: ^testing.T) {
	a := context.allocator
	for stage in 0..<5 {
		c := Canary{failed_step = stage, allocator = a}
		p := provider.Provider{data = &c, capabilities = {.Read, .Reread, .Write, .Delete}, create = canary_create, reread = canary_read, remove = canary_delete}
		check, e := bws.run_write_canary(&p, "proj", canary_random, &c, a)
		defer fault.destroy(&e)
		defer delete(check.cleanup_id, a)
		testing.expect(t, c.random_seen)
		testing.expect_value(t, check.status, "ok" if stage == 0 else "failed")
		testing.expect_value(t, check.cleanup_id, "ephemeral-id" if stage >= 3 else "")
		testing.expect(t, !strings.contains(check.detail, "08090a0b0c0d0e0f"))
		testing.expect_value(t, e.kind == .None, stage == 0)
		if stage == 0 {
			testing.expect_value(t, c.calls, 3)
			short, missing := bws.run_write_canary(&p, "", canary_random, &c, a)
			defer fault.destroy(&missing)
			testing.expect_value(t, short.detail, "project id is required")
			p.capabilities -= {.Reread}
			short, missing = bws.run_write_canary(&p, "proj", canary_random, &c, a)
			testing.expect_value(t, short.detail, "value-safe mutation capability unavailable")
		}
	}
}
