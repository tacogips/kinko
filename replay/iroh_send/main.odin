package main

import "core:fmt"
import "core:mem"
import "core:mem/virtual"
import "core:os"
import "core:strings"

import coverage "../coverage"
import "../../src/app"
import "../../src/fault"
import "../../src/iroh"
import peers "../../src/iroh/peers"
import "../../src/peer"
import "../../src/provider"
import "../../src/session"
import "../../src/storage"
import "../../src/sync"
import "../../src/sync/run"
import "../../src/vault"
import fixture "../../tests/fixture"
import wire "../../tests/fixture/iroh_link"
import stores "../../tests/fixture/stores"
import engine "../../tests/fixture/sync_engine"
import "../../tests/fixture/vaults"

NAME :: "laptop"
KEY :: "SELECTED"
VALUE :: "fixture-selected"
CHANGED :: "fixture-edited!"
PASSWORD :: engine.PASSWORD
// Canonical payload for KEY and VALUE, independent of the production encoder.
PAYLOAD :: "kinkopl1\x43\x00\x00\x00\x0fsecret-entry/v1\x01\x00\x00\x00" +
           "\x00\x00\x00\x00\x00\x08\x00SELECTED\x10\x00\x00\x00fixture-selected"
PREVIEW :: "send shared / SELECTED\nentries=1\n"

Hits :: struct {
	steps: [Operation]bool,
	answers: [Reply]bool,
	results: [Outcome]bool,
	refused_stranger, refused_old, relisted, revoked, changed, busy: bool,
	pending_edit, pending_revoke, pending_allow_a, pending_allow_c, leave_arrive: bool,
	lost_read, lost_write: bool,
}
hits: Hits

Pending_Change :: enum { Edit, Revoke, Allow_A, Allow_C }

Trace :: struct {
	path, dir, lock_path: string,
	rows: []Step,
	index, connection, releases, content, ends, refusals: int,
	pending_answer, exhausted, fail_first, failed_first, lost_by_read: bool,
	pending_changes: bit_set[Pending_Change],
	failure: Result,
	queued: Connection,
	named: Device,
	drift: bool,
	sys, editor: storage.System,
	other_lock: storage.Lock,
	rt: app.Runtime,
	env: session.Env,
	host: peer.Host,
	peer_rt: app.Runtime,
	output, diagnostic, peer_output: strings.Builder,
	script: wire.Script,
	input: fixture.Script,
	send_id: [32]byte,
	devices: [Device]peers.Id,
	sender: peers.Id,
	contact: iroh.Ticket,
	peer_body: [68]byte,
	read_phase: enum { Hello, Ready, Transfer },
	a, backing: mem.Allocator,
}

main :: proc() {
	if len(os.args) < 2 do os.exit(2)
	for path, i in os.args[1:] {
		result := replay(path, i % 2 == 0)
		if result != .Match do os.exit(int(result))
		free_all(context.temp_allocator)
	}
	if !coverage.check({
		{"init", hits.steps[.Init]}, {"arrive", hits.steps[.Arrive]}, {"leave", hits.steps[.Leave]},
		{"edit", hits.steps[.Edit]}, {"revoke", hits.steps[.Revoke]}, {"allow", hits.steps[.Allow]},
		{"block", hits.steps[.Block]}, {"free", hits.steps[.Free]}, {"answer", hits.steps[.Answer]},
		{"confirm", hits.steps[.Confirm]}, {"lost", hits.steps[.Lost]}, {"timeout", hits.steps[.Timeout]},
		{"refuse", hits.answers[.Refuse]}, {"release", hits.answers[.Release]}, {"stop", hits.answers[.Stop]},
		{"nothing", hits.results[.Nothing]}, {"unclear", hits.results[.Unclear]}, {"delivered", hits.results[.Delivered]},
		{"stranger", hits.refused_stranger}, {"old_ticket", hits.refused_old},
		{"relisted", hits.relisted}, {"revoked", hits.revoked}, {"changed", hits.changed}, {"busy", hits.busy},
		{"pending_edit", hits.pending_edit}, {"pending_revoke", hits.pending_revoke},
		{"pending_allow_a", hits.pending_allow_a}, {"pending_allow_c", hits.pending_allow_c},
		{"leave_then_arrive", hits.leave_arrive}, {"lost_by_read", hits.lost_read}, {"lost_by_write", hits.lost_write},
	}, regression = {"pending_allow_a"}) {
		os.exit(2)
	}
	fmt.printf("Replayed %d iroh send traces\n", len(os.args) - 1)
}

replay :: proc(path: string, fail_first: bool) -> Result {
	backing := context.allocator
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != nil do return .Infrastructure
	defer virtual.arena_destroy(&arena)
	a := virtual.arena_allocator(&arena)
	context.allocator = a
	rows, valid := read_trace(path, a)
	if !valid {
		fmt.eprintf("[infrastructure] %s: invalid iroh trace\n", path)
		return .Infrastructure
	}
	root, re := os.make_directory_temp("", "kinko-iroh-replay-*", a)
	if re != nil do return .Infrastructure
	t := Trace{path = path, rows = rows, sys = vaults.quick_system(), editor = vaults.quick_system(), a = a,
		backing = backing, send_id = wire.SEND_ID, named = .A, fail_first = fail_first}
	if configure(&t, root) do run_trace(&t)
	if err := os.remove_all(root); err != nil {
		report(&t, "could not remove temporary vault", .Infrastructure)
		return .Infrastructure
	}
	return t.failure
}

configure :: proc(t: ^Trace, root: string) -> bool {
	a := t.a
	dir, de := storage.join_path(root, "data", a)
	config, ce := storage.join_path(root, "config.toml", a)
	lock, le := storage.vault_path(dir, storage.MUTATION_LOCK, a)
	data_env, dae := strings.concatenate({"KINKO_DATA_DIR=", dir}, a)
	config_env, cae := strings.concatenate({"KINKO_CONFIG=", config}, a)
	vars, ve := make([]string, 2, a)
	if de != nil || ce != nil || le != nil || dae != nil || cae != nil || ve != nil {
		return report(t, "could not prepare temporary paths", .Infrastructure)
	}
	t.dir, t.lock_path = dir, lock
	vars[0], vars[1] = data_env, config_env
	t.rt = {opts = {data_dir = dir, config_path = config, data_dir_explicit = true}, env = {vars = vars}}
	t.sys.pause = proc(_: rawptr, _: i64) {}
	t.editor.process_id = proc(_: rawptr) -> i64 { return 2_000_000_001 }
	t.sys.process_state = proc(_: rawptr, _: i64) -> storage.Process_State { return .Running }
	t.output.buf.allocator, t.diagnostic.buf.allocator, t.peer_output.buf.allocator = a, a, a
	t.rt.stdout.stream = strings.to_stream(&t.output)
	t.rt.stderr.stream = strings.to_stream(&t.diagnostic)
	t.peer_rt = t.rt
	t.peer_rt.stdout.stream = strings.to_stream(&t.peer_output)
	for d in ([3]Device{.A, .B, .C}) {
		key := [32]byte{0 = byte(d)}
		t.devices[d] = peers.public_id(&key)
	}
	t.script = {data = t, next = next_frame, sent = sent_frame}
	return true
}

run_trace :: proc(t: ^Trace) {
	fake := stores.Fake_Store{allocator = t.backing}
	defer stores.destroy(&fake)
	t.env = {store = stores.fake_store(&fake), sys = &t.sys}
	defer t.env = {}
	t.host = {&t.peer_rt, &t.env, t.backing}
	defer storage.release_lock(&t.other_lock)
	if !check(t, engine.prepare_disk(&t.sys, t.dir, t.backing), "initialize vault") ||
	   !check(t, session.unlock(&t.env, t.dir, 60_000_000_000, false, PASSWORD), "unlock fixture") ||
	   !allow(t, .A) || !save_value(t, false) {
		return
	}
	strings.builder_reset(&t.peer_output)
	if !check(t, peer.show_id(&t.host), "read public device id") do return
	text := strings.trim_space(strings.to_string(t.peer_output))
	id, ok := peers.parse_id(text)
	if !ok {
		report(t, "invalid public id from fixture", .Infrastructure)
		return
	}
	t.sender = id
	t.contact = {sender = id, send_id = t.send_id, count = 1, addresses = {0 = {ip = {0 = 192, 2 = 2, 3 = 1}, port = 7340}}}
	selection, sel_err := sync.make_selector({include_keys = {KEY}}, t.a)
	if !check(t, sel_err, "build replay selector") || !compare_step(t) do return
	hits.steps[.Init] = true
	t.input = {bytes = PASSWORD + "\n"}
	fixture.script_input(&t.input, &t.rt.stdin)
	table := [1]provider.Descriptor{iroh.DESCRIPTOR}
	table[0].open = proc(s: ^provider.Settings, _: provider.Purpose, a: mem.Allocator) -> (provider.Provider, provider.Fault) {
		t := (^Trace)(s.runner.data)
		return iroh.open_with(s, wire.starter(&t.script), t.send_id, a)
	}
	host := run.Host{rt = &t.rt, env = &t.env, providers = table[:], runner = {data = t}, backing = t.backing}
	args := [1]provider.Option{{"to", NAME, true}}
	err := run.sync_direction(&host, {common = {provider = "iroh", args = args[:], selector = selection}, operation = .Push})
	defer fault.destroy(&err)
	if t.failure != .Match do return
	if t.script.starts != 1 || t.script.stops != 1 || t.script.bad {
		report(t, "link lifecycle or framing differed")
		return
	}
	if (t.pending_answer && !compare_answer(t)) || !probe_lock(t, t.other_lock.held) do return
	if t.failed_first && !finish_write_loss(t) do return
	final := t.rows[t.index]
	if t.index != len(t.rows) - 1 || (final.result == .Pending && !t.exhausted) {
		report(t, "command ended before the model did")
		return
	}
	compare_output(t, final, err)
}

allow :: proc(t: ^Trace, who: Device) -> bool {
	id := peers.id_text(t.devices[who])
	strings.builder_reset(&t.peer_output)
	return check(t, peer.allow(&t.host, NAME, string(id[:])), "allow peer")
}

save_value :: proc(t: ^Trace, drift: bool) -> bool {
	s: run.Snapshot
	defer run.close_snapshot(&s)
	if !check(t, storage.acquire_mutation_lock(&t.editor, t.dir, &s.lock, t.a), "take editor lock") ||
	   !check(t, engine.load_disk(&t.editor, t.dir, &s, t.backing), "load editor snapshot") {
		return false
	}
	if vault.put_secret(&s.data, {shared = true}, KEY, CHANGED if drift else VALUE) != nil {
		return report(t, "could not set editor value", .Infrastructure)
	}
	_, err := vault.save_vault(&t.editor, t.dir, &s.dek, &s.data, t.backing)
	return check(t, err, "save editor value")
}

report :: proc(t: ^Trace, why: string, result := Result.Divergence) -> bool {
	if t.failure == .Match {
		t.failure = result
		fmt.eprintf("[%s] %s state %d (%v): %s\n",
			"violation" if result == .Divergence else "infrastructure", t.path, t.index, t.rows[t.index].op, why)
	}
	return false
}

check :: proc(t: ^Trace, err: fault.Error, why: string) -> bool {
	owned := err
	defer fault.destroy(&owned)
	return err.kind == .None || report(t, why, .Infrastructure)
}
