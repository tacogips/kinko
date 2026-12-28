package parity_bws

import "core:testing"
import "../../../src/bws"
import transport "../../../src/bws/kernel"
import "../../../src/fault"
import "../../../src/provider"

@(test)
TestValidateBWSTransportSelection :: proc(t: ^testing.T) {
	for c in ([?]struct { mode: string, ack: bool, kind: fault.Kind }{
		{"", false, .None}, {"auto", false, .None}, {"auto", true, .None}, {"cli-legacy", true, .None},
		{"cli-legacy", false, .Secure_Mutation_Unavailable}, {"sdk", false, .Other}, {" auto ", true, .Other},
	}) {
		e := bws.validate_transport_selection(c.mode, c.ack, context.allocator)
		defer fault.destroy(&e)
		testing.expect_value(t, e.kind, c.kind)
	}
}

@(test)
TestSelectBWSTransportCLILegacyGrantsValueSafeMutation :: proc(t: ^testing.T) {
	cli := provider.Provider{capabilities = {.Read}}
	p, tr, e := bws.select_transport("cli-legacy", true, nil, &cli, context.allocator)
	defer fault.destroy(&e)
	testing.expect_value(t, e.kind, fault.Kind.None)
	testing.expect_value(t, tr, transport.ARGV)
	testing.expect(t, .Write in p.capabilities && .Write not_in cli.capabilities)
	_, _, e = bws.select_transport("cli-legacy", true, nil, nil, context.allocator)
	testing.expect_value(t, e.text, "legacy BWS CLI transport is unavailable")
}

@(test)
TestSelectBWSTransportAutoStripsValueSafeMutationFromCLIOnlyProvider :: proc(t: ^testing.T) {
	cli := provider.Provider{capabilities = {.Read, .Delete, .Write}}
	p, tr, e := bws.select_transport("auto", true, nil, &cli, context.allocator)
	defer fault.destroy(&e)
	testing.expect_value(t, tr, transport.READ_ONLY)
	testing.expect(t, .Write not_in p.capabilities && .Write in cli.capabilities)
	_, f := p.create(p.data, {}, context.allocator)
	expect_fault(t, f, .Refused, bws.SECURE_UNAVAILABLE)
	safe := provider.Provider{capabilities = {.Read, .Write}}
	p, tr, e = bws.select_transport("auto", false, &safe, &cli, context.allocator)
	testing.expect_value(t, tr, transport.VALUE_SAFE)
	testing.expect_value(t, p.capabilities, safe.capabilities)
	safe.capabilities -= {.Write}
	p, tr, e = bws.select_transport("auto", false, &safe, nil, context.allocator)
	testing.expect_value(t, tr, transport.READ_ONLY)
	testing.expect_value(t, p.capabilities, safe.capabilities)
}

@(test)
sdk_transport_remains_unavailable :: proc(t: ^testing.T) {
	e := bws.sdk_gate()
	testing.expect_value(t, e.kind, fault.Kind.Secure_Mutation_Unavailable)
	when bws.KINKO_BWS_SDK {
		testing.expect_value(t, e.text, "BWS SDK transport gate is not accepted for this build")
	} else {
		testing.expect_value(t, e.text, "BWS SDK transport is not compiled; license acceptance and target validation are required")
	}
}
