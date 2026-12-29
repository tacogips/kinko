#+test
package parity_iroh_formats

import "core:slice"
import "core:mem"
import "core:testing"

import "../../../src/fault"
import "../../../src/iroh"
import peers "../../../src/iroh/peers"
import "../../../src/provider"
import "../../../src/secret"
import "../../../src/sync/model"
import "../../fixture"

@(rodata)
wire_payload := #load("../../vectors/iroh-formats/payload.bin", []byte)

make_entries :: proc() -> [2]provider.Mutation {
	return {
		{identity = {provider = "ignored", machine = "source", profile = "test",
		             scope = model.SCOPE_PATH, path = "logical:root/demo", key = "ALPHA"}, value = "café\x00"},
		{identity = {scope = model.SCOPE_SHARED, key = "ZED"}, value = "example"},
	}
}

@(test)
canonical_payload_and_stateless_records :: proc(t: ^testing.T) {
	a := context.allocator
	items := make_entries()
	size, err := iroh.check_payload(items[:])
	testing.expect(t, err.kind == .None && size == len(wire_payload))
	wire: secret.Secret
	secret.init(&wire, a)
	defer secret.destroy(&wire)
	if err = iroh.encode_payload(items[:], &wire, a); !testing.expect(t, err.kind == .None) do return
	testing.expect(t, slice.equal(wire.data[:wire.used], wire_payload))

	arena: secret.Arena
	secret.arena_init(&arena, a)
	defer secret.arena_destroy(&arena)
	records, ok := iroh.decode_payload(wire.data[:wire.used], secret.arena_allocator(&arena))
	if !testing.expect(t, ok && len(records) == 2) do return
	testing.expect(t, records[0].value == items[1].value && records[1].value == items[0].value)
	testing.expect(t, records[0].id == "" && records[0].metadata == "" && records[0].name == "" && records[0].revision == "")
	testing.expect(t, model.attribute(records[0].attributes, "scope") == model.SCOPE_SHARED)
	testing.expect(t, model.attribute(records[1].attributes, "scope") == model.SCOPE_PATH)
	testing.expect(t, model.attribute(records[1].attributes, "path") == "logical:root/demo")

	id, id_ok := peers.parse_id(PUBLIC_ID)
	if !testing.expect(t, id_ok) do return
	digest := iroh.boundary_identity(id)
	ctx := model.Context{boundary = {identity = model.digest_text(&digest)}, machine = "local-machine"}
	format := &iroh.FORMAT
	testing.expect(t, !format.has_metadata && format.read_state == nil && format.write_state == nil && format.forget == nil)
	testing.expect(t, format.check_context(&ctx, a).kind == .None)
	testing.expect(t, format.in_boundary(&ctx, &records[0]))
	observed, observe_err := format.observe(&ctx, records, a)
	defer delete(observed, a)
	if !testing.expect(t, observe_err.kind == .None && len(observed) == 2) do return
	pin := observed[0].pin
	testing.expect(t, observed[0].identity.machine == ctx.machine && observed[0].identity.provider == ctx.boundary.identity)
	testing.expect(t, format.check_pin(&pin, &records[0], a).kind == .None)
	testing.expect(t, format.check_pin(&pin, &records[1], a).kind != .None)
	for bad in 0..<8 {
		changed := pin
		switch bad {
		case 0: changed.id = "foreign"
		case 1: changed.name = "foreign"
		case 2: changed.revision = "foreign"
		case 3: changed.metadata_sha256 = digest
		case 4: changed.value_sha256 = {}
		case 5: changed.boundary.realm = "foreign"
		case 6: changed.boundary.attributes = {{name = "foreign"}}
		case 7: changed.boundary.identity = "invalid"
		}
		pin_err := format.check_pin(&changed, &records[0], a)
		testing.expect(t, pin_err.kind != .None)
		fault.destroy(&pin_err)
	}
	duplicate := [2]model.Record{records[0], records[0]}
	duplicate_rows, duplicate_err := format.observe(&ctx, duplicate[:], a)
	testing.expect(t, len(duplicate_rows) == 0 && duplicate_err.kind != .None)
	fault.destroy(&duplicate_err)
	bad_ctx := ctx
	bad_ctx.boundary.realm = "foreign"
	testing.expect(t, format.check_context(&bad_ctx, a).kind != .None)
	_, state_err := format.open_state("", a)
	testing.expect(t, state_err.text == "peer sync keeps no state")
}

put_size :: proc(bytes: []byte) {
	size := len(bytes)
	bytes[8], bytes[9], bytes[10], bytes[11] = byte(size), byte(size >> 8), byte(size >> 16), byte(size >> 24)
}

expect_invalid_payload :: proc(t: ^testing.T, wire: []byte) {
	arena: secret.Arena
	secret.arena_init(&arena, context.allocator)
	defer secret.arena_destroy(&arena)
	rows, ok := iroh.decode_payload(wire, secret.arena_allocator(&arena))
	testing.expect(t, !ok && rows == nil)
}

@(test)
payload_rejects_noncanonical_and_truncated_input :: proc(t: ^testing.T) {
	a := context.allocator
	prefix :: 8 + 4 + 1 + len("secret-entry/v1") + 4
	first_entry :: 11 + len("ZED") + len("example")
	bytes, ae := make([]byte, len(wire_payload)+1, a)
	if !testing.expect(t, ae == nil) do return
	defer delete(bytes, a)
	for n in 0..<len(wire_payload) {
		copy(bytes, wire_payload)
		expect_invalid_payload(t, bytes[:n])
		if n >= iroh.PAYLOAD_HEADER {
			put_size(bytes[:n])
			expect_invalid_payload(t, bytes[:n])
		}
	}
	copy(bytes, wire_payload)
	put_size(bytes)
	expect_invalid_payload(t, bytes)
	for patch in ([?]struct{at: int, byte_: byte}{
		{0, 'K'}, {8, 0}, {12, 0}, {13, 'x'}, {prefix-4, 0}, {prefix-2, 2},
		{prefix, 2}, {prefix+1, 255}, {prefix+5, 255}, {prefix+7, ' '},
		{prefix+10, 255}, {prefix+14, 0xff}, {prefix+first_entry, 0},
		{prefix+first_entry+3, 0xff}, {prefix+first_entry+9, 'x'},
	}) {
		copy(bytes, wire_payload)
		bytes[patch.at] = patch.byte_
		expect_invalid_payload(t, bytes[:len(wire_payload)])
	}
	// Reverse valid entries, then repeat a valid shared entry.
	copy(bytes, wire_payload)
	second_at := prefix + first_entry
	n := copy(bytes[prefix:], wire_payload[second_at:])
	copy(bytes[prefix+n:], wire_payload[prefix:second_at])
	expect_invalid_payload(t, bytes[:len(wire_payload)])
	copy(bytes[prefix:prefix+first_entry], wire_payload[prefix:second_at])
	copy(bytes[second_at:second_at+first_entry], wire_payload[prefix:second_at])
	put_size(bytes[:second_at+first_entry])
	expect_invalid_payload(t, bytes[:second_at+first_entry])
}

@(test)
payload_limits_and_allocation_failures :: proc(t: ^testing.T) {
	a := context.allocator
	counted, count_err := make([]provider.Mutation, iroh.PAYLOAD_COUNT_MAX + 1, a)
	if !testing.expect(t, count_err == nil) do return
	defer delete(counted, a)
	for &item in counted do item.identity = {scope = model.SCOPE_SHARED, key = "K"}
	_, exact_count := iroh.check_payload(counted[:iroh.PAYLOAD_COUNT_MAX])
	_, too_many := iroh.check_payload(counted)
	testing.expect(t, exact_count.kind == .None && too_many.text == iroh.PAYLOAD_TOO_LARGE)
	items := [1]provider.Mutation{{identity = {scope = model.SCOPE_SHARED, key = "K"}}}
	overhead, err := iroh.check_payload(items[:])
	if !testing.expect(t, err.kind == .None) do return
	big, big_err := make([]byte, iroh.PAYLOAD_MAX - overhead + 1, a)
	if !testing.expect(t, big_err == nil) do return
	defer delete(big, a)
	items[0].value = string(big[:len(big)-1])
	size, at_limit := iroh.check_payload(items[:])
	testing.expect(t, size == iroh.PAYLOAD_MAX && at_limit.kind == .None)
	items[0].value = string(big)
	_, above := iroh.check_payload(items[:])
	testing.expect(t, above.text == iroh.PAYLOAD_TOO_LARGE)
	for &b in big[:65_536] do b = 'A'
	items[0].value = ""
	items[0].identity.key = string(big[:65_535])
	_, key_exact := iroh.check_payload(items[:])
	items[0].identity.key = string(big[:65_536])
	_, key_above := iroh.check_payload(items[:])
	testing.expect(t, key_exact.kind == .None && key_above.text == iroh.PAYLOAD_TOO_LARGE)
	items[0].identity = {scope = model.SCOPE_PATH, path = "local:/tmp", profile = string(big[:65_535]), key = "K"}
	_, profile_exact := iroh.check_payload(items[:])
	items[0].identity.profile = string(big[:65_536])
	_, profile_above := iroh.check_payload(items[:])
	testing.expect(t, profile_exact.kind == .None && profile_above.text == iroh.PAYLOAD_TOO_LARGE)
	copy(big, "local:/")
	items[0].identity.profile = "P"
	items[0].identity.path = string(big[:65_535])
	_, path_exact := iroh.check_payload(items[:])
	items[0].identity.path = string(big[:65_536])
	_, path_above := iroh.check_payload(items[:])
	testing.expect(t, path_exact.kind == .None && path_above.text == iroh.PAYLOAD_TOO_LARGE)

	fixture_entries := make_entries()
	for fail_at in 1..=2 {
		needles := [?][]byte{transmute([]byte)fixture_entries[1].value}
		w: fixture.Wiping
		f := Fail_Alloc{backing = fixture.wiping_allocator(&w, needles[:]), fail_at = fail_at}
		allocator := mem.Allocator{fail_allocation, &f}
		out: secret.Secret
		secret.init(&out, allocator)
		encode_err := iroh.encode_payload(fixture_entries[:], &out, allocator)
		testing.expect(t, encode_err.kind == .Out_Of_Memory && out.used == 0)
		secret.destroy(&out)
		testing.expect(t, w.blocks == nil && !w.failed)
	}
}
