package model

import "core:crypto/sha2"
import "core:mem"
import "core:slice"
import "core:strconv"
import "../../fault"
import "../../gostd"
import "../kernel"

operation_name :: proc(op: Operation) -> string {
	names := [?]string{"push", "pull", "bootstrap", "reset", "reconcile", "prune"}
	if int(op) >= len(names) do return ""
	return names[op]
}

target_side :: proc(op: Operation) -> kernel.Side {
	return .Local if op == .Pull || op == .Bootstrap else .Remote
}

resolution_name :: proc(by: kernel.Resolution) -> string {
	names := [?]string{"", "local", "remote", "delete-local", "delete-remote", "skip"}
	if int(by) >= len(names) do return ""
	return names[by]
}

phase_name :: proc(phase: Phase) -> string {
	names := [?]string{"prepared", "executing", "complete"}
	if int(phase) >= len(names) do return ""
	return names[phase]
}

upgrade_phase_name :: proc(phase: Upgrade_Phase) -> string {
	return "created" if phase == .Created else "state-replaced"
}

CAPABILITIES_ORDERED :: [?]Capability{.Delete, .Read, .Reread, .Write}

capability_name :: proc(cap: Capability) -> string {
	names := [?]string{"read", "reread", "value-safe-mutation", "delete"}
	if int(cap) >= len(names) do return ""
	return names[cap]
}

// Copy ordinary printable ASCII in one write. The shared escaping rules handle
// Unicode, controls and every string that needs an escape.
put_json_string :: proc(out: ^gostd.Json_Out, text: string, html := true) {
	for i in 0..<len(text) {
		b := text[i]
		if b < 32 || b >= 128 || b == '"' || b == '\\' || (html && (b == '<' || b == '>' || b == '&')) {
			gostd.json_append_string(out, text, html)
			return
		}
	}
	gostd.json_append_raw(out, "\"")
	gostd.json_append_raw(out, text)
	gostd.json_append_raw(out, "\"")
}

put_field :: proc(out: ^gostd.Json_Out, name: string) {
	put_json_string(out, name)
	gostd.json_append_raw(out, ":")
}

put_string :: proc(out: ^gostd.Json_Out, name, value: string, optional := false, html := true) {
	if optional && value == "" do return
	gostd.json_append_raw(out, ",")
	put_field(out, name)
	put_json_string(out, value, html)
}

put_bool :: proc(out: ^gostd.Json_Out, name: string, value: bool, optional := false) {
	if optional && !value do return
	gostd.json_append_raw(out, ",")
	put_field(out, name)
	gostd.json_append_raw(out, "true" if value else "false")
}

put_integer :: proc(out: ^gostd.Json_Out, n: int) {
	buffer: [32]byte
	gostd.json_append_raw(out, strconv.write_int(buffer[:], i64(n), 10))
}

put_action :: proc(out: ^gostd.Json_Out, f: ^Format, a: ^Action) {
	gostd.json_append_raw(out, "{\"action_id\":")
	put_json_string(out, digest_text(&a.id))
	put_string(out, "entry_id", digest_text(&a.entry_id))
	gostd.json_append_raw(out, ",\"kind\":")
	put_integer(out, int(a.kind))
	gostd.json_append_raw(out, ",\"identity\":")
	f.put_identity(out, &a.identity)
	if a.pinned {
		gostd.json_append_raw(out, ",\"precondition\":")
		f.put_pin(out, &a.pin)
	}
	if a.needs != {} {
		gostd.json_append_raw(out, ",\"required_capabilities\":[")
		first := true
		for cap in CAPABILITIES_ORDERED {
			if cap not_in a.needs do continue
			if !first do gostd.json_append_raw(out, ",")
			first = false
			put_json_string(out, capability_name(cap))
		}
		gostd.json_append_raw(out, "]")
	}
	put_string(out, "reason", a.reason, true)
	put_string(out, "resolution", resolution_name(a.resolution), true)
	put_bool(out, "local_present", a.local)
	put_bool(out, "remote_present", a.remote)
	put_bool(out, "baseline_present", a.baseline, true)
	put_bool(out, "remote_delete_allowed", a.remote_delete_allowed, true)
	put_string(out, "intended_name", a.intended_name, true)
	put_string(out, "intended_note_sha256", digest_text(&a.intended_metadata_sha256), true)
	put_string(out, "intended_value_sha256", digest_text(&a.intended_value_sha256), true)
	gostd.json_append_raw(out, "}")
}

@(private)
put_actions :: proc(out: ^gostd.Json_Out, f: ^Format, actions: []Action) {
	gostd.json_append_raw(out, ",\"actions\":[")
	for &action, i in actions {
		if i > 0 do gostd.json_append_raw(out, ",")
		put_action(out, f, &action)
	}
	gostd.json_append_raw(out, "]")
}

put_plan :: proc(out: ^gostd.Json_Out, f: ^Format, p: ^Plan) {
	gostd.json_append_raw(out, "{\"format\":2")
	put_string(out, "operation", operation_name(p.operation))
	put_string(out, "provider_identity", p.provider_identity)
	put_string(out, "selector_digest", digest_text(&p.selector_digest))
	put_string(out, "path_map_digest", digest_text(&p.path_map_digest), true)
	put_string(out, "plan_digest", digest_text(&p.digest))
	put_actions(out, f, p.actions)
	gostd.json_append_raw(out, ",\"conflicts\":[")
	for &conflict, i in p.conflicts {
		if i > 0 do gostd.json_append_raw(out, ",")
		gostd.json_append_raw(out, "{\"entry_id\":")
		put_json_string(out, digest_text(&conflict.entry_id))
		put_string(out, "reason", conflict.reason)
		put_bool(out, "local_present", conflict.local)
		put_bool(out, "remote_present", conflict.remote)
		put_bool(out, "baseline_present", conflict.baseline, true)
		put_bool(out, "remote_delete_allowed", conflict.remote_delete_allowed, true)
		gostd.json_append_raw(out, "}")
	}
	gostd.json_append_raw(out, "]")
	if p.maintenance != "" {
		gostd.json_append_raw(out, ",\"maintenance\":")
		gostd.json_append_raw(out, p.maintenance)
	}
	gostd.json_append_raw(out, "}")
}

put_checkpoint :: proc(out: ^gostd.Json_Out, f: ^Format, c: ^Checkpoint) {
	gostd.json_append_raw(out, "{\"format\":1")
	put_string(out, "operation", operation_name(c.operation))
	put_string(out, "provider_identity", c.provider_identity)
	put_string(out, "selector_digest", digest_text(&c.selector_digest))
	put_string(out, "plan_digest", digest_text(&c.plan_digest))
	put_actions(out, f, c.actions)
	put_string(out, "phase", phase_name(c.phase))
	gostd.json_append_raw(out, ",\"confirmed\":[")
	for &confirmed, i in c.confirmed {
		if i > 0 do gostd.json_append_raw(out, ",")
		gostd.json_append_raw(out, "{\"action_id\":")
		put_json_string(out, digest_text(&confirmed.action_id))
		put_string(out, "secret_id", confirmed.record_id, true)
		put_string(out, "revision", confirmed.revision, true)
		gostd.json_append_raw(out, "}")
	}
	gostd.json_append_raw(out, "]}")
}

put_upgrade :: proc(out: ^gostd.Json_Out, f: ^Format, u: ^Upgrade) {
	gostd.json_append_raw(out, "{\"old\":")
	f.put_pin(out, &u.old)
	gostd.json_append_raw(out, ",\"new\":")
	f.put_pin(out, &u.new)
	put_string(out, "phase", upgrade_phase_name(u.phase))
	gostd.json_append_raw(out, "}")
}

Hash_Out :: struct {
	hash: sha2.Context_256,
	buffer: [1024]byte,
	used: int,
}

hash_output :: proc(h: ^Hash_Out) -> gostd.Json_Out {
	h.used = 0
	sha2.init_256(&h.hash)
	return {sink_data = h, sink = hash_bytes}
}

@(private)
hash_bytes :: proc(data: rawptr, bytes: []byte) {
	h := cast(^Hash_Out)data
	if len(bytes) > len(h.buffer) - h.used {
		sha2.update(&h.hash, h.buffer[:h.used])
		h.used = 0
	}
	if len(bytes) >= len(h.buffer) {
		sha2.update(&h.hash, bytes)
	} else {
		copy(h.buffer[h.used:], bytes)
		h.used += len(bytes)
	}
}

hash_result :: proc(h: ^Hash_Out) -> Digest {
	sha2.update(&h.hash, h.buffer[:h.used])
	return finish_sha256(&h.hash)
}

digest_less :: proc(left, right: Digest) -> bool {
	l, r := left, right
	return digest_text(&l) < digest_text(&r)
}

finish_plan :: proc(p: ^Plan, f: ^Format, _: mem.Allocator) -> fault.Error {
	hash: Hash_Out
	for &action in p.actions {
		out := hash_output(&hash)
		action.id = {}
		put_action(&out, f, &action)
		action.id = hash_result(&hash)
	}
	slice.sort_by(p.actions, proc(a, b: Action) -> bool { return digest_less(a.entry_id, b.entry_id) })
	slice.sort_by(p.conflicts, proc(a, b: Conflict) -> bool { return digest_less(a.entry_id, b.entry_id) })
	p.digest = {}
	out := hash_output(&hash)
	put_plan(&out, f, p)
	p.digest = hash_result(&hash)
	return {}
}

@(private)
valid_digest :: proc(digest: ^Digest) -> bool { return is_lower_hex(digest_text(digest), 64) }

check_plan :: proc(p: ^Plan, f: ^Format, a: mem.Allocator) -> fault.Error {
	if p == nil || !is_lower_hex(p.provider_identity, 64) || !valid_digest(&p.selector_digest) || !valid_digest(&p.digest) {
		return fault.fixed(1, "sync plan has invalid format or digest pins")
	}
	final := p^
	var_err: mem.Allocator_Error
	final.actions, var_err = slice.clone(p.actions, a)
	if var_err != nil do return fault.out_of_memory()
	defer delete(final.actions, a)
	final.conflicts, var_err = slice.clone(p.conflicts, a)
	if var_err != nil do return fault.out_of_memory()
	defer delete(final.conflicts, a)
	_ = finish_plan(&final, f, a)
	for &action, i in p.actions {
		want := &final.actions[i]
		if action.id != want.id {
			return message(a, "sync action digest does not match its contents: got %s want %s", digest_text(&action.id), digest_text(&want.id))
		}
	}
	if p.digest != final.digest do return message(a, "sync plan digest does not match its contents: got %s want %s", digest_text(&p.digest), digest_text(&final.digest))
	for &action, i in p.actions {
		id := digest_text(&action.id)
		if !valid_digest(&action.id) || !valid_digest(&action.entry_id) || entry_id(action.identity) != action.entry_id {
			return quoted_error("sync action %s has invalid identity pins", id, a)
		}
		if i > 0 && p.actions[i-1].entry_id == action.entry_id {
			return message(a, "duplicate planned entry %s", digest_text(&action.entry_id))
		}
		if action.pinned {
			pin := &action.pin
			if pin.boundary.identity != p.provider_identity || pin.boundary.realm != action.identity.realm || pin.machine != action.identity.machine {
				return message(a, "action %s precondition crosses a pinned boundary", id)
			}
			metadata_ok := valid_digest(&pin.metadata_sha256) if f.has_metadata else pin.name == "" && pin.metadata_sha256 == {}
			if !metadata_ok || !valid_digest(&pin.value_sha256) do return message(a, "action %s has invalid content hashes", id)
		}
		writes := kernel.effect(target_side(p.operation), action.kind, action.resolution) == .Write_Remote
		has_value := action.intended_value_sha256 != {}
		metadata_ok := true
		if f.has_metadata {
			if has_value do metadata_ok = action.intended_name != "" && valid_digest(&action.intended_metadata_sha256)
		} else {
			metadata_ok = action.intended_name == "" && action.intended_metadata_sha256 == {}
		}
		if !metadata_ok || (writes && !has_value) || (has_value && !valid_digest(&action.intended_value_sha256)) {
			return message(a, "action %s has invalid intended remote content pins", id)
		}
	}
	return {}
}

// Lookup borrows from the decoded document. Exact lookup is used for object keys.
json_get :: proc(object: gostd.Json_Value, name: string) -> gostd.Json_Value {
	for i := len(object.members)-1; i >= 0; i -= 1 {
		if object.members[i].name == name do return object.members[i].value
	}
	return {}
}

json_kind_name :: proc(value: gostd.Json_Value) -> string {
	names := [?]string{"null", "bool", "number", "string", "array", "object"}
	return names[value.kind]
}
