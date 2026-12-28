package parity_vault

import "core:crypto"
import "core:crypto/ed25519"
import "core:encoding/hex"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "../../../src/fault"
import "../../../src/gostd"
import "../../../src/storage"
import "../../../src/vault"
import "../../fixture/vaults"

member :: proc(root: gostd.Json_Value, key: string) -> gostd.Json_Value {
	for m in root.members {
		if m.name == key do return m.value
	}
	return {}
}

uint_field :: proc(root: gostd.Json_Value, key: string) -> u32 {
	n, _ := strconv.parse_u64_of_base(member(root, key).raw, 10)
	return u32(n)
}

aes_vector :: proc(t: ^testing.T, row: gostd.Json_Value) {
	a := A()
	key, _, ae := gostd.base64_decode(member(row, "key").text, a)
	if !testing.expect(t, ae == .None) do return
	defer { crypto.zero_explicit(raw_data(key), len(key)); delete(key, a) }
	input := member(row, "plain").text
	context_name := member(row, "context").text
	want := member(row, "blob").raw
	nonce: [12]byte
	for &b, i in nonce do b = byte(32+i)
	fake := vaults.Fake_System{random = nonce[:]}
	sys := vaults.fake_system(&fake)
	got, err := vault.seal_blob(&sys, key, bytes(input), context_name, a)
	if !expect_ok(t, err) do return
	defer delete(got, a)
	testing.expect_value(t, got, want)
	plain, oe := vault.open_blob(key, want, context_name, a)
	if !expect_ok(t, oe) do return
	defer { crypto.zero_explicit(raw_data(plain), len(plain)); delete(plain, a) }
	testing.expect_value(t, string(plain), input)
}

argon_vector :: proc(t: ^testing.T, row: gostd.Json_Value) {
	a := A()
	kdf := vault.Kdf_Params{"argon2id", uint_field(row, "time"), uint_field(row, "memory"), u8(uint_field(row, "threads")), 32}
	out: [32]byte
	defer crypto.zero_explicit(&out, size_of(out))
	err := vault.derive_kek("fixture", bytes("fixed salt value"), kdf, &out, a)
	if !expect_ok(t, err) do return
	encoded, ae := hex.encode(out[:], a)
	if !testing.expect(t, ae == nil) do return
	defer { crypto.zero_explicit(raw_data(encoded), len(encoded)); delete(encoded, a) }
	testing.expect_value(t, string(encoded), member(row, "tag").text)
}

ed_vector :: proc(t: ^testing.T, row: gostd.Json_Value) {
	a := A()
	seed, _, se := gostd.base64_decode(member(row, "seed").text, a)
	if !testing.expect(t, se == .None) do return
	defer { crypto.zero_explicit(raw_data(seed), len(seed)); delete(seed, a) }
	want_public, _, pe := gostd.base64_decode(member(row, "public").text, a)
	if !testing.expect(t, pe == .None) do return
	defer delete(want_public, a)
	want_sig, _, ge := gostd.base64_decode(member(row, "signature").text, a)
	if !testing.expect(t, ge == .None) do return
	defer delete(want_sig, a)
	msg := bytes(member(row, "message").text)
	key: ed25519.Private_Key
	defer ed25519.private_key_clear(&key)
	if !testing.expect(t, ed25519.private_key_set_bytes(&key, seed)) do return
	public: [32]byte
	ed25519.private_key_public_bytes(&key, public[:])
	testing.expect_value(t, string(public[:]), string(want_public))
	sig: [64]byte
	ed25519.sign(&key, msg, sig[:])
	testing.expect_value(t, string(sig[:]), string(want_sig))
	testing.expect(t, vault.verify_signature(&public, msg, want_sig))
}

data_error_vector :: proc(t: ^testing.T, root: string, row: gostd.Json_Value, config: bool) {
	a := A()
	sys := storage.system()
	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	aad := vault.AAD_CONFIG if config else vault.AAD_VAULT_DATA
	blob, err := vault.seal_blob(&sys, dek[:], bytes(member(row, "input").text), aad, a)
	if !expect_ok(t, err) do return
	defer delete(blob, a)
	path, pe := storage.vault_path(root, storage.CONFIG_FILE if config else storage.VAULT_FILE, a)
	if !testing.expect(t, pe == nil) do return
	defer delete(path, a)
	write(t, &sys, path, blob)
	want := member(row, "error").text
	if config {
		data, load_err := vault.load_config(&sys, root, &dek, a)
		vault.destroy_config(&data)
		expect_error(t, load_err, .Syntax, want)
	} else {
		data, load_err := vault.load_vault(&sys, root, &dek, a)
		vault.destroy_vault(&data)
		expect_error(t, load_err, .Syntax, want)
	}
}

@(test)
TestGoVaultVectors :: proc(t: ^testing.T) {
	root := temp_root(t)
	defer drop_root(root)
	sys := storage.system()
	if !expect_ok(t, storage.ensure_layout(&sys, root, A())) do return
	vector, read_err := os.read_entire_file("tests/vectors/vault/go.tsv", A())
	if !testing.expect(t, read_err == nil) do return
	defer delete(vector, A())
	text := string(vector)
	count := 0
	for line in strings.split_lines_iterator(&text) {
		if line == "" do continue
		tab := strings.index_byte(line, '\t')
		if !testing.expect(t, tab > 0) do return
		doc: gostd.Json_Document
		defer gostd.json_destroy(&doc)
		err := gostd.json_parse(&doc, bytes(line[tab+1:]), A())
		defer gostd.json_error_destroy(&err)
		if !testing.expect(t, err.kind == .None) do return
		switch line[:tab] {
		case "aes": aes_vector(t, doc.root)
		case "argon2id": argon_vector(t, doc.root)
		case "ed25519": ed_vector(t, doc.root)
		case "meta_error":
			meta, me := vault.parse_meta(bytes(member(doc.root, "input").text), A())
			defer vault.destroy_meta(&meta)
			defer fault.destroy(&me)
			testing.expect_value(t, me.text, member(doc.root, "error").text)
		case "data_error": data_error_vector(t, root, doc.root, false)
		case "config_error": data_error_vector(t, root, doc.root, true)
		case: testing.expect(t, false, "unknown vector category")
		}
		count += 1
	}
	testing.expect_value(t, count, 26)
}

@(test)
TestVaultMetadataErrorTexts :: proc(t: ^testing.T) {
	root := temp_root(t)
	defer drop_root(root)
	a := A()
	sys := storage.system()
	if !expect_ok(t, storage.ensure_layout(&sys, root, a)) do return
	path, pe := storage.vault_path(root, storage.META_FILE, a)
	if !testing.expect(t, pe == nil) do return
	defer delete(path, a)

	write(t, &sys, path, `{"version":2}`)
	meta, err := vault.load_meta(&sys, root, a)
	vault.destroy_meta(&meta)
	expect_error(t, err, .Invalid, "unsupported vault version: 2")
	meta, err = vault.parse_meta(bytes(`{"version":2}`), a, "unsupported restored vault version")
	vault.destroy_meta(&meta)
	expect_error(t, err, .Invalid, "unsupported restored vault version: 2")
	if !expect_ok(t, storage.remove_file(&sys, path, a)) do return

	when ODIN_OS != .Windows {
		target := join(t, root, "target")
		defer delete(target, a)
		write(t, &sys, target, "fixture")
		if !testing.expect(t, os.symlink(target, path) == nil) do return
		link_outcome, link_err := vault.save_meta(&sys, root, &meta, a)
		expect_error(t, link_err, .Invalid, "meta target must not be a symlink")
		testing.expect_value(t, link_outcome, storage.Replace_Outcome.Not_Replaced)
		if !expect_ok(t, storage.remove_file(&sys, path, a)) do return
	}
	if !expect_ok(t, storage.make_dir(&sys, path, a)) do return
	outcome, save_err := vault.save_meta(&sys, root, &meta, a)
	expect_error(t, save_err, .Invalid, "meta target must be a regular file")
	testing.expect_value(t, outcome, storage.Replace_Outcome.Not_Replaced)

	for row in ([3]struct{password, text: string}{
		{" \t", "password must not be empty after trimming whitespace"},
		{"bad\xff", "password must be valid UTF-8"},
		{"with\tcontrol", "control characters are not allowed in password"},
	}) {
		message, ae := strings.concatenate({"normalize password: ", row.text}, a)
		if !testing.expect(t, ae == nil) do return
		defer delete(message, a)
		expect_error(t, vault.init_vault(&sys, root, row.password, a, vault.CHEAP_KDF), .Invalid, message)
	}
	fake := vaults.Fake_System{entropy_failure = true}
	sys = vaults.fake_system(&fake)
	expect_error(t, vault.init_vault(&sys, root, "fixture", a, vault.CHEAP_KDF), .Invalid, "read random bytes")
}

@(test)
TestVaultKeyErrorTexts :: proc(t: ^testing.T) {
	a := A()
	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	for row in ([5]struct{kdf: vault.Kdf_Params, text: string}{
		{{"custom", 1, 8, 1, 32}, `unsupported kdf algorithm "custom"`},
		{{"argon2id", 0, 8, 1, 32}, "invalid kdf params"},
		{{"argon2id", 11, 8, 1, 32}, "kdf params exceed safety caps"},
		{{"argon2id", 1, 8, 1, 31}, "unsupported kdf key length"},
		{{"argon2id", 1, 15, 2, 32}, "invalid kdf params"},
	}) {
		message, ae := strings.concatenate({"metadata invalid: ", row.text}, a)
		if !testing.expect(t, ae == nil) do return
		defer delete(message, a)
		_, validate_err := vault.validate_kdf(row.kdf, a)
		expect_error(t, validate_err, .Metadata_Invalid, message)
		_, floor_err := vault.floor_kdf(row.kdf, a)
		expect_error(t, floor_err, .Metadata_Invalid, message)
		meta := vault.Meta{has_kdf = true, kdf = row.kdf}
		expect_error(t, vault.unwrap_dek(&meta, "fixture", &dek, a), .Metadata_Invalid, "metadata invalid")
	}
	for row in ([7]struct{key_size: int, blob, aad: string, kind: fault.Kind, text: string}{
		{0, "", "", .Invalid, "empty encryption key"},
		{1, `{}`, "", .Invalid, "crypto/aes: invalid key size 1"},
		{32, `{"nonce_b64":"AA$A"}`, "", .Syntax, "illegal base64 data at input byte 2"},
		{32, `{"nonce_b64":"AAAAAAAAAAAAAAAA","ciphertext_b64":"!"}`, "", .Syntax, "illegal base64 data at input byte 0"},
		{32, `{"nonce_b64":"AAAAAAAAAAAAAAAA","ciphertext_b64":"AA=="}`, "", .Decrypt_Failed, "decrypt failed"},
		{32, `{"nonce_b64":"AAAAAAAAAAAAAAAA","ciphertext_b64":"AAAAAAAAAAAAAAAAAAAAAA=="}`, "", .Decrypt_Failed, "decrypt failed"},
		{32, `{"aad_b64":"YWJj"}`, "xyz", .Decrypt_Failed, "decrypt failed"},
	}) {
		plain, err := vault.open_blob(dek[:row.key_size], row.blob, row.aad, a)
		defer delete(plain, a)
		expect_error(t, err, row.kind, row.text)
	}
	sys := storage.system()
	blob, err := vault.seal_blob(&sys, dek[:], bytes("short"), vault.AAD_SESSION_PRIVATE_KEY, a)
	if !expect_ok(t, err) do return
	defer delete(blob, a)
	meta := vault.Meta{enc_session_priv_key_b64 = blob, session_pub_key_b64 = "AA=="}
	key: ed25519.Private_Key
	defer ed25519.private_key_clear(&key)
	expect_error(t, vault.session_private_key(&meta, &dek, &key, a), .Invalid, "invalid session private key size")
	_, public_err := vault.session_public_key(&meta, a)
	expect_error(t, public_err, .Invalid, "invalid session public key size")
}
