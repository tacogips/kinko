#+test
package parity_vault

import "core:crypto"
import "core:mem"
import "core:strings"
import "core:testing"
import "../../../src/fault"
import "../../../src/secret"
import "../../../src/storage"
import "../../../src/vault"
import "../../fixture"

SEALED_KEY :: "sync.iroh.v1"
SEALED_AAD :: "kinko.config_value.v1:sync.iroh.v1"
SEALED_RAW_KEY :: "0123456789abcdefFEDCBA9876543210"
SEALED_KEY_B64 :: "MDEyMzQ1Njc4OWFiY2RlZkZFRENCQTk4NzY1NDMyMTA="
SEALED_PLAIN :: `{"format":1,"secret_key":"` + SEALED_KEY_B64 + `","peers":[]}`

sealed_needles :: proc() -> [3][]byte {
	return {bytes(SEALED_PLAIN), bytes(SEALED_RAW_KEY), bytes(SEALED_KEY_B64)}
}

@(test)
TestSealedValueOpen :: proc(t: ^testing.T) {
	a := A()
	sys := storage.system()
	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	copy(dek[:], bytes(SEALED_RAW_KEY))

	sealed, err := vault.seal_value(&sys, &dek, SEALED_KEY, bytes(SEALED_PLAIN), a)
	if !expect_ok(t, err) do return
	defer delete(sealed, a)

	absent, absent_err := vault.seal_blob(&sys, dek[:], bytes(SEALED_PLAIN), "", a)
	if !expect_ok(t, absent_err) do return
	defer delete(absent, a)
	if !testing.expect(t, !strings.contains(absent, "\"aad_b64\"")) do return
	// Explicit empty AAD has the same authenticated bytes as an omitted field.
	empty, empty_err := strings.concatenate({absent[:len(absent)-1], `,"aad_b64":""}`}, a)
	if !testing.expect(t, empty_err == nil) do return
	defer delete(empty, a)

	other_key, other_err := vault.seal_value(&sys, &dek, "sync.iroh.v2", bytes(SEALED_PLAIN), a)
	if !expect_ok(t, other_err) do return
	defer delete(other_key, a)

	changed, change_err := strings.clone(sealed, a)
	if !testing.expect(t, change_err == nil) do return
	defer delete(changed, a)
	ciphertext_field :: `"ciphertext_b64":"`
	at := strings.index(changed, ciphertext_field)
	if !testing.expect(t, at >= 0 && at + len(ciphertext_field) < len(changed)) do return
	at += len(ciphertext_field)
	mutable := bytes(changed)
	mutable[at] = 'A' if mutable[at] != 'A' else 'B'

	check_sealed_open(t, &dek, sealed, "round trip", .None)
	check_sealed_open(t, &dek, empty, "empty AAD", .Decrypt_Failed)
	check_sealed_open(t, &dek, absent, "omitted AAD", .Decrypt_Failed)
	check_sealed_open(t, &dek, other_key, "other key", .Decrypt_Failed)
	check_sealed_open(t, &dek, changed, "changed ciphertext", .Decrypt_Failed)

	compatible := [3]string{sealed, empty, absent}
	for blob in compatible {
		plain, open_err := vault.open_blob(dek[:], blob, SEALED_AAD, a)
		if !expect_ok(t, open_err) do return
		testing.expect_value(t, string(plain), SEALED_PLAIN)
		if len(plain) > 0 do crypto.zero_explicit(raw_data(plain), len(plain))
		delete(plain, a)
	}
	// The blob must carry the exact AAD, even when a caller uses the legacy API.
	plain, wrong_aad_err := vault.open_blob(dek[:], sealed, SEALED_KEY, a)
	if len(plain) > 0 do crypto.zero_explicit(raw_data(plain), len(plain))
	delete(plain, a)
	expect_error(t, wrong_aad_err, .Decrypt_Failed, "decrypt failed")
	testing.expect_value(t, len(plain), 0)
}

check_sealed_open :: proc(t: ^testing.T, dek: ^vault.Dek, sealed, label: string, expected: fault.Kind) {
	needles := sealed_needles()
	allocations := 0
	for fail_at := 0; fail_at <= allocations; fail_at += 1 {
		w: fixture.Wiping
		backing := fixture.wiping_allocator(&w, needles[:])
		state := Fail_Allocator{backing = backing, fail_at = fail_at}
		a := mem.Allocator{fail_allocation, &state}
		out: secret.Secret
		secret.init(&out, a)
		err := vault.open_value(dek, SEALED_KEY, sealed, &out)
		if fail_at == 0 do allocations = state.seen
		testing.expect(t, state.seen >= fail_at)
		want := fault.Kind.Out_Of_Memory if fail_at > 0 else expected
		testing.expectf(t, err.kind == want, "%s at allocation %d: expected %v, got %v", label, fail_at, want, err.kind)
		if want == .None {
			testing.expect_value(t, secret.view(&out), SEALED_PLAIN)
		} else {
			testing.expect_value(t, secret.view(&out), "")
		}
		if want == .Decrypt_Failed do testing.expect_value(t, err.text, "decrypt failed")
		// The final allocation on a successful open is the copy into out.
		copy_failed := expected == .None && fail_at > 0 && fail_at == allocations
		testing.expect_value(t, out.allocator.procedure == nil, copy_failed)
		fault.destroy(&err)
		secret.destroy(&out)
		testing.expectf(t, !w.failed && w.blocks == nil, "%s at allocation %d left live or unwiped memory", label, fail_at)
		if fail_at == 0 do testing.expect(t, allocations > 0 && w.freed > 0)
	}
}

@(test)
TestSealedValueSealAllocationFailures :: proc(t: ^testing.T) {
	sys := storage.system()
	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	copy(dek[:], bytes(SEALED_RAW_KEY))
	needles := sealed_needles()
	allocations := 0
	for fail_at := 0; fail_at <= allocations; fail_at += 1 {
		w: fixture.Wiping
		backing := fixture.wiping_allocator(&w, needles[:])
		state := Fail_Allocator{backing = backing, fail_at = fail_at}
		a := mem.Allocator{fail_allocation, &state}
		sealed, err := vault.seal_value(&sys, &dek, SEALED_KEY, bytes(SEALED_PLAIN), a)
		if fail_at == 0 do allocations = state.seen
		testing.expect(t, state.seen >= fail_at)
		if fail_at > 0 {
			testing.expectf(t, err.kind == .Out_Of_Memory && sealed == "", "seal allocation %d returned %v", fail_at, err.kind)
		} else {
			testing.expect(t, err.kind == .None && sealed != "")
		}
		fault.destroy(&err)
		delete(sealed, a)
		testing.expectf(t, !w.failed && w.blocks == nil, "seal allocation %d left live or unwiped memory", fail_at)
		if fail_at == 0 do testing.expect(t, allocations > 0 && w.freed > 0)
	}
}
