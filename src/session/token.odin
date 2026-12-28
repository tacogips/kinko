package session

import "core:crypto/ed25519"
import "core:fmt"
import "core:mem"
import "core:strconv"
import "core:strings"
import "core:time"

import "../app"
import "../fault"
import "../gostd"
import "../storage"
import "../vault"
import kernel "kernel"

State :: struct { permanent: bool, expires_at: i64 }
Stage :: enum u8 {
	Missing, Unreadable, Bad_JSON, Bad_Payload_B64, Bad_Signature_B64, Bad_Public_Key,
	Bad_Signature, Bad_Payload_JSON, Permanent_With_Expiry, Bad_Expiry, Expired,
	No_Wrap_Key, Bad_DEK, Active,
}

@(private)
token_path :: proc(dir: string, a: mem.Allocator) -> (path: string, err: mem.Allocator_Error) {
	lock_dir := storage.join_path(dir, storage.LOCK_DIR, a) or_return
	defer delete(lock_dir, a)
	return storage.join_path(lock_dir, storage.SESSION_TOKEN, a)
}

// Coordinates token publication and revocation, including vault purge.
acquire_session_lock :: proc(env: ^Env, dir: string, held: ^storage.Lock, a: mem.Allocator) -> fault.Error {
	path, ae := storage.join_path(dir, storage.LOCK_DIR + storage.PATH_SEPARATOR + storage.SESSION_LOCK, a)
	if ae != nil do return fault.out_of_memory()
	defer delete(path, a)
	return fault.wrap(storage.acquire_lock(env.sys, path, held, a), "acquire session lock")
}

@(private)
read_clock :: proc(sys: ^storage.System) -> (seconds, nanos: i64) {
	value := sys.now_unix_ns(sys.data)
	seconds, nanos = value / kernel.NANOS, value % kernel.NANOS
	if nanos < 0 {
		seconds -= 1
		nanos += kernel.NANOS
	}
	return
}

@(private)
migrate_legacy :: proc(env: ^Env, dir: string, meta: ^vault.Meta, dek: ^vault.Dek, a: mem.Allocator) -> fault.Error {
	if !vault.uses_legacy_session_key(meta) do return {}
	held: storage.Lock
	if err := storage.acquire_mutation_lock(env.sys, dir, &held, a); err.kind != .None {
		return fault.wrap(err, "acquire mutation lock for legacy session key migration")
	}
	defer storage.release_lock(&held)
	current, err := vault.load_meta(env.sys, dir, a)
	if err.kind != .None do return fault.wrap(err, "reload meta under mutation lock")
	defer vault.destroy_meta(&current)
	_, err = vault.migrate_legacy_session_key(env.sys, dir, &current, dek, a)
	if err.kind != .None do return err
	vault.destroy_meta(meta)
	meta^, current = current, {}
	return {}
}

unlock :: proc(env: ^Env, dir: string, timeout: time.Duration, permanent: bool, password: string) -> fault.Error {
	if !permanent && timeout <= 0 do return fault.fixed(1, "timeout must be positive", .Invalid)
	a := context.allocator
	meta, err := vault.load_meta(env.sys, dir, a)
	if err.kind != .None do return fault.wrap(err, "load meta")
	defer vault.destroy_meta(&meta)
	dek: vault.Dek
	defer wipe(dek[:])
	err = vault.unwrap_dek(&meta, password, &dek, a)
	if err.kind == .Decrypt_Failed {
		fault.destroy(&err)
		return fault.fixed(1, "unlock failed", .Credential)
	}
	if err.kind != .None do return fault.wrap(err, "unwrap data key")
	if me := migrate_legacy(env, dir, &meta, &dek, a); me.kind != .None {
		return fault.wrap(me, "migrate session key metadata")
	}

	// Hold the lock from wrap-key lookup through publication. Cleanup may
	// otherwise remove a key already selected by a publisher.
	held: storage.Lock
	err = acquire_session_lock(env, dir, &held, a)
	if err.kind != .None do return err
	defer storage.release_lock(&held)

	current, read_err := vault.load_meta(env.sys, dir, a)
	if read_err.kind != .None do return fault.wrap(read_err, "reload meta under session lock")
	defer vault.destroy_meta(&current)
	if current.machine_id != meta.machine_id {
		return fault.fixed(1, "vault was replaced during unlock", .Invalid)
	}

	key: vault.Dek
	defer wipe(key[:])
	if ke := wrap_key(env, dir, &meta, &key, true); ke.kind != .None {
		return fault.wrap(ke, "prepare session wrap key")
	}
	blob, be := vault.seal_blob(env.sys, key[:], dek[:], vault.AAD_SESSION_DEK, a)
	if be.kind != .None do return fault.wrap(be, "encrypt session dek")
	defer delete(blob, a)
	private_key: ed25519.Private_Key
	defer ed25519.private_key_clear(&private_key)
	if pe := vault.session_private_key(&meta, &dek, &private_key, a); pe.kind != .None {
		return fault.wrap(pe, "load session private key")
	}
	state := State{permanent = permanent}
	if !permanent {
		s, ns := read_clock(env.sys)
		state.expires_at = kernel.expiry_seconds(s, ns, i64(timeout))
	}
	token, te := encode_token(state, blob, &private_key, a)
	if te.kind != .None do return te
	defer delete(token, a)
	path, ae := token_path(dir, a)
	if ae != nil do return fault.out_of_memory()
	defer delete(path, a)
	_, err = storage.replace_file(env.sys, path, transmute([]byte)token, a)
	return err
}

@(private)
write_payload :: proc(out: ^gostd.Json_Out, state: State, blob: string) {
	gostd.json_append_raw(out, `{"expires_at_unix":`)
	buf: [24]byte
	number, _ := strconv.write_int(buf[:], state.expires_at, 10)
	gostd.json_append_raw(out, number)
	if state.permanent do gostd.json_append_raw(out, `,"permanent":true`)
	gostd.json_append_raw(out, `,"enc_dek":`)
	gostd.json_append_string(out, blob)
	gostd.json_append_raw(out, "}")
}

// Serializes and signs the exact payload bytes. The returned token belongs to a.
encode_token :: proc(state: State, blob: string, key: ^ed25519.Private_Key, a: mem.Allocator) -> (string, fault.Error) {
	payload: gostd.Json_Out
	write_payload(&payload, state, blob)
	b, ae := make([]byte, payload.used, a)
	if ae != nil do return "", fault.out_of_memory()
	defer delete(b, a)
	payload = {buffer = b}
	write_payload(&payload, state, blob)

	sig: [64]byte
	ed25519.sign(key, b, sig[:])
	payload_b64, pe := gostd.base64_encode(b, a)
	if pe != nil do return "", fault.out_of_memory()
	defer delete(payload_b64, a)
	sig_b64, se := gostd.base64_encode(sig[:], a)
	if se != nil do return "", fault.out_of_memory()
	defer delete(sig_b64, a)

	first :: `{"payload_b64":"`
	second :: `","sig_b64":"`
	last :: `"}`
	out, oe := make([]byte, len(first) + len(payload_b64) + len(second) + len(sig_b64) + len(last), a)
	if oe != nil do return "", fault.out_of_memory()
	writer := gostd.Json_Out{buffer = out}
	gostd.json_append_raw(&writer, first)
	gostd.json_append_raw(&writer, payload_b64)
	gostd.json_append_raw(&writer, second)
	gostd.json_append_raw(&writer, sig_b64)
	gostd.json_append_raw(&writer, last)
	return string(out), {}
}

// Both readers follow Go's struct-key folding for ASCII names, including
// the two non-ASCII code points that fold to ASCII.
@(private)
field_matches :: proc(key, field: string) -> bool {
	if key == field do return true
	i := 0
	for original in key {
		r := original
		switch r {
		case 'A'..='Z': r += 'a'-'A'
		case 0x017f: r = 's'
		case 0x212a: r = 'k'
		}
		if i >= len(field) || r != rune(field[i]) do return false
		i += 1
	}
	return i == len(field)
}

@(private)
parse_object :: proc(doc: ^gostd.Json_Document, src: []byte, a: mem.Allocator) -> bool {
	err := gostd.json_parse(doc, src, a)
	defer gostd.json_error_destroy(&err)
	return err.kind == .None && (doc.root.kind == .Object || doc.root.kind == .Null)
}

@(private)
parse_file :: proc(doc: ^gostd.Json_Document, src: []byte, a: mem.Allocator) -> (payload, sig: string, ok: bool) {
	if !parse_object(doc, src, a) do return "", "", false
	for member in doc.root.members {
		if member.value.kind == .Null do continue
		if field_matches(member.name, "payload_b64") {
			if member.value.kind != .String do return "", "", false
			payload = member.value.text
		} else if field_matches(member.name, "sig_b64") {
			if member.value.kind != .String do return "", "", false
			sig = member.value.text
		}
	}
	return payload, sig, true
}

@(private)
parse_payload :: proc(doc: ^gostd.Json_Document, src: []byte, a: mem.Allocator) -> (state: State, encrypted: string, ok: bool) {
	if !parse_object(doc, src, a) do return {}, "", false
	for member in doc.root.members {
		v := member.value
		if v.kind == .Null do continue
		if field_matches(member.name, "expires_at_unix") {
			if v.kind != .Number do return {}, "", false
			// strconv permits a leading + and other bases. JSON syntax has
			// already excluded those forms, and base 10 excludes fractions.
			expiry, parsed := strconv.parse_i64(v.raw, 10)
			if !parsed do return {}, "", false
			state.expires_at = expiry
		} else if field_matches(member.name, "permanent") {
			if v.kind != .Bool do return {}, "", false
			state.permanent = v.raw == "true"
		} else if field_matches(member.name, "enc_dek") {
			if v.kind != .String do return {}, "", false
			encrypted = v.text
		}
	}
	return state, encrypted, true
}

inspect :: proc(env: ^Env, dir: string, meta: ^vault.Meta, dek: ^vault.Dek) -> (stage: Stage, state: State, err: fault.Error) {
	return inspect_token(env, dir, meta, dek, nil)
}

// When requested, transfers the observed expired token bytes to the caller.
@(private)
inspect_token :: proc(env: ^Env, dir: string, meta: ^vault.Meta, dek: ^vault.Dek, expired: ^[]byte) -> (Stage, State, fault.Error) {
	wipe(dek[:])
	a := context.allocator
	path, ae := token_path(dir, a)
	if ae != nil do return .Unreadable, {}, fault.out_of_memory()
	defer delete(path, a)
	file, fe := storage.read_file(env.sys, path, a)
	if fe.kind == .Not_Exist {
		fault.destroy(&fe)
		return .Missing, {}, {}
	}
	if fe.kind != .None do return .Unreadable, {}, fe
	defer delete(file, a)
	file_doc: gostd.Json_Document
	defer gostd.json_destroy(&file_doc)
	payload_b64, sig_b64, file_ok := parse_file(&file_doc, file, a)
	if !file_ok do return .Bad_JSON, {}, {}
	payload, _, pe := gostd.base64_decode(payload_b64, a)
	if pe != .None do return .Bad_Payload_B64, {}, {}
	defer delete(payload, a)
	sig, _, se := gostd.base64_decode(sig_b64, a)
	if se != .None do return .Bad_Signature_B64, {}, {}
	defer delete(sig, a)
	pub, ke := vault.session_public_key(meta, a)
	if ke.kind != .None do return .Bad_Public_Key, {}, ke
	if !vault.verify_signature(&pub, payload, sig) do return .Bad_Signature, {}, {}
	payload_doc: gostd.Json_Document
	defer gostd.json_destroy(&payload_doc)
	fields, blob, parsed := parse_payload(&payload_doc, payload, a)
	if !parsed do return .Bad_Payload_JSON, {}, {}
	now: i64
	if !fields.permanent do now, _ = read_clock(env.sys)
	switch kernel.classify(fields.permanent, fields.expires_at, now) {
	case kernel.INVALID: return (.Permanent_With_Expiry if fields.permanent else .Bad_Expiry), {}, {}
	case kernel.EXPIRED:
		if expired != nil do expired^, file = file, nil
		return .Expired, {}, {}
	}
	key: vault.Dek
	defer wipe(key[:])
	wrap_err := wrap_key(env, dir, meta, &key, false)
	if wrap_err.kind != .None {
		fault.destroy(&wrap_err)
		return .No_Wrap_Key, {}, {}
	}
	plain, de := vault.open_blob(key[:], blob, vault.AAD_SESSION_DEK, a)
	defer { wipe(plain); delete(plain, a); fault.destroy(&de) }
	if de.kind != .None || len(plain) != len(dek^) do return .Bad_DEK, {}, {}
	copy(dek[:], plain)
	return .Active, fields, {}
}

@(private)
cleanup_expired_token :: proc(env: ^Env, dir: string, meta: ^vault.Meta, observed: []byte, a: mem.Allocator) {
	path, ae := token_path(dir, a)
	if ae != nil do return
	defer delete(path, a)
	held: storage.Lock
	err := acquire_session_lock(env, dir, &held, a)
	if err.kind != .None {
		fault.destroy(&err)
		return
	}
	defer storage.release_lock(&held)

	current, read_err := storage.read_file(env.sys, path, a)
	defer delete(current, a)
	defer fault.destroy(&read_err)
	if read_err.kind != .None || string(current) != string(observed) do return
	err = storage.remove_file(env.sys, path, a)
	if err.kind == .None do err = delete_wrap_key_for(env, dir, meta)
	fault.destroy(&err)
}

load_dek_with :: proc(env: ^Env, dir: string, meta: ^vault.Meta, dek: ^vault.Dek) -> (state: State, err: fault.Error) {
	expired: []byte
	a := context.allocator
	stage, fields, e := inspect_token(env, dir, meta, dek, &expired)
	defer delete(expired, a)
	#partial switch stage {
	case .Active: return fields, {}
	case .Bad_Public_Key: return {}, e
	case .Expired: cleanup_expired_token(env, dir, meta, expired, a)
	case:
	}
	fault.destroy(&e)
	return {}, fault.fixed(1, "locked", .Locked)
}

load_dek :: proc(env: ^Env, dir: string, dek: ^vault.Dek) -> (state: State, err: fault.Error) {
	wipe(dek[:])
	meta, e := vault.load_meta(env.sys, dir, context.allocator)
	if e.kind != .None do return {}, e
	defer vault.destroy_meta(&meta)
	return load_dek_with(env, dir, &meta, dek)
}

status :: proc(env: ^Env, dir: string) -> (unlocked: bool, state: State, err: fault.Error) {
	meta, e := vault.load_meta(env.sys, dir, context.allocator)
	if e.kind != .None do return false, {}, e
	defer vault.destroy_meta(&meta)
	dek: vault.Dek
	defer wipe(dek[:])
	fields, load_err := load_dek_with(env, dir, &meta, &dek)
	defer fault.destroy(&load_err)
	return load_err.kind == .None, fields, {}
}

lock :: proc(env: ^Env, dir: string, warnings: ^app.Output) -> fault.Error {
	a := context.allocator
	held: storage.Lock
	err := acquire_session_lock(env, dir, &held, a)
	if err.kind != .None && err.kind != .Not_Exist do return err
	has_lock := err.kind == .None
	defer if has_lock do storage.release_lock(&held)
	fault.destroy(&err)
	if has_lock {
		path, ae := token_path(dir, a)
		if ae != nil do return fault.out_of_memory()
		defer delete(path, a)
		err = storage.remove_file(env.sys, path, a)
		if err.kind != .None && err.kind != .Not_Exist do return err
		fault.destroy(&err)
	}
	// Losing the lock directory can leave a wrap key in the store.
	cleanup := delete_wrap_key(env, dir)
	defer fault.destroy(&cleanup)
	if cleanup.kind != .None && warnings != nil {
		prefix :: "warning: session wrap key cleanup failed: "
		message, message_err := strings.concatenate({prefix, cleanup.text, "\n"}, a)
		if message_err == nil {
			app.write_quiet(warnings, transmute([]byte)message)
			delete(message, a)
		} else {
			app.write_quiet(warnings, transmute([]byte)string(prefix + "out of memory\n"))
		}
	}
	return {}
}

// An unreadable-token warning that includes a path borrows the caller's temp arena.
diagnose :: proc(env: ^Env, dir: string, meta: ^vault.Meta) -> string {
	dek: vault.Dek
	defer wipe(dek[:])
	stage, _, err := inspect(env, dir, meta, &dek)
	defer fault.destroy(&err)
	prefix :: "WARNING session-token: "
	switch stage {
	case .Missing, .Expired, .Active: return ""
	case .Unreadable: return fmt.tprintf(prefix + "session token could not be read: %s", err.text)
	case .Bad_JSON: return prefix + "session token is not valid JSON."
	case .Bad_Payload_B64: return prefix + "session token payload is not valid base64."
	case .Bad_Signature_B64: return prefix + "session token signature is not valid base64."
	case .Bad_Public_Key: return prefix + "session public key metadata is invalid."
	case .Bad_Signature: return prefix + "session token signature does not match current metadata."
	case .Bad_Payload_JSON: return prefix + "session token payload is not valid JSON."
	case .Permanent_With_Expiry: return prefix + "permanent session token has an expiry."
	case .Bad_Expiry: return prefix + "bounded session token has an invalid expiry."
	case .No_Wrap_Key: return prefix + "active session token exists but session wrap key cannot be loaded."
	case .Bad_DEK: return prefix + "active session token cannot decrypt a valid data key."
	}
	return ""
}
