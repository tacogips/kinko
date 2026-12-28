package parity_sync_plan

import "core:fmt"
import "core:mem"
import "core:testing"
import "../../../src/bws/format"
import "../../../src/gostd"
import "../../../src/sync/kernel"
import "../../../src/sync/model"

hand_plan :: proc(op: model.Operation, c: model.Context, f: ^model.Format, kind: kernel.Kind, local, remote, proof: bool, a: mem.Allocator) -> model.Plan {
	id := id_for(c, "TEST_KEY")
	entry := model.entry_id(id)
	actions := make([]model.Action, 1, a)
	actions[0] = {entry_id = entry, kind = kind, identity = id, local = local, remote = remote, remote_delete_allowed = proof}
	if local do actions[0].local_sha256 = model.sha256_hex("local")
	p := model.Plan{operation = op, provider_identity = id.provider, selector_digest = model.sha256_hex("selector"), actions = actions}
	if kind == .Conflict {
		p.conflicts = make([]model.Conflict, 1, a)
		p.conflicts[0] = {entry_id = entry, local = local, remote = remote, remote_delete_allowed = proof}
	}
	_ = model.finish_plan(&p, f, a)
	return p
}

legacy_state :: proc(t: ^testing.T, c: model.Context, key, value, revision: string, a: mem.Allocator) -> model.Stored {
	id := id_for(c, key)
	name := format.build_name(1, id, a)
	hash := model.sha256_hex(value)
	raw := fmt.aprintf(`{{"format":1,"machine_id":%q,"project_id":%q,"entries":{{%q:{{"secret_id":"s1","name":%q,"scope":"shared","key":%q,"revision_date":%q,"value_sha256":%q}}}}}}`,
		c.machine, c.boundary.realm, name, name, key, revision, model.digest_text(&hash), allocator = a)
	stored, err := format.open_state(raw, a)
	testing.expect_value(t, err.text, "")
	return stored
}

baseline_for :: proc(c: model.Context, key: string, path := "", local := "") -> model.Baseline {
	id := id_for(c, key, "p" if path != "" else "", path)
	return {
		id = model.entry_id(id), identity = id, boundary = c.boundary, record_id = "s1", name = "record",
		revision = "r1", value_sha256 = model.sha256_hex("fixture-secret"), local_path = local,
	}
}

record_change :: proc(base: model.Baseline, own := false) -> model.Change {
	ch := model.Change{id = base.id, what = .Record, baseline = base}
	if own do ch.owner = model.Owner{id = base.id, identity = base.identity, provider_identity = base.boundary.identity, record_id = base.record_id, revision = base.revision}
	return ch
}

opened :: proc(t: ^testing.T, text: string, a: mem.Allocator) -> model.Stored {
	s, err := format.open_state(text, a)
	testing.expect_value(t, err.text, "")
	return s
}

saved :: proc(t: ^testing.T, source: ^model.Stored, edit: ^model.Edit, a: mem.Allocator) -> string {
	raw, err := format.write_state(source, edit, a)
	testing.expect_value(t, err.text, "")
	return raw
}

owner_state :: proc(t: ^testing.T, id: model.Identity, key, revision: string, a: mem.Allocator) -> model.Stored {
	quoted: gostd.Json_Out
	gostd.json_append_string(&quoted, key)
	quoted = {buffer = make([]byte, quoted.used, a)}
	gostd.json_append_string(&quoted, key)
	raw := fmt.aprintf(`{{"format":2,"ownership":{{%s:{{"secret_id":"s1","provider_identity":%q,"revision":%q,"identity":{{"provider":%q,"project_id":%q,"machine_id":%q,"key":%q,"scope":"shared"}}}}}}}}`,
		string(quoted.buffer), id.provider, revision, id.provider, id.realm, id.machine, id.key, allocator = a)
	return opened(t, raw, a)
}
