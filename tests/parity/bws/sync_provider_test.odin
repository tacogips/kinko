package parity_bws

import "core:strings"
import "core:testing"
import "../../../src/bws"
import "../../../src/fault"
import "../../../src/provider"

@(test)
TestValidateSyncPayloadAllowsOnlySecretEntryV1 :: proc(t: ^testing.T) {
	a := context.allocator
	testing.expect_value(t, provider.payload_supported("secret-entry/v1", a).kind, fault.Kind.None)
	e := provider.payload_supported("secret-entry/v2", a)
	defer fault.destroy(&e)
	testing.expect_value(t, e.text, `unsupported sync payload: "secret-entry/v2"`)
}

@(test)
TestValidateBWSMutationRequestLimit :: proc(t: ^testing.T) {
	m := provider.Mutation{name = "ITEM"}
	for bytes in ([?]int{bws.MAX_VALUE_BYTES - 1, bws.MAX_VALUE_BYTES, bws.MAX_VALUE_BYTES + 1}) {
		m.value = strings.repeat("x", bytes, context.temp_allocator)
		e := bws.validate_mutation("project", m, false)
		testing.expect_value(t, e.text, "" if bytes <= bws.MAX_VALUE_BYTES else "BWS secret value exceeds provider limit")
	}
	testing.expect_value(t, bws.validate_mutation("", m, false).text, "BWS mutation project id is required")
	testing.expect_value(t, bws.validate_mutation("project", m, true).text, "BWS update secret id is required")
	testing.expect_value(t, bws.validate_mutation("project", {}, false).text, "BWS mutation name is required")
}

@(test)
TestRequireSyncCapabilitiesFailsClosed :: proc(t: ^testing.T) {
	a := context.allocator
	p := provider.Provider{capabilities = {.Read}}
	expect_fault(t, provider.require(nil, {.Read}, a), .Refused, "sync provider capability unavailable: provider is not configured")
	expect_fault(t, provider.require(&p, {.Read, .Write, .Delete, .Reread}, a), .Refused, "sync provider capability unavailable: reread")
	expect_fault(t, provider.require(&p, {.Write, .Delete}, a), .Refused, "sync provider capability unavailable: value-safe-mutation")
	expect_fault(t, provider.require(&p, {.Read}, a), .None, "")
}

@(test)
transfer_deletion_policy_is_independent_of_transport :: proc(t: ^testing.T) {
	a := context.allocator
	peer := provider.Provider{capabilities = {.Read}}
	expect_fault(t, provider.require(&peer, {.Read}, a), .None, "")
	testing.expect_value(t, provider.allows_deletion(&peer, .Local), false)
	testing.expect_value(t, provider.allows_deletion(&peer, .Remote), false)

	peer.capabilities += {.Delete}
	expect_fault(t, provider.require(&peer, {.Delete}, a), .None, "")
	testing.expect_value(t, provider.allows_deletion(&peer, .Remote), false)

	peer.capabilities -= {.Delete}
	peer.transfer_policy = {.Local}
	testing.expect_value(t, provider.allows_deletion(&peer, .Local), true)
	testing.expect_value(t, provider.allows_deletion(&peer, .Remote), false)
	peer.transfer_policy = {.Remote}
	testing.expect_value(t, provider.allows_deletion(&peer, .Local), false)
	testing.expect_value(t, provider.allows_deletion(&peer, .Remote), true)
	expect_fault(t, provider.require(&peer, {.Delete}, a), .Refused, "sync provider capability unavailable: delete")

	for side in provider.Deletion_Target {
		testing.expect_value(t, provider.allows_deletion(nil, side), false)
	}
	for name, i in ([?]string{"read", "reread", "value-safe-mutation", "delete"}) {
		testing.expect_value(t, provider.capability_name(provider.Capability(i)), name)
	}
}

@(test)
provider_choice_and_foreign_flags :: proc(t: ^testing.T) {
	a := context.allocator
	table := [?]provider.Descriptor{bws.DESCRIPTOR, {name = "peer", leaves = {.Push, .Pull}, flags = {"to"}}}
	for c in ([?]struct { leaf: provider.Leaf, flag, stored: string, configured: []string, index: int, source: provider.Choice_Source, err: string }{
		{.Push, "bws", "peer", {"peer"}, 0, .Flag, ""},
		{.Pull, "", " peer ", {"bws"}, 1, .Config, ""},
		{.Pull, "", "", {"bws"}, 0, .Only_Configured, ""},
		{.Prune, "", "", {"peer"}, -1, .Only_Configured, "Prune requires --provider=bws."},
		{.Reset, "peer", "", nil, -1, .Flag, "Reset supports only --provider=bws."},
		{.Bootstrap, "peer", "", nil, -1, .Flag, "Bootstrap requires --provider=bws."},
		{.Reconcile, "peer", "", nil, -1, .Flag, "Reconcile requires --provider=bws."},
		{.Status, "peer", "", nil, -1, .Flag, "Online status requires --provider=bws."},
		{.Push, "unknown", "", nil, -1, .Flag, "Completion sync requires --provider=bws or --provider=peer."},
		{.Pull, "", "x", nil, -1, .Config, `Unsupported sync provider "x" in sync.provider; choices: bws, peer.`},
		{.Status, "", "", {"bws", "peer"}, -1, .Config, "No sync provider selected. Use --provider or set sync.provider; choices: bws."},
	}) {
		i, source, e := provider.choose_provider(table[:], c.leaf, c.flag, c.stored, c.configured, a)
		defer fault.destroy(&e)
		testing.expect_value(t, i, c.index)
		testing.expect_value(t, source, c.source)
		testing.expect_value(t, e.text, c.err)
	}
	f := provider.check_foreign_args(table[:], 1, {{"project-id", "", true}}, a)
	defer fault.destroy(&f)
	testing.expect_value(t, f.text, "--project-id does not apply to --provider=peer.")
	testing.expect_value(t, provider.check_foreign_args(table[:], 1, {{"project-id", "", false}}, a).kind, fault.Kind.None)
	settings := provider.Settings{env = {vars = {"KINKO_BWS_ACCESS_TOKEN= "}}}
	selected, by, e := provider.choose(table[:], .Push, "", &settings, a)
	defer fault.destroy(&e)
	testing.expect(t, selected == &table[0] && by == .Only_Configured)
}

@(test)
retry_classification_handles_whole_seconds :: proc(t: ^testing.T) {
	for c in ([?]struct { message: string, retry: bool, seconds: i64 }{
		{"STATUS CODE 599 Retry-After: 9223372036854775807", true, max(i64)},
		{"status 503 retry-after: 9223372036854775808 retry after 2", true, 2},
		{"too many requests retry-after: +5;", true, 5},
		{"rate limit retry-after: -1", true, 0},
		{"status 429 retry-after: 1_0", true, 0},
		{"status 401 invalid token; status 503 retry after 30", false, 0},
		{"status 499 retry-after: 42", false, 42},
	}) {
		transient, seconds := provider.classify_text(c.message)
		testing.expect_value(t, transient, c.retry)
		testing.expect_value(t, seconds, c.seconds)
	}
}
