package secret

import "core:crypto"
import "core:mem"
import "core:unicode/utf8"

import "../fault"
import "../gostd"

Secret :: struct {
	data: []byte,
	used: int,
	allocator: mem.Allocator,
}

init :: proc(s: ^Secret, backing: mem.Allocator) {
	assert(s.allocator.procedure == nil && s.data == nil)
	assert(backing.procedure != nil)
	s.allocator = backing
}

// Borrows the contents until the next add or destroy.
view :: proc(s: ^Secret) -> string {
	return string(s.data[:s.used])
}

add :: proc(s: ^Secret, bytes: []byte) -> mem.Allocator_Error {
	assert(s.allocator.procedure != nil)
	if len(bytes) > max(int) - s.used do return .Out_Of_Memory
	size := s.used + len(bytes)
	if size <= len(s.data) {
		copy(s.data[s.used:size], bytes)
		s.used = size
		return nil
	}
	capacity := max(size, 64)
	if len(s.data) <= max(int) / 2 do capacity = max(capacity, 2 * len(s.data))
	data := make([]byte, capacity, s.allocator) or_return
	copy(data, s.data[:s.used])
	copy(data[s.used:size], bytes)
	wipe(s.data)
	delete(s.data, s.allocator)
	s.data = data
	s.used = size
	return nil
}

destroy :: proc(s: ^Secret) {
	if s.data != nil {
		wipe(s.data)
		delete(s.data, s.allocator)
	}
	s^ = {}
}

@(private)
wipe :: proc(bytes: []byte) {
	if len(bytes) > 0 do crypto.zero_explicit(raw_data(bytes), len(bytes))
}

sanitize_password :: proc(raw: string, out: ^Secret) -> fault.Error {
	assert(out.allocator.procedure != nil)
	password := gostd.trim_space(raw)
	if password == "" do return fault.fixed(1, "password must not be empty after trimming whitespace", .Invalid)
	if !utf8.valid_string(password) do return fault.fixed(1, "password must be valid UTF-8", .Invalid)
	for r in password {
		if gostd.is_control(r) do return fault.fixed(1, "control characters are not allowed in password", .Invalid)
	}
	if len(password) <= len(out.data) {
		copy(out.data, password)
		wipe(out.data[len(password):])
		out.used = len(password)
		return {}
	}
	replacement: Secret
	init(&replacement, out.allocator)
	if add(&replacement, transmute([]byte)password) != nil do return fault.out_of_memory()
	destroy(out)
	out^ = replacement
	return {}
}

@(private)
Block :: struct {
	data: []byte,
	prior: ^Block,
}

Arena :: struct {
	backing: mem.Allocator,
	last: ^Block,
}

arena_init :: proc(a: ^Arena, backing := context.allocator) {
	assert(a.backing.procedure == nil && backing.procedure != nil)
	a.backing = backing
}

// The returned allocator borrows a fixed address until arena_destroy.
arena_allocator :: proc(a: ^Arena) -> mem.Allocator {
	assert(a.backing.procedure != nil)
	return {arena_proc, a}
}

arena_destroy :: proc(a: ^Arena) {
	for a.last != nil {
		block := a.last
		a.last = block.prior
		wipe(block.data)
		delete(block.data, a.backing)
		free(block, a.backing)
	}
	a^ = {}
}

@(private)
arena_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	a := (^Arena)(data)
	#partial switch mode {
	case .Query_Features:
		(^mem.Allocator_Mode_Set)(old)^ = {.Alloc, .Alloc_Non_Zeroed, .Free, .Resize, .Resize_Non_Zeroed, .Query_Features}
		return nil, nil
	case .Free:
		return nil, nil
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if size == 0 do return nil, nil
		block, err := new(Block, a.backing, loc)
		if err != nil do return nil, err
		bytes, bytes_err := a.backing.procedure(a.backing.data, .Alloc, size, alignment, nil, 0, loc)
		if bytes_err != nil {
			free(block, a.backing, loc)
			return nil, bytes_err
		}
		if old != nil do copy(bytes, (cast([^]byte)old)[:min(old_size, size)])
		block^ = {bytes, a.last}
		a.last = block
		return bytes, nil
	case:
		return nil, .Mode_Not_Implemented
	}
}
