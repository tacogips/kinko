package iroh

import "core:crypto"
import "core:fmt"
import "core:mem"

import "../app"
import "../fault"
import "../gostd"
import "../provider"
import "../secret"
import iroh_kernel "kernel"
import iroh_peers "peers"

Send_Job :: struct {
	key: ^[32]byte,
	peer: iroh_peers.Peer,
	send_id: [32]byte,
	relay: Relay,
	timeout: i64,
	stderr: ^app.Output,
}

@(private)
SEND_SETUP :: "The peer connection could not be prepared. Nothing was sent."

run_send :: proc(link: ^Link, job: ^Send_Job, offer: ^provider.Offer, backing, a: mem.Allocator) -> provider.Fault {
	defer link.stop(link.data)
	lock_returned := false
	defer if !lock_returned do offer.done(offer.data)
	buffer: [FRAME_MAX]byte
	defer crypto.zero_explicit(&buffer, size_of(buffer))
	if end := read_hello(link, buffer[:]); end != .None {
		if end == .Closed do return provider_fault(SEND_SETUP)
		return provider_fault(HELPER_MISMATCH)
	}

	ready_by := deadline_after(link, 20 * SECOND)
	if end := write_start(link.data, link.write, job.key, job.relay, job.timeout, nil, ready_by); end != .None {
		return provider_fault(SEND_SETUP)
	}
	ready, ready_end := read_frame(link.data, link.read, buffer[:], ready_by, {.Ready})
	if ready_end == .Protocol do return provider_fault(HELPER_MISMATCH)
	if ready_end != .None || ready.kind == .Failed do return provider_fault(SEND_SETUP)
	if err := invite(offer, job, ready.body, a); err.kind != .None do return {err = err, class = .Rejected}
	wait_by := deadline_after(link, job.timeout)
	duration: [32]byte
	line: [192]byte
	wait := gostd.format_duration(job.timeout, duration[:])
	notice := fmt.bprintf(line[:], "Waiting up to %s for \"%s\". Press Ctrl-C to cancel.\n", wait, job.peer.name)
	app.write_quiet(job.stderr, transmute([]byte)notice)

	phase := iroh_kernel.Phase.Waiting
	refused := false
	approval := Approval{job.peer, backing}
	unclear: fault.Error
	defer fault.destroy(&unclear)
	for {
		frame, end := read_frame(link.data, link.read, buffer[:], wait_by, {.Peer})
		if end != .None || frame.kind == .Failed do return wait_fault(end, job.peer.name, a)
		connection, id, send_id, ok := decode_peer(frame.body)
		if !ok do return provider_fault(SEND_SETUP)
		same_device := crypto.compare_constant_time(id[:], job.peer.id[:]) == 1
		same_send := crypto.compare_constant_time(send_id[:], job.send_id[:]) == 1
		look := iroh_kernel.look_at(phase, same_device, same_send)
		vault := provider.Vault_Check.Failed
		err: fault.Error
		items: []provider.Mutation
		if look == .Ask {
			// Reserve the diagnostic before committing. The payload may fail to allocate.
			unclear = provider.message(16, {
				"The connection ended before \"", job.peer.name,
				"\" confirmed. It may have the secrets. Start a new send to try again.",
			}, a)
			if unclear.kind == .Out_Of_Memory do return {err = fault.out_of_memory(), class = .Rejected}
			vault, err = offer.commit(offer.data, {&approval, approve_peer}, &items)
		}
		decision := iroh_kernel.judge(phase, look, iroh_kernel.Vault(vault))
		phase = iroh_kernel.phase_after(phase, decision)
		switch decision {
		case .Refuse:
			end = write_answer(link.data, link.write, .Refuse, connection, wait_by)
			if end != .None do return wait_fault(end, job.peer.name, a)
			if !refused {
				app.write_quiet(job.stderr, transmute([]byte)string("Refused a connection that is not for this send.\n"))
				refused = true
			}
		case .Stop:
			if vault == .Revoked {
				fault.destroy(&err)
				err = provider.message(11, {"\"", job.peer.name, "\" is no longer allowed. Nothing was sent."}, a)
			} else if err.kind == .None {
				err = fault.fixed(16, SEND_SETUP)
			}
			return {err = err, class = .Rejected}
		case .Release:
			transfer_by := deadline_after(link, TRANSFER_TIME)
			notice = fmt.bprintf(line[:], "Sending to \"%s\". This send cannot be used again.\n", job.peer.name)
			app.write_quiet(job.stderr, transmute([]byte)notice)
			transfer := send_payload(link, offer, connection, items, buffer[:], transfer_by, &lock_returned, backing, a)
			switch iroh_kernel.ending_of(phase, transfer == .Confirmed) {
			case .Delivered: return {}
			case .Nothing_Sent: return provider_fault(SEND_SETUP)
			case .Unclear:
				problem := provider.Fault{err = unclear, class = .Bad_Response}
				unclear = {}
				return problem
			}
		}
	}
}

@(private)
invite :: proc(offer: ^provider.Offer, job: ^Send_Job, ready: []byte, a: mem.Allocator) -> fault.Error {
	ticket, ok := decode_ready(ready, job.relay.mode == .Loopback)
	if !ok || (ticket.relay != "" && (job.relay.mode == .None || job.relay.mode == .Loopback)) {
		return fault.fixed(16, HELPER_MISMATCH)
	}
	ticket.sender = iroh_peers.public_id(job.key)
	ticket.send_id = job.send_id
	text, err := encode_ticket(&ticket, a)
	if err.kind != .None do return err
	defer delete(text, a)
	return offer.invite(offer.data, text)
}

@(private)
wait_fault :: proc(end: Frame_End, name: string, a: mem.Allocator) -> provider.Fault {
	if end == .Timeout {
		return {err = provider.message(16, {"\"", name, "\" did not connect in time. Nothing was sent."}, a), class = .Rejected}
	}
	return provider_fault(SEND_SETUP)
}

@(private)
Transfer_End :: enum { Interrupted, Unconfirmed, Confirmed }

@(private)
send_payload :: proc(link: ^Link, offer: ^provider.Offer, connection: u32, items: []provider.Mutation,
                    buffer: []byte, transfer_by: i64, lock_returned: ^bool, backing, a: mem.Allocator) -> Transfer_End {
	payload: secret.Secret
	secret.init(&payload, backing)
	defer secret.destroy(&payload)
	if err := encode_payload(items, &payload, a); err.kind != .None {
		fault.destroy(&err)
		return .Interrupted
	}
	if end := write_answer(link.data, link.write, .Release, connection, min(transfer_by, deadline_after(link, FRAME_TIME))); end != .None {
		return .Interrupted
	}
	bytes := payload.data[:payload.used]
	first := min(len(bytes), FRAME_MAX)
	end := write_frame(link.data, link.write, .Send_Content, bytes[:first], min(transfer_by, deadline_after(link, FRAME_TIME)))
	offer.done(offer.data)
	lock_returned^ = true
	if end != .None do return .Interrupted
	for at := first; at < len(bytes); {
		n := min(len(bytes) - at, FRAME_MAX)
		end = write_frame(link.data, link.write, .Send_Content, bytes[at:at+n], min(transfer_by, deadline_after(link, FRAME_TIME)))
		if end != .None do return .Interrupted
		at += n
	}
	if end = write_frame(link.data, link.write, .Send_End, nil, min(transfer_by, deadline_after(link, FRAME_TIME))); end != .None {
		return .Interrupted
	}
	secret.destroy(&payload)
	frame, read_end := read_frame(link.data, link.read, buffer, min(transfer_by, deadline_after(link, 60 * SECOND)), {.Done})
	return .Confirmed if read_end == .None && frame.kind == .Done else .Unconfirmed
}
