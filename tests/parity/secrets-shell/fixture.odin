#+test
package parity_secrets_shell

import "core:os"
import "core:strings"
import "core:testing"

import "../../../src/fault"
import "../../../src/secrets"
import "../../../src/session"
import "../../../src/storage"
import "../../../src/vault"
import "../../fixture"
import "../../fixture/stores"
import "../../fixture/vaults"

PASSWORD :: "secrets-shell-test-password"
VALUE :: "secrets-shell-fixture-value"
OTHER :: "secrets-shell-other-value"
MARKER :: "secrets-shell-malformed-marker"

Rig :: struct {
	bench: fixture.Bench,
	store: stores.Fake_Store,
	fake: vaults.Fake_System,
	sys: storage.System,
	session_env: session.Env,
	host: secrets.Host,
	script: fixture.Script,
}

start :: proc(t: ^testing.T, r: ^Rig, vars: ..string) {
	fixture.make_runtime(t, &r.bench, ..vars)
	rt := &r.bench.rt
	rt.opts.profile = "default"
	rt.opts.path = rt.env.cwd
	r.sys = vaults.fake_system(&r.fake)
	r.session_env = {stores.fake_store(&r.store), &r.sys}
	r.host = {rt = rt, env = &r.session_env, backing = context.allocator}
	vaults.make_vault(t, &r.sys, rt.opts.data_dir, PASSWORD)
	check(t, session.unlock(&r.session_env, rt.opts.data_dir, 0, true, PASSWORD))
	feed(r, "")
}

finish :: proc(r: ^Rig) {
	stores.destroy(&r.store)
}

feed :: proc(r: ^Rig, text: string) {
	r.script = {bytes = text}
	fixture.script_input(&r.script, &r.bench.rt.stdin)
}

reset_output :: proc(r: ^Rig) {
	clear(&r.bench.stdout.buf)
	clear(&r.bench.stderr.buf)
}

out :: proc(r: ^Rig) -> string { return strings.to_string(r.bench.stdout) }
err_out :: proc(r: ^Rig) -> string { return strings.to_string(r.bench.stderr) }

check :: proc(t: ^testing.T, source: fault.Error, code := 0, fragment := "") {
	err := source
	defer fault.destroy(&err)
	testing.expect_value(t, fault.exit_status(err), code)
	testing.expect(t, fragment == "" || strings.contains(err.text, fragment), "unexpected diagnostic")
	testing.expect(t, value_free(err.text) && value_free(err.cause), "diagnostic disclosed a fixture value")
}

value_free :: proc(text: string) -> bool {
	for value in ([4]string{VALUE, OTHER, PASSWORD, MARKER}) {
		if strings.contains(text, value) do return false
	}
	return true
}

audit_output :: proc(t: ^testing.T, r: ^Rig, reveal := false) {
	testing.expect(t, reveal || value_free(out(r)), "stdout disclosed a fixture value")
	testing.expect(t, value_free(err_out(r)), "stderr disclosed a fixture value")
}

path_at :: proc(r: ^Rig, name: string, a := context.allocator) -> string {
	path, err := storage.join_path(r.bench.root, name, a)
	assert(err == nil)
	return path
}

seed :: proc(t: ^testing.T, r: ^Rig, key, value: string, shared := false, path := "", profile := "") {
	ref := secrets.current_scope(&r.host, shared)
	if path != "" do ref.path = path
	if profile != "" do ref.profile = profile
	opened: secrets.Opened_Vault
	defer secrets.close_vault(&opened)
	check(t, secrets.open_vault(&r.host, &opened))
	testing.expect(t, vault.put_secret(&opened.data, ref, key, value) == nil)
	check(t, secrets.save_vault(&r.host, &opened))
}

seed_empty :: proc(t: ^testing.T, r: ^Rig, path: string) {
	opened: secrets.Opened_Vault
	defer secrets.close_vault(&opened)
	check(t, secrets.open_vault(&r.host, &opened))
	ref := secrets.current_scope(&r.host)
	ref.path = path
	_, alloc_err := vault.ensure_scope(&opened.data, ref)
	testing.expect(t, alloc_err == nil)
	check(t, secrets.save_vault(&r.host, &opened))
}

expect_secret :: proc(t: ^testing.T, r: ^Rig, key, value: string, exists := true, shared := false, path := "", profile := "") {
	opened: secrets.Opened_Vault
	defer secrets.close_vault(&opened)
	check(t, secrets.open_vault(&r.host, &opened))
	ref := secrets.current_scope(&r.host, shared)
	if path != "" do ref.path = path
	if profile != "" do ref.profile = profile
	scope := vault.find_scope(&opened.data, ref)
	got: string
	found: bool
	if scope != nil do got, found = scope^[key]
	testing.expect_value(t, found, exists)
	testing.expect(t, got == value, "unexpected vault value")
}

expect_local_scope :: proc(t: ^testing.T, r: ^Rig, present: bool, profile_present := true) {
	opened: secrets.Opened_Vault
	defer secrets.close_vault(&opened)
	check(t, secrets.open_vault(&r.host, &opened))
	testing.expect_value(t, vault.find_scope(&opened.data, secrets.current_scope(&r.host)) != nil, present)
	testing.expect_value(t, r.host.rt.opts.profile in opened.data.profiles, profile_present)
}

lock_mutation :: proc(t: ^testing.T, r: ^Rig, lock: ^storage.Lock) {
	check(t, secrets.acquire_lock(&r.host, lock))
}

filename :: proc(t: ^testing.T, r: ^Rig, name, content: string, a := context.allocator) -> string {
	path := path_at(r, name, a)
	testing.expect(t, os.write_entire_file(path, content, {.Read_User, .Write_User}) == nil)
	return path
}
