package iroh

import "core:mem"
import "core:slice"
import "core:unicode/utf8"

import "../fault"
import "../provider"
import "../secret"
import "../sync/model"
import iroh_kernel "kernel"

PAYLOAD_MAX :: 64 * 1024 * 1024
PAYLOAD_COUNT_MAX :: 65_536
PAYLOAD_HEADER :: 12
PAYLOAD_TOO_LARGE :: "The selection is too large for one send."

@(private)
PAYLOAD_MAGIC :: "kinkopl1"
@(private)
PAYLOAD_KIND :: "secret-entry/v1"
@(private)
PAYLOAD_PREFIX :: PAYLOAD_HEADER + 1 + len(PAYLOAD_KIND) + 4
@(private)
ENTRY_PREFIX :: 1 + 2 + 2 + 2 + 4

@(private)
bad_payload :: proc() -> fault.Error {
	return fault.fixed(11, "The selection is not valid for a peer send.", .Invalid)
}

@(private)
large_payload :: proc() -> fault.Error {
	return fault.fixed(11, PAYLOAD_TOO_LARGE, .Invalid)
}

@(private)
check_wire_identity :: proc(id: model.Identity, a: mem.Allocator) -> fault.Error {
	if !utf8.valid_string(id.profile) || !utf8.valid_string(id.path) ||
	   !utf8.valid_string(id.key) {
		return bad_payload()
	}
	err := model.check_identity(id, a)
	if err.kind == .None || err.kind == .Out_Of_Memory do return err
	fault.destroy(&err)
	return bad_payload()
}

@(private)
check_entry :: proc(id: model.Identity, value: string, a: mem.Allocator) -> fault.Error {
	if !utf8.valid_string(value) do return bad_payload()
	return check_wire_identity(id, a)
}

check_payload :: proc(items: []provider.Mutation) -> (int, fault.Error) {
	if len(items) > PAYLOAD_COUNT_MAX do return 0, large_payload()
	if len(items) == 0 do return 0, bad_payload()
	size := PAYLOAD_PREFIX
	for &item in items {
		id := &item.identity
		if len(id.profile) > int(max(u16)) || len(id.path) > int(max(u16)) || len(id.key) > int(max(u16)) {
			return 0, large_payload()
		}
		entry := ENTRY_PREFIX + len(id.profile) + len(id.path) + len(id.key)
		if !iroh_kernel.fits(u64(size + entry), u64(len(item.value)), PAYLOAD_MAX) do return 0, large_payload()
		size += entry + len(item.value)
	}
	for &item in items {
		if err := check_entry(item.identity, item.value, context.temp_allocator); err.kind != .None do return 0, err
	}
	return size, {}
}

@(private)
identity_less :: proc(a, b: model.Identity) -> bool {
	if a.scope != b.scope do return a.scope == model.SCOPE_SHARED
	if a.profile != b.profile do return a.profile < b.profile
	if a.path != b.path do return a.path < b.path
	return a.key < b.key
}

@(private)
put_short :: proc(dst: []byte, text: string) -> int {
	l := u16_bytes(u16(len(text)))
	copy(dst[:2], l[:])
	return 2 + copy(dst[2:], text)
}

encode_payload :: proc(items: []provider.Mutation, out: ^secret.Secret, a: mem.Allocator) -> fault.Error {
	assert(out.used == 0 && out.allocator.procedure != nil)
	size, err := check_payload(items)
	if err.kind != .None do return err
	order, ae := make([]^provider.Mutation, len(items), a)
	if ae != nil do return fault.out_of_memory()
	defer delete(order, a)
	for &item, i in items do order[i] = &item
	slice.sort_by(order, proc(a, b: ^provider.Mutation) -> bool {
		return identity_less(a.identity, b.identity)
	})
	for i in 1..<len(order) {
		if !identity_less(order[i-1].identity, order[i].identity) do return bad_payload()
	}

	backing := out.allocator
	bytes, alloc_err := make([]byte, size, backing)
	if alloc_err != nil do return fault.out_of_memory()
	copy(bytes[:8], PAYLOAD_MAGIC)
	length := u32_bytes(u32(size))
	copy(bytes[8:12], length[:])
	bytes[12] = len(PAYLOAD_KIND)
	copy(bytes[13:], PAYLOAD_KIND)
	count := u32_bytes(u32(len(items)))
	copy(bytes[PAYLOAD_PREFIX-4:PAYLOAD_PREFIX], count[:])
	at := PAYLOAD_PREFIX
	for item in order {
		bytes[at] = 0 if item.identity.scope == model.SCOPE_SHARED else 1
		at += 1
		at += put_short(bytes[at:], item.identity.profile)
		at += put_short(bytes[at:], item.identity.path)
		at += put_short(bytes[at:], item.identity.key)
		value_size := u32_bytes(u32(len(item.value)))
		copy(bytes[at:at+4], value_size[:])
		at += 4 + copy(bytes[at+4:], item.value)
	}
	assert(at == size)
	secret.destroy(out)
	out^ = {data = bytes, used = size, allocator = backing}
	return {}
}

// Inspect a complete header before reserving the receive buffer.
payload_size :: proc(header: []byte) -> (int, bool) {
	r := Wire_Reader{bytes = header}
	if string(take(&r, 8)) != PAYLOAD_MAGIC do return 0, false
	size := int(read_u32(&r))
	if r.bad || size < PAYLOAD_PREFIX + ENTRY_PREFIX + 1 || size > PAYLOAD_MAX do return 0, false
	return size, true
}

// The arena owns the records and attributes. Text borrows bytes.
decode_payload :: proc(bytes: []byte, arena: mem.Allocator) -> ([]model.Record, bool) {
	size, ok := payload_size(bytes)
	if !ok || size != len(bytes) do return nil, false
	r := Wire_Reader{bytes = bytes, at = PAYLOAD_HEADER}
	kind_size := read_byte(&r)
	kind := string(take(&r, int(kind_size)))
	if r.bad || kind != PAYLOAD_KIND do return nil, false
	err := provider.payload_supported(kind, arena)
	if err.kind != .None {
		fault.destroy(&err)
		return nil, false
	}
	count := int(read_u32(&r))
	if r.bad || count < 1 || count > PAYLOAD_COUNT_MAX ||
	   !iroh_kernel.fits(u64(r.at), u64(count * (ENTRY_PREFIX + 1)), u64(size)) {
		return nil, false
	}
	records, ae := make([]model.Record, count, arena)
	if ae != nil do return nil, false
	attrs, attr_err := make([]model.Attribute, count * 4, arena)
	if attr_err != nil {
		delete(records, arena)
		return nil, false
	}
	published := false
	defer if !published {
		delete(attrs, arena)
		delete(records, arena)
	}
	previous: model.Identity
	for &record, i in records {
		scope: string
		switch read_byte(&r) {
		case 0: scope = model.SCOPE_SHARED
		case 1: scope = model.SCOPE_PATH
		case: return nil, false
		}
		profile := string(take(&r, int(read_u16(&r))))
		path := string(take(&r, int(read_u16(&r))))
		key := string(take(&r, int(read_u16(&r))))
		value := string(take(&r, int(read_u32(&r))))
		if r.bad do return nil, false
		id := model.Identity{scope = scope, profile = profile, path = path, key = key}
		if e := check_entry(id, value, arena); e.kind != .None {
			owned := e
			fault.destroy(&owned)
			return nil, false
		}
		if i != 0 && !identity_less(previous, id) do return nil, false
		fields := attrs[i*4:i*4+4]
		fields[0] = {"scope", scope}
		fields[1] = {"profile", profile}
		fields[2] = {"path", path}
		fields[3] = {"key", key}
		record = {value = value, attributes = fields}
		previous = id
	}
	if r.at != len(bytes) do return nil, false
	published = true
	return records, true
}
