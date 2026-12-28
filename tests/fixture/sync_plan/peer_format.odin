package sync_plan

import "core:encoding/json"
import "core:mem"
import "core:slice"
import "core:strings"
import "../../../src/fault"
import "../../../src/gostd"
import "../../../src/sync/model"

PEER_FORMAT := model.Format{
	check_context = peer_check_context,
	in_boundary = peer_in_boundary, observe = peer_observe, check_pin = peer_check_pin,
	open_state = peer_open_state, read_state = peer_read_state, write_state = peer_write_state,
	put_identity = peer_put_identity, put_pin = peer_put_pin,
}

// The fixture transports the entry identity in an opaque field and has no remote metadata.
peer_record :: proc(id: model.Identity, value: string, a: mem.Allocator) -> model.Record {
	payload, err := json.marshal(id, allocator = a)
	assert(err == nil)
	return {metadata = string(payload), value = value}
}

@(private)
peer_check_context :: proc(c: ^model.Context, _: mem.Allocator) -> fault.Error {
	if c == nil do return fault.fixed(1, "missing peer context")
	if c.boundary.realm != "" || len(c.boundary.attributes) != 0 do return fault.fixed(1, "unexpected peer boundary")
	return model.check_boundary(c.boundary)
}

@(private)
peer_identity :: proc(r: ^model.Record, a: mem.Allocator) -> (model.Identity, fault.Error) {
	id: model.Identity
	if err := json.unmarshal(transmute([]byte)r.metadata, &id, allocator = a); err != nil {
		return {}, fault.fixed(1, "invalid peer identity")
	}
	if err := model.check_identity(id, a); err.kind != .None do return {}, err
	return id, {}
}

@(private)
peer_in_boundary :: proc(c: ^model.Context, r: ^model.Record) -> bool {
	id, err := peer_identity(r, context.temp_allocator)
	return err.kind == .None && id.provider == c.boundary.identity && id.machine == c.machine && id.realm == ""
}

@(private)
peer_observe :: proc(c: ^model.Context, records: []model.Record, a: mem.Allocator) -> ([]model.Observed, fault.Error) {
	out, alloc_err := make([]model.Observed, len(records), a)
	if alloc_err != nil do return nil, fault.out_of_memory()
	seen, seen_err := make(map[model.Digest]bool, len(records), a)
	if seen_err != nil do return nil, fault.out_of_memory()
	defer delete(seen)
	for &r, i in records {
		id, err := peer_identity(&r, a)
		if err.kind != .None do return nil, err
		if id.provider != c.boundary.identity || id.machine != c.machine || id.realm != "" do return nil, fault.fixed(1, "peer record crosses the pinned boundary")
		entry := model.entry_id(id)
		if entry in seen do return nil, fault.fixed(1, "duplicate peer identity")
		if _, insert_err := map_insert(&seen, entry, true); insert_err != nil do return nil, fault.out_of_memory()
		pin := model.Pin{boundary = c.boundary, machine = c.machine, value_sha256 = model.sha256_hex(r.value)}
		pin.id, alloc_err = strings.clone(r.id, a)
		if alloc_err != nil do return nil, fault.out_of_memory()
		pin.revision, alloc_err = strings.clone(r.revision, a)
		if alloc_err != nil do return nil, fault.out_of_memory()
		out[i] = {entry, id, &r, pin}
	}
	return out, {}
}

@(private)
peer_check_pin :: proc(pin: ^model.Pin, r: ^model.Record, a: mem.Allocator) -> fault.Error {
	if pin == nil || r == nil do return fault.fixed(1, "missing peer pin or record")
	id, err := peer_identity(r, a)
	if err.kind != .None do return err
	if pin.boundary.identity != id.provider || pin.machine != id.machine || pin.revision != r.revision || pin.id != r.id || pin.value_sha256 != model.sha256_hex(r.value) {
		return fault.fixed(1, "peer record changed")
	}
	return {}
}

@(private)
peer_put_identity :: proc(out: ^gostd.Json_Out, id: ^model.Identity) {
	gostd.json_append_raw(out, "{\"provider\":")
	gostd.json_append_string(out, id.provider)
	model.put_string(out, "machine", id.machine)
	model.put_string(out, "profile", id.profile, true)
	model.put_string(out, "scope", id.scope)
	model.put_string(out, "path", id.path, true)
	model.put_string(out, "key", id.key)
	gostd.json_append_raw(out, "}")
}

@(private)
peer_put_pin :: proc(out: ^gostd.Json_Out, p: ^model.Pin) {
	gostd.json_append_raw(out, "{\"provider_identity\":")
	gostd.json_append_string(out, p.boundary.identity)
	model.put_string(out, "machine", p.machine)
	model.put_string(out, "record", p.id, true)
	model.put_string(out, "revision", p.revision, true)
	model.put_string(out, "value_sha256", model.digest_text(&p.value_sha256))
	gostd.json_append_raw(out, "}")
}

@(private)
Peer_State :: struct {
	baselines: []model.Baseline,
	owners: []model.Owner,
}

@(private)
peer_open_state :: proc(text: string, a: mem.Allocator) -> (model.Stored, fault.Error) {
	stored := model.Stored{format = 2, text = text}
	_, err := peer_read_state(&stored, nil, a)
	if err.kind != .None do return {}, err
	return stored, {}
}

@(private)
peer_read_state :: proc(s: ^model.Stored, _: ^model.Context, a: mem.Allocator) -> (model.State, fault.Error) {
	if s == nil || s.format == 0 do return {}, {}
	object: Peer_State
	if err := json.unmarshal(transmute([]byte)s.text, &object, allocator = a); err != nil {
		return {}, fault.fixed(1, "invalid peer test state")
	}
	return {baselines = object.baselines, owners = object.owners}, {}
}

@(private)
peer_write_state :: proc(s: ^model.Stored, e: ^model.Edit, a: mem.Allocator) -> (string, fault.Error) {
	assert(e.checkpoint == nil && e.upgrade == nil)
	state, err := peer_read_state(s, e.ctx, a)
	if err.kind != .None do return "", err
	entries, entry_err := make(map[model.Digest]model.Baseline, len(state.baselines), a)
	if entry_err != nil do return "", fault.out_of_memory()
	defer delete(entries)
	owners, owner_err := make(map[model.Digest]model.Owner, len(state.owners), a)
	if owner_err != nil do return "", fault.out_of_memory()
	defer delete(owners)
	for b in state.baselines {
		if _, failure := map_insert(&entries, b.id, b); failure != nil do return "", fault.out_of_memory()
	}
	for o in state.owners {
		if _, failure := map_insert(&owners, o.id, o); failure != nil do return "", fault.out_of_memory()
	}
	for &change in e.changes {
		switch change.what {
		case .Record:
			b := change.baseline
			b.stored_key, _ = strings.clone(model.digest_text(&change.id), a)
			if b.stored_key == "" do return "", fault.out_of_memory()
			if _, failure := map_insert(&entries, change.id, b); failure != nil do return "", fault.out_of_memory()
			if o, present := change.owner.?; present && o.record_id != "" {
				o.stored_key = b.stored_key
				if _, failure := map_insert(&owners, change.id, o); failure != nil do return "", fault.out_of_memory()
			}
		case .Drop, .Drop_Owned: delete_key(&entries, change.id)
		case .Keep:
		}
		if change.what == .Drop_Owned do delete_key(&owners, change.id)
	}
	for id in e.disown do delete_key(&owners, id)
	wire: Peer_State
	alloc_err: mem.Allocator_Error
	wire.baselines, alloc_err = make([]model.Baseline, len(entries), a)
	if alloc_err != nil do return "", fault.out_of_memory()
	wire.owners, alloc_err = make([]model.Owner, len(owners), a)
	if alloc_err != nil do return "", fault.out_of_memory()
	i := 0
	for _, b in entries {
		wire.baselines[i] = b
		i += 1
	}
	i = 0
	for _, o in owners {
		wire.owners[i] = o
		i += 1
	}
	slice.sort_by(wire.baselines, proc(l, r: model.Baseline) -> bool { return l.stored_key < r.stored_key })
	slice.sort_by(wire.owners, proc(l, r: model.Owner) -> bool { return l.stored_key < r.stored_key })
	data, encode_err := json.marshal(wire, allocator = a)
	if encode_err != nil do return "", fault.fixed(1, "encode peer test state")
	return string(data), {}
}
