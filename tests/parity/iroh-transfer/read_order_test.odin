#+test
package parity_iroh_transfer

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"

import "../../../src/fault"
import "../../../src/iroh"
import peers "../../../src/iroh/peers"
import "../../../src/provider"
import "../../../src/secret"
import "../../../src/session"
import "../../../src/storage"
import sync "../../../src/sync"
import "../../../src/sync/run"
import "../../../src/vault"
import fixture "../../fixture"
import wire "../../fixture/iroh_link"
import engine "../../fixture/sync_engine"

Read_Order_Counts :: struct {
	opens, creates: int,
	locked: bool,
}

Read_Order_Observer :: struct {
	conversation: ^Conversation,
	bench: ^fixture.Bench,
	vault_path, lock_path: string,
	opens, creates, refusals: int,
	opened: [2]struct {locked, ticket: bool},
	waiting: Read_Order_Counts,
	refused: [2]Read_Order_Counts,
}

read_order_counts :: proc(o: ^Read_Order_Observer) -> Read_Order_Counts {
	return {o.opens, o.creates, os.exists(o.lock_path)}
}

observe_read_order :: proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
	o := (^Read_Order_Observer)(data)
	if step == .Create && path == o.lock_path do o.creates += 1
	if step == .Open && path == o.vault_path {
		if o.opens < len(o.opened) {
			o.opened[o.opens] = {os.exists(o.lock_path), strings.contains(strings.to_string(o.bench.stdout), "ticket=")}
		}
		o.opens += 1
	}
	return 0
}

read_order_next :: proc(data: rawptr, by: i64) -> wire.Incoming {
	o := (^Read_Order_Observer)(data)
	c := o.conversation
	if c.index == 2 {
		switch c.deny_count {
		case 2: o.waiting = read_order_counts(o)
		case 1:
			old_send := wire.SEND_ID
			old_send[0] ~= 1
			c.wrong_peer = wire.peer_bytes(232, c.ticket.sender, old_send)
		}
	}
	return next(c, by)
}

read_order_sent :: proc(data: rawptr, kind: iroh.Frame_Kind, body: []byte, by: i64) -> iroh.Link_End {
	o := (^Read_Order_Observer)(data)
	if kind == .Refuse {
		if o.refusals < len(o.refused) do o.refused[o.refusals] = read_order_counts(o)
		o.refusals += 1
	}
	return sent(o.conversation, kind, body, by)
}

seed_read_order :: proc(t: ^testing.T, sys: ^storage.System, dir: string, c: ^Conversation, a: mem.Allocator) -> fault.Error {
	if err := engine.prepare_disk(sys, dir, a); err.kind != .None do return err
	s: run.Snapshot
	defer run.close_snapshot(&s)
	if err := engine.load_disk(sys, dir, &s, a); err.kind != .None do return err

	state: secret.Secret
	make_state(t, c, &state, c.ticket.sender)
	defer secret.destroy(&state)
	sealed, err := vault.seal_value(sys, &s.dek, peers.CONFIG_KEY, state.data[:state.used], a)
	if err.kind != .None do return err
	defer delete(sealed, a)
	if vault.put_config(&s.config, peers.CONFIG_KEY, sealed) != nil ||
	   vault.put_config(&s.config, iroh.RELAY_KEY, "loopback") != nil ||
	   vault.put_secret(&s.data, {shared = true}, "TOKEN", VALUE) != nil {
		return fault.out_of_memory()
	}
	if _, save_err := vault.save_vault(sys, dir, &s.dek, &s.data, a); save_err.kind != .None do return save_err
	_, save_err := vault.save_config(sys, dir, &s.dek, &s.config, a)
	return save_err
}

@(test)
push_reads_vault_twice_under_lock :: proc(t: ^testing.T) {
	a := context.allocator
	b: fixture.Bench
	fixture.make_runtime(t, &b)
	sys := storage.system()
	env := session.Env{sys = &sys}
	dir := b.rt.opts.data_dir

	c: Conversation
	frames: [4]wire.Incoming
	init(&c, frames[:])
	defer cleanup(&c)
	send_frames(&c, &frames)
	c.deny_count = 2
	seed_err := seed_read_order(t, &sys, dir, &c, a)
	seeded := seed_err.kind == .None
	check_error(t, seed_err, 0, "")
	if !seeded do return

	vault_path, ve := storage.vault_path(dir, storage.VAULT_FILE, a)
	if !testing.expect(t, ve == nil) do return
	defer delete(vault_path, a)
	lock_path, le := storage.vault_path(dir, storage.MUTATION_LOCK, a)
	if !testing.expect(t, le == nil) do return
	defer delete(lock_path, a)
	o := Read_Order_Observer{conversation = &c, bench = &b, vault_path = vault_path, lock_path = lock_path}
	sys.data, sys.fault = &o, observe_read_order
	sys.pause = proc(_: rawptr, _: i64) {}
	c.link.data, c.link.next, c.link.sent = &o, read_order_next, read_order_sent

	row := [1]provider.Descriptor{iroh.DESCRIPTOR}
	row[0].open = proc(s: ^provider.Settings, _: provider.Purpose, a: mem.Allocator) -> (provider.Provider, provider.Fault) {
		return iroh.open_with(s, wire.starter((^wire.Script)(s.runner.data)), wire.SEND_ID, a)
	}
	host := run.Host{rt = &b.rt, env = &env, providers = row[:], backing = a, runner = {data = &c.link}}
	input := fixture.Script{bytes = engine.PASSWORD + "\n"}
	fixture.script_input(&input, &b.rt.stdin)
	args := [1]provider.Option{{"to", "laptop", true}}

	arena: secret.Arena
	secret.arena_init(&arena, a)
	defer secret.arena_destroy(&arena)
	{
		context.allocator = secret.arena_allocator(&arena)
		selector, err := sync.make_selector({include_keys = {"TOKEN"}}, context.allocator)
		selected := err.kind == .None
		check_error(t, err, 0, "")
		if !selected do return
		opts := run.Direction_Options{common = {provider = "iroh", args = args[:], selector = selector}, operation = .Push}
		check_error(t, run.sync_direction(&host, opts), 0, "")
	}

	testing.expect(t, o.waiting == {1, 1, false}, "the first snapshot must be closed before waiting for peers")
	testing.expect_value(t, o.refusals, 2)
	for refused in o.refused {
		testing.expect(t, refused == {1, 1, false}, "refusing a connection must not open or lock the vault")
	}
	testing.expect(t, o.opened[0].locked && !o.opened[0].ticket, "the first vault read must be locked and precede the ticket")
	testing.expect(t, o.opened[1].locked && o.opened[1].ticket, "the second vault read must be locked and follow the ticket")
	testing.expect_value(t, o.opens, 2)
	testing.expect_value(t, o.creates, 2)
	testing.expect(t, !os.exists(lock_path), "the vault lock must be gone after delivery")
	testing.expect(t, !c.link.bad && c.writes[.Release] == 1)
	testing.expect(t, strings.has_suffix(strings.to_string(b.stdout), "\ndelivered=true\n"))
}
