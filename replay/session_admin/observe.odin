package main

import "core:crypto"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import coverage_check "../coverage"

import "../../src/fault"
import "../../src/session"
import "../../src/storage"
import "../../src/vault"

authorized :: proc(s: Trace_State) -> bool {
	t := s.token
	return t.live && t.gen == s.gen && (t.permanent || s.now < t.expiry) &&
		t.wrap != 0 && s.wraps[s.gen] == t.wrap
}

observe :: proc(r: ^Replay, s: Trace_State, before: string, cov: ^Coverage) -> Replay_Result {
	a := context.allocator
	_, token_err := storage.lstat(&r.sys, r.token, a)
	defer fault.destroy(&token_err)
	if token_err.kind != .None && token_err.kind != .Not_Exist do return .Infrastructure
	if r.clock.now != (EPOCH + i64(s.now)) * NANO || (token_err.kind == .None) != s.token.live {
		fmt.eprintln("clock or token presence differs")
		return .Mismatch
	}
	meta, err := vault.load_meta(&r.sys, r.root, a)
	if !success(err) do return .Infrastructure
	defer vault.destroy_meta(&meta)
	if r.public[s.gen] == "" {
		for known in r.public {
			if known == meta.session_pub_key_b64 {
				fmt.eprintln("metadata reused a session public key for a new generation")
				return .Mismatch
			}
		}
		key, ae := strings.clone(meta.session_pub_key_b64, a)
		if ae != nil do return .Infrastructure
		r.public[s.gen] = key
	}
	if meta.session_pub_key_b64 != r.public[s.gen] {
		fmt.eprintln("current metadata generation differs")
		return .Mismatch
	}
	for pub, g in r.public {
		if pub == "" {
			if s.wraps[g] != 0 do return .Mismatch
			continue
		}
		account, e := session.wrap_key_account(r.root, &vault.Meta{session_pub_key_b64 = pub}, a)
		if !success(e) do return .Infrastructure
		defer delete(account, a)
		_, present := r.store.items[fmt.tprintf("%s|%s", session.WRAP_SERVICE, account)]
		if present != (s.wraps[g] != 0) {
			fmt.eprintf("generation %d wrap key presence differs\n", g)
			return .Mismatch
		}
	}

	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	stage, state, inspect_err := session.inspect(&r.env, r.root, &meta, &dek)
	if !success(inspect_err) do return .Infrastructure
	if (stage == .Active) != authorized(s) {
		fmt.eprintf("authorization differs: %v\n", stage)
		return .Mismatch
	}
	if stage == .Active {
		expiry := EPOCH + i64(s.token.expiry) if !s.token.permanent else 0
		if state.expires_at != expiry || state.permanent != s.token.permanent do return .Mismatch
	}
	cov.expiry |= stage == .Expired

	if s.op == "change" || s.op == "race" {
		password := fmt.tprintf("pw-%d", s.pw)
		password_err := vault.unwrap_dek(&meta, password, &dek, a)
		defer fault.destroy(&password_err)
		if password_err.kind == .Decrypt_Failed do return .Mismatch
		if password_err.kind != .None do return .Infrastructure
		if r.current != s.pw {
			old_err := vault.unwrap_dek(&meta, fmt.tprintf("pw-%d", r.current), &dek, a)
			defer fault.destroy(&old_err)
			if old_err.kind == .None do return .Mismatch
			if old_err.kind != .Decrypt_Failed do return .Infrastructure
		}
		r.current = s.pw
	} else if s.op != "init" {
		raw, read_err := storage.read_file(&r.sys, r.metadata, a)
		if !success(read_err) do return .Infrastructure
		defer delete(raw, a)
		if string(raw) != before do return .Mismatch
	}
	return .Match
}

replay :: proc(path: string, cov: ^Coverage) -> Replay_Result {
	a := context.allocator
	data, read_err := os.read_entire_file(path, a)
	if read_err != nil {
		fmt.eprintln("could not read trace:", read_err)
		return .Infrastructure
	}
	defer delete(data, a)
	doc, parse_err := json.parse(data, allocator = a)
	if parse_err != .None {
		fmt.eprintln("could not parse trace:", parse_err)
		return .Infrastructure
	}
	defer json.destroy_value(doc, a)
	obj, _ := doc.(json.Object)
	rows, found := obj["states"].(json.Array)
	if !found || len(rows) == 0 {
		fmt.eprintln("trace has no states")
		return .Infrastructure
	}
	states, alloc_err := make([]Trace_State, len(rows), a)
	if alloc_err != nil do return .Infrastructure
	defer delete(states, a)
	for row, i in rows {
		s, ok := read_state(row)
		valid := s == (Trace_State{op = "init", failure = "none"}) if i == 0 else valid_action(s)
		if !ok || !valid {
			fmt.eprintf("invalid trace state %d\n", i)
			return .Infrastructure
		}
		states[i] = s
	}
	r: Replay
	defer destroy_replay(&r)
	if !init_replay(&r) {
		fmt.eprintln("could not initialize replay vault")
		return .Infrastructure
	}
	if initial := observe(&r, states[0], "", cov); initial != .Match do return initial
	active := false
	for s, i in states[1:] {
		previous, err := storage.read_file(&r.sys, r.metadata, a)
		if !success(err) do return .Infrastructure
		defer delete(previous, a)
		result, status := run_action(&r, s, cov)
		if status == .Match {
			status = .Mismatch if result != s.result else observe(&r, s, string(previous), cov)
		}
		if status != .Match {
			fmt.eprintf("state %d, %s/%s: result %q, expected %q\n", i + 1, s.op, s.failure, result, s.result)
			return status
		}
		cov.refresh_refused |= active && s.op == "unlock" && result == "auth"
		active = authorized(s)
		free_all(context.temp_allocator)
	}
	return .Match
}

main :: proc() {
	if len(os.args) < 2 {
		fmt.eprintln("usage: session_admin TRACE ...")
		os.exit(2)
	}
	cov: Coverage
	for path in os.args[1:] {
		switch replay(path, &cov) {
		case .Match:
		case .Mismatch:
			fmt.eprintf("replay mismatch: %s\n", path)
			os.exit(int(Replay_Result.Mismatch))
		case .Infrastructure:
			fmt.eprintf("replay infrastructure failure: %s\n", path)
			os.exit(int(Replay_Result.Infrastructure))
		}
	}
	if !coverage_check.check({
		{"expiry", cov.expiry}, {"refresh_refused", cov.refresh_refused}, {"race", cov.race},
		{"damage", cov.damage}, {"lock_warning", cov.lock_warning},
		{"change_commit", .Commit in cov.changes}, {"change_sync", .Sync in cov.changes},
		{"change_sync_twice", .Sync_Twice in cov.changes}, {"change_revoke", .Revoke in cov.changes},
		{"change_revoke_twice", .Revoke_Twice in cov.changes}, {"change_token", .Token in cov.changes},
	}, regression = {"expiry", "refresh_refused"}) {
		os.exit(int(Replay_Result.Infrastructure))
	}
	fmt.printf("Replayed %d session administration traces. Coverage %v\n", len(os.args) - 1, cov)
}
