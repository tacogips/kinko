package parity_sync_plan

import "core:mem/virtual"
import "core:strings"
import "core:testing"
import "../../../src/bws/format"
import "../../../src/fault"
import "../../../src/sync"
import "../../../src/sync/model"
import peer "../../fixture/sync_plan"

@(test)
TestBuildSyncPlanV2OwnershipProofRequiresExactRevision :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	f := &format.FORMAT
	c := context_for(f, a)
	r := record_for(t, c, f, "KEY", "fixture-proof", a)
	id := id_for(c, "KEY")
	d := model.entry_id(id)
	s, _ := sync.make_selector({}, a)
	revisions := [?]string{"r1", "older-revision"}
	for revision in revisions {
		stored := owner_state(t, id, model.digest_text(&d), revision, a)
		p, err := sync.build_plan({operation = .Prune, records = {r}, stored = &stored, selector = &s, ctx = &c, format = f}, a)
		testing.expect_value(t, err.text, "")
		if testing.expect_value(t, len(p.actions), 1) do testing.expect_value(t, p.actions[0].remote_delete_allowed, revision == "r1")
	}
}

@(test)
TestBuildSyncPlanV2RejectsOwnershipAcrossPinnedBoundary :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	f := &format.FORMAT
	c := context_for(f, a)
	r := record_for(t, c, f, "KEY", "fixture-proof", a)
	id := id_for(c, "KEY")
	id.realm = "foreign"
	d := model.entry_id(id)
	s, _ := sync.make_selector({}, a)
	stored := owner_state(t, id, model.digest_text(&d), "r1", a)
	_, err := sync.build_plan({operation = .Prune, records = {r}, stored = &stored, selector = &s, ctx = &c, format = f}, a)
	testing.expect(t, strings.contains(err.text, "crosses the pinned provider boundary"))
}

@(test)
TestBuildSyncPlanV2SelectorFenceAndEmptyMutation :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	formats := [?]^model.Format{&format.FORMAT, &peer.PEER_FORMAT}
	for f in formats {
		c := context_for(f, a)
		locals := [?]sync.Local{{{shared = true}, "ONE", "a"}, {{shared = true}, "TWO", "b"}}
		selected, _ := sync.make_selector({include_keys = {"ONE"}}, a)
		in_ := sync.Plan_Input{operation = .Push, local = locals[:], selector = &selected, ctx = &c, format = f}
		p, err := sync.build_plan(in_, a)
		testing.expect_value(t, err.text, "")
		if testing.expect_value(t, len(p.actions), 1) do testing.expect_value(t, p.actions[0].identity.key, "ONE")
		empty, _ := sync.make_selector({exclude_keys = {"glob:*"}}, a)
		in_.selector = &empty
		_, err = sync.build_plan(in_, a)
		testing.expect_value(t, err.kind, fault.Kind.Empty_Selection)
	}
}

@(test)
TestCapabilitiesForPlannedActionSeparatesDeleteFromValueMutation :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	c := context_for(&format.FORMAT, a)
	p := hand_plan(.Pull, c, &format.FORMAT, .Conflict, true, true, true, a)
	id := model.digest_text(&p.actions[0].entry_id)
	testing.expect_value(t, sync.resolve_conflicts(&p, &format.FORMAT, .Fail, {{id, .Delete_Remote}}, false, a).text, "")
	testing.expect(t, p.actions[0].needs == {.Delete})
	p = hand_plan(.Pull, c, &format.FORMAT, .Conflict, true, true, true, a)
	testing.expect_value(t, sync.resolve_conflicts(&p, &format.FORMAT, .Local, nil, false, a).text, "")
	testing.expect(t, p.actions[0].needs == {.Read, .Write})
	testing.expect(t, p.actions[0].intended_name != "" && p.actions[0].intended_metadata_sha256 != {} && p.actions[0].intended_value_sha256 != {})
}
