#+test
package parity_session

import "core:crypto"
import "core:crypto/ed25519"
import "core:crypto/hash"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

import "../../../src/app"
import "../../../src/fault"
import "../../../src/gostd"
import "../../../src/session"
import "../../../src/storage"
import "../../../src/vault"
import "../../fixture"
import "../../fixture/stores"
import "../../fixture/vaults"

A :: proc() -> mem.Allocator { return context.allocator }
bytes :: proc(s: string) -> []byte { return transmute([]byte)s }

Fixture :: struct {
	dir, token, metadata: string,
	clock: vaults.Fake_System,
	sys: storage.System,
	store: stores.Fake_Store,
	env: session.Env,
}

setup :: proc(t: ^testing.T, f: ^Fixture, init := true) -> bool {
	root, err := os.make_directory_temp("", "kinko-session-test-*", A())
	if !testing.expect(t, err == nil) do return false
	f.dir = root
	f.clock.now = 1_767_225_600_750_000_000
	f.sys = vaults.fake_system(&f.clock)
	f.env = {stores.fake_store(&f.store), &f.sys}
	if !ok(t, storage.ensure_layout(&f.sys, root, A())) do return false
	token, te := storage.join_path(root, "lock/session.token", A())
	if !testing.expect(t, te == nil) do return false
	f.token = token
	metadata, me := storage.vault_path(root, storage.META_FILE, A())
	if !testing.expect(t, me == nil) do return false
	f.metadata = metadata
	return !init || ok(t, vault.init_vault(&f.sys, root, "pw", A(), vault.CHEAP_KDF))
}

teardown :: proc(f: ^Fixture) {
	stores.destroy(&f.store)
	delete(f.token, A())
	delete(f.metadata, A())
	if f.dir != "" {
		err := storage.remove_tree(nil, f.dir, A())
		fault.destroy(&err)
		delete(f.dir, A())
	}
}

ok :: proc(t: ^testing.T, e: fault.Error) -> bool {
	err := e
	defer fault.destroy(&err)
	return testing.expectf(t, err.kind == .None, "%s", err.text)
}

expect_kind :: proc(t: ^testing.T, e: fault.Error, kind: fault.Kind) {
	err := e
	defer fault.destroy(&err)
	testing.expectf(t, err.kind == kind, "expected %v, got %v: %s", kind, err.kind, err.text)
}

write :: proc(t: ^testing.T, f: ^Fixture, path, content: string) -> bool {
	return ok(t, storage.write_private(&f.sys, path, bytes(content), A()))
}

unlock :: proc(t: ^testing.T, f: ^Fixture) -> bool {
	return ok(t, session.unlock(&f.env, f.dir, 5*time.Minute, false, "pw"))
}

wipe :: proc(b: []byte) {
	if len(b) > 0 do crypto.zero_explicit(raw_data(b), len(b))
}

@(test)
TestUnlockSession_TokenDoesNotStoreRawDEK :: proc(t: ^testing.T) {
	f: Fixture
	defer teardown(&f)
	if !setup(t, &f) || !unlock(t, &f) do return

	file, err := storage.read_file(&f.sys, f.token, A())
	if !ok(t, err) do return
	defer delete(file, A())
	testing.expect(t, !strings.contains(string(file), "dek_b64"))
	doc: gostd.Json_Document
	defer gostd.json_destroy(&doc)
	if !parse(t, &doc, file) do return
	payload, _, base_err := gostd.base64_decode(field(&doc, "payload_b64"), A())
	defer delete(payload, A())
	if !testing.expect(t, base_err == .None) do return
	testing.expect(t, !strings.contains(string(payload), "dek_b64"))
	fields: gostd.Json_Document
	defer gostd.json_destroy(&fields)
	if !parse(t, &fields, payload) do return
	blob: gostd.Json_Document
	defer gostd.json_destroy(&blob)
	if !parse(t, &blob, bytes(field(&fields, "enc_dek"))) do return
	testing.expect_value(t, field(&blob, "aad_b64"), "a2lua28uc2Vzc2lvbl9kZWsudjE=")
	dek: vault.Dek
	defer wipe(dek[:])
	state, e := session.load_dek(&f.env, f.dir, &dek)
	if !ok(t, e) do return
	testing.expect_value(t, state.expires_at, i64(1_767_225_900))
	testing.expect(t, dek != {})
}

parse :: proc(t: ^testing.T, doc: ^gostd.Json_Document, raw: []byte) -> bool {
	err := gostd.json_parse(doc, raw, A())
	defer gostd.json_error_destroy(&err)
	return testing.expect(t, err.kind == .None)
}

field :: proc(doc: ^gostd.Json_Document, name: string) -> string {
	for item in doc.root.members {
		if item.name == name do return item.value.text
	}
	return ""
}

@(test)
TestLoadUnlockedDEK_FailsWhenWrapKeyMismatches :: proc(t: ^testing.T) {
	f: Fixture
	defer teardown(&f)
	if !setup(t, &f) || !unlock(t, &f) do return
	meta, err := vault.load_meta(&f.sys, f.dir, A())
	if !ok(t, err) do return
	defer vault.destroy_meta(&meta)
	account, ae := session.wrap_key_account(f.dir, &meta)
	if !ok(t, ae) do return
	defer delete(account, A())
	if !ok(t, f.env.store.set(f.env.store.ctx, session.WRAP_SERVICE, account, bytes("MDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDA="))) do return
	dek := vault.Dek{0 = 1}
	defer wipe(dek[:])
	_, e := session.load_dek(&f.env, f.dir, &dek)
	expect_kind(t, e, .Locked)
	testing.expect(t, dek == {})
}

@(test)
TestLockSession_RemovesWrapKeyFromStore :: proc(t: ^testing.T) {
	f: Fixture
	defer teardown(&f)
	if !setup(t, &f) || !unlock(t, &f) do return
	testing.expect_value(t, len(f.store.items), 1)
	if !ok(t, session.lock(&f.env, f.dir, nil)) do return
	testing.expect_value(t, len(f.store.items), 0)
	testing.expect(t, !storage.file_exists(f.token))
}

remove_lock_directory :: proc(t: ^testing.T, f: ^Fixture) -> bool {
	path, ae := storage.join_path(f.dir, storage.LOCK_DIR, A())
	if !testing.expect(t, ae == nil) do return false
	defer delete(path, A())
	return ok(t, storage.remove_tree(&f.sys, path, A()))
}

@(test)
lock_revokes_wrap_key_without_lock_directory :: proc(t: ^testing.T) {
	f: Fixture
	defer teardown(&f)
	if !setup(t, &f) || !unlock(t, &f) || !remove_lock_directory(t, &f) do return
	testing.expect_value(t, len(f.store.items), 1)
	if !ok(t, session.lock(&f.env, f.dir, nil)) do return
	testing.expect_value(t, len(f.store.items), 0)
}

@(test)
lock_warns_about_corrupt_metadata_without_lock_directory :: proc(t: ^testing.T) {
	f: Fixture
	defer teardown(&f)
	if !setup(t, &f, false) || !write(t, &f, f.metadata, "{not-json") || !remove_lock_directory(t, &f) do return
	warnings := strings.builder_make(A())
	defer strings.builder_destroy(&warnings)
	out := app.Output{stream = strings.to_stream(&warnings)}
	if !ok(t, session.lock(&f.env, f.dir, &out)) do return
	testing.expect(t, strings.has_prefix(strings.to_string(warnings), "warning: session wrap key cleanup failed: load meta for session wrap key cleanup: "))
}

@(test)
TestDeleteSessionWrapKey_MetaCorruptReturnsError :: proc(t: ^testing.T) {
	f: Fixture
	defer teardown(&f)
	if !setup(t, &f, false) || !write(t, &f, f.metadata, "{not-json") do return
	expect_kind(t, session.delete_wrap_key(&f.env, f.dir), .Syntax)
}

@(test)
TestLockSession_SucceedsWhenMetaCorruptIfTokenRemoved :: proc(t: ^testing.T) {
	f: Fixture
	defer teardown(&f)
	if !setup(t, &f, false) || !write(t, &f, f.metadata, "{not-json") || !write(t, &f, f.token, "x") do return
	if !ok(t, session.lock(&f.env, f.dir, nil)) do return
	testing.expect(t, !storage.file_exists(f.token))
}

@(test)
TestLockSessionWithWarning_ReportsCleanupFailure :: proc(t: ^testing.T) {
	f: Fixture
	defer teardown(&f)
	if !setup(t, &f, false) || !write(t, &f, f.metadata, "{not-json") || !write(t, &f, f.token, "x") do return
	warnings := strings.builder_make(A())
	defer strings.builder_destroy(&warnings)
	out := app.Output{stream = strings.to_stream(&warnings)}
	if !ok(t, session.lock(&f.env, f.dir, &out)) do return
	testing.expect(t, !storage.file_exists(f.token))
	testing.expect(t, strings.has_prefix(strings.to_string(warnings), "warning: session wrap key cleanup failed: load meta for session wrap key cleanup: "))
}

make_legacy :: proc(t: ^testing.T, f: ^Fixture) -> (string, bool) {
	meta, err := vault.load_meta(&f.sys, f.dir, A())
	if !ok(t, err) do return "", false
	defer vault.destroy_meta(&meta)
	dek: vault.Dek
	defer wipe(dek[:])
	if !ok(t, vault.unwrap_dek(&meta, "pw", &dek, A())) do return "", false
	priv: [64]byte
	defer wipe(priv[:])
	_ = hash.hash_string_to_buffer(.SHA256, "kinko.session.seed.v1:password:pw", priv[:32])
	key: ed25519.Private_Key
	defer ed25519.private_key_clear(&key)
	if !testing.expect(t, ed25519.private_key_set_bytes(&key, priv[:32])) do return "", false
	ed25519.private_key_public_bytes(&key, priv[32:])
	public, pe := gostd.base64_encode(priv[32:], A())
	if !testing.expect(t, pe == nil) do return "", false
	moved := false
	defer if !moved do delete(public, A())
	blob, e := vault.seal_blob(&f.sys, dek[:], priv[:], "", A())
	if !ok(t, e) do return "", false
	defer delete(blob, A())
	if !testing.expect(t, vault.set_meta_text(&meta, &meta.session_pub_key_b64, public) == nil &&
		vault.set_meta_text(&meta, &meta.enc_session_priv_key_b64, blob) == nil &&
		vault.set_meta_text(&meta, &meta.session_key_source, "") == nil) {
		return "", false
	}
	_, e = vault.save_meta(&f.sys, f.dir, &meta, A())
	if !ok(t, e) do return "", false
	moved = true
	return public, true
}

@(test)
TestUnlockSession_MigratesLegacyPasswordDerivedSessionKey :: proc(t: ^testing.T) {
	f: Fixture
	defer teardown(&f)
	if !setup(t, &f) do return
	legacy, made := make_legacy(t, &f)
	if !made do return
	defer delete(legacy, A())
	if !unlock(t, &f) do return
	meta, err := vault.load_meta(&f.sys, f.dir, A())
	if !ok(t, err) do return
	defer vault.destroy_meta(&meta)
	testing.expect_value(t, meta.session_key_source, "random")
	testing.expect(t, meta.session_pub_key_b64 != legacy)
	dek: vault.Dek
	defer wipe(dek[:])
	_, e := session.load_dek(&f.env, f.dir, &dek)
	_ = ok(t, e)
}

@(test)
TestUnlockSession_MigrationContendsForMutationLock :: proc(t: ^testing.T) {
	f: Fixture
	defer teardown(&f)
	if !setup(t, &f) do return
	legacy, made := make_legacy(t, &f)
	if !made do return
	defer delete(legacy, A())
	held: storage.Lock
	if !ok(t, storage.acquire_mutation_lock(&f.sys, f.dir, &held, A())) do return
	defer storage.release_lock(&held)
	err := session.unlock(&f.env, f.dir, 5*time.Minute, false, "pw")
	defer fault.destroy(&err)
	testing.expect(t, err.kind == .Lock_Conflict && strings.contains(err.text, "mutation lock"))
	meta, me := vault.load_meta(&f.sys, f.dir, A())
	if !ok(t, me) do return
	defer vault.destroy_meta(&meta)
	testing.expect_value(t, meta.session_key_source, "")
	testing.expect_value(t, meta.session_pub_key_b64, legacy)
	storage.release_lock(&held)
	if !unlock(t, &f) do return
	migrated, e := vault.load_meta(&f.sys, f.dir, A())
	if !ok(t, e) do return
	defer vault.destroy_meta(&migrated)
	testing.expect_value(t, migrated.session_key_source, "random")
}

@(test)
TestUnlockSession_NormalUnlockDoesNotBlockOnMutationLock :: proc(t: ^testing.T) {
	f: Fixture
	defer teardown(&f)
	if !setup(t, &f) do return
	held: storage.Lock
	if !ok(t, storage.acquire_mutation_lock(&f.sys, f.dir, &held, A())) do return
	defer storage.release_lock(&held)
	_ = unlock(t, &f)
}

@(test)
preflight_and_secret_wiping :: proc(t: ^testing.T) {
	f: Fixture
	defer teardown(&f)
	if !setup(t, &f) do return
	random: [32]byte
	for &b in random do b = 0x9a
	f.clock.random = random[:]
	encoded, ae := gostd.base64_encode(random[:], A())
	if !testing.expect(t, ae == nil) do return
	defer delete(encoded, A())
	needles := [3][]byte{random[:], bytes(encoded), bytes("session-vector-password")}
	w: fixture.Wiping
	a := fixture.wiping_allocator(&w, needles[:])

	{
		context.allocator = a
		_ = ok(t, session.preflight(&f.env))
		testing.expect_value(t, len(f.store.items), 0)
		f.store.fail = {.Get}
		expect_kind(t, session.preflight(&f.env), .Other)
		testing.expect_value(t, len(f.store.items), 0)
		f.store.fail = {}
		_ = unlock(t, &f)
		dek: vault.Dek
		defer wipe(dek[:])
		_, e := session.load_dek(&f.env, f.dir, &dek)
		_ = ok(t, e)
		_ = ok(t, session.lock(&f.env, f.dir, nil))
	}
	testing.expect(t, w.freed > 0 && !w.failed)
}

@(test)
password_results :: proc(t: ^testing.T) {
	f: Fixture
	defer teardown(&f)
	if !setup(t, &f, false) do return
	dek := vault.Dek{0 = 1}
	defer wipe(dek[:])
	unreadable, e := session.verify_password(&f.env, f.dir, "pw", &dek)
	testing.expect_value(t, unreadable, session.Password_Result.Unreadable)
	expect_kind(t, e, .Not_Exist)
	testing.expect(t, dek == {})
	if !ok(t, vault.init_vault(&f.sys, f.dir, "pw", A(), vault.CHEAP_KDF)) do return
	wrong, err := session.verify_password(&f.env, f.dir, "wrong", &dek)
	testing.expect_value(t, wrong, session.Password_Result.Wrong)
	testing.expect_value(t, err.code, 10)
	expect_kind(t, err, .Credential)
	testing.expect(t, dek == {})
	pass, pe := session.verify_password(&f.env, f.dir, "pw", &dek)
	testing.expect_value(t, pass, session.Password_Result.Ok)
	if !ok(t, pe) do return
	testing.expect(t, dek != {})

	meta, me := vault.load_meta(&f.sys, f.dir, A())
	if !ok(t, me) do return
	defer vault.destroy_meta(&meta)
	if !testing.expect(t, vault.set_meta_text(&meta, &meta.salt_password_b64, "?") == nil) do return
	_, se := vault.save_meta(&f.sys, f.dir, &meta, A())
	if !ok(t, se) do return
	bad, be := session.verify_password(&f.env, f.dir, "pw", &dek)
	testing.expect_value(t, bad, session.Password_Result.Invalid_Metadata)
	testing.expect_value(t, be.code, 14)
	expect_kind(t, be, .Metadata_Invalid)
	testing.expect(t, dek == {})
}

signed :: proc(t: ^testing.T, key: ^ed25519.Private_Key, raw: string) -> string {
	sig: [64]byte
	ed25519.sign(key, bytes(raw), sig[:])
	payload, pe := gostd.base64_encode(bytes(raw), A())
	defer delete(payload, A())
	signature, se := gostd.base64_encode(sig[:], A())
	defer delete(signature, A())
	if !testing.expect(t, pe == nil && se == nil) do return ""
	text, ae := strings.concatenate({`{"payload_b64":"`, payload, `","sig_b64":"`, signature, `"}`}, A())
	testing.expect(t, ae == nil)
	return text
}

@(test)
lock_does_not_delete_wrap_key_if_token_removal_fails :: proc(t: ^testing.T) {
	f: Fixture
	defer teardown(&f)
	if !setup(t, &f) || !unlock(t, &f) do return
	f.clock.fault = proc(_: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
		return 13 if step == .Remove && strings.has_suffix(path, "session.token") else 0
	}
	expect_kind(t, session.lock(&f.env, f.dir, nil), .Path_Failed)
	testing.expect(t, storage.file_exists(f.token))
	testing.expect_value(t, len(f.store.items), 1)
}

@(test)
wrap_key_lookup_failure_leaves_store_and_token_untouched :: proc(t: ^testing.T) {
	f: Fixture
	defer teardown(&f)
	if !setup(t, &f) do return
	f.store.fail = {.Get}
	err := session.unlock(&f.env, f.dir, 5*time.Minute, false, "pw")
	defer fault.destroy(&err)
	testing.expect_value(t, err.kind, fault.Kind.Other)
	testing.expect_value(t, err.text, "prepare session wrap key: fake get failed")
	testing.expect_value(t, len(f.store.items), 0)
	testing.expect(t, !storage.file_exists(f.token))
}

@(test)
invalid_wrap_key_is_not_replaced_on_unlock :: proc(t: ^testing.T) {
	f: Fixture
	defer teardown(&f)
	if !setup(t, &f) do return
	meta, me := vault.load_meta(&f.sys, f.dir, A())
	if !ok(t, me) do return
	defer vault.destroy_meta(&meta)
	account, ae := session.wrap_key_account(f.dir, &meta)
	if !ok(t, ae) do return
	defer delete(account, A())
	if !ok(t, f.env.store.set(f.env.store.ctx, session.WRAP_SERVICE, account, bytes("invalid value"))) do return
	err := session.unlock(&f.env, f.dir, 5*time.Minute, false, "pw")
	defer fault.destroy(&err)
	testing.expect_value(t, err.text, "prepare session wrap key: invalid session wrap key")
	testing.expect(t, !storage.file_exists(f.token))
	out: [session.STORE_MAX]byte
	defer wipe(out[:])
	n, e := f.env.store.get(f.env.store.ctx, session.WRAP_SERVICE, account, &out)
	if !ok(t, e) do return
	testing.expect(t, string(out[:n]) == "invalid value")
}
