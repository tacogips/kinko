package iroh_peers

import "core:crypto"
import "core:encoding/base64"
import "core:mem"
import "core:strings"

import "../../fault"
import "../../gostd"
import "../../secret"

MAX_STATE :: 64 * 1024

@(private)
invalid_state :: proc() -> fault.Error {
	return fault.fixed(14, INVALID_STATE, .Invalid)
}

// Decode into an empty state. The caller retains and wipes the input.
decode :: proc(text: string, out: ^State, allocator: mem.Allocator) -> fault.Error {
	assert(!out.present && out.peers == nil && out.allocator.procedure == nil)
	if len(text) > MAX_STATE do return invalid_state()
	building := State{allocator = allocator}
	building.peers.allocator = allocator
	defer destroy(&building)
	if text != "" {
		err := decode_present(text, &building)
		if err.kind != .None do return err
	}
	out.present, out.peers, out.allocator = building.present, building.peers, allocator
	copy(out.key[:], building.key[:])
	building.peers = nil
	return {}
}

@(private)
decode_present :: proc(text: string, state: ^State) -> fault.Error {
	arena: secret.Arena
	secret.arena_init(&arena, state.allocator)
	defer secret.arena_destroy(&arena)
	doc: gostd.Json_Document
	defer gostd.json_destroy(&doc)
	parse_err := gostd.json_parse_borrowed(&doc, transmute([]byte)text, secret.arena_allocator(&arena))
	defer gostd.json_error_destroy(&parse_err)
	if parse_err.kind == .Out_Of_Memory do return fault.out_of_memory()
	if parse_err.kind != .None || doc.root.kind != .Object || len(doc.root.members) != 3 do return invalid_state()

	format, key, peers: gostd.Json_Value
	for m in doc.root.members {
		switch m.name {
		case "format": format = m.value
		case "secret_key": key = m.value
		case "peers": peers = m.value
		case: return invalid_state()
		}
	}
	if format.kind != .Number || format.raw != "1" || key.kind != .String ||
	   peers.kind != .Array || len(peers.items) > MAX_PEERS || len(key.text) != 44 {
		return invalid_state()
	}
	decoded, decode_err := base64.decode_into_buf(state.key[:], key.text, options = {.Strict})
	if decode_err != nil || len(decoded) != len(state.key) do return invalid_state()
	canonical: [44]byte
	defer crypto.zero_explicit(&canonical, size_of(canonical))
	encoded, encode_err := base64.encode_into_buf(canonical[:], state.key[:])
	assert(encode_err == nil)
	if crypto.compare_constant_time(encoded, transmute([]byte)key.text) != 1 ||
	   !key_present(&state.key) {
		return invalid_state()
	}
	if reserve(&state.peers, len(peers.items)) != nil do return fault.out_of_memory()
	previous := ""
	for item in peers.items {
		if item.kind != .Object || len(item.members) != 2 do return invalid_state()
		name, text_id: string
		for m in item.members {
			if m.value.kind != .String do return invalid_state()
			switch m.name {
			case "name": name = m.value.text
			case "id": text_id = m.value.text
			case: return invalid_state()
			}
		}
		id, ok := parse_id(text_id)
		if !ok || !check_name(name) || name <= previous do return invalid_state()
		for p in state.peers {
			if p.id == id do return invalid_state()
		}
		owned, err := strings.clone(name, state.allocator)
		if err != nil do return fault.out_of_memory()
		if _, ae := append(&state.peers, Peer{owned, id}); ae != nil {
			delete(owned, state.allocator)
			return fault.out_of_memory()
		}
		previous = name
	}
	state.present = true
	return {}
}

@(private)
Sink :: struct { target: ^secret.Secret, err: mem.Allocator_Error }

@(private)
write_secret :: proc(data: rawptr, bytes: []byte) {
	s := (^Sink)(data)
	if s.err == nil do s.err = secret.add(s.target, bytes)
}

encode :: proc(s: ^State, out: ^secret.Secret) -> fault.Error {
	assert(s.present && out.used == 0 && key_present(&s.key))
	key: [44]byte
	defer crypto.zero_explicit(&key, size_of(key))
	encoded, err := base64.encode_into_buf(key[:], s.key[:])
	assert(err == nil)
	sink := Sink{target = out}
	json := gostd.Json_Out{sink = write_secret, sink_data = &sink}
	gostd.json_append_raw(&json, "{\"format\":1,\"secret_key\":")
	gostd.json_append_string(&json, string(encoded))
	gostd.json_append_raw(&json, ",\"peers\":[")
	for p, i in s.peers {
		if i != 0 do gostd.json_append_raw(&json, ",")
		gostd.json_append_raw(&json, "{\"name\":")
		gostd.json_append_string(&json, p.name)
		gostd.json_append_raw(&json, ",\"id\":")
		id := id_text(p.id)
		gostd.json_append_string(&json, string(id[:]))
		gostd.json_append_raw(&json, "}")
	}
	gostd.json_append_raw(&json, "]}")
	if sink.err != nil {
		secret.destroy(out)
		return fault.out_of_memory()
	}
	return {}
}
