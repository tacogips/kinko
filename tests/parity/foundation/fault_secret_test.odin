package parity_foundation

import "core:mem"
import "core:testing"

import "../../../src/fault"
import "../../../src/secret"
import "../../../src/secrets/keys"
import "../../fixture"

@(test)
error_ownership :: proc(t: ^testing.T) {
	a: secret.Arena
	secret.arena_init(&a)
	allocator := secret.arena_allocator(&a)
	err := fault.fail(13, "no entry", "lookup", .Not_Exist, allocator)
	err = fault.wrap(err, "vault", allocator)
	err = fault.wrap(err, "load", allocator)
	result := fault.clone(err, context.allocator)
	fault.destroy(&err)
	secret.arena_destroy(&a)
	defer fault.destroy(&result)
	testing.expect(t, fault.is_path_error(result))
	testing.expect_value(t, fault.exit_status(result), 13)
	testing.expect_value(t, result.text, "load: vault: no entry")
	testing.expect_value(t, result.cause, "lookup")
	fault.destroy(&result)
	testing.expect_value(t, fault.exit_status(result), 0)
	testing.expect_value(t, fault.exit_status(fault.fixed(0, "zero code failure")), 1)
	result = fault.wrap(fault.fixed(12, "lock conflict", .Lock_Conflict), "save")
	testing.expect_value(t, result.text, "save: lock conflict")
	testing.expect_value(t, fault.exit_status(fault.recode(result, 16)), 16)
}

Failing :: struct {
	backing: mem.Allocator,
	at, calls: int,
}

@(private)
fail_allocation :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	state := (^Failing)(data)
	if mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed {
		state.calls += 1
		if state.calls == state.at do return nil, .Out_Of_Memory
	}
	return state.backing.procedure(state.backing.data, mode, size, alignment, old, old_size, loc)
}

@(test)
error_allocation_failures :: proc(t: ^testing.T) {
	for at in 1..=3 {
		state := Failing{context.allocator, at, 0}
		a := mem.Allocator{fail_allocation, &state}
		err := fault.fail(11, "invalid input", "bad option", .Syntax, a)
		defer fault.destroy(&err)
		testing.expect_value(t, err.code, 11)
		if at < 3 {
			testing.expect(t, err.kind == .Out_Of_Memory)
		} else {
			testing.expect(t, err.kind == .Syntax)
		}
		fault.destroy(&err)
		state.calls = 0
		err = fault.wrap(fault.fail(13, "failed", "I/O"), "open", a)
		testing.expect_value(t, err.code, 13)
		testing.expect_value(t, err.kind, fault.Kind.Out_Of_Memory if at < 3 else .Other)
	}
}

@(test)
wipes_secret_and_arena :: proc(t: ^testing.T) {
	needle := transmute([]byte)string("secret-sample")
	needles := [1][]byte{needle}
	w: fixture.Wiping
	backing := fixture.wiping_allocator(&w, needles[:])
	s: secret.Secret
	secret.init(&s, backing)
	defer secret.destroy(&s)
	err := secret.sanitize_password("  secret-sample\u3000", &s)
	defer fault.destroy(&err)
	testing.expect(t, err.kind == .None)
	testing.expect_value(t, secret.view(&s), "secret-sample")
	extension: [75]byte
	testing.expect(t, secret.add(&s, extension[:]) == nil)
	secret.destroy(&s)
	testing.expect(t, w.freed >= 2 && !w.failed)
	a: secret.Arena
	secret.arena_init(&a, backing)
	defer secret.arena_destroy(&a)
	allocator := secret.arena_allocator(&a)
	buffer, alloc_err := make([]byte, len(needle), allocator)
	testing.expect(t, alloc_err == nil)
	if alloc_err != nil do return
	copy(buffer, needle)
	delete(buffer, allocator)
	secret.arena_destroy(&a)
	testing.expect(t, w.freed >= 4 && !w.failed)
}

@(test)
wiping_allocator_detects_unwiped_blocks :: proc(t: ^testing.T) {
	needle := transmute([]byte)string("secret-sample")
	needles := [1][]byte{needle}
	w: fixture.Wiping
	allocator := fixture.wiping_allocator(&w, needles[:])
	buffer, slice_err := make([]byte, 32, allocator)
	if !testing.expect(t, slice_err == nil) do return
	copy(buffer, needle)
	delete(buffer, allocator)
	testing.expect(t, w.failed)
	testing.expect_value(t, w.freed, 1)

	w.failed = false
	block, ptr_err := new([32]byte, allocator)
	if !testing.expect(t, ptr_err == nil) do return
	copy(block[:], needle)
	free(block, allocator)
	testing.expect(t, w.failed)
	testing.expect_value(t, w.freed, 2)
}

@(test)
wiping_allocator_tracks_resize :: proc(t: ^testing.T) {
	needle := transmute([]byte)string("secret-sample")
	needles := [1][]byte{needle}
	modes := [2]mem.Allocator_Mode{.Resize, .Resize_Non_Zeroed}
	for mode in modes {
		state := Failing{context.allocator, 0, 0}
		context.allocator = {fail_allocation, &state}
		w: fixture.Wiping
		allocator := fixture.wiping_allocator(&w, needles[:])
		buffer, alloc_err := make([]byte, 32, allocator)
		if !testing.expect(t, alloc_err == nil) do return
		defer delete(buffer, allocator)

		state.at = state.calls + 1
		_, failure := allocator.procedure(allocator.data, mode, 64, 1, raw_data(buffer), len(buffer))
		testing.expect(t, failure == .Out_Of_Memory)
		testing.expect_value(t, w.freed, 0)

		resized, resize_err := allocator.procedure(allocator.data, mode, 64, 1, raw_data(buffer), len(buffer))
		if !testing.expect(t, resize_err == nil) do return
		buffer = resized
		testing.expect_value(t, w.freed, 1)
		testing.expect(t, !w.failed)
		copy(buffer[32:], needle)
		free(raw_data(buffer), allocator)
		buffer = nil
		testing.expect(t, w.failed)
		testing.expect_value(t, w.freed, 2)
	}
}

@(private)
first_key :: proc(b: int) -> bool {
	return (b >= 'A' && b <= 'Z') || (b >= 'a' && b <= 'z') || b == '_'
}

@(test)
key_rule_matches_independent_table :: proc(t: ^testing.T) {
	for b in 0..<256 {
		key := [2]byte{byte(b), 0}
		one := keys.validate_env_key(string(key[:1]))
		testing.expect(t, (one.kind == .None) == first_key(b))
		fault.destroy(&one)
		for c in 0..<256 {
			key[1] = byte(c)
			two := keys.validate_env_key(string(key[:]))
			valid := first_key(b) && (first_key(c) || ('0' <= c && c <= '9'))
			testing.expect(t, (two.kind == .None) == valid)
			fault.destroy(&two)
		}
	}
	samples := [3]string{"", "=", "a\n"}
	for sample, index in samples {
		expected := [3]string{"environment key must not be empty", "invalid environment key \"=\"", "invalid environment key \"a\\n\""}
		err := keys.validate_env_key(sample)
		testing.expect_value(t, err.text, expected[index])
		fault.destroy(&err)
	}
}
