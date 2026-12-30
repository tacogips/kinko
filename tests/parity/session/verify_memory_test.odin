#+test
package parity_session

import "core:mem"
import "core:testing"
import "../../../src/fault"
import "../../../src/session"
import "../../../src/vault"

VERIFY_KDF_BYTES :: 8 * 1024

Verify_Memory :: struct {
	track: ^mem.Tracking_Allocator,
	allocations, fail_at, large_requests, large_frees: int,
	unwiped: bool,
}

verify_memory_alloc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int,
                            loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	state := (^Verify_Memory)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		state.allocations += 1
		if size >= VERIFY_KDF_BYTES do state.large_requests += 1
		if state.allocations == state.fail_at do return nil, .Out_Of_Memory
	}
	#partial switch mode {
	case .Free, .Resize, .Resize_Non_Zeroed:
		if entry, present := state.track.allocation_map[old]; present && entry.size >= VERIFY_KDF_BYTES {
			state.large_frees += 1
			for value in (cast([^]byte)old)[:entry.size] {
				if value != 0 {
					state.unwiped = true
					break
				}
			}
		}
	}
	return mem.tracking_allocator_proc(state.track, mode, size, alignment, old, old_size, loc)
}

Verify_Expectation :: struct {
	result: session.Password_Result,
	kind: fault.Kind,
	code: int,
	text, cause: string,
}

VERIFY_OK :: Verify_Expectation{.Ok, .None, 0, "", ""}
VERIFY_WRONG :: Verify_Expectation{.Wrong, .Credential, 10, "password verification failed", "decrypt failed"}
VERIFY_INVALID :: Verify_Expectation{.Invalid_Metadata, .Metadata_Invalid, 14,
	"vault password metadata is invalid", "illegal base64 data at input byte 0"}
VERIFY_OOM :: Verify_Expectation{.Unreadable, .Out_Of_Memory, 1, "out of memory", ""}

expect_verify_memory :: proc(t: ^testing.T, result: session.Password_Result, err: fault.Error, want: Verify_Expectation,
                             diagnostic: string) {
	testing.expectf(t, result == want.result && err.kind == want.kind && err.code == want.code &&
		err.text == want.text && err.cause == want.cause, "%s: got %v, %v (%d), %q, cause %q",
		diagnostic, result, err.kind, err.code, err.text, err.cause)
}

run_verify_memory :: proc(t: ^testing.T, f: ^Fixture, password: string, fail_at: int, want: Verify_Expectation,
                          expected_dek: ^vault.Dek) -> int {
	dek: vault.Dek
	defer wipe(dek[:])
	for &value in dek do value = 0x55
	result: session.Password_Result
	err: fault.Error
	defer fault.destroy(&err)
	allocations := 0
	{
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, A(), A())
		defer mem.tracking_allocator_destroy(&track)
		scratch := Verify_Memory{track = &track, fail_at = fail_at}
		result, err = session.verify_password_in(&f.env, f.dir, password, &dek, {verify_memory_alloc, &scratch})
		allocations = scratch.allocations
		testing.expect(t, len(track.allocation_map) == 0, "password scratch left live allocations")
		testing.expect(t, !scratch.unwiped, "password scratch freed a large allocation without wiping it")
		if fail_at == 0 {
			testing.expect_value(t, scratch.large_requests, 1)
			testing.expect_value(t, scratch.large_frees, scratch.large_requests)
		} else {
			testing.expect(t, allocations >= fail_at)
		}
	}
	// The scratch allocator is out of scope. Compare the full owned diagnostic.
	expect_verify_memory(t, result, err, want, "password scratch returned the wrong result")
	testing.expect(t, dek == expected_dek^, "password scratch returned the wrong DEK")
	return allocations
}

damage_wrapped_dek :: proc(t: ^testing.T, f: ^Fixture) -> bool {
	meta, err := vault.load_meta(&f.sys, f.dir, A())
	if !ok(t, err) do return false
	defer vault.destroy_meta(&meta)
	if !testing.expect_value(t, vault.set_meta_text(&meta, &meta.wrapped_dek_pass_b64, `{"nonce_b64":"!"}`), nil) do return false
	_, save_err := vault.save_meta(&f.sys, f.dir, &meta, A())
	return ok(t, save_err)
}

@(test)
verify_password_scratch :: proc(t: ^testing.T) {
	f: Fixture
	defer teardown(&f)
	if !setup(t, &f) do return
	meta, err := vault.load_meta(&f.sys, f.dir, A())
	if !ok(t, err) do return
	defer vault.destroy_meta(&meta)
	want, zero: vault.Dek
	defer wipe(want[:])
	if !ok(t, vault.unwrap_dek(&meta, "pw", &want, A())) do return
	if !testing.expect(t, want != zero) do return

	for c in ([3]struct{password: string, expected: Verify_Expectation, dek: ^vault.Dek}{
		{"pw", VERIFY_OK, &want},
		{"wrong", VERIFY_WRONG, &zero},
		{"pw", VERIFY_INVALID, &zero},
	}) {
		if c.expected.result == .Invalid_Metadata && !damage_wrapped_dek(t, &f) do return
		allocations := run_verify_memory(t, &f, c.password, 0, c.expected, c.dek)
		testing.expect(t, allocations > 0)
		for fail_at in 1..=allocations do run_verify_memory(t, &f, c.password, fail_at, VERIFY_OOM, &zero)
	}
}

@(test)
verify_password_owns_scratch :: proc(t: ^testing.T) {
	f: Fixture
	defer teardown(&f)
	if !setup(t, &f) do return
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, A(), A())
	defer mem.tracking_allocator_destroy(&track)
	memory := Verify_Memory{track = &track}
	a := mem.Allocator{verify_memory_alloc, &memory}
	dek: vault.Dek
	defer wipe(dek[:])
	for c in ([3]struct{password: string, expected: Verify_Expectation}{
		{"pw", VERIFY_OK},
		{"wrong", VERIFY_WRONG},
		{"pw", VERIFY_INVALID},
	}) {
		if c.expected.result == .Invalid_Metadata && !damage_wrapped_dek(t, &f) do return
		result: session.Password_Result
		err: fault.Error
		{
			context.allocator = a
			result, err = session.verify_password(&f.env, f.dir, c.password, &dek)
		}
		// verify_password has already destroyed its arena.
		expect_verify_memory(t, result, err, c.expected, "password arena returned the wrong result")
		fault.destroy(&err)
		testing.expect_value(t, dek == (vault.Dek{}), c.expected.result != .Ok)
		testing.expect_value(t, len(track.allocation_map), 0)
	}
	testing.expect(t, memory.large_requests == 0, "password verification requested a large block from context.allocator")
}
