package parity_vault

import "core:crypto"
import "core:crypto/ed25519"
import "core:crypto/hash"
import "core:fmt"
import "core:os"
import "core:testing"
import "core:thread"
import "../../../src/fault"
import "../../../src/gostd"
import "../../../src/storage"
import "../../../src/vault"
import "../../fixture/vaults"

blob_round_trip :: proc(t: ^testing.T, key: []byte, plain, stored, expected: string) {
	sys := storage.system()
	blob, err := vault.seal_blob(&sys, key, bytes(plain), stored, A())
	if !expect_ok(t, err) do return
	defer delete(blob, A())
	out, oe := vault.open_blob(key, blob, expected, A())
	if !expect_ok(t, oe) do return
	defer { crypto.zero_explicit(raw_data(out), len(out)); delete(out, A()) }
	testing.expect_value(t, string(out), plain)
	if stored != "" {
		bad, be := vault.open_blob(key, blob, "other context", A())
		delete(bad, A())
		expect_kind(t, be, .Decrypt_Failed)
	}
}

@(test)
TestEncryptDecryptBlob :: proc(t: ^testing.T) {
	key: [32]byte
	crypto.rand_bytes(key[:])
	defer crypto.zero_explicit(&key, size_of(key))
	blob_round_trip(t, key[:], "hello", "", "")
}

@(test)
TestEncryptDecryptBlob_WithInjectedMockKeyResolver :: proc(t: ^testing.T) {
	key: [32]byte
	_ = hash.hash_string_to_buffer(.SHA256, "kinko-test-mock-key", key[:])
	defer crypto.zero_explicit(&key, size_of(key))
	blob_round_trip(t, key[:], "hello", "", "")
	sys := storage.system()
	_, err := vault.seal_blob(&sys, nil, bytes("hello"), "", A())
	expect_kind(t, err, .Invalid)
}

@(test)
TestEncryptDecryptBlob_WithAADContext :: proc(t: ^testing.T) {
	key: [32]byte
	crypto.rand_bytes(key[:])
	defer crypto.zero_explicit(&key, size_of(key))
	blob_round_trip(t, key[:], "hello", vault.AAD_VAULT_DATA, vault.AAD_VAULT_DATA)
}

@(test)
TestDecryptBlobWithAAD_AcceptsLegacyNilAADBlob :: proc(t: ^testing.T) {
	key: [32]byte
	crypto.rand_bytes(key[:])
	defer crypto.zero_explicit(&key, size_of(key))
	blob_round_trip(t, key[:], "legacy", "", vault.AAD_VAULT_DATA)
}

legacy_pair :: proc(password: string, key: ^ed25519.Private_Key, public: ^[32]byte) -> bool {
	input := fmt.aprintf("kinko.session.seed.v1:password:%s", gostd.trim_space(password), allocator = A())
	defer { crypto.zero_explicit(raw_data(input), len(input)); delete(input, A()) }
	seed: [32]byte
	defer crypto.zero_explicit(&seed, size_of(seed))
	_ = hash.hash_string_to_buffer(.SHA256, input, seed[:])
	if !ed25519.private_key_set_bytes(key, seed[:]) do return false
	ed25519.private_key_public_bytes(key, public[:])
	return true
}

@(test)
TestDeriveSessionKeyPairFromPassword_Deterministic :: proc(t: ^testing.T) {
	keys: [3]ed25519.Private_Key
	defer { for &key in keys { ed25519.private_key_clear(&key) } }
	public: [3][32]byte
	for &key, i in keys {
		testing.expect(t, legacy_pair("test-password" if i < 2 else "test-passwordx", &key, &public[i]))
	}
	testing.expect_value(t, public[0], public[1])
	testing.expect(t, public[0] != public[2])
	first, second: [32]byte
	defer crypto.zero_explicit(&first, size_of(first))
	defer crypto.zero_explicit(&second, size_of(second))
	ed25519.private_key_bytes(&keys[0], first[:])
	ed25519.private_key_bytes(&keys[1], second[:])
	testing.expect_value(t, first, second)
}

@(test)
TestNewVaultUsesRandomSessionKeyMaterial :: proc(t: ^testing.T) {
	root := temp_root(t)
	defer drop_root(root)
	sys := storage.system()
	vaults.make_vault(t, &sys, root, "test-password")
	meta, err := vault.load_meta(&sys, root, A())
	if !expect_ok(t, err) do return
	defer vault.destroy_meta(&meta)
	testing.expect_value(t, meta.session_key_source, "random")
	key: ed25519.Private_Key
	defer ed25519.private_key_clear(&key)
	legacy: [32]byte
	testing.expect(t, legacy_pair("test-password", &key, &legacy))
	public, pe := vault.session_public_key(&meta, A())
	if expect_ok(t, pe) do testing.expect(t, public != legacy)
}

Writer :: struct { path, payload: string, result: ^bool }

write_worker :: proc(job: Writer) {
	sys := storage.system()
	out, err := storage.replace_file(&sys, job.path, bytes(job.payload), A())
	job.result^ = err.kind == .None && out == .Replaced
	fault.destroy(&err)
}

@(test)
TestWrite0600Atomically_ConcurrentWritersNeverCorruptFile :: proc(t: ^testing.T) {
	root := temp_root(t)
	defer drop_root(root)
	p := join(t, root, "meta.v1.json")
	defer delete(p, A())
	payloads: [16]string
	defer { for payload in payloads { delete(payload, A()) } }
	handles: [16]^thread.Thread
	results: [16]bool
	for &handle, i in handles {
		buf: [280]byte
		for &b in buf do b = 'x'
		payloads[i] = fmt.aprintf("writer-%02d:%s\n", i, string(buf[:256+i]), allocator = A())
		// lifetime: the target, payload and result slots live until all workers join.
		handle = thread.create_and_start_with_poly_data(Writer{p, payloads[i], &results[i]}, write_worker)
		if !testing.expect(t, handle != nil) do break
	}
	for h, i in handles {
		if h != nil {
			thread.destroy(h)
			testing.expect(t, results[i])
		}
	}
	current, err := storage.read_file(nil, p, A())
	if !expect_ok(t, err) do return
	defer delete(current, A())
	matched := false
	for payload in payloads do matched = matched || (payload != "" && string(current) == payload)
	testing.expect(t, matched)
	info, ie := os.stat(p, A())
	if testing.expect(t, ie == nil) {
		defer os.file_info_delete(info, A())
		testing.expect_value(t, info.size, i64(len(current)))
		when ODIN_OS != .Windows {
			testing.expect_value(t, info.mode & os.Permissions_All, os.Permissions{.Read_User, .Write_User})
		}
	}
	names, ne := storage.list_dir(nil, root, A())
	if expect_ok(t, ne) {
		defer storage.destroy_names(names, A())
		testing.expect(t, len(names) == 1 && names[0] == "meta.v1.json")
	}
}
