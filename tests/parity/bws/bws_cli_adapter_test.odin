package parity_bws

import "core:strings"
import "core:testing"
import "../../../src/app"
import "../../../src/bws"
import transport "../../../src/bws/kernel"
import "../../../src/fault"
import "../../../src/provider"

@(test)
TestInspectBWSVersionExactMutationGate :: proc(t: ^testing.T) {
	dir := test_root(t)
	defer drop_root(dir)
	s := Script{t = t, expect = {"fixture-bin", "--version"}}
	client := script_client(&s, dir)
	for raw in ([?]string{"bws 2.0.0", " 2.0.0\r\n", "bws2.0.0", "bws 2.0.1", "2.0.0-alpha", "bws 2.0.0 build", "", "bws"}) {
		s.stdout = raw
		version, exact, f := bws.inspect_version(&client, context.allocator, context.allocator)
		defer delete(version, context.allocator)
		defer fault.destroy(&f.err)
		valid := raw != "" && raw != "bws" && raw != "bws 2.0.0 build"
		testing.expect_value(t, f.err.kind == .None, valid)
		testing.expect_value(t, exact, raw == "bws 2.0.0" || raw == " 2.0.0\r\n" || raw == "bws2.0.0")
	}
}

@(test)
TestInspectBWSVersionRedactsTokenAndIsolatedEnvironment :: proc(t: ^testing.T) {
	dir := test_root(t)
	defer drop_root(dir)
	s := Script{t = t, stderr = " fixture-kinko-token ", status = "exit status 3", code = 3, inspect_home = true}
	client := script_client(&s, dir)
	_, _, f := bws.inspect_version(&client, context.allocator, context.allocator)
	expect_fault(t, f, .Rejected, "bws command failed while inspecting version: [REDACTED]")
	check_homes(&s)
}

@(test)
TestIsolatedBWSEnvironmentPinsConfigAndCleansUp :: proc(t: ^testing.T) {
	dir := test_root(t)
	defer drop_root(dir)
	s := Script{t = t, stdout = "bws 2.0.0", inspect_home = true,
		expect_config = "[profiles.default]\nserver_base = \"https://vault.example\"\nserver_api = \"https://api.example\"\nserver_identity = \"https://identity.example\"\nstate_opt_out = \"true\"\n"}
	client := script_client(&s, dir)
	for _ in 0..<2 {
		version, exact, f := bws.inspect_version(&client, context.allocator, context.allocator)
		defer delete(version, context.allocator)
		expect_fault(t, f, .None, "")
		testing.expect(t, exact)
	}
	testing.expect_value(t, len(s.homes), 2)
	check_homes(&s)
}

@(test)
TestIsolatedBWSConfigContentsMatchesBWSCLIExpectations :: proc(t: ^testing.T) {
	text, ae := bws.isolated_config_contents({base = "https://h/\"\\x"}, context.allocator)
	defer delete(text, context.allocator)
	testing.expect(t, ae == nil)
	testing.expect_value(t, text, "[profiles.default]\nserver_base = \"https://h/\\\"\\\\x\"\nstate_opt_out = \"true\"\n")
}

@(test)
TestBWSCLIAdapterMutationValidationGateAndWarning :: proc(t: ^testing.T) {
	dir := test_root(t)
	defer drop_root(dir)
	s := Script{t = t, stdout = ROW}
	out := strings.builder_make()
	defer strings.builder_destroy(&out)
	a := bws.Adapter{client = script_client(&s, dir), version = "2.0.1", project = "fixture-project",
		stderr = app.Output{stream = strings.to_stream(&out)}, backing = context.allocator}
	p := bws.adapter_provider(&a, {})
	m := provider.Mutation{name = "ITEM", value = "fixture-remote", metadata = "{}"}
	_, f := p.create(p.data, m, context.allocator)
	expect_fault(t, f, .Refused, bws.SECURE_UNAVAILABLE)
	a.transport = transport.ARGV
	_, f = p.update(p.data, m, context.allocator)
	expect_fault(t, f, .Refused, "BWS update secret id is required")
	_, f = p.create(p.data, m, context.allocator)
	expect_fault(t, f, .Refused, "BWS CLI version is not approved for mutation: inspected \"2.0.1\"; exact 2.0.0 is required")
	testing.expect_value(t, s.calls, 0)
	testing.expect_value(t, strings.to_string(out), "")
	a.exact = true
	for _ in 0..<2 {
		batch, result := p.create(p.data, m, context.allocator)
		defer provider.destroy_batch(&batch)
		expect_fault(t, result, .None, "")
	}
	testing.expect_value(t, s.calls, 2)
	testing.expect_value(t, strings.to_string(out), bws.ARGV_WARNING)
	a.warned = false
	a.stderr = {}
	_, f = p.create(p.data, m, context.allocator)
	expect_fault(t, f, .Refused, "Could not write legacy BWS CLI mutation warning.")
	testing.expect_value(t, s.calls, 2)
}

@(test)
TestSelectBWSTransportRequiresBothLegacyAcknowledgements :: proc(t: ^testing.T) {
	cli := provider.Provider{capabilities = {.Read, .Reread, .Delete}}
	for mode in ([?]string{"", "auto", "cli-legacy"}) {
		for ack in ([?]bool{false, true}) {
			p, selected, e := bws.select_transport(mode, ack, nil, &cli, context.allocator)
			defer fault.destroy(&e)
			testing.expect_value(t, .Write in p.capabilities, mode == "cli-legacy" && ack)
			testing.expect_value(t, selected == transport.ARGV, mode == "cli-legacy" && ack)
			testing.expect(t, .Write not_in cli.capabilities)
		}
	}
}
