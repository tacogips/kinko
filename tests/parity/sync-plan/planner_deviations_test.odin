#+test
package parity_sync_plan

import "core:fmt"
import "core:mem/virtual"
import "core:strings"
import "core:testing"
import "../../../src/bws/format"
import "../../../src/fault"
import "../../../src/sync"
import "../../../src/sync/model"

@(test)
TestPlannerMapErrorsAndOfflineProviderUseFirstStoredKey :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	ctx := context_for(&format.FORMAT, a)
	first, last := baseline_for(ctx, "ONE"), baseline_for(ctx, "TWO")
	first.identity.provider, last.identity.provider = "ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff", PROVIDER
	first.id, last.id = model.entry_id(first.identity), model.entry_id(last.identity)
	if model.digest_less(last.id, first.id) do first, last = last, first
	first.boundary.identity, last.boundary.identity = first.identity.provider, last.identity.provider
	left := saved(t, nil, &model.Edit{changes = {record_change(first)}}, a)
	right := saved(t, nil, &model.Edit{changes = {record_change(last)}}, a)
	left_state, right_state := opened(t, left, a), opened(t, right, a)
	left_key, right_key := model.digest_text(&first.id), model.digest_text(&last.id)
	left_entry := model.json_get(model.json_get(left_state.doc.root, "entries"), left_key).raw
	right_entry := model.json_get(model.json_get(right_state.doc.root, "entries"), right_key).raw
	reversed := fmt.aprintf(`{{"format":2,"entries":{{%q:%s,%q:%s}}}}`, right_key, right_entry, left_key, left_entry, allocator = a)
	stored := opened(t, reversed, a)
	selector, sel_err := sync.make_selector({}, a)
	if !testing.expect_value(t, sel_err.kind, fault.Kind.None) do return
	status, err := sync.build_status({plan = {stored = &stored, format = &format.FORMAT, selector = &selector}}, a)
	testing.expect_value(t, err.text, "")
	testing.expect_value(t, status.provider_identity, first.boundary.identity)

	broken := opened(t, `{"format":2,"entries":{"z":null,"a":null}}`, a)
	_, err = sync.build_status({plan = {stored = &broken, format = &format.FORMAT, selector = &selector}}, a)
	testing.expect_value(t, err.text, `decode BWS sync state entry "a": unsupported schema ""`)
}

@(test)
TestPlannerRefusesStateMemberWithWrongIdentity :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	f := &format.FORMAT
	ctx := context_for(f, a)
	base := baseline_for(ctx, "ONE")
	raw := saved(t, nil, &model.Edit{changes = {record_change(base)}}, a)
	wrong := model.sha256_hex("another member name")
	tampered, replaced := strings.replace_all(raw, model.digest_text(&base.id), model.digest_text(&wrong), a)
	if !testing.expect(t, replaced) do return
	stored := opened(t, tampered, a)
	selector, sel_err := sync.make_selector({}, a)
	if !testing.expect_value(t, sel_err.kind, fault.Kind.None) do return
	plan, err := sync.build_plan({.Push, {{{shared = true}, "ONE", "fixture-local"}}, nil, &stored, &selector, &ctx, f}, a)
	testing.expect_value(t, err.kind, fault.Kind.Sync_State_Invalid)
	testing.expect_value(t, err.text, fmt.aprintf("entry %q has an invalid entry identity", model.digest_text(&wrong), allocator = a))
	testing.expect_value(t, len(plan.actions), 0)
}

@(test)
TestPlannerRefusesRelativePathsAtAllThreeInputs :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	f := &format.FORMAT
	ctx := context_for(f, a)
	selector, sel_err := sync.make_selector({}, a)
	if !testing.expect_value(t, sel_err.kind, fault.Kind.None) do return
	_, err := sync.build_plan({.Push, {{{profile = "p", path = "relative"}, "ONE", "fixture-local"}}, nil, nil, &selector, &ctx, f}, a)
	testing.expect_value(t, err.text, `local entry 0: path identity is invalid: path selector "local:relative" is invalid: path must be absolute`)
	_, err = format.parse_note(`{"kinko_sync_format":1,"machine_id":"0123456789abcdef","profile":"p","scope":"path","path":"relative","key":"ONE"}`, a)
	testing.expect_value(t, err.text, "BWS note scope is invalid: path must be absolute")
	stored := opened(t, `{"format":1,"machine_id":"0123456789abcdef","project_id":"project","entries":{"record":{"name":"record","secret_id":"s","revision_date":"r","value_sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","scope":"path","profile":"p","path":"relative","key":"ONE"}}}`, a)
	_, err = format.read_state(&stored, &ctx, a)
	testing.expect_value(t, err.text, `validate legacy BWS sync state: entry "record": scope is invalid: path must be absolute`)
}

@(test)
TestPlannerDecodesCheckpointDiscriminantsAndDigestsFailClosed :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	f := &format.FORMAT
	ctx := context_for(f, a)
	plan := hand_plan(.Push, ctx, f, .Create, true, false, false, a)
	plan.actions[0].resolution = .Local
	plan.actions[0].needs = {.Read}
	_ = model.finish_plan(&plan, f, a)
	checkpoint := model.Checkpoint{operation = .Push, provider_identity = plan.provider_identity, selector_digest = plan.selector_digest,
		plan_digest = plan.digest, actions = plan.actions}
	valid := saved(t, nil, &model.Edit{checkpoint = &checkpoint}, a)
	ok := opened(t, valid, a)
	state, err := format.read_state(&ok, nil, a)
	if !testing.expect_value(t, err.text, "") do return
	testing.expect(t, state.checkpoint != nil)
	cases := [?]struct{from, to, error: string}{
		{`"kind":0`, `"kind":99`, "unsupported sync checkpoint action kind 99"},
		{`"operation":"push"`, `"operation":"future"`, `unsupported sync operation "future"`},
		{`["read"]`, `["future"]`, `unsupported sync checkpoint capability "future"`},
		{`"resolution":"local"`, `"resolution":"future"`, `unsupported conflict resolution "future"`},
		{model.digest_text(&plan.actions[0].id), "wrong-action-digest", "sync checkpoint contains an invalid action id"},
		{model.digest_text(&plan.actions[0].entry_id), "wrong-entry-digest", "sync checkpoint contains an invalid digest"},
	}
	for tc in cases {
		if !testing.expect_value(t, strings.count(valid, tc.from), 1) do continue
		raw, replaced := strings.replace_all(valid, tc.from, tc.to, a)
		if !testing.expect(t, replaced) do continue
		stored := opened(t, raw, a)
		rejected, decode_err := format.read_state(&stored, nil, a)
		testing.expect_value(t, decode_err.kind, fault.Kind.Sync_State_Invalid)
		testing.expect_value(t, decode_err.text, fmt.aprintf("decode BWS sync checkpoint: %s", tc.error, allocator = a))
		testing.expect(t, rejected.checkpoint == nil)
	}
}

@(test)
TestPlannerPoliciesRehashButExecutionValidationRejectsTampering :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	f := &format.FORMAT
	ctx := context_for(f, a)
	for change_action in ([2]bool{true, false}) {
		for conflict in ([2]bool{true, false}) {
			p := hand_plan(.Push, ctx, f, .Conflict if conflict else .Unchanged, true, true, false, a)
			testing.expect_value(t, model.check_plan(&p, f, a).text, "")
			if change_action {
				p.actions[0].reason = "tampered action"
			} else {
				p.digest = model.sha256_hex("tampered plan digest")
			}
			err := model.check_plan(&p, f, a)
			prefix := "sync action digest does not match its contents" if change_action else "sync plan digest does not match its contents"
			testing.expect(t, strings.has_prefix(err.text, prefix))
			if conflict {
				err = sync.resolve_conflicts(&p, f, .Skip, nil, false, a)
			} else {
				err = sync.limit_deletions(&p, f, .Keep, false, a)
			}
			testing.expect_value(t, err.text, "")
			testing.expect_value(t, model.check_plan(&p, f, a).text, "")
		}
	}
}

@(test)
TestPlannerRequiresValuePinForEveryRemoteWrite :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	f := &format.FORMAT
	ctx := context_for(f, a)
	for op in ([2]model.Operation{.Push, .Pull}) {
		p := hand_plan(op, ctx, f, .Conflict, true, true, false, a)
		err := sync.resolve_conflicts(&p, f, .Local, nil, false, a)
		if !testing.expect_value(t, err.text, "") do return
		testing.expect_value(t, model.check_plan(&p, f, a).text, "")
		p.actions[0].intended_value_sha256 = {}
		_ = model.finish_plan(&p, f, a)
		err = model.check_plan(&p, f, a)
		testing.expect_value(t, err.text, fmt.aprintf("action %s has invalid intended remote content pins",
			model.digest_text(&p.actions[0].id), allocator = a))
	}
}

@(test)
TestPlannerLegacyStatusPreservesValidationPrefix :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	stored := opened(t, `{"format":1,"machine_id":"0123456789abcdef","project_id":"project","entries":{"broken":{"name":"broken"}}}`, a)
	selector, sel_err := sync.make_selector({}, a)
	if !testing.expect_value(t, sel_err.kind, fault.Kind.None) do return
	_, err := sync.build_status({plan = {stored = &stored, format = &format.FORMAT, selector = &selector}}, a)
	testing.expect_value(t, err.kind, fault.Kind.Sync_State_Invalid)
	testing.expect_value(t, err.text, `validate legacy BWS sync state: entry "broken": secret_id is required`)
}

@(test)
TestPlannerOnlineStatusUsesCurrentMapForStoredLogicalIdentity :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	f := &format.FORMAT
	ctx := context_for(f, a)
	maps := [1]model.Path_Map{{"work", "/fixture/current"}}
	ctx.path_maps = maps[:]
	base := baseline_for(ctx, "KEY", "logical:work/tools", "/fixture/old/tools")
	base.value_sha256 = model.sha256_hex("fixture-equal")
	blob := saved(t, nil, &model.Edit{ctx = &ctx, changes = {record_change(base, true)}}, a)
	stored := opened(t, blob, a)
	record := record_for(t, ctx, f, "KEY", "fixture-equal", a, profile = "p", path = base.identity.path)
	selector, sel_err := sync.make_selector({}, a)
	if !testing.expect_value(t, sel_err.kind, fault.Kind.None) do return
	in_ := sync.Status_Input{
		plan = {.Reconcile, {{{profile = "p", path = "/fixture/current/tools"}, "KEY", "fixture-equal"}}, {record}, &stored, &selector, &ctx, f},
		online = true, has_records = true, path_maps = maps[:],
	}
	status, err := sync.build_status(in_, a)
	testing.expect_value(t, err.text, "")
	testing.expect_value(t, len(status.drift), 0)
	testing.expect_value(t, status.baseline_health, "healthy")
	other := [1]model.Path_Map{{"other", "/fixture/current"}}
	ctx.path_maps, in_.path_maps = other[:], other[:]
	_, err = sync.build_status(in_, a)
	testing.expect_value(t, err.text, `logical path anchor "work" is not mapped`)
	ctx.path_maps, in_.path_maps = nil, nil
	// The last recorded local path cannot substitute for an active mapping.
	// Use an empty provider listing to also exercise a state-only identity.
	in_.plan.records, in_.plan.local = nil, nil
	_, err = sync.build_status(in_, a)
	testing.expect_value(t, err.text, "logical sync path has no materialization mapping")
	in_.online = false
	status, err = sync.build_status(in_, a)
	testing.expect_value(t, err.text, "")
	testing.expect_value(t, status.baseline_health, "healthy")
	keys := [1]string{model.digest_text(&base.id)}
	reset, reset_err := f.forget(&stored, keys[:], false, a)
	testing.expect_value(t, reset_err.text, "")
	after := opened(t, reset, a)
	testing.expect_value(t, model.json_get(after.doc.root, "entries").raw, "{}")
	testing.expect_value(t, model.json_get(after.doc.root, "ownership").raw, model.json_get(stored.doc.root, "ownership").raw)
}
