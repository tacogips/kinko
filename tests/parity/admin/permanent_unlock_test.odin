#+test
package parity_admin

import "core:crypto"
import "core:crypto/ed25519"
import "core:fmt"
import "core:strings"
import "core:testing"

import "../../../src/admin"
import "../../../src/gostd"
import "../../../src/session"
import "../../../src/vault"

token_part :: proc(t: ^testing.T, raw, field: string) -> string {
	doc: gostd.Json_Document
	a := context.temp_allocator
	err := gostd.json_parse(&doc, transmute([]byte)raw, a)
	defer gostd.json_destroy(&doc)
	defer gostd.json_error_destroy(&err)
	if !testing.expect(t, err.kind == .None) do return ""
	for pair in doc.root.members {
		if pair.name == field {
			v, _, de := gostd.base64_decode(pair.value.text, a)
			if testing.expect(t, de == .None) do return string(v)
		}
	}
	testing.expectf(t, false, "missing token field %s", field)
	return ""
}

@(test)
TestPermanentSessionUsesExplicitSignedMarker :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) || !seed_session(t, &f, true) do return
	raw := read(t, &f, f.token)
	payload, sig := token_part(t, raw, "payload_b64"), token_part(t, raw, "sig_b64")
	testing.expect(t, strings.has_prefix(payload, `{"expires_at_unix":0,"permanent":true,"enc_dek":`))
	meta, err := vault.load_meta(&f.sys, dir(&f), context.allocator)
	if !ok(t, err) do return
	defer vault.destroy_meta(&meta)
	pub, pe := vault.session_public_key(&meta, context.allocator)
	if !ok(t, pe) do return
	testing.expect(t, vault.verify_signature(&pub, transmute([]byte)payload, transmute([]byte)sig))
	expect_session(t, &f, true, permanent = true)
	ok(t, admin.lock(&f.host))
	expect_session(t, &f, false)
}

@(test)
TestLegacyZeroExpiryDoesNotBecomePermanent :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) || !seed_session(t, &f) do return
	a := context.temp_allocator
	raw := read(t, &f, f.token)
	payload := token_part(t, raw, "payload_b64")
	at := strings.index_byte(payload, ',')
	if !testing.expect(t, at >= 0) do return
	legacy := fmt.tprintf("%s%s", `{"expires_at_unix":0`, payload[at:])
	meta, err := vault.load_meta(&f.sys, dir(&f), context.allocator)
	if !ok(t, err) do return
	defer vault.destroy_meta(&meta)
	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	_, err = session.load_dek(&f.env, dir(&f), &dek)
	if !ok(t, err) do return
	private: ed25519.Private_Key
	defer ed25519.private_key_clear(&private)
	if !ok(t, vault.session_private_key(&meta, &dek, &private, context.allocator)) do return
	signature: [64]byte
	ed25519.sign(&private, transmute([]byte)legacy, signature[:])
	enc, ee := gostd.base64_encode(transmute([]byte)legacy, a)
	if !testing.expect(t, ee == nil) do return
	sig, se := gostd.base64_encode(signature[:], a)
	if !testing.expect(t, se == nil) do return
	if !put(t, &f, f.token, fmt.tprintf("%s%s%s%s%s", `{"payload_b64":"`, enc, `","sig_b64":"`, sig, `"}`)) do return
	expect_session(t, &f, false)
	testing.expect(t, strings.contains(session.diagnose(&f.env, dir(&f), &meta), "invalid expiry"))
}

@(test)
TestRunUnlockPermanentOutputRefreshAndMutualExclusion :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) do return
	send(&f, "pw\n")
	if !ok(t, admin.unlock(&f.host, {permanent = true})) do return
	testing.expect_value(t, stdout(&f), "unlocked (permanent)\n")
	send(&f, "")
	ok(t, admin.unlock(&f.host, {}))
	testing.expect_value(t, stdout(&f), "unlocked (permanent)\n")
	testing.expect(t, !f.script.fired)
	send(&f, "")
	ok(t, admin.status(&f.host))
	testing.expect_value(t, stdout(&f), "unlocked (permanent)\n")
	before := read(t, &f, f.token)
	fails(t, admin.unlock(&f.host, {BASE, true, true}), 11, "--permanent and --timeout are mutually exclusive")
	testing.expect_value(t, read(t, &f, f.token), before)
	send(&f, "wrong\nwrong\nwrong\n")
	fails(t, admin.unlock(&f.host, {permanent = true}), 10, "credential mismatch")
	expect_session(t, &f, false)
}

@(test)
TestDoctorTreatsPermanentSessionAsActive :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) || !seed_session(t, &f, true) do return
	ok(t, admin.doctor(&f.host))
	testing.expect_value(t, stdout(&f), DOCTOR_OK)
	f.store.fail = {.Get}
	send(&f, "")
	ok(t, admin.doctor(&f.host))
	testing.expect(t, strings.contains(stdout(&f), "active session token exists but session wrap key cannot be loaded"))
}
