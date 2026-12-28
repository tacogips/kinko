package main

import "core:encoding/json"
import "core:fmt"
import "core:io"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"

import "../../src/admin"
import "../../src/app"
import "../../src/fault"
import "../../src/input"
import "../../src/session"
import "../../src/storage"
import "../../src/vault"
import "../../tests/fixture"
import "../../tests/fixture/stores"
import "../../tests/fixture/vaults"

EPOCH :: i64(1767225600)
NANO :: i64(time.Second)
GENERATIONS :: 6
CHANGE :: input.Change_Options{current_stdin = true, new_stdin = true, current_fd = -1, new_fd = -1}

Trace_State :: struct {
	op, failure, result: string,
	guess, ttl, pw, gen, now: int,
	token: struct { live, permanent: bool, gen, wrap, expiry: int },
	wraps: [GENERATIONS]int,
}

Replay_Result :: enum int {
	Match = 0,
	Mismatch = 1,
	Infrastructure = 2,
}

Replay :: struct {
	root, metadata, token, session_lock: string,
	clock: vaults.Fake_System,
	sys: storage.System,
	store: stores.Fake_Store,
	env: session.Env,
	public: [GENERATIONS]string,
	current: int,
	injected, race_result: string,
	race_status: Replay_Result,
	race_pending: bool,
	renames, guess: int,
}

Coverage :: struct {
	expiry, refresh_refused, race, damage, lock_warning: bool,
	changes: bit_set[Change_Fault],
}
Change_Fault :: enum { Commit, Sync, Sync_Twice, Revoke, Revoke_Twice, Token }

bytes :: proc(s: string) -> []byte { return transmute([]byte)s }

integer :: proc(value: json.Value) -> (int, bool) {
	obj, ok := value.(json.Object)
	if !ok do return 0, false
	text, found := obj["#bigint"].(string)
	if !found do return 0, false
	return strconv.parse_int(text, 10)
}

read_state :: proc(row: json.Value) -> (s: Trace_State, ok: bool) {
	x := row.(json.Object) or_return
	arg := x["arg"].(json.Object) or_return
	token := x["token"].(json.Object) or_return
	wraps := x["wraps"].(json.Object) or_return
	wrap_entries := wraps["#map"].(json.Array) or_return
	if len(wrap_entries) != len(s.wraps) do return
	s.op = x["op"].(string) or_return
	s.result = x["result"].(string) or_return
	s.failure = arg["fault"].(string) or_return
	s.guess = integer(arg["guess"]) or_return
	s.ttl = integer(arg["ttl"]) or_return
	s.pw = integer(x["pw"]) or_return
	s.gen = integer(x["gen"]) or_return
	s.now = integer(x["now"]) or_return
	s.token.live = token["live"].(bool) or_return
	s.token.permanent = token["permanent"].(bool) or_return
	s.token.gen = integer(token["gen"]) or_return
	s.token.wrap = integer(token["wrap"]) or_return
	s.token.expiry = integer(token["exp"]) or_return
	seen: [GENERATIONS]bool
	for entry in wrap_entries {
		pair := entry.(json.Array) or_return
		if len(pair) != 2 do return
		gen := integer(pair[0]) or_return
		if gen < 0 || gen >= len(seen) || seen[gen] do return
		seen[gen] = true
		s.wraps[gen] = integer(pair[1]) or_return
		if s.wraps[gen] < 0 do return
	}
	return s, s.gen >= 0 && s.gen < GENERATIONS && s.pw >= 0 && s.pw < GENERATIONS &&
		s.guess >= 0 && s.guess < 16 && s.ttl >= 0 && s.ttl <= 2 &&
		s.now >= 0 && s.now <= 4 && s.token.gen >= -1 && s.token.gen < GENERATIONS &&
		s.token.wrap >= 0 && s.token.expiry >= 0 && s.token.expiry <= 6
}

valid_action :: proc(s: Trace_State) -> bool {
	switch s.op {
	case "unlock":
		return s.failure == "none" && (s.result == "unlocked" || s.result == "auth")
	case "race":
		return s.failure == "none" && s.result == "locked"
	case "lock":
		return (s.failure == "none" || s.failure == "revoke") && s.result == "locked"
	case "status":
		return s.failure == "none" && (s.result == "unlocked" || s.result == "locked")
	case "change":
		switch s.failure {
		case "none", "sync", "sync_twice", "revoke", "revoke_twice", "token":
			return s.result == "changed" || s.result == "auth" || s.result == "unchanged" || s.result == "unknown"
		}
	case "tick":
		return s.failure == "none" && s.result == ""
	case "damage":
		return (s.failure == "lose" || s.failure == "tamper") && s.result == ""
	}
	return false
}

init_replay :: proc(r: ^Replay) -> bool {
	a := context.allocator
	dir, de := os.make_directory_temp("", "kinko-admin-replay-*", a)
	if de != nil do return false
	r.root = dir
	token, te := storage.join_path(dir, "lock/session.token", a)
	if te != nil do return false
	r.token = token
	lock, le := storage.join_path(dir, storage.LOCK_DIR + storage.PATH_SEPARATOR + storage.SESSION_LOCK, a)
	if le != nil do return false
	r.session_lock = lock
	meta, me := storage.vault_path(dir, storage.META_FILE, a)
	if me != nil do return false
	r.metadata = meta
	r.clock = {now = EPOCH * NANO, fault = inject, fault_data = r}
	r.sys = vaults.fake_system(&r.clock)
	r.env = {stores.fake_store(&r.store), &r.sys}
	if !success(storage.ensure_layout(&r.sys, dir, a)) do return false
	return success(vault.init_vault(&r.sys, dir, "pw-0", a, vault.CHEAP_KDF))
}

destroy_replay :: proc(r: ^Replay) {
	a := context.allocator
	stores.destroy(&r.store)
	for key in r.public do delete(key, a)
	delete(r.metadata, a)
	delete(r.token, a)
	delete(r.session_lock, a)
	if r.root != "" {
		err := storage.remove_tree(nil, r.root, a)
		fault.destroy(&err)
		delete(r.root, a)
	}
}

success :: proc(e: fault.Error) -> bool {
	err := e
	defer fault.destroy(&err)
	return err.kind == .None
}

inject :: proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
	r := (^Replay)(data)
	if r.race_pending && step == .Create && path == r.session_lock {
		// Unlock has checked the password. The competing change finishes before
		// unlock acquires the publication lock and looks up its wrap key.
		r.race_pending = false
		r.race_result, r.race_status = run_change(r, r.guess, "none")
	}
	if step == .Remove && path == r.token && r.injected == "token" do return 5
	if step == .Rename && path == r.metadata {
		r.renames += 1
		if r.renames == 2 && (r.injected == "sync_twice" || r.injected == "revoke_twice") do return 5
	}
	if step == .Sync_Dir && r.renames == 1 && (r.injected == "sync" || r.injected == "sync_twice") do return 5
	return 0
}

runtime_for :: proc(r: ^Replay) -> app.Runtime {
	return {opts = {data_dir = r.root, keychain_preflight = "off"}, env = {vars = {"TZ=UTC"}}}
}

classify :: proc(e: fault.Error, out: string) -> (string, Replay_Result) {
	err := e
	defer fault.destroy(&err)
	if err.kind == .Out_Of_Memory do return "", .Infrastructure
	switch fault.exit_status(err) {
	case 0:
		switch {
		case strings.has_prefix(out, "unlocked ("): return "unlocked", .Match
		case strings.has_prefix(out, "Password changed successfully."): return "changed", .Match
		case out == "locked\n" || out == "": return "locked", .Match
		}
	case 10: return "auth", .Match
	case 13:
		switch {
		case err.text == "locked": return "locked", .Match
		case strings.contains(err.text, "No changes were applied."), strings.contains(err.text, "was rolled back."): return "unchanged", .Match
		case strings.contains(err.text, "rollback failed."): return "unknown", .Match
		}
	}
	fmt.eprintf("unexpected handler result, code %d: %s\n", fault.exit_status(err), err.text)
	if err.kind == .Path_Failed do return "", .Infrastructure
	return "invalid", .Mismatch
}

run_change :: proc(r: ^Replay, guess: int, failure: string) -> (string, Replay_Result) {
	r.injected, r.renames = failure, 0
	defer { r.injected = ""; r.store.fail = {} }
	if failure == "revoke" || failure == "revoke_twice" do r.store.fail = {.Delete}
	rt := runtime_for(r)
	script := fixture.Script{bytes = fmt.tprintf("pw-%d\npw-%d\n", guess, r.current + 1)}
	fixture.script_input(&script, &rt.stdin)
	out := strings.builder_make(context.temp_allocator)
	defer strings.builder_destroy(&out)
	rt.stdout.stream = strings.to_stream(&out)
	h := admin.Host{rt = &rt, env = &r.env, backing = context.allocator}
	err := admin.password_change(&h, CHANGE)
	return classify(err, strings.to_string(out))
}

arm_race :: proc(data: rawptr) {
	(^Replay)(data).race_pending = true
}

run_action :: proc(r: ^Replay, s: Trace_State, cov: ^Coverage) -> (string, Replay_Result) {
	rt := runtime_for(r)
	rt.stderr.stream = {discard, nil}
	out := strings.builder_make(context.temp_allocator)
	defer strings.builder_destroy(&out)
	rt.stdout.stream = strings.to_stream(&out)
	h := admin.Host{rt = &rt, env = &r.env, backing = context.allocator}
	err: fault.Error
	switch s.op {
	case "unlock", "race":
		defer r.race_pending = false
		script := fixture.Script{bytes = fmt.tprintf("pw-%d\npw-%d\npw-%d\n", s.guess, s.guess, s.guess)}
		if s.op == "race" {
			r.guess = s.guess
			r.race_result, r.race_status = "", .Match
			script.hook, script.hook_ctx = arm_race, r
		}
		fixture.script_input(&script, &rt.stdin)
		err = admin.unlock(&h, {timeout = time.Duration(s.ttl) * time.Second, timeout_given = s.ttl != 0, permanent = s.ttl == 0})
		result, status := classify(err, strings.to_string(out))
		if status != .Match do return result, status
		if s.op == "race" && r.race_result != "changed" {
			fmt.eprintf("password change during unlock: %q, expected changed\n", r.race_result)
			return "", .Infrastructure if r.race_status == .Infrastructure else .Mismatch
		}
		cov.race |= s.op == "race"
		return result, .Match
	case "lock":
		if s.failure == "revoke" do r.store.fail = {.Delete}
		err = admin.lock(&h)
		r.store.fail = {}
		cov.lock_warning |= s.failure == "revoke"
	case "status":
		err = admin.status(&h)
	case "change":
		result, status := run_change(r, s.guess, s.failure)
		if status != .Match do return result, status
		if result != "auth" {
			switch s.failure {
			case "none": cov.changes += {.Commit}
			case "sync": cov.changes += {.Sync}
			case "sync_twice": cov.changes += {.Sync_Twice}
			case "revoke": cov.changes += {.Revoke}
			case "revoke_twice": cov.changes += {.Revoke_Twice}
			case "token": cov.changes += {.Token}
			}
		}
		return result, .Match
	case "tick":
		r.clock.now += NANO
		return "", .Match
	case "damage":
		cov.damage = true
		if damage(r, s.failure) do return "", .Match
		fmt.eprintln("could not apply fixture token damage")
		return "", .Infrastructure
	case: return "", .Infrastructure
	}
	return classify(err, strings.to_string(out))
}

discard :: proc(_: rawptr, mode: io.Stream_Mode, data: []byte, offset: i64, whence: io.Seek_From) -> (i64, io.Error) {
	if mode == .Write do return i64(len(data)), nil
	if mode == .Query do return i64(io.Stream_Mode_Set{.Query, .Write}), nil
	return 0, .Unsupported
}

damage :: proc(r: ^Replay, kind: string) -> bool {
	a := context.allocator
	if kind == "lose" {
		meta, err := vault.load_meta(&r.sys, r.root, a)
		if !success(err) do return false
		defer vault.destroy_meta(&meta)
		return success(session.delete_wrap_key_for(&r.env, r.root, &meta))
	}
	if kind != "tamper" do return false
	raw, err := storage.read_file(&r.sys, r.token, a)
	if err.kind == .Not_Exist {
		fault.destroy(&err)
		return true
	}
	if !success(err) do return false
	defer delete(raw, a)
	at := strings.index(string(raw), `"sig_b64":"`) + len(`"sig_b64":"`)
	if at < len(`"sig_b64":"`) || at >= len(raw) do return false
	raw[at] = 'B' if raw[at] == 'A' else 'A'
	_, err = storage.replace_file(&r.sys, r.token, raw, a)
	return success(err)
}
