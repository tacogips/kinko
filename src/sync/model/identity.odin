package model

import "core:crypto/sha2"
import "core:fmt"
import "core:mem"
import "core:strings"
import "../../fault"
import "../../gostd"
import "../../secrets/keys"

check_key :: keys.validate_env_key

sha256_parts :: proc(parts: []string) -> Digest {
	hash: sha2.Context_256
	sha2.init_256(&hash)
	for part, i in parts {
		if i != 0 do sha2.update(&hash, {0})
		sha2.update(&hash, transmute([]byte)part)
	}
	return finish_sha256(&hash)
}

finish_sha256 :: proc(hash: ^sha2.Context_256) -> Digest {
	raw: [32]byte
	sha2.final(hash, raw[:])
	hex := "0123456789abcdef"
	digest: Digest
	for b, i in raw {
		digest[2*i] = hex[b >> 4]
		digest[2*i+1] = hex[b & 15]
	}
	return digest
}

sha256_hex := proc(data: string) -> Digest { return sha256_parts({data}) }

entry_id :: proc(id: Identity) -> Digest {
	return sha256_parts({"kinko.sync.entry.v2", id.provider, id.realm, id.machine, id.profile, id.scope, id.path, id.key})
}

// The string borrows the digest.
digest_text :: proc(d: ^Digest) -> string {
	if d^ == {} do return ""
	return string(d[:])
}

digest_from_text :: proc(s: string) -> (Digest, bool) {
	if !is_lower_hex(s, 64) do return {}, false
	d: Digest
	copy(d[:], s)
	return d, true
}

is_lower_hex := proc(s: string, length: int) -> bool {
	if len(s) != length do return false
	for i in 0..<len(s) {
		b := s[i]
		if !(b >= '0' && b <= '9') && !(b >= 'a' && b <= 'f') do return false
	}
	return true
}

check_boundary :: proc(b: Boundary) -> fault.Error {
	if !is_lower_hex(b.identity, 64) do return fault.fixed(1, "provider identity must be a SHA-256 digest")
	return {}
}

check_identity :: proc(id: Identity, a: mem.Allocator) -> fault.Error {
	if err := check_key(id.key, a); err.kind != .None do return fault.wrap(err, "key is invalid", a)
	switch id.scope {
	case SCOPE_SHARED:
		if id.profile != "" || id.path != "" do return fault.fixed(1, "shared identity must not include profile or path")
	case SCOPE_PATH:
		if id.profile == "" do return fault.fixed(1, "path identity profile is required")
		if err := check_path_selector(id.path, a); err.kind != .None do return fault.wrap(err, "path identity is invalid", a)
	case:
		return quoted_error("unsupported scope kind %s", id.scope, a)
	}
	return {}
}

// Formatting uses Go quoting for identifiers supplied as data.
quoted_error :: proc(pattern, value: string, a: mem.Allocator) -> fault.Error {
	q, err := gostd.quote(value, a)
	if err != nil do return fault.out_of_memory()
	defer delete(q, a)
	return message(a, pattern, q)
}

message :: proc(a: mem.Allocator, pattern: string, args: ..any) -> fault.Error {
	text := fmt.tprintf(pattern, ..args)
	return fault.fail(1, text, allocator = a)
}

quoted_wrap :: proc(err: fault.Error, pattern, value: string, a: mem.Allocator) -> fault.Error {
	if err.kind == .Out_Of_Memory do return err
	q, alloc_err := gostd.quote(value, a)
	if alloc_err != nil {
		owned := err
		fault.destroy(&owned)
		return fault.out_of_memory()
	}
	defer delete(q, a)
	return fault.wrap(err, fmt.tprintf(pattern, q), a)
}

// The caller owns the identity. Any matching context fields share the already
// cloned context strings.
clone_identity :: proc(id: Identity, a: mem.Allocator, owned_context: ^Context = nil) -> (Identity, fault.Error) {
	out := id
	c: ^Context = owned_context
	fallback: Context
	if c == nil do c = &fallback
	scope := SCOPE_SHARED if id.scope == SCOPE_SHARED else SCOPE_PATH
	fields := [?]struct { field: ^string, owned: string }{
		{&out.provider, c.boundary.identity}, {&out.realm, c.boundary.realm}, {&out.machine, c.machine},
		{&out.profile, ""}, {&out.scope, scope}, {&out.path, ""}, {&out.key, ""},
	}
	for field in fields {
		if field.field^ == field.owned {
			field.field^ = field.owned
			continue
		}
		cloned, err := strings.clone(field.field^, a)
		if err != nil do return {}, fault.out_of_memory()
		field.field^ = cloned
	}
	return out, {}
}

attribute :: proc(attrs: []Attribute, name: string) -> string {
	for attr in attrs {
		if attr.name == name do return attr.value
	}
	return ""
}

clone_boundary :: proc(b: Boundary, a: mem.Allocator) -> (Boundary, fault.Error) {
	out := b
	alloc_err: mem.Allocator_Error
	out.identity, alloc_err = strings.clone(b.identity, a)
	if alloc_err != nil do return {}, fault.out_of_memory()
	out.realm, alloc_err = strings.clone(b.realm, a)
	if alloc_err != nil do return {}, fault.out_of_memory()
	out.attributes, alloc_err = make([]Attribute, len(b.attributes), a)
	if alloc_err != nil do return {}, fault.out_of_memory()
	for attr, i in b.attributes {
		out.attributes[i].name, alloc_err = strings.clone(attr.name, a)
		if alloc_err != nil do return {}, fault.out_of_memory()
		out.attributes[i].value, alloc_err = strings.clone(attr.value, a)
		if alloc_err != nil do return {}, fault.out_of_memory()
	}
	return out, {}
}

clone_context :: proc(c: Context, a: mem.Allocator) -> (Context, fault.Error) {
	out := c
	boundary, err := clone_boundary(c.boundary, a)
	if err.kind != .None do return {}, err
	out.boundary = boundary
	alloc_err: mem.Allocator_Error
	out.machine, alloc_err = strings.clone(c.machine, a)
	if alloc_err != nil do return {}, fault.out_of_memory()
	out.path_maps, alloc_err = make([]Path_Map, len(c.path_maps), a)
	if alloc_err != nil do return {}, fault.out_of_memory()
	for m, i in c.path_maps {
		out.path_maps[i].anchor, alloc_err = strings.clone(m.anchor, a)
		if alloc_err != nil do return {}, fault.out_of_memory()
		out.path_maps[i].root, alloc_err = strings.clone(m.root, a)
		if alloc_err != nil do return {}, fault.out_of_memory()
	}
	return out, {}
}
