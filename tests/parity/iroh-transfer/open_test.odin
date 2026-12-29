#+test
package parity_iroh_transfer

import "core:encoding/base64"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"

import "../../../src/fault"
import "../../../src/iroh"
import peers "../../../src/iroh/peers"
import "../../../src/provider"
import "../../../src/secret"
import "../../../src/sync/model"
import fixture "../../fixture"
import wire "../../fixture/iroh_link"

MISSING_ID :: "This device has no peer id yet. Run 'kinko peer id' first."
NEWER :: "kinko1algc54sh"
RELAY_URL :: "https://relay.example/path"
PUSH_MISSING :: "sync push --provider=iroh requires --to NAME."
PULL_MISSING :: "sync pull --provider=iroh requires --from TICKET."
BAD_TIMEOUT :: "--timeout must be between 1s and 1h."

Private_View :: struct { text: string, read_error: fault.Error, calls: int }

read_private :: proc(data: rawptr, key: string, out: ^secret.Secret) -> fault.Error {
	view := (^Private_View)(data)
	view.calls += 1
	if key != peers.CONFIG_KEY do return fault.fixed(1, "fixture got wrong config key")
	if view.read_error.kind != .None do return view.read_error
	if secret.add(out, transmute([]byte)view.text) != nil do return fault.out_of_memory()
	return {}
}

check_error :: proc(t: ^testing.T, err: fault.Error, code: int, text: string) {
	owned := err
	defer fault.destroy(&owned)
	testing.expect_value(t, fault.exit_status(err), code)
	testing.expect_value(t, err.text, text)
	testing.expect_value(t, err.cause, "")
}

make_state :: proc(t: ^testing.T, c: ^Conversation, out: ^secret.Secret, other: peers.Id) {
	a := context.allocator
	secret.init(out, a)
	state := peers.State{present = true, key = c.key, allocator = a}
	state.peers.allocator = a
	defer peers.destroy(&state)
	_, err := peers.allow(&state, "laptop", other)
	check_error(t, err, 0, "")
	check_error(t, peers.encode(&state, out), 0, "")
}

the_ticket :: proc(t: ^testing.T, ticket: ^iroh.Ticket) -> string {
	text, err := iroh.encode_ticket(ticket, context.allocator)
	check_error(t, err, 0, "")
	return text
}

@(test)
descriptor_and_arguments :: proc(t: ^testing.T) {
	a := context.allocator
	d := iroh.DESCRIPTOR
	testing.expect(t, d.exchange && d.name == "iroh" && d.label == "iroh" && d.leaves == {.Push, .Pull})
	testing.expect(t, d.check_args == nil && d.doctor == nil && d.config_prefix == "sync.iroh." && d.state_key == "")
	testing.expect(t, d.check_leaf != nil && d.configured != nil && d.format == &iroh.FORMAT)
	testing.expect(t, len(d.flags) == 3 && d.flags[0] == "to" && d.flags[1] == "from" && d.flags[2] == "timeout")
	testing.expect(t, !d.configured(&provider.Settings{}))
	check_error(t, d.check_leaf(.Push, nil, a), 11, PUSH_MISSING)
	check_error(t, d.check_leaf(.Pull, nil, a), 11, PULL_MISSING)
	for name in ([?]string{"", "x\"y", "x\ny", "x\e", " A", "x y", "-a", "é",
	                       "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789abc"}) {
		err := d.check_leaf(.Push, {{"to", name, true}, {"timeout", "0s", true}}, a)
		check_error(t, err, 11, PUSH_MISSING if name == "" else peers.BAD_NAME)
	}
	good := "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._"
	testing.expect_value(t, len(good), 64)
	check_error(t, d.check_leaf(.Push, {{"to", good, true}}, a), 0, "")

	c: Conversation
	init(&c, nil)
	defer cleanup(&c)
	ticket := the_ticket(t, &c.ticket)
	defer delete(ticket, a)
	for leaf in ([2]provider.Leaf{.Push, .Pull}) {
		args := [2]provider.Option{{"to", "laptop", true}, {"timeout", "", true}}
		if leaf == .Pull do args[0] = {"from", ticket, true}
		for value in ([?]string{"0s", "999ms", "1s", "1h", "1h1s", "", "not-a-time"}) {
			args[1].value = value
			err := d.check_leaf(leaf, args[:], a)
			if value == "1s" || value == "1h" {
				check_error(t, err, 0, "")
			} else {
				check_error(t, err, 11, BAD_TIMEOUT)
			}
		}
	}
	check_error(t, d.check_leaf(.Pull, {{"from", "", true}}, a), 11, PULL_MISSING)
	check_error(t, d.check_leaf(.Pull, {{"from", "invalid", true}, {"timeout", "0s", true}}, a), 11, iroh.BAD_TICKET)
	check_error(t, d.check_leaf(.Pull, {{"from", NEWER, true}, {"timeout", "0s", true}}, a), 11, iroh.NEWER_TICKET)
}

set_config :: proc(t: ^testing.T, s: ^provider.Settings, key, value: string) {
	_, err := map_insert(&s.config, key, value)
	testing.expect(t, err == nil)
}

@(test)
open_orders_checks_and_keeps_state_unchanged :: proc(t: ^testing.T) {
	a := context.allocator
	c: Conversation
	init(&c, nil)
	defer cleanup(&c)
	state: secret.Secret
	make_state(t, &c, &state, c.ticket.sender)
	defer secret.destroy(&state)
	view: Private_View
	args := [1]provider.Option{{"from", "", true}}
	settings := provider.Settings{leaf = .Pull, options = args[:], backing = a, private = {&view, read_private}}
	defer delete(settings.config)

	ticket := c.ticket
	ticket.sender = peers.public_id(&c.key)
	ticket.count, ticket.relay = 0, RELAY_URL
	own_ticket := the_ticket(t, &ticket)
	defer delete(own_ticket, a)
	ticket.sender = c.ticket.sender
	relay_ticket := the_ticket(t, &ticket)
	defer delete(relay_ticket, a)
	direct_ticket := the_ticket(t, &c.ticket)
	defer delete(direct_ticket, a)

	zero_text: [128]byte
	for i in 0..<11 {
		settings.leaf = .Pull
		view.text, view.read_error = secret.view(&state), {}
		args[0] = {"from", own_ticket, true}
		relay, code, message := "none", 11, ""
		switch i {
		case 0: view.text, message = "", MISSING_ID
		case 1:
			set_config(t, &settings, peers.CONFIG_KEY, "")
			view.text, message = "", MISSING_ID
		case 2:
			// The zero seed is encoded as valid Base64 but may not be used.
			zero: [32]byte
			encoded: [44]byte
			raw, err := base64.encode_into_buf(encoded[:], zero[:])
			testing.expect(t, err == nil)
			view.text = fmt.bprintf(zero_text[:], `{"format":1,"secret_key":"%s","peers":[]}`, string(raw))
			code, message = 14, peers.INVALID_STATE
		case 3: view.read_error, code, message = fault.fixed(1, "internal sealed state error"), 14, peers.INVALID_STATE
		case 4: view.text, code, relay, message = "{bad", 14, "invalid", peers.INVALID_STATE
		case 5:
			settings.leaf, args[0] = .Push, {"to", "missing", true}
			relay, message = "invalid", "No allowed peer named \"missing\"."
		case 6: relay, message = "invalid", iroh.BAD_RELAY
		case 7: message = "The ticket is from this device."
		case 8:
			args[0].value = relay_ticket
			message = "This ticket needs a relay, but sync.iroh.relay turns it off."
		case 9:
			args[0].value = direct_ticket
			message = iroh.BAD_TICKET
		case 10:
			args[0].value, relay = direct_ticket, "loopback"
			code, message = 0, ""
		}
		set_config(t, &settings, iroh.RELAY_KEY, relay)
		before := settings.config[peers.CONFIG_KEY]
		p, problem := iroh.open_with(&settings, wire.starter(&c.link), wire.SEND_ID, a)
		if p.close != nil do defer p.close(p.data)
		expect_problem(t, problem, code, message)
		testing.expect(t, c.link.starts == 0 && c.link.stops == 0 && settings.config[peers.CONFIG_KEY] == before)
		if code == 0 {
			testing.expect(t, p.capabilities == {.Read} && p.transfer_policy == {} && p.state_key == "")
			testing.expect(t, p.boundary.identity != "" && p.boundary.realm == "" && len(p.boundary.attributes) == 0)
			testing.expect(t, p.list == nil && p.reread == nil && p.create == nil && p.update == nil && p.remove == nil)
			testing.expect(t, p.exchange.check != nil && p.exchange.send != nil && p.exchange.receive != nil)
		}
	}
}

@(test)
opening_only_copies_and_checks_limits_before_start :: proc(t: ^testing.T) {
	a := context.allocator
	c: Conversation
	init(&c, nil)
	defer cleanup(&c)
	state: secret.Secret
	make_state(t, &c, &state, c.ticket.sender)
	defer secret.destroy(&state)
	view := Private_View{text = secret.view(&state)}
	args := [1]provider.Option{{"to", "laptop", true}}
	s := provider.Settings{leaf = .Push, options = args[:], backing = a, private = {&view, read_private}}
	set_config(t, &s, iroh.RELAY_KEY, "loopback")
	defer delete(s.config)
	p, problem := iroh.open_with(&s, wire.starter(&c.link), wire.SEND_ID, a)
	expect_problem(t, problem, 0, "")
	if !testing.expect(t, p.close != nil) do return
	defer p.close(p.data)

	too_many, one := make([]provider.Mutation, iroh.PAYLOAD_COUNT_MAX + 1, a)
	if !testing.expect(t, one == nil) do return
	defer delete(too_many, a)
	check_error(t, p.exchange.check(p.data, too_many), 11, iroh.PAYLOAD_TOO_LARGE)
	big, two := make([]byte, iroh.PAYLOAD_MAX, a)
	if !testing.expect(t, two == nil) do return
	defer delete(big, a)
	items := [1]provider.Mutation{private_mutation()}
	for n in 0..<4 {
		switch n {
		case 0: items[0].identity.profile = string(big[:65536])
		case 1: items[0].identity.path = string(big[:65536])
		case 2: items[0].identity.key = string(big[:65536])
		case 3: items[0].value = string(big)
		}
		check_error(t, p.exchange.check(p.data, items[:]), 11, iroh.PAYLOAD_TOO_LARGE)
		items[0] = private_mutation()
	}
	testing.expect_value(t, c.link.starts, 0)

	// A subsequent send must use the original arguments and settings.
	args[0].value = "changed"
	set_config(t, &s, iroh.RELAY_KEY, "invalid")
	view.text = "changed"
	frames: [4]wire.Incoming
	send_frames(&c, &frames)
	c.frames, c.items = frames[:], items[:]
	c.view = {} // The provider must not consult Settings.private again.
	offer := provider.Offer{&c, invite, commit, done}
	expect_problem(t, p.exchange.send(p.data, &offer, a), 0, "")
	testing.expect(t, c.link.starts == 1 && c.link.stops == 1 && c.start_valid && view.calls == 1)
}

@(test)
missing_helper_and_startup_errors_are_redacted :: proc(t: ^testing.T) {
	a := context.allocator
	for leaf in ([2]provider.Leaf{.Push, .Pull}) {
		c: Conversation
		init(&c, nil)
		defer cleanup(&c)
		state: secret.Secret
		make_state(t, &c, &state, c.ticket.sender)
		defer secret.destroy(&state)
		view := Private_View{text = secret.view(&state)}
		ticket := the_ticket(t, &c.ticket)
		defer delete(ticket, a)
		args := [1]provider.Option{{"to", "laptop", true}}
		if leaf == .Pull do args[0] = {"from", ticket, true}
		s := provider.Settings{leaf = leaf, options = args[:], backing = a, private = {&view, read_private}, stderr = c.stderr}
		set_config(t, &s, iroh.RELAY_KEY, "loopback")
		defer delete(s.config)
		p, problem := iroh.open_with(&s, wire.starter(&c.link), wire.SEND_ID, a)
		expect_problem(t, problem, 0, "")
		if !testing.expect(t, p.close != nil) do return
		defer p.close(p.data)
		for kind in ([2]fault.Kind{.Not_Found, .Path_Failed}) {
			c.link.start_error = fault.fixed(1, VALUE, kind)
			if leaf == .Push {
				offer := provider.Offer{&c, invite, commit, done}
				problem = p.exchange.send(p.data, &offer, a)
			} else {
				batch: provider.Batch
				batch, problem = p.exchange.receive(p.data, a)
				testing.expect(t, batch.records == nil)
				provider.destroy_batch(&batch)
			}
			expected := SEND_SETUP if leaf == .Push else RECV_SETUP
			if kind == .Not_Found do expected = "The helper program kinko-iroh was not found."
			expect_problem(t, problem, 16, expected)
		}
		testing.expect(t, c.link.starts == 2 && c.link.stops == 0 && strings.to_string(c.output) == "")
	}
}

@(test)
pin_checks_every_field_it_binds :: proc(t: ^testing.T) {
	a := context.allocator
	boundary := model.sha256_hex("fixture-boundary")
	pin := model.Pin{boundary = {identity = string(boundary[:])}, machine = "0123456789abcdef", value_sha256 = model.sha256_hex(VALUE)}
	fields := [4]model.Attribute{{"scope", "shared"}, {"profile", ""}, {"path", ""}, {"key", "TOKEN"}}
	record := model.Record{attributes = fields[:], value = VALUE}
	check_error(t, iroh.FORMAT.check_pin(&pin, &record, a), 0, "")
	for i in 0..<10 {
		bad, item := pin, record
		switch i {
		case 0: bad.id = "id"
		case 1: bad.name = "name"
		case 2: bad.revision = "revision"
		case 3: bad.metadata_sha256 = model.sha256_hex("metadata")
		case 4: bad.value_sha256 = model.sha256_hex("different value")
		case 5: bad.boundary.realm = "realm"
		case 6: bad.boundary.attributes = fields[:1]
		case 7: bad.boundary.identity = "invalid"
		case 8: item.attributes = nil
		case 9: item.attributes = fields[:1]
		}
		err := iroh.FORMAT.check_pin(&bad, &item, a)
		defer fault.destroy(&err)
		testing.expect(t, err.kind != .None)
	}
}

Failing :: struct { parent: mem.Allocator, nth, count: int }

fail_alloc :: proc(data: rawptr, mode: mem.Allocator_Mode, n, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	f := (^Failing)(data)
	if mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed {
		f.count += 1
		if f.count == f.nth do return nil, .Out_Of_Memory
	}
	return f.parent.procedure(f.parent.data, mode, n, alignment, old, old_size, loc)
}

@(test)
session_allocation_failures_wipe_key_and_plaintext :: proc(t: ^testing.T) {
	a := context.allocator
	c: Conversation
	init(&c, nil)
	defer cleanup(&c)
	state: secret.Secret
	make_state(t, &c, &state, c.ticket.sender)
	defer secret.destroy(&state)
	view := Private_View{text = secret.view(&state)}
	c.ticket.relay, c.ticket.count = RELAY_URL, 0
	ticket := the_ticket(t, &c.ticket)
	defer delete(ticket, a)
	args := [1]provider.Option{{"from", ticket, true}}
	s := provider.Settings{leaf = .Pull, options = args[:], private = {&view, read_private}}
	set_config(t, &s, iroh.RELAY_KEY, RELAY_URL)
	defer delete(s.config)
	encoded: [44]byte
	raw, he := base64.encode_into_buf(encoded[:], c.key[:])
	if !testing.expect(t, he == nil) do return
	needles := [3][]byte{c.key[:], raw, state.data[:state.used]}
	success := false
	for n in 1..=128 {
		w: fixture.Wiping
		parent := fixture.wiping_allocator(&w, needles[:])
		fail := Failing{parent, n, 0}
		s.backing = {fail_alloc, &fail}
		p, problem := iroh.open_with(&s, wire.starter(&c.link), wire.SEND_ID, a)
		success = problem.err.kind == .None
		if success {
			p.close(p.data)
		} else {
			testing.expect(t, problem.err.kind == .Out_Of_Memory && p.data == nil)
		}
		fault.destroy(&problem.err)
		testing.expect(t, !w.failed && w.blocks == nil && c.link.starts == 0)
		if success do break
	}
	testing.expect(t, success)
}
