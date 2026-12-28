package parity_sync_plan

import "core:mem"
import "core:mem/virtual"
import "core:strings"
import "core:testing"
import "../../../src/bws/format"
import "../../../src/fault"
import "../../../src/sync"
import "../../../src/sync/model"
import peer "../../fixture/sync_plan"

@(test)
mapped_pull_rejects_local_and_remote_aliases :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	root, path, physical := "/work", "/work/demo", "local:/work/demo"
	when ODIN_OS == .Windows {
		root, path, physical = `\??\c:\work`, `\??\c:\work\demo`, `local:\??\c:\work\demo`
	}
	logical :: "logical:work/demo"
	maps := [1]model.Path_Map{{"work", root}}
	formats := [?]^model.Format{&format.FORMAT, &peer.PEER_FORMAT}
	all, _ := sync.make_selector({}, a)
	physical_only, _ := sync.make_selector({include_paths = {physical}, shared = "exclude"}, a)
	other_key, _ := sync.make_selector({include_keys = {"OTHER"}}, a)
	selectors := [?]^sync.Selector{&all, &physical_only}
	for f in formats {
		c := context_for(f, a)
		c.path_maps = maps[:]
		local := sync.Local{{profile = "p", path = path}, "X", "local"}
		r := record_for(t, c, f, "X", "remote", a, profile = "p", path = physical)
		in_ := sync.Plan_Input{operation = .Pull, local = {local}, records = {r}, selector = &all, ctx = &c, format = f}
		for s in selectors {
			in_.selector = s
			plan, err := sync.build_plan(in_, a)
			testing.expect(t, strings.contains(err.text, "map to the same local destination"))
			testing.expect(t, len(plan.actions) == 0 && plan.digest == {})
		}

		portable := record_for(t, c, f, "X", "remote", a, id = "s2", profile = "p", path = logical)
		in_.local, in_.records, in_.selector = nil, {r, portable}, &all
		_, err := sync.build_plan(in_, a)
		testing.expect(t, strings.contains(err.text, "map to the same local destination"))
		in_.records = {portable, r}
		_, swapped := sync.build_plan(in_, a)
		testing.expect_value(t, swapped.text, err.text)

		// Both aliases are outside the selection for the other key.
		in_.local = {{{shared = true}, "OTHER", "local"}}
		in_.selector = &other_key
		plan, selected_err := sync.build_plan(in_, a)
		testing.expect_value(t, selected_err.text, "")
		if testing.expect_value(t, len(plan.actions), 1) do testing.expect_value(t, plan.actions[0].identity.key, "OTHER")

		// A physical record for a different profile has its own destination.
		other_profile := record_for(t, c, f, "X", "remote", a, profile = "q", path = physical)
		in_.local, in_.records, in_.selector = {local}, {other_profile}, &all
		plan, err = sync.build_plan(in_, a)
		testing.expect_value(t, err.text, "")
		if testing.expect_value(t, len(plan.actions), 2) {
			for action in plan.actions {
				if action.identity.profile == "q" {
					testing.expect(t, action.kind == .Create && action.identity.path == physical)
				} else {
					testing.expect(t, action.kind == .Ignore && action.identity.path == logical)
				}
			}
		}
	}
}

@(test)
mapped_pull_checks_stored_destinations :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	root, path, physical := "/work", "/work/demo", "local:/work/demo"
	when ODIN_OS == .Windows {
		root, path, physical = `\??\c:\work`, `\??\c:\work\demo`, `local:\??\c:\work\demo`
	}
	f := &format.FORMAT
	c := context_for(f, a)
	c.path_maps = {{"work", root}}
	logical :: "logical:work/demo"
	s, _ := sync.make_selector({}, a)
	local := sync.Local{{profile = "p", path = path}, "X", "fixture-secret"}
	portable := record_for(t, c, f, "X", local.value, a, profile = "p", path = logical)
	in_ := sync.Plan_Input{operation = .Pull, local = {local}, records = {portable}, selector = &s, ctx = &c, format = f}
	base := baseline_for(c, "X", physical)
	with_base := opened(t, saved(t, nil, &model.Edit{ctx = &c, changes = {record_change(base, true)}}, a), a)
	owner_only := opened(t, saved(t, &with_base, &model.Edit{ctx = &c, changes = {{id = base.id, what = .Drop}}}, a), a)
	states := [?]model.Stored{with_base, owner_only}
	for &stored in states {
		in_.stored = &stored
		_, err := sync.build_plan(in_, a)
		testing.expect(t, strings.contains(err.text, "map to the same local destination"))
	}

	// A baseline that uses the selected logical identity is merged as usual.
	base = baseline_for(c, "X", logical, path)
	stored := opened(t, saved(t, nil, &model.Edit{ctx = &c, changes = {record_change(base, true)}}, a), a)
	in_.stored = &stored
	plan, err := sync.build_plan(in_, a)
	testing.expect_value(t, err.text, "")
	if testing.expect_value(t, len(plan.actions), 1) {
		action := plan.actions[0]
		testing.expect(t, action.kind == .Unchanged && action.baseline && action.remote_delete_allowed)
		testing.expect(t, action.entry_id == base.id && action.identity == base.identity)
	}
}

read_state_calls: int

counting_read_state :: proc(s: ^model.Stored, c: ^model.Context, a: mem.Allocator) -> (model.State, fault.Error) {
	read_state_calls += 1
	return format.read_state(s, c, a)
}

@(test)
online_status_and_decoded_plan_read_state_once :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	f := format.FORMAT
	f.read_state = counting_read_state
	c := context_for(&f, a)
	s, _ := sync.make_selector({}, a)
	r := record_for(t, c, &f, "X", "fixture-secret", a)
	base := baseline_for(c, "X")
	legacy := legacy_state(t, c, "X", "fixture-secret", "r1", a)
	current := opened(t, saved(t, nil, &model.Edit{ctx = &c, changes = {record_change(base, true)}}, a), a)
	states := [?]model.Stored{legacy, current}
	for &stored in states {
		in_ := sync.Plan_Input{
			operation = .Reconcile, local = {{{shared = true}, "X", "edited"}}, records = {r},
			stored = &stored, selector = &s, ctx = &c, format = &f,
		}
		read_state_calls = 0
		status, err := sync.build_status({plan = in_, online = true, has_records = true}, a)
		testing.expect_value(t, err.text, "")
		testing.expect_value(t, read_state_calls, 1)
		testing.expect(t, status.online && status.provider_identity == c.boundary.identity && status.selector_digest == s.digest)
		testing.expect_value(t, status.baseline_health, "healthy")
		testing.expect_value(t, status.checkpoint_health, "absent")
		if testing.expect_value(t, len(status.formats), 1) do testing.expect_value(t, status.formats[0], stored.format)
		if testing.expect_value(t, len(status.drift), 1) do testing.expect_value(t, status.drift[0], sync.Item{action = "update", scope = "shared", key = "X"})

		read_state_calls = 0
		expected, plan_err := sync.build_plan(in_, a)
		testing.expect_value(t, plan_err.text, "")
		testing.expect_value(t, read_state_calls, 1)
		read_state_calls = 0
		state, state_err := f.read_state(&stored, &c, a)
		testing.expect_value(t, state_err.text, "")
		actual, reuse_err := sync.build_plan_from_state(in_, &state, a)
		testing.expect_value(t, reuse_err.text, "")
		testing.expect_value(t, read_state_calls, 1)
		testing.expect_value(t, serialize_plan(&actual, &f, a), serialize_plan(&expected, &f, a))
	}
}
