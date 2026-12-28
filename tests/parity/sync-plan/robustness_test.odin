package parity_sync_plan

import "core:mem"
import "core:mem/virtual"
import "core:strings"
import "core:testing"
import "../../../src/bws/format"
import "../../../src/fault"
import "../../../src/gostd"
import "../../../src/sync"
import "../../../src/sync/kernel"
import "../../../src/sync/model"
import peer "../../fixture/sync_plan"

@(test)
offline_status_ignores_path_maps_and_online_requires_a_listing :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	f := &format.FORMAT
	c := context_for(f, a)
	workspace, mapped, outside := "/fixture/work", "/fixture/work/<item>", "/outside"
	when ODIN_OS == .Windows {
		workspace, mapped, outside = `\??\c:\fixture\work`, `\??\c:\fixture\work\<item>`, `\??\c:\outside`
	}
	maps := [1]model.Path_Map{{"work", workspace}}
	c.path_maps = maps[:]
	s, _ := sync.make_selector({}, a)
	in_ := sync.Status_Input{
		plan = {selector = &s, format = f, local = {{{profile = "p", path = outside}, "KEY", "fixture-no-output"}}},
		path_maps = maps[:],
	}
	out, err := sync.build_status(in_, a)
	testing.expect_value(t, err.text, "")
	testing.expect_value(t, len(out.drift), 0)
	testing.expect_value(t, len(out.path_maps), 1)
	in_.online, in_.ctx = true, &c
	_, err = sync.build_status(in_, a)
	testing.expect_value(t, err.text, "online sync status requires a pinned provider snapshot")
	in_.has_records, in_.local = true, nil
	out, err = sync.build_status(in_, a)
	testing.expect_value(t, err.text, "")
	testing.expect_value(t, len(out.drift), 0)
	in_.local = {{{profile = "p", path = mapped}, "KEY", "fixture-no-output"}}
	out, err = sync.build_status(in_, a)
	testing.expect_value(t, err.text, "")
	testing.expect_value(t, len(out.drift), 1)
	buf: [2048]byte
	json := gostd.Json_Out{buffer = buf[:]}
	sync.put_status(&json, &out)
	text := string(buf[:json.used])
	testing.expect(t, strings.contains(text, `"path":"logical:work/<item>"`))
	testing.expect(t, !strings.contains(text, "fixture-no-output"))
}

@(test)
legacy_offline_reset_keeps_state_and_foreign_realm_warns :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	c := context_for(&format.FORMAT, a)
	old := c
	old.boundary.realm = "old-project"
	s := legacy_state(t, old, "KEY", "key-canary", "r1", a)
	state, err := format.read_state(&s, nil, a)
	testing.expect_value(t, err.text, "")
	if !testing.expect_value(t, len(state.baselines), 1) do return
	baseline := &state.baselines[0]
	testing.expect_value(t, baseline.identity.provider, "")
	testing.expect_value(t, baseline.identity.realm, "old-project")
	keys := [1]string{baseline.stored_key}
	reset, failure := format.forget(&s, keys[:], false, a)
	testing.expect_value(t, failure.text, "")
	testing.expect_value(t, reset, `{"entries":{},"format":1,"machine_id":"0123456789abcdef","project_id":"old-project"}`)
	online, online_err := format.read_state(&s, &c, a)
	testing.expect_value(t, online_err.text, "")
	testing.expect_value(t, len(online.baselines), 0)
	testing.expect_value(t, online.notice, "WARNING: BWS project changed from old-project to project; treating this project as never synced.")
}

@(test)
checkpoint_decoder_validates_shape_and_digest_types :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	cases := [?]struct{text, error: string}{
		{`{"format":2,"context":3}`, "decode BWS sync provider context: json: cannot unmarshal number into Go value of type kinko.syncPlanContext"},
		{`{"format":2,"context":{"provider_identity":true}}`, "decode BWS sync provider context: json: cannot unmarshal bool into Go struct field .provider_identity of type string"},
		{`{"format":2,"entries":{"a":null}}`, `decode BWS sync state entry "a": unsupported schema ""`},
		{`{"format":2,"entries":{"a":{"schema":true}}}`, `decode BWS sync state entry "a": json: cannot unmarshal bool into Go struct field syncStateEntryV2.schema of type string`},
		{`{"format":2,"ownership":{"a":{"identity":{"key":1}}}}`, "decode BWS sync ownership: json: cannot unmarshal number into Go struct field .a.identity.key of type string"},
		{`{"format":2,"checkpoint":{"actions":[{"identity":{"zz":true}}]}}`, `decode BWS sync checkpoint: json: unknown field "zz"`},
		{`{"format":2,"checkpoint":{"format":1,"operation":"push","plan_digest":"bad"}}`, "decode BWS sync checkpoint: sync checkpoint digest pins are invalid"},
		{`{"format":2,"metadata_upgrade":{"old":{},"new":{}}}`, `validate BWS metadata-upgrade checkpoint: unsupported metadata-upgrade phase ""`},
	}
	for tc in cases {
		s := opened(t, tc.text, a)
		_, err := format.read_state(&s, nil, a)
		testing.expect_value(t, err.text, tc.error)
	}
	ctx := context_for(&format.FORMAT, a)
	digest := model.sha256_hex("test")
	checkpoint := model.Checkpoint{provider_identity = ctx.boundary.identity, selector_digest = digest, plan_digest = digest}
	text := saved(t, nil, &model.Edit{checkpoint = &checkpoint}, a)
	with_null, _ := strings.replace_all(text, `"confirmed":[]`, `"confirmed":null`, a)
	s := opened(t, with_null, a)
	state, err := format.read_state(&s, nil, a)
	testing.expect_value(t, err.text, "")
	got, present := state.checkpoint.?
	testing.expect(t, present && len(got.confirmed) == 0)
}

@(test)
plan_and_inferred_context_outlive_borrowed_inputs :: proc(t: ^testing.T) {
	durable: virtual.Arena
	a := arena_for(t, &durable)
	defer virtual.arena_destroy(&durable)
	borrowed: virtual.Arena
	temp := arena_for(t, &borrowed)
	defer virtual.arena_destroy(&borrowed)
	f := &format.FORMAT
	c := context_for(f, temp, "")
	c.boundary.identity, _ = strings.clone(PROVIDER, temp)
	c.boundary.realm, _ = strings.clone(REALM, temp)
	c.machine, _ = strings.clone(MACHINE, temp)
	c.boundary.attributes[0].value, _ = strings.clone(ENDPOINT, temp)
	data_ctx := context_for(f, temp, "observed-organization")
	data_ctx.boundary.attributes[1].value, _ = strings.clone("observed-organization", temp)
	remote_note_identity := id_for(c, "REMOTE_ONLY")
	record := record_for(t, data_ctx, f, remote_note_identity.key, "remote-secret-canary", temp)
	record.id, _ = strings.clone(record.id, temp)
	record.revision, _ = strings.clone(record.revision, temp)
	local_key, _ := strings.clone("LOCAL_ONLY", temp)
	local_value, _ := strings.clone("local-secret-canary", temp)
	state_base := baseline_for(c, "STATE_ONLY")
	raw := saved(t, nil, &model.Edit{changes = {record_change(state_base)}}, temp)
	stored := opened(t, raw, temp)
	selector, _ := sync.make_selector({}, temp)
	p, err := sync.build_plan({
		operation = .Pull, local = {{{shared = true}, local_key, local_value}}, records = {record},
		stored = &stored, selector = &selector, ctx = &c, format = f,
	}, a)
	testing.expect_value(t, err.text, "")
	want := p.digest
	inferred, infer_err := f.infer_context(&c, {record}, &stored, a)
	testing.expect_value(t, infer_err.text, "")
	owned := [?]string{
		c.boundary.identity, c.boundary.realm, c.machine, c.boundary.attributes[0].value, data_ctx.boundary.attributes[1].value,
		record.id, record.revision, record.name, record.metadata, local_key, local_value, raw,
	}
	for text in owned {
		for &b in transmute([]byte)text do b = 0xaa
	}
	virtual.arena_destroy(&borrowed)
	borrowed = {}
	testing.expect_value(t, model.check_plan(&p, f, a).text, "")
	testing.expect(t, p.digest == want && len(p.actions) == 3)
	testing.expect_value(t, inferred.boundary.identity, PROVIDER)
	testing.expect_value(t, f.check_context(&inferred, a).text, "")
	for &action in p.actions {
		if action.pinned do testing.expect_value(t, model.attribute(action.pin.boundary.attributes, format.ORGANIZATION), "observed-organization")
	}
	testing.expect(t, !strings.contains(serialize_plan(&p, f, a), "secret-canary"))
}

Fail_Allocator :: struct { backing: mem.Allocator, count, fail_at: int }

fail_allocation :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	s := cast(^Fail_Allocator)data
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		index := s.count
		s.count += 1
		if index == s.fail_at do return nil, .Out_Of_Memory
	}
	return s.backing.procedure(s.backing.data, mode, size, alignment, old, old_size, loc)
}

@(test)
allocator_errors_leave_plan_and_state_unpublished :: proc(t: ^testing.T) {
	root: virtual.Arena
	a := arena_for(t, &root)
	defer virtual.arena_destroy(&root)
	f := &format.FORMAT
	c := context_for(f, a)
	r := record_for(t, c, f, "KEY", "remote", a)
	s, _ := sync.make_selector({}, a)
	base := baseline_for(c, "OLD")
	raw := saved(t, nil, &model.Edit{changes = {record_change(base, true)}}, a)
	stored := opened(t, raw, a)
	in_ := sync.Plan_Input{
		operation = .Pull, local = {{{shared = true}, "KEY", "local"}}, records = {r},
		stored = &stored, selector = &s, ctx = &c, format = f,
	}
	p, plan_err := sync.build_plan(in_, a)
	testing.expect_value(t, plan_err.text, "")
	before := p.digest
	actions := [?]string{"build plan", "write state", "resolve conflicts", "limit deletions"}
	for operation in actions {
		completed := false
		for offset in 0..<1000 {
			scratch: virtual.Arena
			backing := arena_for(t, &scratch)
			defer virtual.arena_destroy(&scratch)
			failure := Fail_Allocator{backing = backing, fail_at = offset}
			injected := mem.Allocator{fail_allocation, &failure}
			working := p
			err: fault.Error
			switch operation {
			case "build plan":
				working, err = sync.build_plan(in_, injected)
				if err.kind != .None do testing.expect(t, len(working.actions) == 0 && working.digest == {})
			case "write state":
				text: string
				change := record_change(baseline_for(c, "FRESH"), true)
				text, err = f.write_state(&stored, &model.Edit{ctx = &c, changes = {change}}, injected)
				if err.kind != .None do testing.expect_value(t, text, "")
			case "resolve conflicts": err = sync.resolve_conflicts(&working, f, .Local, nil, false, injected)
			case "limit deletions": err = sync.limit_deletions(&working, f, .Keep, false, injected)
			}
			testing.expect(t, p.digest == before)
			testing.expect_value(t, model.check_plan(&p, f, backing).text, "")
			testing.expect_value(t, stored.text, raw)
			if err.kind == .None {
				testing.expect_value(t, failure.count, offset)
				completed = true
				break
			}
			if operation == "resolve conflicts" || operation == "limit deletions" do testing.expect(t, working.digest == before)
			if !testing.expectf(t, err.kind == .Out_Of_Memory, "%s allocation %d returned %v: %s", operation, offset, err.kind, err.text) do break
		}
		testing.expectf(t, completed, "%s did not reach its first successful allocation sequence", operation)
	}
}

@(test)
resolved_remote_writes_pin_content_in_both_formats :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	formats := [?]^model.Format{&format.FORMAT, &peer.PEER_FORMAT}
	ops := [?]model.Operation{.Push, .Pull, .Bootstrap}
	for f in formats {
		c := context_for(f, a)
		for op in ops {
			for flags in 0..<8 {
				local, remote, proof := (flags & 1) != 0, (flags & 2) != 0, (flags & 4) != 0
				for by in kernel.Resolution {
					if by == .None do continue
					p := hand_plan(op, c, f, .Conflict, local, remote, proof, a)
					id := model.digest_text(&p.actions[0].entry_id)
					if err := sync.resolve_conflicts(&p, f, .Fail, {{id, by}}, false, a); err.kind != .None do continue
					action := &p.actions[0]
					if kernel.effect(model.target_side(op), action.kind, action.resolution) == .Write_Remote {
						testing.expect(t, action.intended_value_sha256 == action.local_sha256 && action.intended_value_sha256 != {})
						testing.expect_value(t, action.intended_name != "", f.has_metadata)
						testing.expect_value(t, action.intended_metadata_sha256 != {}, f.has_metadata)
					}
					testing.expect_value(t, model.check_plan(&p, f, a).text, "")
				}
			}
		}
	}
}
