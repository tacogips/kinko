package stores

import "core:crypto"
import "core:mem"
import "core:slice"
import "core:strings"

import "../../../src/fault"
import "../../../src/session"

Operation :: enum { Get, Set, Delete }

Fake_Store :: struct {
	items: map[string][]byte,
	fail: bit_set[Operation],
	hook: proc(ctx: rawptr, op: string),
	hook_ctx: rawptr,
	allocator: mem.Allocator,
}

fake_store :: proc(f: ^Fake_Store) -> session.Store {
	if f.allocator.procedure == nil do f.allocator = context.allocator
	return {f, get, set, remove}
}

destroy :: proc(f: ^Fake_Store) {
	for key, value in f.items {
		wipe(value)
		delete(value, f.allocator)
		delete(key, f.allocator)
	}
	delete(f.items)
	f^ = {}
}

@(private)
wipe :: proc(b: []byte) {
	if len(b) != 0 do crypto.zero_explicit(raw_data(b), len(b))
}

@(private)
before :: proc(f: ^Fake_Store, op: Operation) -> bool {
	if f.hook != nil {
		hook := f.hook
		f.hook = nil
		hook(f.hook_ctx, "get" if op == .Get else "set" if op == .Set else "delete")
	}
	return op in f.fail
}

@(private)
missing :: proc() -> fault.Error { return fault.fixed(1, "secret not found in keyring", .Not_Found) }

@(private)
get :: proc(ctx: rawptr, service, account: string, out: ^[session.STORE_MAX]byte) -> (int, fault.Error) {
	f := (^Fake_Store)(ctx)
	if before(f, .Get) do return 0, fault.fixed(1, "fake get failed")
	key, ae := strings.concatenate({service, "|", account}, f.allocator)
	if ae != nil do return 0, fault.out_of_memory()
	defer delete(key, f.allocator)
	value, found := f.items[key]
	if !found do return 0, missing()
	if len(value) > len(out^) do return 0, fault.fixed(1, "secret too long")
	return copy(out[:], value), {}
}

@(private)
set :: proc(ctx: rawptr, service, account: string, value: []byte) -> fault.Error {
	f := (^Fake_Store)(ctx)
	if before(f, .Set) do return fault.fixed(1, "fake set failed")
	key, ae := strings.concatenate({service, "|", account}, f.allocator)
	if ae != nil do return fault.out_of_memory()
	moved := false
	defer if !moved do delete(key, f.allocator)

	bytes, be := slice.clone(value, f.allocator)
	if be != nil do return fault.out_of_memory()
	published := false
	defer if !published {
		wipe(bytes)
		delete(bytes, f.allocator)
	}
	if old, present := f.items[key]; present {
		// Updating an existing key retains the map's original string.
		f.items[key] = bytes
		wipe(old)
		delete(old, f.allocator)
	} else {
		if f.items == nil {
			items, e := make(map[string][]byte, 1, f.allocator)
			if e != nil do return fault.out_of_memory()
			f.items = items
		}
		if _, e := map_insert(&f.items, key, bytes); e != nil do return fault.out_of_memory()
		moved = true
	}
	published = true
	return {}
}

@(private)
remove :: proc(ctx: rawptr, service, account: string) -> fault.Error {
	f := (^Fake_Store)(ctx)
	if before(f, .Delete) do return fault.fixed(1, "fake delete failed")
	key, ae := strings.concatenate({service, "|", account}, f.allocator)
	if ae != nil do return fault.out_of_memory()
	defer delete(key, f.allocator)
	for stored, value in f.items {
		if stored != key do continue
		delete_key(&f.items, key)
		wipe(value)
		delete(value, f.allocator)
		delete(stored, f.allocator)
		return {}
	}
	return missing()
}
