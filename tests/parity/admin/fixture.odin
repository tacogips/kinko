#+test
package parity_admin

import "core:crypto"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import "core:time"

import "../../../src/admin"
import "../../../src/fault"
import "../../../src/gostd"
import "../../../src/input"
import "../../../src/session"
import "../../../src/storage"
import "../../../src/vault"
import "../../fixture"
import "../../fixture/stores"
import "../../fixture/vaults"

Fixture :: struct {
	bench: fixture.Bench,
	vars: [4]string,
	sys: storage.System,
	clock: vaults.Fake_System,
	store: stores.Fake_Store,
	env: session.Env,
	host: admin.Host,
	script: fixture.Script,
	token, mutation, meta: string,
}

PASS :: "pw"
BASE :: time.Duration(5 * time.Minute)
EPOCH :: i64(1767225600)
CHANGE :: input.Change_Options{current_stdin = true, new_stdin = true, current_fd = -1, new_fd = -1}

setup :: proc(t: ^testing.T, f: ^Fixture, initialized := true) -> bool {
	fixture.make_runtime(t, &f.bench)
	if f.bench.root == "" do return false
	rt := &f.bench.rt
	a := context.temp_allocator
	f.vars = {fmt.tprintf("HOME=%s", f.bench.root), fmt.tprintf("USERPROFILE=%s", f.bench.root),
		fmt.tprintf("TMPDIR=%s", f.bench.root), "TZ=UTC"}
	rt.env.vars = f.vars[:]
	rt.opts.keychain_preflight = "off"
	f.clock.now = EPOCH * i64(time.Second)
	f.sys = vaults.fake_system(&f.clock)
	f.env = {stores.fake_store(&f.store), &f.sys}
	f.host = {rt, &f.env, {nil, no_mounts}, context.allocator}
	dir := rt.opts.data_dir
	f.token = storage.join_path(dir, "lock/session.token", a) or_else ""
	f.meta = storage.vault_path(dir, storage.META_FILE, a) or_else ""
	f.mutation = storage.vault_path(dir, storage.MUTATION_LOCK, a) or_else ""
	if !testing.expect(t, f.token != "" && f.meta != "" && f.mutation != "") do return false
	return !initialized || (ok(t, storage.ensure_layout(&f.sys, dir, context.allocator)) &&
		ok(t, vault.init_vault(&f.sys, dir, PASS, context.allocator, vault.CHEAP_KDF)))
}

destroy :: proc(f: ^Fixture) {
	stores.destroy(&f.store)
}

no_mounts :: proc(_: rawptr, _: ^storage.System, _: string, _: ^vault.Config, _: mem.Allocator) -> fault.Error {
	return {}
}

send :: proc(f: ^Fixture, script: string, chunk := 0) {
	strings.builder_reset(&f.bench.stdout)
	strings.builder_reset(&f.bench.stderr)
	f.script = {bytes = script, chunk = chunk}
	fixture.script_input(&f.script, &f.bench.rt.stdin)
}

stdout :: proc(f: ^Fixture) -> string { return strings.to_string(f.bench.stdout) }
stderr :: proc(f: ^Fixture) -> string { return strings.to_string(f.bench.stderr) }
dir :: proc(f: ^Fixture) -> string { return f.bench.rt.opts.data_dir }

ok :: proc(t: ^testing.T, e: fault.Error) -> bool {
	err := e
	defer fault.destroy(&err)
	return testing.expectf(t, err.kind == .None, "%s", err.text)
}

fails :: proc(t: ^testing.T, e: fault.Error, code: int, text: string) {
	err := e
	defer fault.destroy(&err)
	testing.expect_value(t, fault.exit_status(err), code)
	testing.expectf(t, strings.contains(err.text, text), "error %q must contain %q", err.text, text)
}

put :: proc(t: ^testing.T, f: ^Fixture, path, text: string) -> bool {
	return ok(t, storage.write_private(&f.sys, path, transmute([]byte)text, context.allocator))
}

read :: proc(t: ^testing.T, f: ^Fixture, path: string) -> string {
	data, err := storage.read_file(&f.sys, path, context.temp_allocator)
	if !ok(t, err) do return ""
	return string(data)
}

path :: proc(f: ^Fixture, suffix: string) -> string {
	p, err := storage.join_path(dir(f), suffix, context.temp_allocator)
	assert(err == nil)
	return p
}

wraps :: proc(f: ^Fixture) -> int {
	return len(f.store.items)
}

set_metadata :: proc(t: ^testing.T, f: ^Fixture, edit: proc(t: ^testing.T, m: ^vault.Meta)) -> bool {
	m, err := vault.load_meta(&f.sys, dir(f), context.allocator)
	if !ok(t, err) do return false
	defer vault.destroy_meta(&m)
	edit(t, &m)
	_, err = vault.save_meta(&f.sys, dir(f), &m, context.allocator)
	return ok(t, err)
}

password_works :: proc(t: ^testing.T, f: ^Fixture, password: string, expected := true) {
	m, err := vault.load_meta(&f.sys, dir(f), context.allocator)
	if !ok(t, err) do return
	defer vault.destroy_meta(&m)
	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	err = vault.unwrap_dek(&m, password, &dek, context.allocator)
	if expected {
		ok(t, err)
	} else {
		fails(t, err, 1, "decrypt failed")
	}
}

seed_session :: proc(t: ^testing.T, f: ^Fixture, permanent := false) -> bool {
	return ok(t, session.unlock(&f.env, dir(f), BASE, permanent, PASS))
}

expect_session :: proc(t: ^testing.T, f: ^Fixture, expected: bool, expiry := i64(0), permanent := false) {
	active, state, err := session.status(&f.env, dir(f))
	if !ok(t, err) do return
	testing.expect_value(t, active, expected)
	if active {
		testing.expect_value(t, state.permanent, permanent)
		if expiry != 0 do testing.expect_value(t, state.expires_at, expiry)
	}
}

confirmation :: proc(f: ^Fixture) -> string {
	clean, err := gostd.clean_path(dir(f), context.temp_allocator)
	assert(err == nil)
	token := admin.explosion_token(clean)
	return fmt.tprintf("%s", string(token[:]))
}
