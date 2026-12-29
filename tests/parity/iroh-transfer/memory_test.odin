#+test
package parity_iroh_transfer

import "core:encoding/base64"
import "core:mem"
import "core:strings"
import "core:testing"

import "../../../src/fault"
import "../../../src/iroh"
import peers "../../../src/iroh/peers"
import "../../../src/provider"
import "../../../src/secret"
import fixture "../../fixture"
import wire "../../fixture/iroh_link"

@(test)
receive_payload_is_wiped_with_the_batch_or_on_failure :: proc(t: ^testing.T) {
	payload: secret.Secret
	make_payload(t, &payload)
	defer secret.destroy(&payload)
	variants := [3]bool{true, false, true}
	for complete, i in variants {
		r: Conversation
		frames: [6]wire.Incoming
		init(&r, frames[:])
		defer cleanup(&r)
		receive_frames(&r, &frames, payload.data[:payload.used])
		if !complete do frames[4].end = .Closed
		for n in 1..=24 {
			r.link.clock, r.link.incoming, r.link.stops, r.index = 0, nil, 0, 0
			r.writes[.Accept] = 0
			strings.builder_reset(&r.output)
			needles := [2][]byte{transmute([]byte)string(VALUE), r.key[:]}
			w: fixture.Wiping
			parent := fixture.wiping_allocator(&w, needles[:])
			fail := Failing{parent, n, 0}
			backing := mem.Allocator{fail_alloc, &fail}
			batch, problem := run_receive(&r, backing, "desk" if i == 2 else "")
			if problem.err.kind == .None {
				testing.expect(t, complete && len(batch.records) == 1 && r.writes[.Accept] == 1)
				testing.expect(t, w.blocks != nil)
			} else {
				testing.expect(t, batch.records == nil && r.writes[.Accept] == 0)
				testing.expect(t, !strings.contains(problem.err.text, VALUE) && problem.err.cause == "")
			}
			fault.destroy(&problem.err)
			provider.destroy_batch(&batch)
			testing.expect(t, !w.failed && w.blocks == nil && r.link.stops == 1)
			testing.expect(t, !strings.contains(strings.to_string(r.output), VALUE))
			if i != 2 {
				testing.expect(t, strings.has_suffix(strings.to_string(r.output), ", which is not in your peer list.\n"))
			}
			if fail.count < n do break
		}
	}
}

@(test)
send_payload_is_wiped_and_allocation_failure_spends_the_send :: proc(t: ^testing.T) {
	a := context.allocator
	for n in 0..<3 {
		c: Conversation
		frames: [4]wire.Incoming
		init(&c, frames[:])
		defer cleanup(&c)
		send_frames(&c, &frames)
		items := [1]provider.Mutation{private_mutation()}
		c.items = items[:]
		needles := [2][]byte{transmute([]byte)string(VALUE), c.key[:]}
		w: fixture.Wiping
		parent := fixture.wiping_allocator(&w, needles[:])
		fail := Failing{parent, 1, 0}
		backing, scratch := parent, a
		switch n {
		case 1: backing = {fail_alloc, &fail}
		case 2:
			// The ticket and diagnostic allocations succeed, then the sort order allocation fails.
			fail.nth = 3
			scratch = {fail_alloc, &fail}
		}
		problem := run_send(&c, backing, scratch)
		if n == 0 {
			expect_problem(t, problem, 0, "")
			testing.expect(t, w.freed > 0 && c.writes[.Release] == 1)
		} else {
			expect_problem(t, problem, 16, UNCLEAR, .Bad_Response)
			testing.expect(t, c.writes[.Release] == 0)
		}
		testing.expect(t, c.commits == 1 && c.dones == 1 && c.link.stops == 1 && w.blocks == nil && !w.failed)
		testing.expect(t, !strings.contains(strings.to_string(c.output), VALUE))
	}
}

@(test)
approval_rereads_encrypted_state_and_never_exposes_its_error :: proc(t: ^testing.T) {
	a := context.allocator
	for i in 0..<6 {
		c: Conversation
		frames: [4]wire.Incoming
		init(&c, frames[:])
		defer cleanup(&c)
		send_frames(&c, &frames)
		items := [1]provider.Mutation{private_mutation()}
		c.items = items[:]
		state, replaced: secret.Secret
		make_state(t, &c, &state, c.ticket.sender)
		defer secret.destroy(&state)
		replacement_key := [32]byte{0 = 98}
		make_state(t, &c, &replaced, peers.public_id(&replacement_key))
		defer secret.destroy(&replaced)
		state_view := Private_View{text = secret.view(&state)}
		encoded: [44]byte
		raw, he := base64.encode_into_buf(encoded[:], c.key[:])
		if !testing.expect(t, he == nil) do return
		needles := [5][]byte{c.key[:], raw, state.data[:state.used], replaced.data[:replaced.used], transmute([]byte)string(VALUE)}
		w: fixture.Wiping
		backing := fixture.wiping_allocator(&w, needles[:])
		args := [1]provider.Option{{"to", "laptop", true}}
		s := provider.Settings{leaf = .Push, options = args[:], private = {&state_view, read_private}, backing = backing, stderr = c.stderr}
		set_config(t, &s, iroh.RELAY_KEY, "loopback")
		defer delete(s.config)
		p, problem := iroh.open_with(&s, wire.starter(&c.link), wire.SEND_ID, a)
		expect_problem(t, problem, 0, "")
		if !testing.expect(t, p.close != nil) do return
		c.view = {&state_view, read_private}
		code, text := 0, ""
		switch i {
		case 1, 2:
			code, text = 11, "\"laptop\" is no longer allowed. Nothing was sent."
			state_view.text = "" if i == 1 else secret.view(&replaced)
		case 3:
			code, text = 14, peers.INVALID_STATE
			state_view.text = "invalid"
		case 4:
			code, text = 14, peers.INVALID_STATE
			state_view.read_error = fault.fixed(1, VALUE)
		case 5:
			code, text = 1, "out of memory"
			state_view.read_error = fault.out_of_memory()
		}
		offer := provider.Offer{&c, invite, commit, done}
		expect_problem(t, p.exchange.send(p.data, &offer, a), code, text)
		p.close(p.data)
		testing.expect(t, c.link.starts == 1 && c.link.stops == 1 && state_view.calls == 2 && c.dones == 1)
		testing.expect_value(t, c.writes[.Release], int(code == 0))
		output := strings.to_string(c.output)
		testing.expect(t, !strings.contains(output, VALUE) && !strings.contains(output, string(raw)) &&
			!strings.contains(output, string(wire.SEND_ID[:])))
		testing.expect(t, !w.failed && w.blocks == nil)
	}
}
