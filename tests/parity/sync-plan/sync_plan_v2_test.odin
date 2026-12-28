package parity_sync_plan

import "core:mem/virtual"
import "core:strings"
import "core:testing"
import "../../../src/bws/format"
import "../../../src/sync"
import "../../../src/sync/model"
import peer "../../fixture/sync_plan"

@(test)
TestBuildSyncPlanV2DeterministicValueFreeAndPinned :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	formats := [?]^model.Format{&format.FORMAT, &peer.PEER_FORMAT}
	for f in formats {
		c := context_for(f, a)
		s, _ := sync.make_selector({}, a)
		in_ := sync.Plan_Input{operation = .Push, selector = &s, ctx = &c, format = f}
		first := sync.Local{{shared = true}, "SECOND_KEY", "do-not-serialize-second"}
		second := sync.Local{{shared = true}, "FIRST_KEY", "do-not-serialize-first"}
		p, plan_err := sync.build_plan({operation = in_.operation, local = {first, second}, selector = &s, ctx = &c, format = f}, a)
		q, diff_err := sync.build_plan({operation = in_.operation, local = {second, first}, selector = &s, ctx = &c, format = f}, a)
		testing.expect_value(t, plan_err.text, "")
		testing.expect_value(t, diff_err.text, "")
		testing.expect(t, p.digest == q.digest && len(p.actions) == 2)
		testing.expect(t, !strings.contains(serialize_plan(&p, f, a), "do-not-serialize"))
		for &action in p.actions {
			testing.expect(t, model.is_lower_hex(model.digest_text(&action.id), 64))
			testing.expect(t, model.is_lower_hex(model.digest_text(&action.entry_id), 64))
		}
	}
}

@(test)
TestBuildSyncPlanV2RejectsMalformedBeforeSelectorExclusion :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	f := &format.FORMAT
	c := context_for(f, a)
	s, _ := sync.make_selector({exclude_keys = {"HIDDEN"}}, a)
	r := record_for(t, c, f, "HIDDEN", "must-be-discarded", a, id = "malformed-id")
	r.metadata = "not-json"
	_, err := sync.build_plan({records = {r}, selector = &s, ctx = &c, format = f}, a)
	testing.expect_value(t, err.text, "malformed metadata on machine-owned BWS secret ids: malformed-id")
}

@(test)
TestBuildSyncPlanV2PinsRemoteContentHashes :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	formats := [?]^model.Format{&format.FORMAT, &peer.PEER_FORMAT}
	for f in formats {
		c := context_for(f, a)
		s, _ := sync.make_selector({}, a)
		r := record_for(t, c, f, "PIN_KEY", "remote-secret-value", a)
		p, err := sync.build_plan({operation = .Pull, records = {r}, selector = &s, ctx = &c, format = f}, a)
		testing.expect_value(t, err.text, "")
		if !testing.expect_value(t, len(p.actions), 1) do continue
		pin := &p.actions[0].pin
		testing.expect(t, p.actions[0].pinned && pin.id == r.id && pin.name == r.name && pin.revision == r.revision)
		testing.expect(t, pin.value_sha256 == model.sha256_hex(r.value))
		want_note := model.sha256_hex(r.metadata) if f.has_metadata else model.Digest{}
		testing.expect(t, pin.metadata_sha256 == want_note)
		testing.expect(t, !strings.contains(serialize_plan(&p, f, a), r.value))
		pin.metadata_sha256 = {} if f.has_metadata else model.sha256_hex("unexpected")
		_ = model.finish_plan(&p, f, a)
		testing.expect(t, strings.has_suffix(model.check_plan(&p, f, a).text, "has invalid content hashes"))
	}
}

@(test)
check_pin_rejects_revision_and_membership_changes :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	f := &format.FORMAT
	c := context_for(f, a)
	r := record_for(t, c, f, "PIN_KEY", "remote", a)
	rows, err := f.observe(&c, {r}, a)
	testing.expect_value(t, err.text, "")
	if !testing.expect_value(t, len(rows), 1) do return
	pin := &rows[0].pin
	testing.expect_value(t, f.check_pin(pin, &r, a).text, "")
	r.revision = "changed"
	testing.expect_value(t, f.check_pin(pin, &r, a).text, `pinned precondition changed for secret "s1"`)
	r.revision = "r1"
	attrs := [?]model.Attribute{{format.PROJECT, "foreign"}, {format.ORGANIZATION, ORG}}
	r.attributes = attrs[:]
	testing.expect_value(t, f.check_pin(pin, &r, a).text, `pinned precondition changed for secret "s1"`)
	testing.expect(t, !f.in_boundary(&c, &r))
}

@(test)
TestPreconditionForSecretPinsObservedOrganizationWhenUnconfigured :: proc(t: ^testing.T) {
	pin_organization_case(t, "")
}

@(test)
TestPreconditionForSecretPinsConfiguredOrganizationVerbatim :: proc(t: ^testing.T) {
	pin_organization_case(t, "fixture-org")
}

pin_organization_case :: proc(t: ^testing.T, org: string) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	f := &format.FORMAT
	c := context_for(f, a, org)
	provider := context_for(f, a, "fixture-org")
	r := record_for(t, provider, f, "PIN_KEY", "remote", a)
	rows, err := f.observe(&c, {r}, a)
	testing.expect_value(t, err.text, "")
	if testing.expect_value(t, len(rows), 1) {
		testing.expect_value(t, model.attribute(rows[0].pin.boundary.attributes, format.ORGANIZATION), "fixture-org")
		testing.expect_value(t, f.check_pin(&rows[0].pin, &r, a).text, "")
	}
}

@(test)
TestInferSyncPlanContextCoalescesEmptyAndNonEmptyOrganization :: proc(t: ^testing.T) {
	infer_context_case(t, "", "")
}

@(test)
TestInferSyncPlanContextTwoDifferentNonEmptyOrganizationsStillErrors :: proc(t: ^testing.T) {
	infer_context_case(t, "other-org", "format-2 state contains more than one provider context")
}

infer_context_case :: proc(t: ^testing.T, second_org, expected: string) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	one := context_for(&format.FORMAT, a, "fixture-org")
	two := context_for(&format.FORMAT, a, second_org)
	first := record_change(baseline_for(one, "ONE"))
	second := record_change(baseline_for(two, "TWO"))
	s := opened(t, saved(t, nil, &model.Edit{changes = {first, second}}, a), a)
	c, err := format.infer_context(nil, nil, &s, a)
	testing.expect_value(t, err.text, expected)
	if expected == "" do testing.expect_value(t, model.attribute(c.boundary.attributes, format.ORGANIZATION), "fixture-org")
}

@(test)
survey_pins_malformed_and_duplicate_targets :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	c := context_for(&format.FORMAT, a, "")
	provider := context_for(&format.FORMAT, a, "fixture-org")
	first := record_for(t, provider, &format.FORMAT, "KEY1", "remote-1", a)
	second := first
	second.id = "s2"
	malformed := record_for(t, provider, &format.FORMAT, "KEY2", "remote-2", a, id = "s3")
	malformed.metadata = "broken"
	rows, err := format.survey(&c, {first, second, malformed}, a)
	testing.expect_value(t, err.text, "")
	if !testing.expect_value(t, len(rows), 3) do return
	testing.expect(t, rows[0].what == .Duplicate && rows[1].what == .Duplicate && rows[2].what == .Malformed)
	testing.expect(t, rows[2].id == {} && rows[2].identity == {})
	for &row in rows {
		testing.expect_value(t, model.attribute(row.pin.boundary.attributes, format.ORGANIZATION), "fixture-org")
		testing.expect_value(t, format.check_prune_pin(&row.pin, true, row.record, a).text, "")
	}
	malformed.value = "changed"
	testing.expect_value(t, format.check_prune_pin(&rows[2].pin, true, &malformed, a).text, `pinned prune precondition changed for secret "s3"`)
}
