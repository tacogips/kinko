package iroh

import "core:mem"

import "../fault"
import "../gostd"
import "../sync/model"
import iroh_peers "peers"

FORMAT := model.Format{
	check_context = check_context,
	in_boundary = in_boundary,
	observe = observe,
	check_pin = check_pin,
	open_state = open_state,
	put_identity = put_identity,
	put_pin = put_pin,
}

boundary_identity :: proc(other: iroh_peers.Id) -> model.Digest {
	id := iroh_peers.id_text(other)
	return model.sha256_parts({"kinko.iroh.provider.v1", string(id[:])})
}

@(private)
check_context :: proc(c: ^model.Context, _: mem.Allocator) -> fault.Error {
	if c == nil || c.boundary.realm != "" || len(c.boundary.attributes) != 0 {
		return fault.fixed(1, "invalid peer boundary")
	}
	return model.check_boundary(c.boundary)
}

@(private)
record_identity :: proc(c: ^model.Context, r: ^model.Record) -> model.Identity {
	return {
		provider = c.boundary.identity,
		realm = c.boundary.realm,
		machine = c.machine,
		scope = model.attribute(r.attributes, "scope"),
		profile = model.attribute(r.attributes, "profile"),
		path = model.attribute(r.attributes, "path"),
		key = model.attribute(r.attributes, "key"),
	}
}

@(private)
in_boundary :: proc(c: ^model.Context, r: ^model.Record) -> bool {
	if c == nil || r == nil do return false
	err := check_wire_identity(record_identity(c, r), context.temp_allocator)
	defer fault.destroy(&err)
	return err.kind == .None
}

@(private)
observe :: proc(c: ^model.Context, records: []model.Record, a: mem.Allocator) -> ([]model.Observed, fault.Error) {
	if err := check_context(c, a); err.kind != .None do return nil, err
	out, ae := make([]model.Observed, len(records), a)
	if ae != nil do return nil, fault.out_of_memory()
	published := false
	defer if !published do delete(out, a)
	seen, seen_err := make(map[model.Digest]bool, len(records), a)
	if seen_err != nil do return nil, fault.out_of_memory()
	defer delete(seen)
	for &r, i in records {
		id := record_identity(c, &r)
		if err := check_wire_identity(id, a); err.kind != .None do return nil, err
		entry := model.entry_id(id)
		if entry in seen do return nil, fault.fixed(1, "duplicate peer identity")
		if _, insert_err := map_insert(&seen, entry, true); insert_err != nil do return nil, fault.out_of_memory()
		pin := model.Pin{boundary = c.boundary, machine = c.machine, value_sha256 = model.sha256_hex(r.value)}
		out[i] = {entry, id, &r, pin}
	}
	published = true
	return out, {}
}

@(private)
check_pin :: proc(pin: ^model.Pin, r: ^model.Record, a: mem.Allocator) -> fault.Error {
	if pin == nil || r == nil do return fault.fixed(1, "missing peer pin or record")
	ctx := model.Context{boundary = {identity = pin.boundary.identity}, machine = pin.machine}
	if err := check_context(&ctx, a); err.kind != .None do return err
	if err := check_wire_identity(record_identity(&ctx, r), a); err.kind != .None do return err
	if pin.id != "" || pin.name != "" || pin.revision != "" || pin.metadata_sha256 != {} ||
	   pin.boundary.realm != "" || len(pin.boundary.attributes) != 0 || pin.value_sha256 != model.sha256_hex(r.value) {
		return fault.fixed(1, "peer record changed")
	}
	return {}
}

@(private)
open_state :: proc(_: string, _: mem.Allocator) -> (model.Stored, fault.Error) {
	return {}, fault.fixed(1, "peer sync keeps no state")
}

@(private)
put_identity :: proc(out: ^gostd.Json_Out, id: ^model.Identity) {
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
put_pin :: proc(out: ^gostd.Json_Out, p: ^model.Pin) {
	gostd.json_append_raw(out, "{\"provider_identity\":")
	gostd.json_append_string(out, p.boundary.identity)
	model.put_string(out, "machine", p.machine)
	model.put_string(out, "record", p.id, true)
	model.put_string(out, "revision", p.revision, true)
	model.put_string(out, "value_sha256", model.digest_text(&p.value_sha256))
	gostd.json_append_raw(out, "}")
}
