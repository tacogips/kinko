package parity_sync_plan

import "core:fmt"
import "core:mem/virtual"
import "core:strings"
import "core:testing"
import "../../../src/bws/format"
import "../../../src/fault"
import "../../../src/sync/model"

@(test)
TestBWSSyncStateAbsentAndMalformed :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	state, absent_err := format.read_state(nil, nil, a)
	testing.expect_value(t, absent_err.kind, fault.Kind.None)
	testing.expect_value(t, len(state.baselines), 0)
	tests := [?]struct {text, error: string}{
		{"", "BWS sync state is empty"}, {" \t", "BWS sync state is empty"},
		{"null", "BWS sync state must be a JSON object"},
		{"[]", "decode BWS sync state envelope: json: cannot unmarshal array into Go value of type map[string]jsontext.Value"},
		{"{", "decode BWS sync state envelope: unexpected EOF"},
		{`{"format":2}{}`, "decode BWS sync state envelope: multiple JSON values"},
		{`{"format":2} x`, "decode BWS sync state envelope: invalid character 'x' looking for beginning of value"},
		{`{"Format":2}`, "BWS sync state format is required"},
		{`{"format":null}`, "unsupported BWS sync state format 0"},
		{`{"format":3}`, "unsupported BWS sync state format 3"},
		{`{"format":"2"}`, "decode BWS sync state format: json: cannot unmarshal string into Go value of type int"},
		{`{"format":2.0}`, "decode BWS sync state format: json: cannot unmarshal number 2.0 into Go value of type int"},
	}
	for tc in tests {
		_, err := format.open_state(tc.text, a)
		testing.expect_value(t, err.kind, fault.Kind.Sync_State_Invalid)
		testing.expect_value(t, err.text, tc.error)
	}
}

@(test)
TestLoadBWSSyncStateRejectsSemanticallyInvalidEntries :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	c := context_for(&format.FORMAT, a)
	base := legacy_state(t, c, "KEY", "fixture-value", "r1", a)
	changes := [?]struct {old, new, error: string}{
		{`"machine_id":"0123456789abcdef"`, `"machine_id":""`, "machine_id is required"},
		{`"project_id":"project"`, `"project_id":""`, "project_id is required"},
		{`"name":"0123456789abcdef_402883a7_KEY"`, `"name":"wrong"`, "map key and name"},
		{`"secret_id":"s1"`, `"secret_id":""`, "secret_id is required"},
		{`"revision_date":"r1"`, `"revision_date":""`, "revision_date is required"},
		{`"value_sha256":"`, `"value_sha256":"invalid`, "value_sha256 must be"},
		{`"key":"KEY"`, `"key":"bad-key"`, "key is invalid"},
		{`"key":"KEY"`, `"key":"KINKO_BWS_ACCESS_TOKEN"`, "reserved BWS access-token"},
		{`"scope":"shared"`, `"scope":"shared","profile":"p"`, "shared scope must not"},
		{`"key":"KEY"`, `"key":"OTHER"`, "name does not match"},
	}
	for tc in changes {
		raw, replaced := strings.replace_all(base.text, tc.old, tc.new, a)
		testing.expect(t, replaced && raw != base.text)
		s := opened(t, raw, a)
		_, err := format.read_state(&s, nil, a)
		testing.expect_value(t, err.kind, fault.Kind.Sync_State_Invalid)
		testing.expectf(t, strings.contains(err.text, tc.error), "error %q should contain %q", err.text, tc.error)
	}
	old := model.json_get(base.doc.root, "entries")
	name := old.members[0].name
	second_name := format.build_name(1, id_for(c, "SECOND"), a)
	second, _ := strings.replace_all(old.members[0].value.raw, name, second_name, a)
	second, _ = strings.replace_all(second, `"key":"KEY"`, `"key":"SECOND"`, a)
	raw := fmt.aprintf(`{{"format":1,"machine_id":%q,"project_id":%q,"entries":{{%q:%s,%q:%s}}}}`, c.machine, c.boundary.realm, name, old.members[0].value.raw, second_name, second, allocator = a)
	duplicate := opened(t, raw, a)
	_, err := format.read_state(&duplicate, nil, a)
	testing.expect(t, strings.contains(err.text, "use the same secret_id"))
}

@(test)
TestLoadBWSSyncStateRejectsScopeHashCollision :: proc(t: ^testing.T) {
	when ODIN_OS != .Windows {
		arena: virtual.Arena
		a := arena_for(t, &arena)
		defer virtual.arena_destroy(&arena)
		c := context_for(&format.FORMAT, a)
		left := id_for(c, "LEFT", "p", "local:/fixture/left")
		right := id_for(c, "RIGHT", "p", "local:/fixture/right")
		left_name, right_name := format.build_name(1, left, a), format.build_name(1, right, a)
		digest := model.sha256_hex("fixture-value")
		hash := model.digest_text(&digest)
		entry :: `%q:{{"secret_id":%q,"name":%q,"profile":"p","scope":"path","path":%q,"key":%q,"revision_date":"r1","value_sha256":%q}}`
		first := fmt.aprintf(entry, left_name, "s1", left_name, "/fixture/left", "LEFT", hash, allocator = a)
		second := fmt.aprintf(entry, right_name, "s2", right_name, "/fixture/right", "RIGHT", hash, allocator = a)
		text := fmt.aprintf(`{{"format":1,"machine_id":%q,"project_id":%q,"entries":{{%s,%s}}}}`, c.machine, c.boundary.realm, first, second, allocator = a)
		s := opened(t, text, a)
		state, valid := format.read_state(&s, nil, a)
		testing.expect_value(t, valid.text, "")
		testing.expect_value(t, len(state.baselines), 2)
		_, err := format.read_state_with_scope_hash(&s, nil, a, fake_scope_hash)
		testing.expect_value(t, err.kind, fault.Kind.Sync_State_Invalid)
		testing.expect(t, strings.has_prefix(err.text, "validate legacy BWS sync state: state scope collision: Scope hash collision"))
	}
}
