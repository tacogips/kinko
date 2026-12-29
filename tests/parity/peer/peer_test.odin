#+test
package parity_peer

import "core:crypto"
import "core:fmt"
import "core:io"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

import "../../../src/admin"
import "../../../src/app"
import "../../../src/fault"
import "../../../src/gostd"
import "../../../src/input"
import peers "../../../src/iroh/peers"
import "../../../src/peer"
import "../../../src/secret"
import "../../../src/session"
import "../../../src/storage"
import "../../../src/vault"
import "../../fixture"
import "../../fixture/stores"
import "../../fixture/vaults"

PASSWORD :: "test-cabinet"
REMOTE :: "fd1724385aa0c75b64fb78cd602fa1d991fdebf76b13c58ed702eac835e9f618"
REMOTE_UPPER :: "FD1724385AA0C75B64FB78CD602FA1D991FDEBF76B13C58ED702EAC835E9F618"
OTHER :: "03a107bff3ce10be1d70dd18e74bc09967e4d6309ba50d5f1ddc8664125531b8"
RAW_KEY :: "0123456789abcdefFEDCBA9876543210"
KEY_B64 :: "MDEyMzQ1Njc4OWFiY2RlZkZFRENCQTk4NzY1NDMyMTA="
NOW :: i64(1_794_000_000) * i64(time.Second)
TTL :: 5 * time.Minute

Fixture :: struct {
	bench: fixture.Bench,
	clock: vaults.Fake_System,
	sys: storage.System,
	store: stores.Fake_Store,
	env: session.Env,
	host: peer.Host,
	script: fixture.Script,
}

setup :: proc(t: ^testing.T, f: ^Fixture, create := true) -> bool {
	fixture.make_runtime(t, &f.bench)
	if f.bench.root == "" do return false
	f.clock.now = NOW
	f.sys = vaults.fake_system(&f.clock)
	f.env = {stores.fake_store(&f.store), &f.sys}
	f.host = {&f.bench.rt, &f.env, context.allocator}
	if !create do return true
	return check(t, storage.ensure_layout(&f.sys, f.host.rt.opts.data_dir, context.allocator)) &&
	       check(t, vault.init_vault(&f.sys, f.host.rt.opts.data_dir, PASSWORD, context.allocator, vault.CHEAP_KDF))
}

check :: proc(t: ^testing.T, e: fault.Error, code := 0, text := "") -> bool {
	err := e
	defer fault.destroy(&err)
	got := fault.exit_status(err)
	testing.expect_value(t, got, code)
	if text != "" do testing.expect(t, err.text == text)
	return got == code
}

unlock :: proc(t: ^testing.T, f: ^Fixture, password := PASSWORD) -> bool {
	return check(t, session.unlock(&f.env, f.host.rt.opts.data_dir, TTL, false, password))
}

set_input :: proc(f: ^Fixture, text: string) {
	f.script = {bytes = text}
	fixture.script_input(&f.script, &f.bench.rt.stdin)
}

reset :: proc(f: ^Fixture) {
	strings.builder_reset(&f.bench.stdout)
	strings.builder_reset(&f.bench.stderr)
}

output :: proc(f: ^Fixture) -> string {
	return strings.to_string(f.bench.stdout)
}

admin_host :: proc(f: ^Fixture) -> admin.Host {
	return {rt = f.host.rt, env = &f.env, backing = f.host.backing}
}

config_bytes :: proc(t: ^testing.T, f: ^Fixture) -> []byte {
	a := context.temp_allocator
	path, ae := storage.vault_path(f.host.rt.opts.data_dir, storage.CONFIG_FILE, a)
	if !testing.expect(t, ae == nil) do return nil
	defer delete(path, a)
	bytes, err := storage.read_file(&f.sys, path, a)
	if !check(t, err) do return nil
	return bytes
}

sealed_value :: proc(t: ^testing.T, f: ^Fixture, dek: ^vault.Dek) -> string {
	dir := f.host.rt.opts.data_dir
	if _, err := session.load_dek(&f.env, dir, dek); !check(t, err) do return ""
	config, err := vault.load_config(&f.sys, dir, dek, context.allocator)
	if !check(t, err) do return ""
	defer vault.destroy_config(&config)
	text, ae := strings.clone(config.values[peers.CONFIG_KEY], context.temp_allocator)
	testing.expect(t, ae == nil)
	return text
}

@(test)
handlers_permissions_and_output :: proc(t: ^testing.T) {
	f: Fixture
	defer stores.destroy(&f.store)
	if !setup(t, &f) do return
	admin_rt := admin_host(&f)
	locked := admin.config_set(&admin_rt, "unrelated", "fixture")
	want_code, want_text := fault.exit_status(locked), locked.text
	defer fault.destroy(&locked)
	for err in ([?]fault.Error{
		peer.show_id(&f.host), peer.list(&f.host),
		peer.allow(&f.host, "laptop", REMOTE), peer.revoke(&f.host, "laptop"),
	}) {
		check(t, err, want_code, want_text)
	}
	testing.expect(t, output(&f) == "")
	if !unlock(t, &f) do return

	before := config_bytes(t, &f)
	check(t, peer.list(&f.host))
	check(t, peer.revoke(&f.host, "laptop"), 11, "No allowed peer named \"laptop\".")
	check(t, peer.revoke(&f.host, "-fake"), 11, peers.BAD_NAME)
	check(t, peer.allow(&f.host, "bad\n", "bad"), 11, peers.BAD_NAME)
	check(t, peer.allow(&f.host, "laptop", "bad"), 11, peers.BAD_ID)
	testing.expect(t, output(&f) == "" && string(config_bytes(t, &f)) == string(before))

	if !check(t, peer.allow(&f.host, "laptop", REMOTE_UPPER)) do return
	testing.expect(t, output(&f) == "Allowed peer \"laptop\".\n")
	current := config_bytes(t, &f)
	reset(&f)
	check(t, peer.allow(&f.host, "laptop", REMOTE))
	testing.expect(t, output(&f) == "Peer \"laptop\" is already allowed.\n")
	testing.expect(t, string(config_bytes(t, &f)) == string(current))
	reset(&f)
	check(t, peer.allow(&f.host, "laptop", OTHER), 11, "Peer \"laptop\" already has another id. Revoke it first.")
	check(t, peer.allow(&f.host, "desk", REMOTE), 11, "This id is already allowed as \"laptop\".")
	testing.expect(t, output(&f) == "")
	if !check(t, peer.show_id(&f.host)) do return
	id, ae := strings.clone(gostd.trim_space(output(&f)), context.temp_allocator)
	if !testing.expect(t, ae == nil) do return
	defer delete(id, context.temp_allocator)
	_, valid := peers.parse_id(id)
	testing.expect(t, valid && len(output(&f)) == 65 && string(config_bytes(t, &f)) == string(current))
	reset(&f)
	check(t, peer.allow(&f.host, "myself", id), 11, "That is the id of this device.")
	check(t, peer.allow(&f.host, "Desk", OTHER))
	reset(&f)
	check(t, peer.list(&f.host))
	testing.expect(t, output(&f) == "Desk " + OTHER + "\nlaptop " + REMOTE + "\n")

	held: storage.Lock
	if !check(t, storage.acquire_mutation_lock(&f.sys, f.host.rt.opts.data_dir, &held, context.allocator)) do return
	if check(t, peer.revoke(&f.host, "Desk"), 12, "Vault mutation in progress.") {
		reset(&f)
		check(t, peer.list(&f.host))
		testing.expect(t, output(&f) == "Desk " + OTHER + "\nlaptop " + REMOTE + "\n")
	}
	storage.release_lock(&held)
	reset(&f)
	check(t, peer.revoke(&f.host, "Desk"))
	testing.expect(t, output(&f) == "Revoked peer \"Desk\".\n")
	reset(&f)
	check(t, peer.list(&f.host))
	testing.expect(t, output(&f) == "laptop " + REMOTE + "\n")

	reset(&f)
	if !check(t, admin.config_set(&admin_rt, peers.CONFIG_KEY, "malformed")) do return
	for err in ([?]fault.Error{
		peer.show_id(&f.host), peer.list(&f.host),
		peer.allow(&f.host, "laptop", REMOTE), peer.revoke(&f.host, "laptop"),
	}) {
		check(t, err, 14, peers.INVALID_STATE)
	}
	testing.expect(t, output(&f) == "")
	check(t, admin.config_set(&admin_rt, peers.CONFIG_KEY, ""))
	check(t, peer.list(&f.host))
	testing.expect(t, output(&f) == "")
}

@(test)
identity_survives_session_and_password_change :: proc(t: ^testing.T) {
	f: Fixture
	defer stores.destroy(&f.store)
	if !setup(t, &f) || !unlock(t, &f) || !check(t, peer.show_id(&f.host)) do return
	id: [65]byte
	if !testing.expect(t, copy(id[:], output(&f)) == len(id)) do return
	before := config_bytes(t, &f)
	if !check(t, session.lock(&f.env, f.host.rt.opts.data_dir, &f.bench.rt.stderr)) do return
	reset(&f)
	check(t, peer.show_id(&f.host), 1, "locked")
	if !unlock(t, &f) || !check(t, peer.show_id(&f.host)) do return
	testing.expect(t, output(&f) == string(id[:]))

	admin_rt := admin_host(&f)
	set_input(&f, PASSWORD + "\nnew-fixture-password\n")
	change := input.Change_Options{current_stdin = true, new_stdin = true, current_fd = -1, new_fd = -1}
	if !check(t, admin.password_change(&admin_rt, change)) do return
	reset(&f)
	check(t, peer.show_id(&f.host), 1, "locked")
	if !unlock(t, &f, "new-fixture-password") || !check(t, peer.show_id(&f.host)) do return
	testing.expect(t, output(&f) == string(id[:]) && string(before) == string(config_bytes(t, &f)))
}

config_fault :: proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
	wanted := (^storage.Step)(data)^
	if step == wanted && (step == .Sync_Dir || strings.has_suffix(path, storage.CONFIG_FILE)) do return 5
	return 0
}

fixed_random :: proc(_: rawptr, dst: []byte) -> bool {
	if len(dst) == 32 {
		copy(dst, RAW_KEY)
	} else {
		crypto.rand_bytes(dst)
	}
	return true
}

@(test)
atomic_save_and_secret_wiping :: proc(t: ^testing.T) {
	f: Fixture
	defer stores.destroy(&f.store)
	if !setup(t, &f) || !unlock(t, &f) do return
	f.sys.random = fixed_random
	needles := [?][]byte{transmute([]byte)string(RAW_KEY), transmute([]byte)string(KEY_B64)}
	w: fixture.Wiping
	f.host.backing = fixture.wiping_allocator(&w, needles[:])
	before := config_bytes(t, &f)
	step := storage.Step.Rename
	f.clock.fault, f.clock.fault_data = config_fault, &step
	check(t, peer.show_id(&f.host), 1)
	testing.expect(t, output(&f) == "" && string(config_bytes(t, &f)) == string(before))
	testing.expect(t, !w.failed && w.blocks == nil && w.freed > 0)

	f.clock.fault = nil
	if !check(t, peer.allow(&f.host, "laptop", REMOTE)) do return
	reset(&f)
	saved := config_bytes(t, &f)
	step = .Rename
	f.clock.fault = config_fault
	check(t, peer.revoke(&f.host, "laptop"), 1)
	testing.expect(t, output(&f) == "" && string(config_bytes(t, &f)) == string(saved))
	step = .Sync_Dir
	e := peer.revoke(&f.host, "laptop")
	testing.expect(t, e.kind != .None && strings.has_prefix(e.text, "The device may still be allowed: "))
	fault.destroy(&e)
	testing.expect(t, output(&f) == "")
	f.clock.fault = nil
	check(t, peer.list(&f.host))
	testing.expect(t, output(&f) == "")
	testing.expect(t, !w.failed && w.blocks == nil)
}

@(test)
config_preserves_and_displays_only_the_seal :: proc(t: ^testing.T) {
	f: Fixture
	defer stores.destroy(&f.store)
	if !setup(t, &f) || !unlock(t, &f) do return
	f.sys.random = fixed_random
	if !check(t, peer.allow(&f.host, "laptop", REMOTE)) do return
	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	before := sealed_value(t, &f, &dek)
	if !testing.expect(t, before != "") do return
	defer delete(before, context.temp_allocator)
	plain: secret.Secret
	secret.init(&plain, context.allocator)
	defer secret.destroy(&plain)
	if !check(t, vault.open_value(&dek, peers.CONFIG_KEY, before, &plain)) do return
	state: peers.State
	defer peers.destroy(&state)
	if !check(t, peers.decode(secret.view(&plain), &state, context.allocator)) do return
	testing.expect(t, string(state.key[:]) == RAW_KEY && len(state.peers) == 1)
	legacy, err := vault.open_blob(dek[:], before, "kinko.config_value.v1:" + peers.CONFIG_KEY, context.allocator)
	defer if legacy != nil {
		crypto.zero_explicit(raw_data(legacy), len(legacy))
		delete(legacy, context.allocator)
	}
	testing.expect(t, check(t, err) && string(legacy) == secret.view(&plain))

	admin_rt := admin_host(&f)
	reset(&f)
	if !check(t, admin.config_show(&admin_rt)) do return
	shown := output(&f)
	if !testing.expect(t, strings.has_prefix(shown, peers.CONFIG_KEY + "=")) do return
	testing.expect(t, shown[len(peers.CONFIG_KEY)+1:] == fmt.tprintf("%s\n", before))
	for needle in ([?]string{RAW_KEY, KEY_B64, REMOTE, "laptop", "secret_key", "\"peers\""}) {
		testing.expect(t, !strings.contains(shown, needle))
	}
	check(t, admin.config_set(&admin_rt, "other.setting", "test"))
	after := sealed_value(t, &f, &dek)
	defer delete(after, context.temp_allocator)
	testing.expect(t, before == after)
}

Read_Gate :: struct { opened, proceed: sync.Sema, triggered: bool }

hold_old_config :: proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
	g := (^Read_Gate)(data)
	if !g.triggered && step == .Read && strings.has_suffix(path, storage.CONFIG_FILE) {
		g.triggered = true
		sync.sema_post(&g.opened)
		sync.sema_wait(&g.proceed)
	}
	return 0
}

Id_Job :: struct { host: peer.Host, text: [65]byte, used: int, err: fault.Error }

id_output :: proc(data: rawptr, mode: io.Stream_Mode, bytes: []byte, _: i64, _: io.Seek_From) -> (i64, io.Error) {
	job := (^Id_Job)(data)
	if mode != .Write do return 0, .Unsupported
	n := copy(job.text[job.used:], bytes)
	job.used += n
	return i64(n), nil
}

run_id :: proc(job: ^Id_Job) {
	job.host.backing = context.allocator
	job.err = peer.show_id(&job.host)
}

@(test)
two_concurrent_ids_recheck_the_first_write :: proc(t: ^testing.T) {
	f: Fixture
	defer stores.destroy(&f.store)
	if !setup(t, &f) || !unlock(t, &f) do return
	gate: Read_Gate
	sys := storage.system()
	sys.data, sys.fault = &gate, hold_old_config
	sys.now_unix_ns = proc(_: rawptr) -> i64 { return NOW }
	env := session.Env{f.env.store, &sys}
	rt := app.Runtime{opts = f.host.rt.opts}
	job := Id_Job{host = {rt = &rt, env = &env}}
	rt.stdout.stream = {id_output, &job}
	// lifetime: job, runtime, environment, gate and vault belong to this test.
	worker := thread.create_and_start_with_poly_data(&job, run_id)
	if !testing.expect(t, worker != nil) do return

	open := sync.sema_wait_with_timeout(&gate.opened, 10 * time.Second)
	ok := false
	if testing.expect(t, open) do ok = check(t, peer.show_id(&f.host))
	first_save := config_bytes(t, &f)
	sync.sema_post(&gate.proceed)
	thread.destroy(worker)
	if !check(t, job.err) || !ok do return
	testing.expect(t, job.used == len(job.text) && output(&f) == string(job.text[:]))
	testing.expect(t, string(config_bytes(t, &f)) == string(first_save))
}

@(test)
peer_limit_is_checked_without_rewriting_config :: proc(t: ^testing.T) {
	f: Fixture
	defer stores.destroy(&f.store)
	if !setup(t, &f) || !unlock(t, &f) do return
	a := context.allocator
	state: peers.State
	defer peers.destroy(&state)
	if !check(t, peers.decode("", &state, a)) do return
	state.present = true
	copy(state.key[:], RAW_KEY)
	key: [32]byte
	defer crypto.zero_explicit(&key, size_of(key))
	key[2] = 1
	for i in 0..<peers.MAX_PEERS {
		key[0] = byte(i)
		added, err := peers.allow(&state, fmt.tprintf("device-%03d", i), peers.public_id(&key))
		if !check(t, err) || !testing.expect(t, added) do return
	}
	plain: secret.Secret
	secret.init(&plain, a)
	defer secret.destroy(&plain)
	if !check(t, peers.encode(&state, &plain)) do return
	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	_, load_err := session.load_dek(&f.env, f.host.rt.opts.data_dir, &dek)
	if !check(t, load_err) do return
	encoded, err := vault.seal_value(&f.sys, &dek, peers.CONFIG_KEY, plain.data[:plain.used], a)
	if !check(t, err) do return
	defer delete(encoded, a)
	admin_rt := admin_host(&f)
	if !check(t, admin.config_set(&admin_rt, peers.CONFIG_KEY, encoded)) do return
	before := config_bytes(t, &f)
	check(t, peer.allow(&f.host, "laptop", REMOTE), 11, "Too many allowed peers.")
	testing.expect(t, output(&f) == "" && string(before) == string(config_bytes(t, &f)))
}
