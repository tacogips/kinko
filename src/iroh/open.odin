package iroh

import "core:crypto"
import "core:mem"
import "core:strings"

import "../app"
import "../fault"
import "../gostd"
import "../provider"
import "../secret"
import "../sync/model"
import iroh_peers "peers"

DESCRIPTOR := provider.Descriptor{
	name = "iroh", label = "iroh", config_prefix = "sync.iroh.",
	leaves = {.Push, .Pull}, flags = {"to", "from", "timeout"},
	configured = configured, open = open, format = &FORMAT,
	exchange = true, check_leaf = check_leaf,
}

@(private)
Session :: struct {
	leaf: provider.Leaf,
	key: [32]byte,
	peer: iroh_peers.Peer,
	send_id: [32]byte,
	ticket: Ticket,
	sender_name: string,
	relay: Relay,
	timeout: i64,
	stderr: app.Output,
	starter: Starter,
	backing: mem.Allocator,
	boundary: model.Digest,
}

@(private)
option_value :: proc(args: []provider.Option, name: string, fallback := "") -> string {
	for option in args {
		if option.name == name do return option.value
	}
	return fallback
}

@(private)
timeout_of :: proc(leaf: provider.Leaf, args: []provider.Option) -> (i64, fault.Error) {
	value := option_value(args, "timeout", "10m" if leaf == .Push else "1m")
	ns, _, err := gostd.parse_duration(value)
	if err != .None || ns < SECOND || ns > 3600 * SECOND {
		return 0, fault.fixed(11, "--timeout must be between 1s and 1h.", .Invalid)
	}
	return ns, {}
}

@(private)
ticket_error :: proc(end: Ticket_End) -> fault.Error {
	switch end {
	case .None: return {}
	case .Invalid: return fault.fixed(11, BAD_TICKET, .Invalid)
	case .Newer: return fault.fixed(11, NEWER_TICKET, .Invalid)
	case .Out_Of_Memory: return fault.out_of_memory()
	}
	unreachable()
}

@(private)
check_leaf :: proc(leaf: provider.Leaf, args: []provider.Option, a: mem.Allocator) -> fault.Error {
	#partial switch leaf {
	case .Push:
		name := option_value(args, "to")
		if name == "" do return fault.fixed(11, "sync push --provider=iroh requires --to NAME.", .Invalid)
		if !iroh_peers.check_name(name) do return fault.fixed(11, iroh_peers.BAD_NAME, .Invalid)
	case .Pull:
		text := option_value(args, "from")
		if text == "" do return fault.fixed(11, "sync pull --provider=iroh requires --from TICKET.", .Invalid)
		ticket, end := decode_ticket(text, a)
		if end != .None do return ticket_error(end)
		delete(ticket.relay, a)
	case: return {}
	}
	_, err := timeout_of(leaf, args)
	return err
}

@(private)
configured :: proc(s: ^provider.Settings) -> bool {
	return s.config[iroh_peers.CONFIG_KEY] != ""
}

@(private)
read_state :: proc(view: provider.Private, state: ^iroh_peers.State, backing: mem.Allocator) -> fault.Error {
	plain: secret.Secret
	secret.init(&plain, backing)
	defer secret.destroy(&plain)
	if view.read != nil {
		err := view.read(view.data, iroh_peers.CONFIG_KEY, &plain)
		if err.kind == .Out_Of_Memory do return err
		if err.kind != .None {
			fault.destroy(&err)
			return fault.fixed(14, iroh_peers.INVALID_STATE, .Invalid)
		}
	}
	return iroh_peers.decode(secret.view(&plain), state, backing)
}

@(private)
open :: proc(s: ^provider.Settings, _: provider.Purpose, a: mem.Allocator) -> (provider.Provider, provider.Fault) {
	send_id: [32]byte
	if s.leaf == .Push do crypto.rand_bytes(send_id[:])
	return open_with(s, {nil, start_link}, send_id, a)
}

// Settings.private is used only here. The result owns its session until close.
open_with :: proc(s: ^provider.Settings, starter: Starter, send_id: [32]byte, a: mem.Allocator) -> (provider.Provider, provider.Fault) {
	backing := s.backing
	state: iroh_peers.State
	defer iroh_peers.destroy(&state)
	if err := read_state(s.private, &state, backing); err.kind != .None do return {}, {err = err, class = .Rejected}

	peer: iroh_peers.Peer
	#partial switch s.leaf {
	case .Push:
		name := option_value(s.options, "to")
		if name == "" {
			return {}, {err = fault.fixed(11, "sync push --provider=iroh requires --to NAME.", .Invalid), class = .Rejected}
		}
		if !iroh_peers.check_name(name) {
			return {}, {err = fault.fixed(11, iroh_peers.BAD_NAME, .Invalid), class = .Rejected}
		}
		found: bool
		peer, found = iroh_peers.find(&state, name)
		if !found {
			return {}, {err = provider.message(11, {"No allowed peer named \"", name, "\"."}, a), class = .Rejected}
		}
	case .Pull:
		if !state.present {
			return {}, {err = fault.fixed(11, "This device has no peer id yet. Run 'kinko peer id' first."), class = .Rejected}
		}
	case:
		return {}, {err = fault.fixed(11, "Peer sync supports only push and pull."), class = .Rejected}
	}

	relay, relay_ok := parse_relay(s.config[RELAY_KEY])
	if !relay_ok do return {}, {err = fault.fixed(11, BAD_RELAY), class = .Rejected}
	ticket: Ticket
	defer delete(ticket.relay, backing)
	other := peer.id
	sender_name := ""
	if s.leaf == .Pull {
		end: Ticket_End
		ticket, end = decode_ticket(option_value(s.options, "from"), backing)
		if end != .None do return {}, {err = ticket_error(end), class = .Rejected}
		other = ticket.sender
		if iroh_peers.public_id(&state.key) == other {
			return {}, {err = fault.fixed(11, "The ticket is from this device."), class = .Rejected}
		}
		if (relay.mode == .None || relay.mode == .Loopback) && ticket.count == 0 {
			return {}, {err = fault.fixed(11, "This ticket needs a relay, but sync.iroh.relay turns it off."), class = .Rejected}
		}
		for &addr in ticket.addresses[:ticket.count] {
			if !usable_address(&addr, relay.mode == .Loopback) {
				return {}, {err = fault.fixed(11, BAD_TICKET), class = .Rejected}
			}
		}
		for p in state.peers {
			if p.id == other {
				sender_name = p.name
				break
			}
		}
	}

	timeout, err := timeout_of(s.leaf, s.options)
	if err.kind != .None do return {}, {err = err, class = .Rejected}
	x, ae := new(Session, backing)
	if ae != nil do return {}, {err = fault.out_of_memory(), class = .Rejected}
	x.backing = backing
	published := false
	defer if !published do close(x)
	x.peer.name, ae = strings.clone(peer.name, backing)
	if ae != nil do return {}, {err = fault.out_of_memory(), class = .Rejected}
	x.sender_name, ae = strings.clone(sender_name, backing)
	if ae != nil do return {}, {err = fault.out_of_memory(), class = .Rejected}
	x.relay.url, ae = strings.clone(relay.url, backing)
	if ae != nil do return {}, {err = fault.out_of_memory(), class = .Rejected}
	copy(x.key[:], state.key[:])
	x.peer.id, x.relay.mode = peer.id, relay.mode
	x.leaf, x.send_id, x.ticket, x.timeout, x.stderr, x.starter = s.leaf, send_id, ticket, timeout, s.stderr, starter
	ticket = {}
	x.boundary = boundary_identity(other)
	published = true
	return {
		data = x, capabilities = {.Read}, boundary = {identity = string(x.boundary[:])},
		close = close, exchange = {check, send, receive},
	}, {}
}

@(private)
close :: proc(data: rawptr) {
	x := (^Session)(data)
	a := x.backing
	crypto.zero_explicit(&x.key, size_of(x.key))
	delete(x.peer.name, a)
	delete(x.sender_name, a)
	delete(x.relay.url, a)
	delete(x.ticket.relay, a)
	free(x, a)
}

@(private)
check :: proc(_: rawptr, items: []provider.Mutation) -> fault.Error {
	_, err := check_payload(items)
	return err
}

@(private)
Approval :: struct { peer: iroh_peers.Peer, backing: mem.Allocator }

@(private)
approve_peer :: proc(data: rawptr, view: provider.Private) -> (bool, fault.Error) {
	x := (^Approval)(data)
	state: iroh_peers.State
	defer iroh_peers.destroy(&state)
	if err := read_state(view, &state, x.backing); err.kind != .None do return false, err
	peer, listed := iroh_peers.find(&state, x.peer.name)
	return listed && crypto.compare_constant_time(peer.id[:], x.peer.id[:]) == 1, {}
}

@(private)
send :: proc(data: rawptr, o: ^provider.Offer, a: mem.Allocator) -> provider.Fault {
	x := (^Session)(data)
	assert(x.leaf == .Push)
	link, err := x.starter.start(x.starter.data, x.backing)
	if err.kind != .None {
		o.done(o.data)
		return startup_fault(err, SEND_SETUP)
	}
	job := Send_Job{&x.key, x.peer, x.send_id, x.relay, x.timeout, &x.stderr}
	return run_send(&link, &job, o, x.backing, a)
}

@(private)
receive :: proc(data: rawptr, a: mem.Allocator) -> (provider.Batch, provider.Fault) {
	x := (^Session)(data)
	assert(x.leaf == .Pull)
	link, err := x.starter.start(x.starter.data, x.backing)
	if err.kind != .None do return {}, startup_fault(err, RECEIVE_SETUP)
	job := Receive_Job{&x.key, &x.ticket, x.sender_name, x.relay, x.timeout, &x.stderr}
	return run_receive(&link, &job, x.backing, a)
}
