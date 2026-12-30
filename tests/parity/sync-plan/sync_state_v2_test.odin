package parity_sync_plan

import "core:fmt"
import "core:mem/virtual"
import "core:strings"
import "core:testing"
import "../../../src/bws/format"
import "../../../src/gostd"
import "../../../src/sync"
import "../../../src/sync/model"

@(test)
TestDecodeBWSSyncStateFormatCompatibility :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	s := opened(t, `{"format":1,"machine_id":"0123456789abcdef","project_id":"project","entries":{},"future":{"spacing": [1, 2]}}`, a)
	testing.expect_value(t, s.format, 1)
	testing.expect_value(t, model.json_get(s.doc.root, "future").raw, `{"spacing": [1, 2]}`)
}

@(test)
TestLegacyDecoderRejectsFormatTwo :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	// Version dispatch now lives in the envelope decoder.
	s := opened(t, `{"format":2,"entries":{},"ownership":{}}`, a)
	testing.expect_value(t, s.format, 2)
	read, err := format.read_state(&s, nil, a)
	testing.expect_value(t, err.text, "")
	testing.expect_value(t, len(read.baselines), 0)
	c := context_for(&format.FORMAT, a)
	foreign_context := c
	foreign_context.machine = "0011223344556677"
	old := legacy_state(t, foreign_context, "ONE", "canary", "r1", a)
	read, err = format.read_state(&old, &c, a)
	testing.expect_value(t, err.text, "")
	testing.expect_value(t, len(read.baselines), 0)
	testing.expect_value(t, read.notice, "WARNING: encrypted BWS sync state belongs to another machine id; treating this vault as never synced.")
	text := saved(t, &old, &model.Edit{ctx = &c}, a)
	testing.expect(t, strings.contains(text, `"entries":{}`))
}

@(test)
TestMergeSelectedBWSSyncStatePreservesRawUnselectedDataAndOwnership :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	c := context_for(&format.FORMAT, a)
	selected := baseline_for(c, "SELECTED_KEY")
	excluded := baseline_for(c, "EXCLUDED_KEY")
	key := model.digest_text(&selected.id)
	other := model.digest_text(&excluded.id)
	baseline_raw :: `{"schema":"future.schema","unknown": [ 1,  2 ]}`
	ownership_raw :: `{"secret_id":"owned","future": { "keep": true }}`
	checkpoint_raw :: `{ "operation": "opaque", "future": [ 3, 4 ] }`
	future :: `{ "root": [ 5, 6 ] }`
	raw := fmt.aprintf(`{{"format":2,"entries":{{%q:{{"old":true}},%q:%s}},"ownership":{{%q:%s}},"checkpoint":%s,"future":%s}}`,
		key, other, baseline_raw, key, ownership_raw, checkpoint_raw, future, allocator = a)
	stored := opened(t, raw, a)
	text := saved(t, &stored, &model.Edit{changes = {record_change(selected)}}, a)
	after := opened(t, text, a)
	entries := model.json_get(after.doc.root, "entries")
	owners := model.json_get(after.doc.root, "ownership")
	testing.expect_value(t, model.json_get(entries, other).raw, baseline_raw)
	testing.expect_value(t, model.json_get(owners, key).raw, ownership_raw)
	testing.expect_value(t, model.json_get(after.doc.root, "checkpoint").raw, checkpoint_raw)
	testing.expect_value(t, model.json_get(after.doc.root, "future").raw, future)
	entry: gostd.Json_Document
	raw_entry := model.json_get(entries, key).raw
	err := gostd.json_parse(&entry, transmute([]byte)raw_entry, a)
	defer gostd.json_destroy(&entry)
	testing.expect_value(t, err.kind, .None)
	testing.expect_value(t, model.json_get(entry.root, "old").raw, "true")
}

@(test)
TestMergeSelectedBWSSyncStateResetDoesNotEraseOwnership :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	c := context_for(&format.FORMAT, a)
	base := baseline_for(c, "RESET_KEY")
	text := saved(t, nil, &model.Edit{changes = {record_change(base, true)}}, a)
	s := opened(t, text, a)
	key := model.digest_text(&base.id)
	before := model.json_get(s.doc.root, "ownership").raw
	keys := [1]string{key}
	reset, err := format.forget(&s, keys[:], false, a)
	testing.expect_value(t, err.text, "")
	out := opened(t, reset, a)
	testing.expect_value(t, model.json_get(out.doc.root, "entries").raw, "{}")
	testing.expect_value(t, model.json_get(out.doc.root, "ownership").raw, before)
	without := saved(t, &s, &model.Edit{disown = {base.id}}, a)
	out = opened(t, without, a)
	testing.expect_value(t, model.json_get(out.doc.root, "ownership").raw, "{}")
	testing.expect_value(t, model.json_get(out.doc.root, "entries").raw, model.json_get(s.doc.root, "entries").raw)
}

@(test)
TestSyncStateEntryV2UnknownFieldRoundTrip :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	c := context_for(&format.FORMAT, a)
	base := baseline_for(c, "PORTABLE_KEY", "logical:work/project", "/fixture/old")
	key := model.digest_text(&base.id)
	raw := fmt.aprintf(`{{"format":2,"entries":{{%q:{{"local_path":"/fixture/old","logical_path":"work/project","profile":"p","future":{{ "spacing": [ 1, 2 ] }} }}}}}}`, key, allocator = a)
	stored := opened(t, raw, a)
	base.local_path = ""
	text := saved(t, &stored, &model.Edit{changes = {record_change(base)}}, a)
	out := opened(t, text, a)
	entry: gostd.Json_Document
	raw_entry := model.json_get(model.json_get(out.doc.root, "entries"), key).raw
	parse_err := gostd.json_parse(&entry, transmute([]byte)raw_entry, a)
	defer gostd.json_destroy(&entry)
	testing.expect_value(t, parse_err.kind, .None)
	testing.expect_value(t, model.json_get(entry.root, "future").raw, `{ "spacing": [ 1, 2 ] }`)
	testing.expect_value(t, model.json_get(entry.root, "local_path").text, "/fixture/old")
	state, err := format.read_state(&out, nil, a)
	testing.expect_value(t, err.text, "")
	if testing.expect_value(t, len(state.baselines), 1) do testing.expect_value(t, state.baselines[0].identity.path, base.identity.path)
}

@(test)
TestSyncStateV2RetainsOwnershipOnlyProviderContext :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	c := context_for(&format.FORMAT, a)
	s := opened(t, saved(t, nil, &model.Edit{ctx = &c}, a), a)
	state, err := format.read_state(&s, nil, a)
	testing.expect_value(t, err.text, "")
	inferred, ctx_err := format.state_context(&state, a)
	testing.expect_value(t, ctx_err.text, "")
	testing.expect_value(t, inferred.boundary.identity, c.boundary.identity)
	testing.expect_value(t, inferred.boundary.realm, c.boundary.realm)
	testing.expect_value(t, inferred.machine, c.machine)
	testing.expect_value(t, model.attribute(inferred.boundary.attributes, format.ORGANIZATION), ORG)
}

@(test)
owner_keys_validate_only_when_planning_maintenance :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	f := &format.FORMAT
	c := context_for(f, a)
	id := id_for(c, "KEY")
	s, _ := sync.make_selector({}, a)
	keys := [?]string{"zz", PROVIDER, "bad\x01key"}
	for key in keys {
		stored := owner_state(t, id, key, "r1", a)
		state, err := format.read_state(&stored, nil, a)
		testing.expect_value(t, err.text, "")
		if testing.expect_value(t, len(state.owners), 1) do testing.expect_value(t, state.owners[0].stored_key, key)
		_, err = format.state_context(&state, a)
		testing.expect(t, strings.has_prefix(err.text, "maintenance ownership record "))
		_, err = sync.build_plan({operation = .Prune, stored = &stored, selector = &s, ctx = &c, format = f}, a)
		testing.expect(t, strings.has_prefix(err.text, "ownership record ") && strings.has_suffix(err.text, "has an invalid entry identity"))
		if key == "bad\x01key" do testing.expect(t, strings.contains(err.text, `"bad\x01key"`))
	}
}
