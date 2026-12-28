#+test
package parity_session

import "core:crypto/ed25519"
import "core:strings"
import "core:testing"
import "core:time"

import "../../../src/fault"
import "../../../src/session"
import "../../../src/storage"
import "../../../src/vault"

GO_META :: #load("../../vectors/session/go_meta.json", string)
GO_ACTIVE :: #load("../../vectors/session/go_active.token.json", string)
GO_WRAP :: "fn5+fn5+fn5+fn5+fn5+fn5+fn5+fn5+fn5+fn5+fn4="

@(test)
go_known_answers :: proc(t: ^testing.T) {
	seed: [32]byte
	defer wipe(seed[:])
	for &b, i in seed do b = byte(i)
	key: ed25519.Private_Key
	defer ed25519.private_key_clear(&key)
	if !testing.expect(t, ed25519.private_key_set_bytes(&key, seed[:])) do return
	Cases :: struct { state: session.State, blob, expected: string }
	cases := [?]Cases{
		{{true, 0}, "x", #load("../../vectors/session/permanent.token.json", string)},
		{{false, 1767225600}, `{"nonce_b64":"AA+/","ciphertext_b64":"<&>"}`, #load("../../vectors/session/bounded.token.json", string)},
	}
	for c in cases {
		token, err := session.encode_token(c.state, c.blob, &key, A())
		if !ok(t, err) do return
		defer delete(token, A())
		testing.expect_value(t, token, c.expected)
	}

	when ODIN_OS != .Windows {
		meta := vault.Meta{session_pub_key_b64 = "A6EHv/POEL4dcN0Y50vAmWfk1jCbpQ1fHdyGZBJVMbg="}
		table := #load("../../vectors/session/account.tsv", string)
		for line in strings.split_lines_iterator(&table) {
			tab := strings.index_byte(line, '\t')
			if !testing.expect(t, tab > 0) do return
			actual, e := session.wrap_key_account(line[:tab], &meta)
			if !ok(t, e) do return
			defer delete(actual, A())
			testing.expect_value(t, actual, line[tab+1:])
		}
	}
}

@(test)
go_token_loads_with_fake_store :: proc(t: ^testing.T) {
	f: Fixture
	defer teardown(&f)
	if !setup(t, &f, false) || !write(t, &f, f.metadata, GO_META) || !write(t, &f, f.token, GO_ACTIVE) do return
	meta, err := vault.load_meta(&f.sys, f.dir, A())
	if !ok(t, err) do return
	defer vault.destroy_meta(&meta)
	account, ae := session.wrap_key_account(f.dir, &meta)
	if !ok(t, ae) do return
	defer delete(account, A())
	if !ok(t, f.env.store.set(f.env.store.ctx, session.WRAP_SERVICE, account, bytes(GO_WRAP))) do return

	dek: vault.Dek
	defer wipe(dek[:])
	state, e := session.load_dek(&f.env, f.dir, &dek)
	if !ok(t, e) do return
	testing.expect_value(t, state, session.State{true, 0})
	for b in dek do testing.expect_value(t, b, byte(0x58))

	if !ok(t, session.unlock(&f.env, f.dir, 0, true, "session-vector-password")) do return
	state, e = session.load_dek(&f.env, f.dir, &dek)
	if !ok(t, e) do return
	testing.expect_value(t, state, session.State{true, 0})
	for b in dek do testing.expect_value(t, b, byte(0x58))
}

check_stage :: proc(t: ^testing.T, f: ^Fixture, meta: ^vault.Meta, stage: session.Stage, warning: string, kind: fault.Kind = .Locked) {
	dek := vault.Dek{0 = 1}
	defer wipe(dek[:])
	actual, _, err := session.inspect(&f.env, f.dir, meta, &dek)
	defer fault.destroy(&err)
	testing.expect_value(t, actual, stage)
	testing.expect(t, (dek != {}) == (stage == .Active))
	testing.expect(t, strings.has_prefix(session.diagnose(&f.env, f.dir, meta), warning))
	if warning == "" do testing.expect_value(t, session.diagnose(&f.env, f.dir, meta), "")
	_, e := session.load_dek_with(&f.env, f.dir, meta, &dek)
	expect_kind(t, e, kind)
	testing.expect(t, (dek != {}) == (kind == .None))
}

@(test)
inspect_diagnose_and_load_cover_each_stage :: proc(t: ^testing.T) {
	f: Fixture
	defer teardown(&f)
	if !setup(t, &f) do return
	meta, err := vault.load_meta(&f.sys, f.dir, A())
	if !ok(t, err) do return
	defer vault.destroy_meta(&meta)
	check_stage(t, &f, &meta, .Missing, "")

	if !ok(t, storage.make_dir(&f.sys, f.token, A())) do return
	check_stage(t, &f, &meta, .Unreadable, "WARNING session-token: session token could not be read: ")
	if !ok(t, storage.remove_file(&f.sys, f.token, A())) do return

	prefix :: "WARNING session-token: "
	Raw_Case :: struct { raw: string, stage: session.Stage, warning: string }
	raw := [?]Raw_Case{
		{`{`, .Bad_JSON, prefix + "session token is not valid JSON."},
		{`{"payload_b64":"?"}`, .Bad_Payload_B64, prefix + "session token payload is not valid base64."},
		{`{"sig_b64":"?"}`, .Bad_Signature_B64, prefix + "session token signature is not valid base64."},
		{`{}`, .Bad_Signature, prefix + "session token signature does not match current metadata."},
	}
	for c in raw {
		if !write(t, &f, f.token, c.raw) do return
		check_stage(t, &f, &meta, c.stage, c.warning)
	}

	bad_meta := vault.Meta{session_pub_key_b64 = ""}
	check_stage(t, &f, &bad_meta, .Bad_Public_Key, prefix + "session public key metadata is invalid.", .Invalid)
	dek: vault.Dek
	defer wipe(dek[:])
	if !ok(t, vault.unwrap_dek(&meta, "pw", &dek, A())) do return
	key: ed25519.Private_Key
	defer ed25519.private_key_clear(&key)
	if !ok(t, vault.session_private_key(&meta, &dek, &key, A())) do return

	for c in ([?]Raw_Case{
		{`{`, .Bad_Payload_JSON, prefix + "session token payload is not valid JSON."},
		{`{"expires_at_unix":1e3}`, .Bad_Payload_JSON, prefix + "session token payload is not valid JSON."},
		{`{"expires_at_unix":9223372036854775808}`, .Bad_Payload_JSON, prefix + "session token payload is not valid JSON."},
		{`{"expires_at_unix":-9223372036854775808}`, .Bad_Expiry, prefix + "bounded session token has an invalid expiry."},
		{`{"expires_at_unix":1,"permanent":true}`, .Permanent_With_Expiry, prefix + "permanent session token has an expiry."},
		{`{"expireſ_at_uniX":0,"PERMANENT":true,"permanent":null,"enc_deK":"x","ENC_DEK":null}`, .No_Wrap_Key,
			prefix + "active session token exists but session wrap key cannot be loaded."},
		{`{"permanent":true,"permanent":false}`, .Bad_Expiry, prefix + "bounded session token has an invalid expiry."},
		{`{"expires_at_unix":9223371974719179008}`, .Expired, ""},
	}) {
		token := signed(t, &key, c.raw)
		defer delete(token, A())
		if !write(t, &f, f.token, token) do return
		check_stage(t, &f, &meta, c.stage, c.warning)
	}

	if !unlock(t, &f) do return
	check_stage(t, &f, &meta, .Active, "", .None)
	bad := signed(t, &key, `{"permanent":true,"enc_dek":"x"}`)
	defer delete(bad, A())
	if !write(t, &f, f.token, bad) do return
	check_stage(t, &f, &meta, .Bad_DEK, prefix + "active session token cannot decrypt a valid data key.")
}

@(test)
unchanged_expired_token_is_removed_by_status :: proc(t: ^testing.T) {
	f: Fixture
	defer teardown(&f)
	if !setup(t, &f) do return
	if !ok(t, session.unlock(&f.env, f.dir, 250*time.Millisecond, false, "pw")) do return
	f.clock.now += 250_000_000
	meta, e := vault.load_meta(&f.sys, f.dir, A())
	if !ok(t, e) do return
	defer vault.destroy_meta(&meta)
	dek: vault.Dek
	stage, _, err := session.inspect(&f.env, f.dir, &meta, &dek)
	_ = ok(t, err)
	testing.expect_value(t, stage, session.Stage.Expired)
	testing.expect_value(t, session.diagnose(&f.env, f.dir, &meta), "")
	testing.expect_value(t, len(f.store.items), 1)
	testing.expect(t, storage.file_exists(f.token))
	unlocked, _, status_err := session.status(&f.env, f.dir)
	_ = ok(t, status_err)
	testing.expect(t, !unlocked)
	testing.expect(t, !storage.file_exists(f.token))
	testing.expect_value(t, len(f.store.items), 0)
}

@(test)
expired_status_versus_refresh :: proc(t: ^testing.T) {
	f: Fixture
	defer teardown(&f)
	if !setup(t, &f) || !unlock(t, &f) do return
	f.clock.now += i64(5 * time.Minute)

	Refresh :: struct {
		test: ^testing.T,
		fixture: ^Fixture,
		published: bool,
	}
	refresh := Refresh{test = t, fixture = &f}
	f.clock.fault_data = &refresh
	f.clock.fault = proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
		r := (^Refresh)(data)
		f := r.fixture
		// Publish after the expired observation, before cleanup acquires the
		// lock (or, without the fix, immediately before the token is removed).
		if !(step == .Create && strings.has_suffix(path, ".session.lock")) &&
		   !(step == .Remove && path == f.token) {
			return 0
		}
		f.clock.fault = nil
		if !ok(r.test, session.unlock(&f.env, f.dir, 0, true, "pw")) do return 0
		active, state, err := session.status(&f.env, f.dir)
		r.published = ok(r.test, err) && active && state.permanent
		return 0
	}
	defer { f.clock.fault = nil; f.clock.fault_data = nil }

	active, _, err := session.status(&f.env, f.dir)
	_ = ok(t, err)
	testing.expect(t, refresh.published)
	testing.expect(t, !active)
	state: session.State
	active, state, err = session.status(&f.env, f.dir)
	_ = ok(t, err)
	testing.expect(t, active && state.permanent)
	testing.expect(t, storage.file_exists(f.token))
	testing.expect_value(t, len(f.store.items), 1)
}

@(test)
refresh_cannot_publish_between_expired_token_and_wrap_key_removal :: proc(t: ^testing.T) {
	f: Fixture
	defer teardown(&f)
	if !setup(t, &f) || !unlock(t, &f) do return
	f.clock.now += i64(5 * time.Minute)

	Refresh :: struct {
		fixture: ^Fixture,
		attempted: bool,
		result: fault.Kind,
	}
	refresh := Refresh{fixture = &f}
	f.clock.fault_data = &refresh
	f.clock.fault = proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
		r := (^Refresh)(data)
		f := r.fixture
		if step != .Remove || path != f.token do return 0
		f.clock.fault = nil
		r.attempted = true
		err := session.unlock(&f.env, f.dir, 0, true, "pw")
		r.result = err.kind
		fault.destroy(&err)
		return 0
	}
	defer { f.clock.fault = nil; f.clock.fault_data = nil }

	active, _, err := session.status(&f.env, f.dir)
	_ = ok(t, err)
	testing.expect(t, !active)
	testing.expect(t, refresh.attempted)
	testing.expect_value(t, refresh.result, fault.Kind.Lock_Conflict)
	testing.expect(t, !storage.file_exists(f.token))
	testing.expect_value(t, len(f.store.items), 0)

	if !unlock(t, &f) do return
	active, _, err = session.status(&f.env, f.dir)
	_ = ok(t, err)
	testing.expect(t, active)
}

@(test)
unlock_rejects_vault_replaced_before_session_publication :: proc(t: ^testing.T) {
	f: Fixture
	defer teardown(&f)
	if !setup(t, &f) do return
	Replacement :: struct { test: ^testing.T, fixture: ^Fixture, replaced: bool }
	replacement := Replacement{test = t, fixture = &f}
	f.clock.fault_data = &replacement
	f.clock.fault = proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
		r := (^Replacement)(data)
		if step != .Create || !strings.has_suffix(path, storage.SESSION_LOCK) do return 0
		f := r.fixture
		f.clock.fault = nil
		r.replaced = ok(r.test, vault.init_vault(&f.sys, f.dir, "new-pw", A(), vault.CHEAP_KDF))
		return 0
	}
	defer { f.clock.fault = nil; f.clock.fault_data = nil }
	err := session.unlock(&f.env, f.dir, 0, true, "pw")
	defer fault.destroy(&err)
	testing.expect(t, replacement.replaced)
	testing.expect_value(t, err.text, "vault was replaced during unlock")
	testing.expect(t, !storage.file_exists(f.token))
	testing.expect_value(t, len(f.store.items), 0)
	ok(t, session.unlock(&f.env, f.dir, 0, true, "new-pw"))
}
