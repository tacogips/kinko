#+test
package parity_iroh_transfer

import "core:bytes"
import "core:mem"
import "core:strings"
import "core:testing"

import "../../../src/app"
import "../../../src/fault"
import "../../../src/iroh"
import peers "../../../src/iroh/peers"
import "../../../src/provider"
import "../../../src/secret"
import "../../../src/sync/model"
import wire "../../fixture/iroh_link"

SECOND :: wire.SECOND
SEND_SETUP :: "The peer connection could not be prepared. Nothing was sent."
RECV_SETUP :: "The peer connection could not be prepared."
MISMATCH :: "The helper program kinko-iroh does not match this kinko."
TIMED_OUT :: "\"laptop\" did not connect in time. Nothing was sent."
UNCLEAR :: "The connection ended before \"laptop\" confirmed. It may have the secrets. Start a new send to try again."
UNREACHABLE :: "The sender could not be reached. Check that its command is still waiting."
REFUSED :: "The sender refused this device or ticket."
INCOMPLETE :: "The transfer was incomplete. Nothing was changed. Ask for a new ticket."
INVALID :: "The sender's data is not valid. Nothing was changed."
VALUE :: "fixture-private-value"

Conversation :: struct {
	link: wire.Script,
	frames: []wire.Incoming,
	index: int,
	writes: #sparse [iroh.Frame_Kind]int,
	deadlines: #sparse [iroh.Frame_Kind]i64,
	write_failure: iroh.Frame_Kind,
	write_end: iroh.Link_End,
	slow_send: bool,
	deny_count: int,
	wrong_peer, correct_peer: [68]byte,
	commits, invites, dones: int,
	commit_delay: i64,
	invite_error, commit_error: fault.Error,
	verdict: provider.Vault_Check,
	view: provider.Private,
	items: []provider.Mutation,
	start_valid, first_locked, tail_unlocked: bool,
	output: strings.Builder,
	stderr: app.Output,
	key: [32]byte,
	ticket: iroh.Ticket,
}

init :: proc(c: ^Conversation, frames: []wire.Incoming) {
	c.link = {data = c, next = next, sent = sent}
	c.frames, c.verdict = frames, .Same
	c.output.buf.allocator = context.allocator
	c.stderr.stream = strings.to_stream(&c.output)
	c.key = wire.FIXTURE_KEY
	remote_key := [32]byte{0 = 3}
	c.ticket = {sender = peers.public_id(&remote_key), send_id = wire.SEND_ID,
		count = 1, addresses = {0 = {ip = {0 = 127, 3 = 1}, port = 7340}}}
	c.correct_peer = wire.peer_bytes(234, c.ticket.sender, wire.SEND_ID)
	old := wire.SEND_ID
	old[0] ~= 1
	c.wrong_peer = wire.peer_bytes(233, c.ticket.sender, old)
}

cleanup :: proc(c: ^Conversation) {
	delete(c.output.buf)
}

next :: proc(data: rawptr, _: i64) -> wire.Incoming {
	c := (^Conversation)(data)
	if c.index == 2 && c.deny_count > 0 {
		c.deny_count -= 1
		return {kind = .Peer, body = c.wrong_peer[:]}
	}
	if c.index >= len(c.frames) do return {end = .Closed}
	frame := c.frames[c.index]
	c.index += 1
	return frame
}

sent :: proc(data: rawptr, kind: iroh.Frame_Kind, body: []byte, by: i64) -> iroh.Link_End {
	c := (^Conversation)(data)
	c.writes[kind] += 1
	c.deadlines[kind] = by
	#partial switch kind {
	case .Serve, .Fetch:
		c.start_valid = len(body) >= 38 && bytes.equal(body[:32], c.key[:]) && body[32] == 3
	case .Send_Content:
		if c.writes[kind] == 1 {
			c.first_locked = c.commits == 1 && c.dones == 0
		} else {
			c.tail_unlocked &= c.dones == 1
		}
		if c.slow_send {
			if by == 1500 * SECOND do return .Timeout
			c.link.clock = by - SECOND
		}
	case .Send_End:
		c.tail_unlocked = c.dones == 1
	}
	if kind == c.write_failure do return c.write_end
	return .None
}

invite :: proc(data: rawptr, ticket: string) -> fault.Error {
	c := (^Conversation)(data)
	c.invites += 1
	decoded, end := iroh.decode_ticket(ticket, context.allocator)
	defer delete(decoded.relay)
	if end != .None || decoded.sender != peers.public_id(&c.key) || decoded.send_id != wire.SEND_ID {
		return fault.fixed(1, "fixture received an invalid ticket")
	}
	return c.invite_error
}

commit :: proc(data: rawptr, approve: provider.Approve, out: ^[]provider.Mutation) -> (provider.Vault_Check, fault.Error) {
	c := (^Conversation)(data)
	c.commits += 1
	c.link.clock += c.commit_delay
	if c.view.read != nil {
		allowed, err := approve.run(approve.data, c.view)
		if err.kind != .None do return .Failed, err
		if !allowed do return .Revoked, {}
	}
	if c.verdict == .Same do out^ = c.items
	return c.verdict, c.commit_error
}

done :: proc(data: rawptr) {
	((^Conversation)(data)).dones += 1
}

run_send :: proc(c: ^Conversation, backing, a: mem.Allocator) -> provider.Fault {
	link := wire.bind(&c.link)
	job := iroh.Send_Job{&c.key, {"laptop", c.ticket.sender}, wire.SEND_ID, {.Loopback, ""}, SECOND, &c.stderr}
	offer := provider.Offer{c, invite, commit, done}
	return iroh.run_send(&link, &job, &offer, backing, a)
}

run_receive :: proc(c: ^Conversation, backing: mem.Allocator, name := "") -> (provider.Batch, provider.Fault) {
	link := wire.bind(&c.link)
	job := iroh.Receive_Job{&c.key, &c.ticket, name, {.Loopback, ""}, SECOND, &c.stderr}
	return iroh.run_receive(&link, &job, backing, context.allocator)
}

expect_problem :: proc(t: ^testing.T, problem: provider.Fault, code: int, text: string, class := provider.Class.Rejected) {
	err := problem.err
	defer fault.destroy(&err)
	testing.expect_value(t, fault.exit_status(err), code)
	testing.expect_value(t, err.text, text)
	testing.expect_value(t, err.cause, "")
	testing.expect_value(t, problem.class, .None if code == 0 else class)
}

private_mutation :: proc(value := VALUE) -> provider.Mutation {
	return {identity = {scope = model.SCOPE_SHARED, key = "TOKEN"}, value = value}
}

send_frames :: proc(c: ^Conversation, frames: ^[4]wire.Incoming) {
	frames^ = {
		{kind = .Hello, body = wire.HELLO[:]},
		{kind = .Ready, body = wire.READY[:]},
		{kind = .Peer, body = c.correct_peer[:]},
		{kind = .Done},
	}
}

@(test)
refuses_a_thousand_then_delivers_once :: proc(t: ^testing.T) {
	c: Conversation
	frames: [4]wire.Incoming
	init(&c, frames[:])
	defer cleanup(&c)
	send_frames(&c, &frames)
	item := [1]provider.Mutation{private_mutation()}
	c.items = item[:]
	c.deny_count = 1000
	c.commit_delay = 2 * SECOND // The original wait expires after commit began.
	a := context.allocator
	expect_problem(t, run_send(&c, a, a), 0, "")
	testing.expect(t, c.start_valid && c.first_locked && c.tail_unlocked && !c.link.bad)
	testing.expect(t, c.invites == 1 && c.commits == 1 && c.writes[.Refuse] == 1000 && c.writes[.Release] == 1)
	testing.expect(t, c.writes[.Send_Content] == 1 && c.writes[.Send_End] == 1 && c.dones == 1 && c.link.stops == 1)
	testing.expect_value(t, strings.to_string(c.output),
		"Waiting up to 1s for \"laptop\". Press Ctrl-C to cancel.\n" +
		"Refused a connection that is not for this send.\n" +
		"Sending to \"laptop\". This send cannot be used again.\n")
	testing.expect_value(t, c.deadlines[.Refuse], i64(SECOND))
	testing.expect_value(t, c.deadlines[.Release], i64(32 * SECOND))
}

@(test)
send_errors_before_and_after_commit :: proc(t: ^testing.T) {
	a := context.allocator
	for i in 0..<21 {
		c: Conversation
		frames: [4]wire.Incoming
		init(&c, frames[:])
		defer cleanup(&c)
		send_frames(&c, &frames)
		items := [1]provider.Mutation{private_mutation()}
		c.items = items[:]
		fail := [1]byte{byte(iroh.Helper_Failure.Setup)}
		code, text, class := 16, SEND_SETUP, provider.Class.Rejected
		switch i {
		case 0: frames[0].at = 5 * SECOND; text = MISMATCH
		case 1: frames[0].body = {2, 0}; text = MISMATCH
		case 2: frames[0].end = .Closed
		case 3: frames[1].at = 20 * SECOND
		case 4: frames[1] = {kind = .Failed, body = fail[:]}
		case 5: frames[1].body = {0, 0}; text = MISMATCH
		case 6: frames[2].at = SECOND; text = TIMED_OUT
		case 7: frames[2].end = .Closed
		case 8:
			frames[2].body = c.wrong_peer[:]
			c.write_failure, c.write_end, text = .Refuse, .Timeout, TIMED_OUT
		case 9:
			c.invite_error = fault.fixed(13, "Could not write the ticket. Nothing was sent.")
			code, text = 13, c.invite_error.text
		case 10:
			c.verdict = .Revoked
			code, text = 11, "\"laptop\" is no longer allowed. Nothing was sent."
		case 11:
			c.verdict, c.commit_error = .Failed, fault.fixed(12, "The vault is busy. Nothing was sent.")
			code, text = 12, c.commit_error.text
		case 12:
			c.verdict, c.commit_error = .Failed, fault.fixed(10, "The vault password or identity changed while waiting. Nothing was sent.")
			code, text = 10, c.commit_error.text
		case 13:
			c.verdict, c.commit_error = .Failed, fault.fixed(13, "The vault could not be read again. Nothing was sent.")
			code, text = 13, c.commit_error.text
		case 14:
			c.verdict, c.commit_error = .Failed, fault.fixed(14, "Encrypted peer settings are invalid.")
			code, text = 14, c.commit_error.text
		case 15:
			c.verdict, c.commit_error = .Changed, fault.fixed(11, "The selected secrets changed while waiting. Nothing was sent.")
			code, text = 11, c.commit_error.text
		case 16: c.write_failure, c.write_end = .Release, .Closed
		case 17: c.write_failure, c.write_end = .Send_Content, .Closed
		case 18: c.write_failure, c.write_end = .Send_End, .Timeout
		case 19: frames[3] = {kind = .Failed, body = fail[:]}
		case 20: frames[3].at = 60 * SECOND
		}
		if i >= 16 do text, class = UNCLEAR, .Bad_Response
		expect_problem(t, run_send(&c, a, a), code, text, class)
		testing.expect(t, c.dones == 1 && c.link.stops == 1)
		if i < 16 do testing.expect(t, c.writes[.Release] == 0 && c.writes[.Send_Content] == 0)
		switch i {
		case 0: testing.expect_value(t, c.link.last_read_by, i64(5 * SECOND))
		case 3: testing.expect_value(t, c.link.last_read_by, i64(20 * SECOND))
		case 6: testing.expect_value(t, c.link.last_read_by, i64(SECOND))
		case 17: testing.expect(t, c.first_locked && c.deadlines[.Send_Content] == 30 * SECOND)
		case 20: testing.expect_value(t, c.link.last_read_by, i64(60 * SECOND))
		}
	}
}

make_payload :: proc(t: ^testing.T, out: ^secret.Secret) {
	a := context.allocator
	secret.init(out, a)
	items := [1]provider.Mutation{private_mutation()}
	err := iroh.encode_payload(items[:], out, a)
	defer fault.destroy(&err)
	testing.expect_value(t, err.kind, .None)
}

receive_frames :: proc(c: ^Conversation, frames: ^[6]wire.Incoming, body: []byte) {
	frames^ = {
		{kind = .Hello, body = wire.HELLO[:]},
		{kind = .Connected, body = c.ticket.sender[:]},
		{kind = .Content, body = body[:3]},
		{kind = .Content, body = body[3:]},
		{kind = .End},
		{kind = .Done},
	}
}

@(test)
receive_returns_batch_after_accept_on_every_result :: proc(t: ^testing.T) {
	payload: secret.Secret
	make_payload(t, &payload)
	defer secret.destroy(&payload)
	a := context.allocator
	for i in 0..<5 {
		c: Conversation
		frames: [6]wire.Incoming
		init(&c, frames[:])
		defer cleanup(&c)
		receive_frames(&c, &frames, payload.data[:payload.used])
		fail := [1]byte{byte(iroh.Helper_Failure.Lost)}
		switch i {
		case 1: frames[5] = {kind = .Failed, body = fail[:]}
		case 2: frames[5].end = .Closed
		case 3: frames[5].at = 10 * SECOND
		case 4: c.write_failure, c.write_end = .Accept, .Closed
		}
		batch, problem := run_receive(&c, a, "desk")
		defer provider.destroy_batch(&batch)
		expect_problem(t, problem, 0, "")
		if testing.expect(t, len(batch.records) == 1) {
			testing.expect(t, batch.records[0].value == VALUE)
		}
		testing.expect_value(t, strings.to_string(c.output), "Receiving from \"desk\".\n")
		testing.expect(t, c.start_valid && c.writes[.Accept] == 1 && c.link.stops == 1 && !c.link.bad)
		if i == 3 do testing.expect_value(t, c.link.last_read_by, i64(10 * SECOND))
	}
}

@(test)
receive_refuses_before_accept :: proc(t: ^testing.T) {
	payload: secret.Secret
	make_payload(t, &payload)
	defer secret.destroy(&payload)
	a := context.allocator
	for i in 0..<18 {
		c: Conversation
		frames: [6]wire.Incoming
		init(&c, frames[:])
		defer cleanup(&c)
		receive_frames(&c, &frames, payload.data[:payload.used])
		fail := [1]byte{byte(iroh.Helper_Failure.Setup)}
		text, class := INCOMPLETE, provider.Class.Rejected
		key := [32]byte{0 = 5}
		id := peers.public_id(&key)
		switch i {
		case 0: frames[0].at, text = 5 * SECOND, MISMATCH
		case 1: frames[0].end, text = .Closed, RECV_SETUP
		case 2: frames[1], text = {kind = .Failed, body = fail[:]}, RECV_SETUP
		case 3:
			fail[0] = byte(iroh.Helper_Failure.Unreachable)
			frames[1], text = {kind = .Failed, body = fail[:]}, UNREACHABLE
		case 4:
			fail[0] = byte(iroh.Helper_Failure.Refused)
			frames[1], text, class = {kind = .Failed, body = fail[:]}, REFUSED, .Refused
		case 5: frames[1].at, text = SECOND, UNREACHABLE
		case 6:
			frames[1].body, text = id[:], UNREACHABLE
		case 7: frames[2].at = 30 * SECOND
		case 8: frames[2].end = .Closed
		case 9:
			fail[0] = byte(iroh.Helper_Failure.Lost)
			frames[2] = {kind = .Failed, body = fail[:]}
		case 10:
			fail[0] = byte(iroh.Helper_Failure.Protocol)
			frames[2], text = {kind = .Failed, body = fail[:]}, INVALID
		case 11: frames[2] = {kind = .End}
		case 12: frames[3].at = 30 * SECOND
		case 13: frames[2], text = {kind = .Done}, INVALID
		case 14: frames[2].body, text = {0, 0, 0}, INVALID
		case 15: frames[4], text = {kind = .Content, body = {1}}, INVALID
		case 16:
			// The helper reports Connected before it reads the sender's refusal.
			fail[0] = byte(iroh.Helper_Failure.Refused)
			frames[2], text, class = {kind = .Failed, body = fail[:]}, REFUSED, .Refused
		case 17:
			// Even a partial payload header counts as content.
			fail[0] = byte(iroh.Helper_Failure.Refused)
			frames[3] = {kind = .Failed, body = fail[:]}
		}
		batch, problem := run_receive(&c, a)
		defer provider.destroy_batch(&batch)
		expect_problem(t, problem, 16, text, class)
		testing.expect(t, batch.records == nil && c.writes[.Accept] == 0 && c.link.stops == 1)
		if i == 5 do testing.expect_value(t, c.link.last_read_by, i64(SECOND))
		if i == 7 || i == 12 do testing.expect_value(t, c.link.last_read_by, i64(30 * SECOND))
	}
}

@(test)
total_transfer_deadlines_take_precedence_over_frame_deadlines :: proc(t: ^testing.T) {
	a := context.allocator
	c: Conversation
	frames: [4]wire.Incoming
	init(&c, frames[:])
	defer cleanup(&c)
	send_frames(&c, &frames)
	big, ae := make([]byte, 60 * iroh.FRAME_MAX, a)
	if !testing.expect(t, ae == nil) do return
	defer delete(big, a)
	items := [1]provider.Mutation{private_mutation(string(big))}
	c.items, c.slow_send = items[:], true
	expect_problem(t, run_send(&c, a, a), 16, UNCLEAR, .Bad_Response)
	testing.expect(t, c.writes[.Send_Content] > 1 && c.writes[.Send_End] == 0 && c.link.stops == 1 && c.dones == 1)
	testing.expect_value(t, c.deadlines[.Send_Content], i64(1500 * SECOND))

	r: Conversation
	input: [56]wire.Incoming
	init(&r, input[:])
	defer cleanup(&r)
	input[0] = {kind = .Hello, body = wire.HELLO[:]}
	input[1] = {kind = .Connected, body = r.ticket.sender[:]}
	// An advertised 64 MiB payload, fed slowly in bounded content frames.
	header := [12]byte{'k', 'i', 'n', 'k', 'o', 'p', 'l', '1', 0, 0, 0, 4}
	input[2] = {kind = .Content, body = header[:]}
	for i in 3..<len(input) do input[i] = {kind = .Content, body = big[:1], at = i64(i-2) * 29 * SECOND}
	batch, problem := run_receive(&r, a)
	defer provider.destroy_batch(&batch)
	expect_problem(t, problem, 16, INCOMPLETE)
	testing.expect(t, batch.records == nil && r.writes[.Accept] == 0 && r.link.stops == 1)
	testing.expect_value(t, r.link.last_read_by, i64(1500 * SECOND))
}
