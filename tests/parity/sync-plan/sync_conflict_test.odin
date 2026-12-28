package parity_sync_plan

import "core:mem/virtual"
import "core:strings"
import "core:testing"
import "../../../src/bws/format"
import "../../../src/fault"
import "../../../src/sync"
import "../../../src/sync/kernel"
import "../../../src/sync/model"
import peer "../../fixture/sync_plan"

@(test)
parse_conflict_policy_accepts_default_and_supported_values :: proc(t: ^testing.T) {
	cases := [?]struct {input: string, want: sync.Conflict_Policy}{
		{"", .Fail}, {"fail", .Fail}, {"local", .Local}, {"remote", .Remote}, {"skip", .Skip},
	}
	for tc in cases {
		policy, err := sync.parse_conflict_policy(tc.input, context.allocator)
		defer fault.destroy(&err)
		testing.expect_value(t, err.kind, fault.Kind.None)
		testing.expect_value(t, policy, tc.want)
	}
	_, err := sync.parse_conflict_policy("LOCAL", context.allocator)
	defer fault.destroy(&err)
	testing.expect_value(t, err.code, fault.EXIT_FAILURE)
	testing.expect_value(t, err.text, `unsupported conflict policy "LOCAL"`)
}

@(test)
parse_resolution_requires_a_supported_value :: proc(t: ^testing.T) {
	cases := [?]struct {input: string, want: kernel.Resolution}{
		{"local", .Local}, {"remote", .Remote}, {"delete-local", .Delete_Local},
		{"delete-remote", .Delete_Remote}, {"skip", .Skip},
	}
	for tc in cases {
		resolution, err := sync.parse_resolution(tc.input, context.allocator)
		defer fault.destroy(&err)
		testing.expect_value(t, err.kind, fault.Kind.None)
		testing.expect_value(t, resolution, tc.want)
	}
	_, err := sync.parse_resolution("", context.allocator)
	defer fault.destroy(&err)
	testing.expect_value(t, err.code, fault.EXIT_FAILURE)
	testing.expect_value(t, err.text, `unsupported conflict resolution ""`)
}

@(test)
TestApplySyncConflictRulesValidationAndDirection :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	rows := [?]struct {
		op: model.Operation, policy: sync.Conflict_Policy, explicit: kernel.Resolution, force, unmatched: bool,
		want: kernel.Kind, effect: kernel.Effect, error: string,
	}{
		{.Push, .Fail, .None, true, false, .Update, .Write_Remote, ""},
		{.Pull, .Fail, .None, true, false, .Update, .Write_Local, ""},
		{.Push, .Fail, .Skip, false, false, .Ignore, .None, ""},
		{.Push, .Local, .None, true, false, .Conflict, .None, "cannot be combined"},
		{.Push, .Fail, .Skip, false, true, .Conflict, .None, "matches no"},
		{.Push, .Remote, .None, false, false, .Update, .Write_Local, ""},
		{.Pull, .Local, .None, false, false, .Update, .Write_Remote, ""},
	}
	formats := [?]^model.Format{&format.FORMAT, &peer.PEER_FORMAT}
	for f in formats {
		c := context_for(f, a)
		for tc in rows {
			p := hand_plan(tc.op, c, f, .Conflict, true, true, true, a)
			before := p.digest
			rules: []sync.Rule
			store: [1]sync.Rule
			if tc.explicit != .None {
				store[0] = {model.digest_text(&p.actions[0].entry_id), tc.explicit}
				if tc.unmatched do store[0].entry_id = "other"
				rules = store[:]
			}
			err := sync.resolve_conflicts(&p, f, tc.policy, rules, tc.force, a)
			if tc.error != "" {
				testing.expect(t, strings.contains(err.text, tc.error))
				testing.expect(t, p.digest == before)
				continue
			}
			testing.expect_value(t, err.text, "")
			testing.expect_value(t, p.actions[0].kind, tc.want)
			testing.expect_value(t, kernel.effect(model.target_side(tc.op), tc.want, p.actions[0].resolution), tc.effect)
			testing.expect_value(t, model.check_plan(&p, f, a).text, "")
		}
	}
}

@(test)
TestApplySyncConflictRulesRejectsAbsentSideDeletion :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	f := &format.FORMAT
	c := context_for(f, a)
	sides := [?]kernel.Resolution{.Delete_Local, .Delete_Remote}
	for by in sides {
		p := hand_plan(.Push, c, f, .Conflict, by != .Delete_Local, by != .Delete_Remote, true, a)
		before := p.digest
		err := sync.resolve_conflicts(&p, f, .Fail, {{model.digest_text(&p.actions[0].entry_id), by}}, false, a)
		testing.expect(t, strings.contains(err.text, "absent") && p.digest == before)
	}
}
