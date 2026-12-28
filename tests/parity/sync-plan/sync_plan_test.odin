package parity_sync_plan

import "core:mem/virtual"
import "core:strings"
import "core:testing"
import "../../../src/bws/format"
import "../../../src/sync"
import "../../../src/sync/kernel"
import "../../../src/sync/model"

@(test)
TestBuildPushPlanDecisionTable :: proc(t: ^testing.T) {
	rows := [?]Decision_Case{
		{"local", "", false, false, .Create, .Create}, {"local", "", true, false, .Conflict, .Create},
		{"equal", "equal", false, false, .Adopt, .Adopt}, {"equal", "equal", true, false, .Adopt, .Adopt},
		{"base", "base", true, true, .Unchanged, .Unchanged}, {"local", "remote", false, false, .Conflict, .Update},
		{"local", "remote", true, true, .Update, .Update}, {"local", "remote", true, false, .Conflict, .Update},
		{"", "remote", true, true, .Delete, .Delete}, {"", "remote", true, false, .Conflict, .Delete},
		{"", "remote", false, false, .Ignore, .Ignore}, {"", "", true, false, .Unchanged, .Unchanged},
	}
	decision_table(t, .Push, rows[:])
}

@(test)
TestBuildPullPlanDecisionTable :: proc(t: ^testing.T) {
	rows := [?]Decision_Case{
		{"", "remote", false, false, .Create, .Create}, {"", "remote", true, false, .Conflict, .Create},
		{"equal", "equal", false, false, .Adopt, .Adopt}, {"equal", "equal", true, false, .Adopt, .Adopt},
		{"base", "base", true, true, .Unchanged, .Unchanged}, {"local", "remote", false, false, .Conflict, .Update},
		{"base", "remote", true, false, .Update, .Update}, {"local", "remote", true, false, .Conflict, .Update},
		{"base", "", true, false, .Delete, .Delete}, {"local", "", true, false, .Conflict, .Delete},
		{"local", "", false, false, .Ignore, .Ignore}, {"", "", true, false, .Unchanged, .Unchanged},
	}
	decision_table(t, .Pull, rows[:])
}

@(test)
TestBuildPlansRemoteValidationAndReservedKey :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	f := &format.FORMAT
	c := context_for(f, a)
	regular := record_for(t, c, f, "REGULAR", "fixture-1", a)
	reserved := record_for(t, c, f, sync.RESERVED_KEY, "fixture-token", a)
	malformed := regular
	malformed.metadata = "bad note"
	_, err := f.observe(&c, {malformed}, a)
	testing.expect_value(t, err.text, "malformed metadata on machine-owned BWS secret ids: s1")
	other := regular
	other.name = "fedcba9876543210_deadbeef_REGULAR"
	duplicates := [?]model.Record{regular, other, reserved}
	for dupe in duplicates {
		_, err = f.observe(&c, {regular, dupe}, a)
		testing.expect_value(t, err.text, "Duplicate BWS secret ids: s1.")
	}
	new_id := reserved
	new_id.id = "s2"
	_, err = f.observe(&c, {reserved, new_id}, a)
	testing.expect(t, strings.contains(err.text, "duplicate machine-owned"))
	s, _ := sync.make_selector({}, a)
	p, selected_err := sync.build_plan({
		operation = .Pull, records = {reserved, {id = "s2", name = other.name, attributes = other.attributes}},
		local = {{{shared = true}, "LOCAL", "fixture-local"}}, ctx = &c, selector = &s, format = f,
	}, a)
	testing.expect_value(t, selected_err.text, "")
	if testing.expect_value(t, len(p.actions), 1) do testing.expect_value(t, p.actions[0].identity.key, "LOCAL")
}

@(test)
TestBuildPlansRejectDuplicateNormalizedLocalNames :: proc(t: ^testing.T) {
	when ODIN_OS != .Windows {
		arena: virtual.Arena
		a := arena_for(t, &arena)
		defer virtual.arena_destroy(&arena)
		c := context_for(&format.FORMAT, a)
		s, _ := sync.make_selector({}, a)
		local := [?]sync.Local{{{profile = "p", path = "/fixture"}, "ONE", "one"}, {{profile = "p", path = "/fixture/"}, "ONE", "two"}}
		ops := [?]model.Operation{.Push, .Pull}
		for op in ops {
			_, err := sync.build_plan({operation = op, local = local[:], ctx = &c, selector = &s, format = &format.FORMAT}, a)
			testing.expect(t, strings.has_prefix(err.text, "duplicate local sync identity "))
		}
	}
}

@(test)
TestBuildPlansRejectRemoteScopeHashCollision :: proc(t: ^testing.T) {
	when ODIN_OS != .Windows {
		arena: virtual.Arena
		a := arena_for(t, &arena)
		defer virtual.arena_destroy(&arena)
		scopes := [?]model.Scope{{shared = true}, {profile = "path", path = "/fixture"}}
		err := format.check_scopes_with_hash(scopes[:], a, fake_scope_hash)
		testing.expect(t, err.code == 11 && strings.contains(err.text, "Scope hash collision"))
	}
}

Decision_Case :: struct { local, remote: string, baseline, same_rev: bool, want, forced: kernel.Kind }

decision_table :: proc(t: ^testing.T, op: model.Operation, cases: []Decision_Case) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	f := &format.FORMAT
	c := context_for(f, a)
	s, _ := sync.make_selector({}, a)
	with_state := legacy_state(t, c, "TEST_KEY", "base", "r1", a)
	for tc in cases {
		locals := [1]sync.Local{{{shared = true}, "TEST_KEY", tc.local}}
		remote := [1]model.Record{record_for(t, c, f, "TEST_KEY", tc.remote, a, rev = "r1" if tc.same_rev else "r2")}
		p, err := sync.build_plan({
			operation = op, local = locals[:int(tc.local != "")], records = remote[:int(tc.remote != "")],
			stored = &with_state if tc.baseline else nil, selector = &s, ctx = &c, format = f,
		}, a)
		if !testing.expectf(t, err.kind == .None && len(p.actions) == 1, "%v failed: %v", tc, err.text) do continue
		testing.expect_value(t, p.actions[0].kind, tc.want)
		testing.expect_value(t, model.check_plan(&p, f, a).text, "")
		if tc.want == .Conflict {
			testing.expect_value(t, sync.resolve_conflicts(&p, f, .Fail, nil, true, a).text, "")
			testing.expect_value(t, p.actions[0].kind, tc.forced)
			testing.expect_value(t, model.check_plan(&p, f, a).text, "")
		}
	}
}
