package iroh

import "core:crypto"
import "core:fmt"
import "core:mem"

import "../app"
import "../fault"
import "../provider"
import "../secret"
import iroh_peers "peers"

Receive_Job :: struct {
	key: ^[32]byte,
	ticket: ^Ticket,
	sender_name: string,
	relay: Relay,
	timeout: i64,
	stderr: ^app.Output,
}

@(private)
RECEIVE_SETUP :: "The peer connection could not be prepared."
@(private)
UNREACHABLE_SENDER :: "The sender could not be reached. Check that its command is still waiting."
@(private)
REFUSED_RECEIVER :: "The sender refused this device or ticket."
@(private)
INCOMPLETE :: "The transfer was incomplete. Nothing was changed. Ask for a new ticket."
@(private)
INVALID_CONTENT :: "The sender's data is not valid. Nothing was changed."

run_receive :: proc(link: ^Link, job: ^Receive_Job, backing, _: mem.Allocator) -> (provider.Batch, provider.Fault) {
	defer link.stop(link.data)
	buffer: [FRAME_MAX]byte
	defer crypto.zero_explicit(&buffer, size_of(buffer))
	if end := read_hello(link, buffer[:]); end != .None {
		if end == .Closed do return {}, provider_fault(RECEIVE_SETUP)
		return {}, provider_fault(HELPER_MISMATCH)
	}
	connect_by := deadline_after(link, job.timeout)
	if end := write_start(link.data, link.write, job.key, job.relay, job.timeout, job.ticket, connect_by); end != .None {
		if end == .Timeout do return {}, provider_fault(UNREACHABLE_SENDER)
		return {}, provider_fault(RECEIVE_SETUP)
	}
	frame, end := read_frame(link.data, link.read, buffer[:], connect_by, {.Connected})
	switch end {
	case .Timeout: return {}, provider_fault(UNREACHABLE_SENDER)
	case .Closed: return {}, provider_fault(RECEIVE_SETUP)
	case .Protocol: return {}, provider_fault(HELPER_MISMATCH)
	case .None:
	}
	if frame.kind == .Failed {
		switch Helper_Failure(frame.body[0]) {
		case .Setup: return {}, provider_fault(RECEIVE_SETUP)
		case .Unreachable: return {}, provider_fault(UNREACHABLE_SENDER)
		case .Refused: return {}, provider_fault(REFUSED_RECEIVER, .Refused)
		case .Lost: return {}, provider_fault(INCOMPLETE)
		case .Protocol: return {}, provider_fault(HELPER_MISMATCH)
		}
	}
	sender, ok := decode_connected(frame.body)
	if !ok || crypto.compare_constant_time(sender[:], job.ticket.sender[:]) != 1 {
		return {}, provider_fault(UNREACHABLE_SENDER)
	}

	transfer_by := deadline_after(link, TRANSFER_TIME)
	first_by := min(transfer_by, deadline_after(link, FRAME_TIME))
	receiving_notice(job, sender)
	batch: provider.Batch
	secret.arena_init(&batch.arena, backing)
	published := false
	defer if !published do provider.destroy_batch(&batch)
	arena := secret.arena_allocator(&batch.arena)
	payload, problem := receive_payload(link, buffer[:], first_by, transfer_by, arena)
	if problem.err.kind != .None do return {}, problem
	batch.records, ok = decode_payload(payload, arena)
	if !ok do return {}, provider_fault(INVALID_CONTENT)
	// A final accept may confirm delivery even if the local pipe subsequently fails.
	if end = write_frame(link.data, link.write, .Accept, nil, min(transfer_by, deadline_after(link, FRAME_TIME))); end == .None {
		read_frame(link.data, link.read, buffer[:], deadline_after(link, 10 * SECOND), {.Done})
	}
	published = true
	return batch, {}
}

@(private)
receiving_notice :: proc(job: ^Receive_Job, sender: iroh_peers.Id) {
	line: [160]byte
	message: string
	if job.sender_name != "" {
		message = fmt.bprintf(line[:], "Receiving from \"%s\".\n", job.sender_name)
	} else {
		id := iroh_peers.id_text(sender)
		message = fmt.bprintf(line[:], "Receiving from %s, which is not in your peer list.\n", string(id[:]))
	}
	app.write_quiet(job.stderr, transmute([]byte)message)
}

// Receives into one exact-size arena buffer. The fixed header is assembled
// first because the helper may split it over several content frames.
@(private)
receive_payload :: proc(link: ^Link, buffer: []byte, first_by, transfer_by: i64, arena: mem.Allocator) -> ([]byte, provider.Fault) {
	header: [PAYLOAD_HEADER]byte
	defer crypto.zero_explicit(&header, size_of(header))
	payload: []byte
	used := 0
	by := first_by
	for {
		frame, end := read_frame(link.data, link.read, buffer, by, {.Content, .End})
		if end == .Protocol do return nil, provider_fault(INVALID_CONTENT)
		if end != .None do return nil, provider_fault(INCOMPLETE)
		if frame.kind == .Failed {
			if frame.body[0] == byte(Helper_Failure.Protocol) do return nil, provider_fault(INVALID_CONTENT)
			if used == 0 && frame.body[0] == byte(Helper_Failure.Refused) do return nil, provider_fault(REFUSED_RECEIVER, .Refused)
			return nil, provider_fault(INCOMPLETE)
		}
		if frame.kind == .End {
			if payload == nil || used != len(payload) do return nil, provider_fault(INCOMPLETE)
			return payload, {}
		}
		rest := frame.body
		if payload == nil {
			n := copy(header[used:], rest)
			used += n
			rest = rest[n:]
			if used == len(header) {
				size, ok := payload_size(header[:])
				if !ok do return nil, provider_fault(INVALID_CONTENT)
				ae: mem.Allocator_Error
				payload, ae = make([]byte, size, arena)
				if ae != nil do return nil, {err = fault.out_of_memory(), class = .Rejected}
				copy(payload, header[:])
			}
		}
		if len(rest) > 0 {
			if len(rest) > len(payload) - used do return nil, provider_fault(INVALID_CONTENT)
			used += copy(payload[used:], rest)
		}
		by = min(transfer_by, deadline_after(link, FRAME_TIME))
	}
}
