package parity_sync_plan

import "core:mem"
import "core:mem/virtual"
import "core:strconv"
import "core:testing"

import "../../../src/bws/format"
import "../../../src/fault"
import "../../../src/gostd"
import "../../../src/sync"
import "../../../src/sync/kernel"
import "../../../src/sync/model"
import peer "../../fixture/sync_plan"

PROVIDER :: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
MACHINE :: "0123456789abcdef"
ENDPOINT :: "https://api.example.invalid"
REALM :: "project"
ORG :: "org"
PLAN_VECTORS :: #load("../../vectors/sync-plan/plan.json", string)
STATE_VECTORS :: #load("../../vectors/sync-plan/states.json", string)
KERNEL_VECTORS :: #load("../../vectors/sync-plan/kernel.json", string)
GLOB_VECTORS :: #load("../../vectors/sync-plan/glob.json", string)

arena_for :: proc(t: ^testing.T, arena: ^virtual.Arena) -> mem.Allocator {
	testing.expect(t, virtual.arena_init_growing(arena) == nil)
	return virtual.arena_allocator(arena)
}

context_for :: proc(f: ^model.Format, a: mem.Allocator, org := ORG) -> model.Context {
	c := model.Context{boundary = {identity = PROVIDER}, machine = MACHINE, path_map_digest = model.sha256_hex("null")}
	if f.has_metadata {
		c.boundary.realm = REALM
		c.boundary.attributes = make([]model.Attribute, 3, a)
		c.boundary.attributes[0] = {format.ENDPOINT, ENDPOINT}
		c.boundary.attributes[1] = {format.ORGANIZATION, org}
		c.boundary.attributes[2] = {format.PROJECT, REALM}
	}
	return c
}

id_for :: proc(c: model.Context, key: string, profile := "", path := "") -> model.Identity {
	return {c.boundary.identity, c.boundary.realm, c.machine, profile, model.SCOPE_SHARED if path == "" else model.SCOPE_PATH, path, key}
}

record_for :: proc(t: ^testing.T, c: model.Context, f: ^model.Format, key, value: string, a: mem.Allocator,
                   id := "s1", rev := "r1", profile := "", path := "") -> model.Record {
	identity := id_for(c, key, profile, path)
	if !f.has_metadata {
		r := peer.peer_record(identity, value, a)
		r.id, r.revision = id, rev
		return r
	}
	name, note, err := f.intended(identity, a)
	testing.expect_value(t, err.kind, fault.Kind.None)
	return {id = id, revision = rev, name = name, metadata = note, value = value, attributes = c.boundary.attributes}
}

parse_vector :: proc(t: ^testing.T, text: string, a: mem.Allocator) -> gostd.Json_Value {
	doc: gostd.Json_Document
	err := gostd.json_parse(&doc, transmute([]byte)text, a)
	testing.expect_value(t, err.kind, gostd.Json_Error_Kind.None)
	return doc.root
}

serialize_plan :: proc(p: ^model.Plan, f: ^model.Format, a: mem.Allocator) -> string {
	out: gostd.Json_Out
	model.put_plan(&out, f, p)
	out = {buffer = make([]byte, out.used, a)}
	model.put_plan(&out, f, p)
	return string(out.buffer)
}

serialize_checkpoint :: proc(c: ^model.Checkpoint, a: mem.Allocator) -> string {
	out: gostd.Json_Out
	model.put_checkpoint(&out, &format.FORMAT, c)
	out = {buffer = make([]byte, out.used, a)}
	model.put_checkpoint(&out, &format.FORMAT, c)
	return string(out.buffer)
}

@(test)
go_plan_and_checkpoint_bytes :: proc(t: ^testing.T) {
	when ODIN_OS != .Windows {
		arena: virtual.Arena
		a := arena_for(t, &arena)
		defer virtual.arena_destroy(&arena)
		root := parse_vector(t, PLAN_VECTORS, a)
		f := &format.FORMAT
		c := context_for(f, a)
		remote := [1]model.Record{record_for(t, c, f, "K1", "remote", a, profile = "p<1>", path = "local:/w/é&")}
		testing.expect_value(t, remote[0].metadata, model.json_get(root, "note").text)
		testing.expect_value(t, remote[0].name, model.json_get(root, "name").text)
		local := [?]sync.Local{
			{{profile = "p<1>", path = "/w/é&"}, "K1", "local"},
			{{shared = true}, "NEW", "x"},
		}
		s, err := sync.make_selector({}, a)
		testing.expect_value(t, err.kind, fault.Kind.None)
		ops := [?]model.Operation{.Push, .Pull}
		for op in ops {
			plan, plan_err := sync.build_plan({operation = op, local = local[:], records = remote[:], selector = &s, ctx = &c, format = f}, a)
			testing.expect_value(t, plan_err.text, "")
			testing.expect_value(t, model.check_plan(&plan, f, a).text, "")
			testing.expect_value(t, serialize_plan(&plan, f, a), model.json_get(root, model.operation_name(op)).text)
			if op == .Push {
				cp := model.Checkpoint{operation = op, provider_identity = plan.provider_identity, selector_digest = s.digest, plan_digest = plan.digest, actions = plan.actions}
				checkpoint := serialize_checkpoint(&cp, a)
				testing.expect_value(t, checkpoint, model.json_get(root, "checkpoint").text)
				state_text, e := f.write_state(nil, &model.Edit{checkpoint = &cp}, a)
				testing.expect_value(t, e.kind, fault.Kind.None)
				stored, open_err := f.open_state(state_text, a)
				testing.expect_value(t, open_err.kind, fault.Kind.None)
				state, failure := f.read_state(&stored, nil, a)
				testing.expect_value(t, failure.text, "")
				if got, ok := state.checkpoint.?; testing.expect(t, ok) {
					testing.expect_value(t, serialize_checkpoint(&got, a), checkpoint)
				}
			}
			policies := [?]sync.Conflict_Policy{.Local, .Remote}
			for policy in policies {
				copy_plan := plan
				testing.expect_value(t, sync.resolve_conflicts(&copy_plan, f, policy, nil, false, a).text, "")
				testing.expect_value(t, model.check_plan(&copy_plan, f, a).text, "")
				key := ""
				if op == .Push {
					key = "push_local" if policy == .Local else "push_remote"
				} else {
					key = "pull_local" if policy == .Local else "pull_remote"
				}
				testing.expect_value(t, serialize_plan(&copy_plan, f, a), model.json_get(root, key).text)
			}
		}
	}
}

@(test)
go_state_roundtrip_and_truncation :: proc(t: ^testing.T) {
	when ODIN_OS != .Windows {
		arena: virtual.Arena
		a := arena_for(t, &arena)
		defer virtual.arena_destroy(&arena)
		corpus := parse_vector(t, STATE_VECTORS, a)
		testing.expect_value(t, len(corpus.items), 200)
		for vector in corpus.items {
			run: virtual.Arena
			scratch := arena_for(t, &run)
			defer virtual.arena_destroy(&run)
			stored, err := format.open_state(vector.text, scratch)
			testing.expect_value(t, err.text, "")
			_, e := format.read_state(&stored, nil, scratch)
			testing.expect_value(t, e.text, "")
			out, write_err := format.write_state(&stored, &model.Edit{}, scratch)
			testing.expect_value(t, write_err.text, "")
			testing.expect_value(t, out, vector.text)
		}
		if len(corpus.items) == 0 do return
		valid := corpus.items[0].text
		for i in 0..<len(valid) {
			_, err := format.open_state(valid[:i], a)
			testing.expect_value(t, err.kind, fault.Kind.Sync_State_Invalid)
		}
	}
}

@(test)
go_glob_corpus :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	root := parse_vector(t, GLOB_VECTORS, a)
	testing.expect_value(t, len(root.items), 20000)
	for item in root.items {
		pattern := model.json_get(item, "Pattern").text
		name := model.json_get(item, "Name").text
		match, bad := sync.glob_match(pattern, name)
		want_match := model.json_get(item, "Match").raw == "true"
		want_bad := model.json_get(item, "Bad").raw == "true"
		if !testing.expectf(t, match == want_match && bad == want_bad, "pattern %q name %q gave (%v, %v), want (%v, %v)", pattern, name, match, bad, want_match, want_bad) do return
	}
}

number :: proc(v: gostd.Json_Value) -> int {
	i, ok := strconv.parse_int(v.raw, 10)
	assert(ok)
	return i
}

@(test)
go_exhaustive_kernel_table :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	root := parse_vector(t, KERNEL_VECTORS, a)
	rows := model.json_get(root, "classify").items
	testing.expect_value(t, len(rows), 128)
	for row, i in rows {
		b := i % 64
		s := kernel.Seen{(b & 1) != 0, (b & 2) != 0, (b & 4) != 0, (b & 8) != 0, (b & 16) != 0, (b & 32) != 0}
		v := kernel.classify(kernel.Side(i / 64), s)
		testing.expect_value(t, int(v.kind), number(row.items[0]))
		testing.expect_value(t, int(v.reason), number(row.items[1]))
	}
	for row, i in model.json_get(root, "resolve").items {
		resolved := kernel.resolve(kernel.Resolution(i / 8), (i & 1) != 0, (i & 2) != 0, (i & 4) != 0)
		testing.expect_value(t, int(resolved.kind), number(row.items[0]))
		testing.expect_value(t, int(resolved.resolution), number(row.items[1]))
		testing.expect_value(t, int(resolved.refusal), number(row.items[2]))
	}
	for row, i in model.json_get(root, "effect").items {
		e := kernel.effect(kernel.Side(i / 42), kernel.Kind((i / 6) % 7), kernel.Resolution(i % 6))
		testing.expect_value(t, int(e), number(row))
	}
	for row, i in model.json_get(root, "limit").items {
		result := kernel.limit_deletion(kernel.Delete_Mode(i / 70), kernel.Kind((i / 10) % 7), kernel.Effect((i / 2) % 5), (i & 1) != 0)
		testing.expect_value(t, int(result.kind), number(row.items[0]))
		testing.expect_value(t, int(result.refused), number(row.items[1]))
	}
	for row, i in model.json_get(root, "baseline").items {
		result := kernel.baseline_after(kernel.Kind(i / 10), kernel.Effect((i / 2) % 5), (i & 1) != 0)
		testing.expect_value(t, int(result), number(row))
	}
}
