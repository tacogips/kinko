package vault

import "core:crypto"
import "core:crypto/aes"
import "core:crypto/argon2id"
import "core:crypto/ed25519"
import "core:mem"
import "core:strconv"
import "../fault"
import "../gostd"
import "../storage"
import vault_kernel "kernel"

Dek :: distinct [32]byte
Kdf_Params :: struct { algorithm: string, time, memory: u32, threads: u8, key_len: u32 }
DEFAULT_KDF :: Kdf_Params{"argon2id", 3, 65536, 1, 32}
CHEAP_KDF :: Kdf_Params{"argon2id", 1, 8, 1, 32}
AAD_WRAPPED_DEK_PASS :: "kinko.wrapped_dek_pass.v1"
AAD_SESSION_PRIVATE_KEY :: "kinko.session_priv_key.v1"
AAD_VAULT_DATA :: "kinko.vault_data.v1"
AAD_CONFIG :: "kinko.config.v1"
AAD_SESSION_DEK :: "kinko.session_dek.v1"

@(private)
invalid_meta :: proc() -> fault.Error {
	return fault.fixed(1, "metadata invalid", .Metadata_Invalid)
}

@(private)
decryption_failed :: proc() -> fault.Error {
	return fault.fixed(1, "decrypt failed", .Decrypt_Failed)
}

validate_kdf :: proc(params: Kdf_Params, allocator: mem.Allocator) -> (Kdf_Params, fault.Error) {
	result := params
	if result.algorithm == "" do result.algorithm = "argon2id"
	if result.key_len == 0 do result.key_len = 32
	if !field_matches(result.algorithm, "argon2id") {
		quoted, ae := gostd.quote(result.algorithm, allocator)
		if ae != nil do return {}, fault.out_of_memory()
		defer delete(quoted, allocator)
		return {}, formatted_error({"metadata invalid: unsupported kdf algorithm ", quoted}, .Metadata_Invalid, allocator)
	}
	switch vault_kernel.kdf_verdict(result.time, result.memory, result.threads, result.key_len) {
	case .Zero, .Memory_Below_Lanes:
		return {}, fault.fixed(1, "metadata invalid: invalid kdf params", .Metadata_Invalid)
	case .Over_Cap:
		return {}, fault.fixed(1, "metadata invalid: kdf params exceed safety caps", .Metadata_Invalid)
	case .Bad_Key_Length:
		return {}, fault.fixed(1, "metadata invalid: unsupported kdf key length", .Metadata_Invalid)
	case .Accepted:
		return result, {}
	}
	unreachable()
}

floor_kdf :: proc(params: Kdf_Params, allocator: mem.Allocator) -> (Kdf_Params, fault.Error) {
	result, err := validate_kdf(params, allocator)
	if err.kind != .None do return {}, err
	result.time = vault_kernel.floor_time(result.time)
	result.memory = vault_kernel.floor_memory(result.memory)
	result.threads = vault_kernel.floor_threads(result.threads)
	return result, {}
}

derive_kek :: proc(password: string, salt: []byte, params: Kdf_Params, kek: ^[32]byte, allocator: mem.Allocator) -> fault.Error {
	crypto.zero_explicit(kek, size_of(kek^))
	valid, err := validate_kdf(params, allocator)
	if err.kind != .None do return err
	if u64(len(password)) > argon2id.MAX_INPUT_SIZE || u64(len(salt)) > argon2id.MAX_INPUT_SIZE do return invalid_meta()
	parameters := argon2id.Parameters{memory_size = valid.memory, passes = valid.time, parallelism = u32(valid.threads)}
	ae := argon2id.derive(&parameters, transmute([]byte)password, salt, kek[:], sanitize = true, allocator = allocator)
	if ae != nil do return fault.out_of_memory()
	return {}
}

@(private)
decode_base64 :: proc(s: string, a: mem.Allocator) -> ([]byte, fault.Error) {
	data, at, err := gostd.base64_decode(s, a)
	switch err {
	case .None: return data, {}
	case .Out_Of_Memory: return nil, fault.out_of_memory()
	case .Corrupt:
		buf: [22]byte
		n, _ := strconv.write_int(buf[:], i64(at), 10)
		return nil, formatted_error({"illegal base64 data at input byte ", n}, .Syntax, a)
	}
	unreachable()
}

@(private)
valid_aes_key :: proc(key: []byte, a: mem.Allocator) -> fault.Error {
	switch len(key) {
	case 16, 24, 32: return {}
	case 0: return fault.fixed(1, "empty encryption key", .Invalid)
	case:
		buf: [22]byte
		n, _ := strconv.write_int(buf[:], i64(len(key)), 10)
		return formatted_error({"crypto/aes: invalid key size ", n}, .Invalid, a)
	}
}

@(private)
Blob :: struct { nonce, ciphertext, aad: string }

@(private)
encode_blob :: proc(out: ^gostd.Json_Out, blob: Blob) {
	gostd.json_append_raw(out, "{")
	append_field(out, "nonce_b64", blob.nonce)
	gostd.json_append_raw(out, ",")
	append_field(out, "ciphertext_b64", blob.ciphertext)
	append_optional_field(out, "aad_b64", blob.aad)
	gostd.json_append_raw(out, "}")
}

seal_blob :: proc(sys: ^storage.System, key, plain: []byte, aad: string, allocator: mem.Allocator) -> (string, fault.Error) {
	a := allocator
	err := valid_aes_key(key, a)
	if err.kind != .None do return "", err
	if len(plain) > max(int) - 16 || u64(len(plain)) > (u64(1)<<36)-32 {
		return "", fault.fixed(1, "message too large for GCM", .Invalid)
	}
	nonce: [12]byte
	if !sys.random(sys.data, nonce[:]) do return "", fault.fixed(1, "read random bytes", .Invalid)
	ciphertext, ce := make([]byte, len(plain)+16, a)
	if ce != nil do return "", fault.out_of_memory()
	defer delete(ciphertext, a)
	gcm: aes.Context_GCM
	aes.init_gcm(&gcm, key)
	defer aes.reset_gcm(&gcm)
	aes.seal_gcm(&gcm, ciphertext[:len(plain)], ciphertext[len(plain):], nonce[:], transmute([]byte)aad, plain)
	n, ne := gostd.base64_encode(nonce[:], a)
	if ne != nil do return "", fault.out_of_memory()
	defer delete(n, a)
	c, be := gostd.base64_encode(ciphertext, a)
	if be != nil do return "", fault.out_of_memory()
	defer delete(c, a)
	d, de := gostd.base64_encode(transmute([]byte)aad, a)
	if de != nil do return "", fault.out_of_memory()
	defer delete(d, a)
	out: gostd.Json_Out
	encode_blob(&out, {n, c, d})
	b, ae := make([]byte, out.used, a)
	if ae != nil do return "", fault.out_of_memory()
	out = {buffer = b}
	encode_blob(&out, {n, c, d})
	return string(b), {}
}

open_blob :: proc(key: []byte, blob: string, aad: string, allocator: mem.Allocator) -> ([]byte, fault.Error) {
	return open_bound(key, blob, aad, false, allocator)
}

@(private)
open_bound :: proc(key: []byte, blob, aad: string, need_aad: bool, allocator: mem.Allocator) -> ([]byte, fault.Error) {
	a := allocator
	if len(key) == 0 do return nil, valid_aes_key(key, a)
	doc: gostd.Json_Document
	defer gostd.json_destroy(&doc)
	err := parse_json(&doc, transmute([]byte)blob, a, borrow = true)
	if err.kind != .None do return nil, err
	if doc.root.kind != .Object && doc.root.kind != .Null {
		return nil, type_error(doc.root, "", "", "kinko.encryptedBlob", a)
	}
	b: Blob
	for m in doc.root.members {
		switch {
		case field_matches(m.name, "nonce_b64"):
			err = assign_json_text(m.value, &b.nonce, "encryptedBlob", "nonce_b64", a)
		case field_matches(m.name, "ciphertext_b64"):
			err = assign_json_text(m.value, &b.ciphertext, "encryptedBlob", "ciphertext_b64", a)
		case field_matches(m.name, "aad_b64"):
			err = assign_json_text(m.value, &b.aad, "encryptedBlob", "aad_b64", a)
		}
		if err.kind != .None do return nil, err
	}
	nonce, ne := decode_base64(b.nonce, a)
	if ne.kind != .None do return nil, ne
	defer delete(nonce, a)
	ciphertext, ce := decode_base64(b.ciphertext, a)
	if ce.kind != .None do return nil, ce
	defer delete(ciphertext, a)
	bound, be := decode_base64(b.aad, a)
	if be.kind != .None do return nil, be
	defer delete(bound, a)
	if need_aad && len(bound) == 0 do return nil, decryption_failed()
	if len(bound) != 0 && (need_aad || aad != "") && crypto.compare_constant_time(bound, transmute([]byte)aad) == 0 {
		return nil, decryption_failed()
	}
	err = valid_aes_key(key, a)
	if err.kind != .None do return nil, err
	if len(nonce) != 12 || len(ciphertext) < 16 || u64(len(ciphertext)) > (u64(1)<<36)-16 {
		return nil, decryption_failed()
	}
	n := len(ciphertext)-16
	plain, ae := make([]byte, n, a)
	if ae != nil do return nil, fault.out_of_memory()
	gcm: aes.Context_GCM
	aes.init_gcm(&gcm, key)
	defer aes.reset_gcm(&gcm)
	if !aes.open_gcm(&gcm, plain, nonce, bound, ciphertext[:n], ciphertext[n:]) {
		wipe(plain)
		delete(plain, a)
		return nil, decryption_failed()
	}
	return plain, {}
}

unwrap_dek :: proc(meta: ^Meta, password: string, dek: ^Dek, allocator: mem.Allocator) -> fault.Error {
	crypto.zero_explicit(dek, size_of(dek^))
	a := allocator
	salt, err := decode_base64(meta.salt_password_b64, a)
	if err.kind != .None do return err
	defer delete(salt, a)
	kek: [32]byte
	defer crypto.zero_explicit(&kek, size_of(kek))
	params := meta.kdf if meta.has_kdf else DEFAULT_KDF
	err = derive_kek(password, salt, params, &kek, a)
	if err.kind == .Metadata_Invalid {
		fault.destroy(&err)
		return invalid_meta()
	}
	if err.kind != .None do return err
	plain, pe := open_blob(kek[:], meta.wrapped_dek_pass_b64, AAD_WRAPPED_DEK_PASS, a)
	if pe.kind != .None do return pe
	defer { wipe(plain); delete(plain, a) }
	if len(plain) != len(dek^) do return invalid_meta()
	copy(dek[:], plain)
	return {}
}

wrap_dek :: proc(sys: ^storage.System, password: string, salt: []byte, params: Kdf_Params, dek: ^Dek, allocator: mem.Allocator) -> (string, fault.Error) {
	kek: [32]byte
	defer crypto.zero_explicit(&kek, size_of(kek))
	err := derive_kek(password, salt, params, &kek, allocator)
	if err.kind != .None do return "", err
	return seal_blob(sys, kek[:], dek[:], AAD_WRAPPED_DEK_PASS, allocator)
}

new_session_keys :: proc(sys: ^storage.System, dek: ^Dek, allocator: mem.Allocator) -> (string, string, fault.Error) {
	a := allocator
	bytes: [64]byte
	defer crypto.zero_explicit(&bytes, size_of(bytes))
	if !sys.random(sys.data, bytes[:32]) do return "", "", fault.fixed(1, "read random bytes", .Invalid)
	key: ed25519.Private_Key
	defer ed25519.private_key_clear(&key)
	if !ed25519.private_key_set_bytes(&key, bytes[:32]) {
		return "", "", fault.fixed(1, "invalid session private key", .Invalid)
	}
	ed25519.private_key_public_bytes(&key, bytes[32:])
	public, ae := gostd.base64_encode(bytes[32:], a)
	if ae != nil do return "", "", fault.out_of_memory()
	blob, err := seal_blob(sys, dek[:], bytes[:], AAD_SESSION_PRIVATE_KEY, a)
	if err.kind != .None {
		delete(public, a)
		return "", "", err
	}
	return public, blob, {}
}

session_private_key :: proc(meta: ^Meta, dek: ^Dek, key: ^ed25519.Private_Key, allocator: mem.Allocator) -> fault.Error {
	ed25519.private_key_clear(key)
	plain, err := open_blob(dek[:], meta.enc_session_priv_key_b64, AAD_SESSION_PRIVATE_KEY, allocator)
	if err.kind != .None do return err
	defer { wipe(plain); delete(plain, allocator) }
	if len(plain) != 64 do return fault.fixed(1, "invalid session private key size", .Invalid)
	if ed25519.private_key_set_bytes(key, plain[:32]) {
		public: [32]byte
		ed25519.private_key_public_bytes(key, public[:])
		if crypto.compare_constant_time(public[:], plain[32:]) == 1 do return {}
	}
	ed25519.private_key_clear(key)
	return fault.fixed(1, "invalid session private key", .Invalid)
}

session_public_key :: proc(meta: ^Meta, allocator: mem.Allocator) -> ([32]byte, fault.Error) {
	data, err := decode_base64(meta.session_pub_key_b64, allocator)
	if err.kind != .None do return {}, err
	defer delete(data, allocator)
	key: [32]byte
	if len(data) != len(key) do return {}, fault.fixed(1, "invalid session public key size", .Invalid)
	copy(key[:], data)
	return key, {}
}

verify_signature :: proc(public_key: ^[32]byte, message, signature: []byte) -> bool {
	key: ed25519.Public_Key
	return ed25519.public_key_set_bytes(&key, public_key[:]) && ed25519.verify(&key, message, signature)
}
