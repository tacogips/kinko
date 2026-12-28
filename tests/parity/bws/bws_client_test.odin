package parity_bws

import "core:strings"
import "core:testing"
import "../../../src/app"
import "../../../src/bws"
import transport "../../../src/bws/kernel"
import "../../../src/fault"
import "../../../src/provider"
import "../../../src/process"
import "../../../src/secret"

@(test)
TestResolveBWSAccessToken :: proc(t: ^testing.T) {
	buf := strings.builder_make()
	defer strings.builder_destroy(&buf)
	out := app.Output{stream = strings.to_stream(&buf)}
	for has_env in ([?]bool{false, true}) {
		for has_shared in ([?]bool{false, true}) {
			env := app.Environment{}
			shared := make(map[string]string)
			defer delete(shared)
			if has_env do env.vars = {"KINKO_BWS_ACCESS_TOKEN= env "}
			if has_shared do shared[bws.ACCESS_TOKEN] = " shared "
			token, e := bws.resolve_token(env, shared, out)
			defer fault.destroy(&e)
			testing.expect_value(t, token, " env " if has_env else " shared " if has_shared else "")
			testing.expect_value(t, fault.exit_status(e), 0 if has_env || has_shared else 11)
		}
	}
	testing.expect_value(t, strings.to_string(buf), "NOTICE: KINKO_BWS_ACCESS_TOKEN is set; the shared secret of the same name is ignored.\n")
}

@(test)
TestBuildBWSChildEnvIsMinimalAndOverridesParentToken :: proc(t: ^testing.T) {
	dir := test_root(t)
	defer drop_root(dir)
	s := Script{t = t, stdout = "[]", inspect_home = true}
	c := script_client(&s, dir)
	c.env.vars = {"HOME=/fixture-parent", "BWS_ACCESS_TOKEN=fixture-parent-token", "KINKO_BWS_ACCESS_TOKEN=other", "PARENT_ONLY_MARKER=present", "LANG=C", "PATH=/bin"}
	store: secret.Arena
	secret.arena_init(&store)
	defer secret.arena_destroy(&store)
	_, f := bws.list_projects(&c, secret.arena_allocator(&store), context.allocator)
	expect_fault(t, f, .None, "")
	check_homes(&s)
}

@(test)
TestBWSClientJSONCallAndArguments :: proc(t: ^testing.T) {
	dir := test_root(t)
	defer drop_root(dir)
	s := Script{t = t, stdout = "[" + ROW + "]",
		expect = {"fixture-bin", "secret", "list", "fixture-project", "--output", "json", "--color", "no"}}
	a := bws.Adapter{client = script_client(&s, dir), project = "fixture-project", backing = context.allocator}
	p := bws.adapter_provider(&a, {})
	batch, f := p.list(p.data, context.allocator)
	defer provider.destroy_batch(&batch)
	expect_fault(t, f, .None, "")
	if !testing.expect_value(t, len(batch.records), 1) do return
	r := batch.records[0]
	testing.expect_value(t, r.id, "id-ITEM")
	testing.expect_value(t, r.value, "fixture-remote")
	testing.expect_value(t, r.attributes[0].value, "org")
	s.stdout = ROW
	s.expect = {"fixture-bin", "secret", "get", "id-ITEM", "--output", "json", "--color", "no"}
	b, e := p.reread(p.data, r.id, context.allocator)
	defer provider.destroy_batch(&b)
	expect_fault(t, e, .None, "")
}

@(test)
TestBWSClientProviderFailureKindsAndRedaction :: proc(t: ^testing.T) {
	dir := test_root(t)
	defer drop_root(dir)
	s := Script{t = t}
	a := bws.Adapter{client = script_client(&s, dir), project = "fixture-project", backing = context.allocator}
	p := bws.adapter_provider(&a, {})
	cases := [?]struct { failure: process.Failure, code: int, stderr, status: string, class: provider.Class, text: string }{
		{.Timeout, 0, "", "", .Timeout, "bws command timed out after 30s"},
		{.None, 4, "status 503 fixture-kinko-token", "exit status 4", .Transient, "bws command failed: status 503 [REDACTED]: exit status 4"},
		{.Start, 0, "", "fork/exec fixture-bin: permission denied", .Rejected, "bws command failed: fork/exec fixture-bin: permission denied"},
		{.Too_Large, 0, "", "", .Rejected, "bws command failed: output exceeds 268435456 bytes"},
		{.Io, 0, "", "wait: no child processes", .Rejected, "bws command failed: wait: no child processes"},
	}
	for c in cases {
		s.failure, s.code, s.stderr, s.status = c.failure, c.code, c.stderr, c.status
		batch, f := p.list(p.data, context.allocator)
		provider.destroy_batch(&batch)
		expect_fault(t, f, c.class, c.text)
	}
	s.failure, s.code, s.stderr, s.status, s.truncated = .None, 4, "status 503 and fixture-kinko-to", "exit status 4", true
	_, f := p.list(p.data, context.allocator)
	expect_fault(t, f, .Transient, "bws command failed: error output exceeds 1048576 bytes: exit status 4")
	a.client.runner = {}
	_, f = p.list(p.data, context.allocator)
	expect_fault(t, f, .Refused, "BWS client is not initialized")
}

@(test)
TestNewBWSClientMissingBinaryAndParentNotice :: proc(t: ^testing.T) {
	dir := test_root(t)
	defer drop_root(dir)
	buf := strings.builder_make()
	defer strings.builder_destroy(&buf)
	e := app.Environment{vars = {"KINKO_BWS_BIN=not-a-fixture-program", "BWS_ACCESS_TOKEN=fixture-parent-token"}}
	_, f := bws.new_client("fixture-kinko-token", e, {}, {stream = strings.to_stream(&buf)}, {}, false, context.allocator)
	defer fault.destroy(&f)
	testing.expect(t, strings.has_prefix(f.text, "bws binary missing: install the Bitwarden Secrets Manager CLI or set KINKO_BWS_BIN: "))
	testing.expect_value(t, strings.to_string(buf), "NOTICE: parent BWS_ACCESS_TOKEN is ignored for kinko sync.\n")
}

configure_mutation :: proc(a: ^bws.Adapter, s: ^Script, dir: string, buf: ^strings.Builder) -> provider.Provider {
	a^ = {client = script_client(s, dir), project = "fixture-project", transport = transport.ARGV, exact = true, backing = context.allocator,
		stderr = app.Output{stream = strings.to_stream(buf)}}
	return bws.adapter_provider(a, {})
}

@(test)
TestBWSClientCreateEditDeleteCalls :: proc(t: ^testing.T) {
	dir := test_root(t)
	defer drop_root(dir)
	buf := strings.builder_make()
	defer strings.builder_destroy(&buf)
	s := Script{t = t, stdout = ROW}
	a: bws.Adapter
	p := configure_mutation(&a, &s, dir, &buf)
	m := provider.Mutation{name = "ITEM", value = "fixture-remote", metadata = "{}"}
	s.expect = {"fixture-bin", "secret", "create", "ITEM", "fixture-remote", "fixture-project", "--note", "{}", "--output", "json", "--color", "no"}
	b, e := p.create(p.data, m, context.allocator)
	provider.destroy_batch(&b)
	expect_fault(t, e, .None, "")
	m.id = "id-ITEM"
	s.expect = {"fixture-bin", "secret", "edit", "id-ITEM", "--value", "fixture-remote", "--note", "{}", "--output", "json", "--color", "no"}
	b, e = p.update(p.data, m, context.allocator)
	provider.destroy_batch(&b)
	expect_fault(t, e, .None, "")
	s.expect = {"fixture-bin", "secret", "delete", "id-ITEM", "--output", "json", "--color", "no"}
	expect_fault(t, p.remove(p.data, m.id, context.allocator), .None, "")
	expect_fault(t, bws.delete_secrets(&a.client, nil, context.allocator, context.allocator), .None, "")
	testing.expect_value(t, s.calls, 3)
}

@(test)
TestBWSClientCreateAndEditFailuresRedactSecretValues :: proc(t: ^testing.T) {
	dir := test_root(t)
	defer drop_root(dir)
	s := Script{t = t, code = 4, status = "exit status 4 fixture-remote", stderr = "fixture-kinko-token fixture-remote"}
	buf := strings.builder_make()
	defer strings.builder_destroy(&buf)
	a: bws.Adapter
	p := configure_mutation(&a, &s, dir, &buf)
	m := provider.Mutation{id = "id-ITEM", name = "ITEM", value = "fixture-remote", metadata = "{}"}
	_, e := p.create(p.data, m, context.allocator)
	expect_fault(t, e, .Rejected, "bws command failed: [REDACTED] [REDACTED]: exit status 4 [REDACTED]")
	_, e = p.update(p.data, m, context.allocator)
	expect_fault(t, e, .Rejected, "bws command failed: [REDACTED] [REDACTED]: exit status 4 [REDACTED]")
	scratch: secret.Arena
	secret.arena_init(&scratch)
	defer secret.arena_destroy(&scratch)
	redacted, ae := bws.redact("abcabcab ab", "ab", "abc", secret.arena_allocator(&scratch))
	testing.expect(t, ae == nil)
	testing.expect_value(t, redacted, "[REDACTED][REDACTED][REDACTED] [REDACTED]")
}

@(test)
TestBWSClientDeleteAcceptsPlainTextSuccess :: proc(t: ^testing.T) {
	dir := test_root(t)
	defer drop_root(dir)
	for stdout in ([?]string{"", "1 secret deleted successfully.", "not JSON"}) {
		s := Script{t = t, stdout = stdout}
		c := script_client(&s, dir)
		expect_fault(t, bws.delete_secrets(&c, {"item"}, context.allocator, context.allocator), .None, "")
	}
}

@(test)
TestBWSClientDeleteFailureRemainsRedacted :: proc(t: ^testing.T) {
	dir := test_root(t)
	defer drop_root(dir)
	s := Script{t = t, code = 4, status = "exit status 4", stderr = "fixture-kinko-token"}
	c := script_client(&s, dir)
	expect_fault(t, bws.delete_secrets(&c, {"item"}, context.allocator, context.allocator), .Rejected, "bws command failed: [REDACTED]: exit status 4")
}

@(test)
TestBWSClientDocumentCallsRejectEmptyOutput :: proc(t: ^testing.T) {
	dir := test_root(t)
	defer drop_root(dir)
	s := Script{t = t, stdout = " \r\t\n"}
	buf := strings.builder_make()
	defer strings.builder_destroy(&buf)
	a: bws.Adapter
	p := configure_mutation(&a, &s, dir, &buf)
	m := provider.Mutation{id = "id-ITEM", name = "ITEM", value = "fixture-remote", metadata = "{}"}
	b, e := p.list(p.data, context.allocator)
	provider.destroy_batch(&b)
	expect_fault(t, e, .Bad_Response, "bws returned invalid JSON: empty response")
	b, e = p.reread(p.data, m.id, context.allocator)
	provider.destroy_batch(&b)
	expect_fault(t, e, .Bad_Response, "bws returned invalid JSON: empty response")
	for mutate in ([?]proc(rawptr, provider.Mutation, type_of(context.allocator)) -> (provider.Batch, provider.Fault){p.create, p.update}) {
		b, e = mutate(p.data, m, context.allocator)
		provider.destroy_batch(&b)
		expect_fault(t, e, .Bad_Response, "bws returned invalid JSON: empty response")
	}
}

@(test)
TestBWSClientListCallsRejectInvalidResponseShapes :: proc(t: ^testing.T) {
	cases := [?]struct { value, reason: string }{
		{"null", "secret list must be an array"},
		{"{}", "json: cannot unmarshal object into Go value of type []kinko.bwsSecret"},
		{"[5]", "json: cannot unmarshal number into .0 of type kinko.bwsSecret"},
		{`[{"id":5}]`, "json: cannot unmarshal number into Go struct field .0.id of type string"},
		{`[{"ID":5}]`, "json: cannot unmarshal number into Go struct field .0.ID of type string"},
		{"[{}]", "secret at index 0: missing id"},
		{`[{"id":"x"}]`, "secret at index 0: missing revisionDate"},
		{`[{"id":"x","revisionDate":"r","projectId":"wrong"}]`, "secret at index 0 has a mismatched projectId"},
		{`[{"id":5},`, "unexpected end of JSON input"},
		{`[{"id":5},{"id":false}]`, "json: cannot unmarshal number into Go struct field .0.id of type string"},
	}
	for c in cases {
		s: secret.Arena
		secret.arena_init(&s)
		defer secret.arena_destroy(&s)
		records, e := bws.decode_records(transmute([]byte)c.value, .List, "fixture-project", "", {}, secret.arena_allocator(&s), context.allocator)
		testing.expect(t, records == nil)
		expect_fault(t, e, .Bad_Response, strings.concatenate({"bws returned invalid JSON: ", c.reason}, context.temp_allocator))
	}
}

@(test)
TestBWSClientCreateAndEditRejectInvalidResponseShapes :: proc(t: ^testing.T) {
	for op in ([?]bws.Response{.Create, .Edit}) {
		s: secret.Arena
		secret.arena_init(&s)
		defer secret.arena_destroy(&s)
		for value in ([?]string{"null", "[]", `{"id":false}`}) {
			rows, f := bws.decode_records(transmute([]byte)value, op, "", "", {}, secret.arena_allocator(&s), context.allocator)
			defer fault.destroy(&f.err)
			testing.expect(t, rows == nil && f.class == .Bad_Response)
		}
	}
}

@(test)
TestBWSClientMutationResponsesMustMatchRequests :: proc(t: ^testing.T) {
	s: secret.Arena
	secret.arena_init(&s)
	defer secret.arena_destroy(&s)
	m := provider.Mutation{id = "other", name = "OTHER", value = "secret", metadata = "other"}
	_, e := bws.decode_records(transmute([]byte)string(ROW), .Edit, "other-project", "", m, secret.arena_allocator(&s), context.allocator)
	expect_fault(t, e, .Bad_Response, "bws returned invalid JSON: mutation response does not match request fields: id, projectId, key, value, note")
}
