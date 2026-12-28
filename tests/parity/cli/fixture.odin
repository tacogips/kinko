package parity_cli

import "core:mem"
import "core:strings"
import "core:testing"

import "../../../src/cli"
import "../../../src/fault"
import "../../../src/process"
import "../../../src/session"
import "../../../src/storage"
import "../../../src/vault"
import sync_run "../../../src/sync/run"
import "../../fixture"
import "../../fixture/folders"
import "../../fixture/stores"
import "../../fixture/vaults"

PASSWORD :: "cli-fixture-password"
PASSWORD_LINE :: PASSWORD + "\n"

Fixture :: struct {
	bench: fixture.Bench,
	store: stores.Fake_Store,
	clock: vaults.Fake_System,
	sys: storage.System,
	env: session.Env,
	backend: folders.Fake_Folders,
	exit: folders.Exit_Script,
	services: cli.Services,
	input: fixture.Script,
}

setup :: proc(t: ^testing.T, f: ^Fixture, seeded := false, vars: ..string) -> bool {
	env: [dynamic]string
	env.allocator = context.temp_allocator
	if _, err := append(&env, "KINKO_KEYCHAIN_PREFLIGHT=off"); !testing.expect(t, err == nil) do return false
	if _, err := append(&env, ..vars); !testing.expect(t, err == nil) do return false
	fixture.make_runtime(t, &f.bench, ..env[:])
	if f.bench.root == "" do return false
	f.clock.now = 1_767_225_600_000_000_000
	f.sys = vaults.fake_system(&f.clock)
	f.env = {stores.fake_store(&f.store), &f.sys}
	f.services = {
		env = &f.env, folders = {folders.fake_backend(&f.backend), folders.scripted_exit(&f.exit)},
		providers = cli.PROVIDERS[:], runner = process.RUNNER,
		backing = context.allocator, sync_direction = sync_run.sync_direction,
	}
	if !seeded do return true
	a := context.allocator
	dir := f.bench.rt.opts.data_dir
	return expect(t, storage.ensure_layout(&f.sys, dir, a), 0) &&
		expect(t, vault.init_vault(&f.sys, dir, PASSWORD, a, vault.CHEAP_KDF), 0) &&
		expect(t, session.unlock(&f.env, dir, 0, true, PASSWORD), 0)
}

destroy :: proc(f: ^Fixture) {
	folders.destroy(&f.backend)
	stores.destroy(&f.store)
}

invoke :: proc(f: ^Fixture, input: string, args: ..string) -> fault.Error {
	strings.builder_reset(&f.bench.stdout)
	strings.builder_reset(&f.bench.stderr)
	f.input = {bytes = input}
	rt := &f.bench.rt
	fixture.script_input(&f.input, &rt.stdin)
	return cli.run(args, &f.services, rt)
}

out :: proc(f: ^Fixture) -> string { return strings.to_string(f.bench.stdout) }
warnings :: proc(f: ^Fixture) -> string { return strings.to_string(f.bench.stderr) }

expect :: proc(t: ^testing.T, failure: fault.Error, code: int, includes := "", loc := #caller_location) -> bool {
	err := failure
	defer fault.destroy(&err)
	matches := fault.exit_status(err) == code && strings.contains(err.text, includes)
	return testing.expectf(t, matches, "wanted exit %d and %q, got exit %d: %s", code, includes, fault.exit_status(err), err.text, loc = loc)
}

put :: proc(t: ^testing.T, f: ^Fixture, path, text: string) -> bool {
	return expect(t, storage.write_private(&f.sys, path, transmute([]byte)text, context.allocator), 0)
}

subpath :: proc(root, suffix: string, a: mem.Allocator = context.temp_allocator) -> string {
	path, err := storage.join_path(root, suffix, a)
	assert(err == nil)
	return path
}
