#+test
package parity_vault

import "core:crypto"
import "core:mem"
import "core:strings"
import "core:testing"
import "../../../src/fault"
import "../../../src/storage"
import "../../../src/vault"

check_envelope_open :: proc(t: ^testing.T, key: []byte, source, label, want_text: string, kind: fault.Kind) {
	input, ae := strings.clone(source, A())
	if !testing.expect_value(t, ae, nil) do return
	defer delete(input, A())
	plain, err := vault.open_blob(key, input, vault.AAD_VAULT_DATA, A())
	defer fault.destroy(&err)
	defer delete(plain, A())
	for &c in bytes(input) do c = '#'
	testing.expectf(t, err.kind == kind, "%s returned %v: %s", label, err.kind, err.text)
	if kind == .None {
		testing.expect_value(t, string(plain), want_text)
		if len(plain) > 0 do crypto.zero_explicit(raw_data(plain), len(plain))
	} else {
		testing.expect(t, plain == nil)
		testing.expect_value(t, err.text, want_text)
	}
}

@(test)
envelope_open_owns_results :: proc(t: ^testing.T) {
	sys := storage.system()
	key: vault.Dek
	content :: "envelope text"
	blob, err := vault.seal_blob(&sys, key[:], bytes(content), "", A())
	if !expect_ok(t, err) do return
	defer delete(blob, A())
	check_envelope_open(t, key[:], blob, "valid", content, .None)
	for edit in ([4]struct{old, new: string}{
		{ "=", `\u003d` },
		{ `"nonce_b64"`, `"n\u006fnce_b64"` },
		{ `"nonce_b64"`, `"NONCE_B64"` },
		{ "{", `{"nonce_b64":"!","ciphertext_b64":null,"unrecognized_雪":"é",` },
	}) {
		spelling, allocated := strings.replace_all(blob, edit.old, edit.new, A())
		if !testing.expect(t, allocated) do return
		defer delete(spelling, A())
		check_envelope_open(t, key[:], spelling, edit.new, content, .None)
	}
	nulls, ae := strings.concatenate({blob[:len(blob)-1], `,"nonce_b64":null,"ciphertext_b64":null,"aad_b64":null}`}, A())
	if !testing.expect_value(t, ae, nil) do return
	defer delete(nulls, A())
	check_envelope_open(t, key[:], nulls, "trailing null members", content, .None)

	for c in ([12]struct{source, text: string, kind: fault.Kind}{
		{"", "unexpected end of JSON input", .Syntax},
		{blob[:len(blob)-1], "unexpected end of JSON input", .Syntax},
		{"null", "decrypt failed", .Decrypt_Failed},
		{"[]", "json: cannot unmarshal array into Go value of type kinko.encryptedBlob", .Syntax},
		{"42", "json: cannot unmarshal number into Go value of type kinko.encryptedBlob", .Syntax},
		{`{"nonce_b64":42}`, "json: cannot unmarshal number into Go struct field encryptedBlob.nonce_b64 of type string", .Syntax},
		{`{"ciphertext_b64":{}}`, "json: cannot unmarshal object into Go struct field encryptedBlob.ciphertext_b64 of type string", .Syntax},
		{`{"ciphertext_b64":"\q"}`, "invalid escape sequence `\\q` in string", .Syntax},
		{`{"ciphertext_b64":"AA!A"}`, "illegal base64 data at input byte 2", .Syntax},
		{`{"nonce_b64":"é"}`, "illegal base64 data at input byte 0", .Syntax},
		{"{\"nonce_b64\":\"\xff\"}", "illegal base64 data at input byte 0", .Syntax},
		{"{}x", "invalid character 'x' after top-level value", .Syntax},
	}) {
		check_envelope_open(t, key[:], c.source, c.source, c.text, c.kind)
	}
}

@(test)
envelope_open_peak :: proc(t: ^testing.T) {
	a := A()
	sys := storage.system()
	key: vault.Dek
	plain, ae := make([]byte, 1024 * 1024, a)
	if !testing.expect_value(t, ae, nil) do return
	defer delete(plain, a)
	for &value, i in plain do value = byte(i % 251 + 1)
	for aad in ([2]string{"", vault.AAD_CONFIG}) {
		blob, err := vault.seal_blob(&sys, key[:], plain, aad, a)
		if !expect_ok(t, err) do return
		defer delete(blob, a)
		tracking: mem.Tracking_Allocator
		mem.tracking_allocator_init(&tracking, a, a)
		defer mem.tracking_allocator_destroy(&tracking)
		open_allocator := mem.tracking_allocator(&tracking)
		result, open_err := vault.open_blob(key[:], blob, vault.AAD_CONFIG, open_allocator)
		if expect_ok(t, open_err) {
			testing.expect_value(t, string(result), string(plain))
			testing.expect_value(t, len(tracking.allocation_map), 1)
			testing.expect_value(t, tracking.current_memory_allocated, i64(len(plain)))
		}
		if len(result) > 0 do crypto.zero_explicit(raw_data(result), len(result))
		delete(result, open_allocator)
		testing.expect_value(t, len(tracking.allocation_map), 0)
		limit := 2 * (len(plain) + 16) + 64 * 1024
		testing.expectf(t, tracking.peak_memory_allocated <= i64(limit),
			"envelope open exceeded peak limit: %d bytes for AAD %q (limit %d)", tracking.peak_memory_allocated, aad, limit)
	}
}
