package session

import "core:crypto"
import "core:crypto/sha2"
import "core:fmt"

import "../fault"
import "../gostd"
import "../storage"
import "../vault"

// Bounds the keychain store buffers. An encoded wrap key uses 44 bytes.
STORE_MAX :: 2560
WRAP_SERVICE :: "kinko-session-wrap"

Store :: struct {
	ctx: rawptr,
	get: proc(ctx: rawptr, service, account: string, out: ^[STORE_MAX]byte) -> (n: int, err: fault.Error),
	set: proc(ctx: rawptr, service, account: string, secret: []byte) -> fault.Error,
	delete: proc(ctx: rawptr, service, account: string) -> fault.Error,
}
Env :: struct { store: Store, sys: ^storage.System }

@(private)
not_found :: proc() -> fault.Error {
	return fault.fixed(1, "secret not found in keyring", .Not_Found)
}

@(private)
too_long :: proc() -> fault.Error {
	return fault.fixed(1, "secret too long", .Invalid)
}

// The returned account belongs to allocator. Cleaning does not resolve symlinks.
wrap_key_account :: proc(dir: string, meta: ^vault.Meta, allocator := context.allocator) -> (string, fault.Error) {
	clean, ae := gostd.clean_path(dir, allocator)
	if ae != nil do return "", fault.out_of_memory()
	defer delete(clean, allocator)
	prefix :: WRAP_SERVICE + ":"
	account, err := make([]byte, len(prefix) + 64, allocator)
	if err != nil do return "", fault.out_of_memory()

	digest: [32]byte
	hash: sha2.Context_256
	sha2.init_256(&hash)
	parts := [?]string{"kinko.session.wrap.account.v1:", clean, ":", meta.session_pub_key_b64}
	for part in parts {
		sha2.update(&hash, transmute([]byte)part)
	}
	sha2.final(&hash, digest[:])
	copy(account, prefix)
	hex := "0123456789abcdef"
	for b, i in digest {
		account[len(prefix) + 2*i] = hex[b >> 4]
		account[len(prefix) + 2*i + 1] = hex[b & 15]
	}
	return string(account), {}
}

@(private)
wrap_key :: proc(env: ^Env, dir: string, meta: ^vault.Meta, key: ^vault.Dek, create: bool) -> fault.Error {
	crypto.zero_explicit(key, size_of(key^))
	a := context.allocator
	account, err := wrap_key_account(dir, meta, a)
	if err.kind != .None do return err
	defer delete(account, a)

	buffer: [STORE_MAX]byte
	defer wipe(buffer[:])
	n, get_err := env.store.get(env.store.ctx, WRAP_SERVICE, account, &buffer)
	if get_err.kind == .None {
		if n < 0 || n > len(buffer) do return too_long()
		decoded, _, de := gostd.base64_decode(string(buffer[:n]), a)
		defer { wipe(decoded); delete(decoded, a) }
		if de == .Out_Of_Memory do return fault.out_of_memory()
		if de != .None || len(decoded) != len(key^) do return fault.fixed(1, "invalid session wrap key", .Invalid)
		copy(key[:], decoded)
		return {}
	}
	if !create || get_err.kind != .Not_Found do return get_err
	fault.destroy(&get_err)

	generated: vault.Dek
	defer wipe(generated[:])
	if !env.sys.random(env.sys.data, generated[:]) do return fault.fixed(1, "generate session wrap key failed")
	encoded, ae := gostd.base64_encode(generated[:], a)
	if ae != nil do return fault.out_of_memory()
	defer { wipe(transmute([]byte)encoded); delete(encoded, a) }
	if set_err := env.store.set(env.store.ctx, WRAP_SERVICE, account, transmute([]byte)encoded); set_err.kind != .None {
		return set_err
	}
	copy(key[:], generated[:])
	return {}
}

delete_wrap_key_for :: proc(env: ^Env, dir: string, meta: ^vault.Meta) -> fault.Error {
	a := context.allocator
	account, err := wrap_key_account(dir, meta, a)
	if err.kind != .None do return err
	defer delete(account, a)
	err = env.store.delete(env.store.ctx, WRAP_SERVICE, account)
	if err.kind == .Not_Found do fault.destroy(&err)
	return fault.wrap(err, "remove session wrap key")
}

delete_wrap_key :: proc(env: ^Env, dir: string) -> fault.Error {
	meta, err := vault.load_meta(env.sys, dir, context.allocator)
	if err.kind == .Not_Exist {
		fault.destroy(&err)
		return {}
	}
	if err.kind != .None do return fault.wrap(err, "load meta for session wrap key cleanup")
	defer vault.destroy_meta(&meta)
	return delete_wrap_key_for(env, dir, &meta)
}

preflight :: proc(env: ^Env) -> fault.Error {
	buf: [96]byte
	account := fmt.bprintf(buf[:], "kinko-session-wrap-probe:%d:%d", env.sys.process_id(env.sys.data), env.sys.now_unix_ns(env.sys.data))
	random: [16]byte
	defer wipe(random[:])
	if !env.sys.random(env.sys.data, random[:]) do return fault.fixed(1, "generate keychain probe secret: random source failed")
	a := context.allocator
	encoded, ae := gostd.base64_encode(random[:], a)
	if ae != nil do return fault.out_of_memory()
	defer { wipe(transmute([]byte)encoded); delete(encoded, a) }
	store := env.store
	if err := store.set(store.ctx, WRAP_SERVICE, account, transmute([]byte)encoded); err.kind != .None {
		return fault.wrap(err, "keychain set failed")
	}
	defer {
		err := store.delete(store.ctx, WRAP_SERVICE, account)
		fault.destroy(&err)
	}
	got: [STORE_MAX]byte
	defer wipe(got[:])
	n, err := store.get(store.ctx, WRAP_SERVICE, account, &got)
	if err.kind != .None do return fault.wrap(err, "keychain get failed")
	if n != len(encoded) || crypto.compare_constant_time(got[:n], transmute([]byte)encoded) != 1 {
		return fault.fixed(1, "keychain roundtrip mismatch")
	}
	err = store.delete(store.ctx, WRAP_SERVICE, account)
	if err.kind == .Not_Found do fault.destroy(&err)
	return fault.wrap(err, "keychain delete failed")
}

@(private)
wipe :: proc(b: []byte) {
	if len(b) != 0 do crypto.zero_explicit(raw_data(b), len(b))
}
