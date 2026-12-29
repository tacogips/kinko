package main

import "core:os"
import "core:strings"

import "../../src/fault"
import "../../src/iroh"
import peers "../../src/iroh/peers"
import "../../src/peer"
import "../../src/storage"
import wire "../../tests/fixture/iroh_link"

READY := [9]byte{0, 1, 4, 192, 0, 2, 1, 0xac, 0x1c}

next_frame :: proc(data: rawptr, by: i64) -> wire.Incoming {
	t := (^Trace)(data)
	switch t.read_phase {
	case .Hello:
		t.read_phase = .Ready
		probe_lock(t, false)
		return {kind = .Hello, body = wire.HELLO[:]}
	case .Ready:
		t.read_phase = .Transfer
		return {kind = .Ready, body = READY[:]}
	case .Transfer:
	}
	if t.pending_answer && !compare_answer(t) do return {end = .Closed}
	for t.index + 1 < len(t.rows) {
		t.index += 1
		s := t.rows[t.index]
		hits.steps[s.op] = true
		#partial switch s.op {
		case .Answer:
			if t.queued != s.input || t.queued.device == .None || t.queued.device == .C {
				report(t, "answer did not name a queued connection", .Infrastructure)
				return {end = .Closed}
			}
			t.pending_answer, t.queued = true, {}
			t.refusals, t.content, t.ends = 0, 0, 0
			send_id := t.send_id
			if s.input.send == 0 do send_id[0] ~= 1
			t.peer_body = wire.peer_bytes(u32(t.connection), t.devices[s.input.device], send_id)
			return {kind = .Peer, body = t.peer_body[:]}
		case .Confirm, .Lost, .Timeout:
			t.queued = {}
			if !compare_step(t) do return {end = .Closed}
			#partial switch s.op {
			case .Confirm: return {kind = .Done}
			case .Timeout: return {at = by}
			case .Lost:
				t.lost_by_read = true
				return {end = .Closed}
			case: unreachable()
			}
		case:
			if !act(t, s) do return {end = .Closed}
		}
	}
	t.exhausted = true
	return {end = .Closed}
}

sent_frame :: proc(data: rawptr, kind: iroh.Frame_Kind, body: []byte, _: i64) -> iroh.Link_End {
	t := (^Trace)(data)
	if t.failure != .Match do return .Closed
	if kind == .Serve {
		if t.read_phase != .Ready || len(body) != 38 || string(body[32:]) != "\x01\x00\xc0\x27\x09\x00" {
			report(t, "serve frame differed")
			return .Closed
		}
		key := (^[32]byte)(raw_data(body))
		if !peers.key_present(key) || peers.public_id(key) != t.sender {
			report(t, "serve used the wrong device key")
			return .Closed
		}
		return .None
	}
	if !t.pending_answer {
		report(t, "unexpected outbound frame")
		return .Closed
	}
	s := t.rows[t.index]
	#partial switch kind {
	case .Refuse, .Release:
		if kind == .Release do t.releases += 1
		if kind == .Refuse do t.refusals += 1
		want_release := s.reply == .Release
		want_refuse := s.reply == .Refuse
		if (kind == .Release && !want_release) || (kind == .Refuse && !want_refuse) ||
		   string(body) != string(t.peer_body[:4]) {
			report(t, "answer frame differed")
			return .Closed
		}
		if want_refuse && !probe_lock(t, s.busy) do return .Closed
	case .Send_Content:
		if s.reply != .Release || t.releases != 1 || t.content != 0 || t.ends != 0 || string(body) != PAYLOAD {
			report(t, "released payload differed")
			return .Closed
		}
		if !probe_lock(t, true) do return .Closed
		t.content += 1
		if t.fail_first && t.rows[len(t.rows)-1].op == .Lost {
			t.failed_first = true
			return .Closed
		}
	case .Send_End:
		if s.reply != .Release || t.content != 1 || t.ends != 0 || !probe_lock(t, false) {
			report(t, "end frame or lock state differed")
			return .Closed
		}
		t.ends += 1
	case:
		report(t, "unexpected outbound frame")
		return .Closed
	}
	return .None
}

act :: proc(t: ^Trace, s: Step) -> bool {
	#partial switch s.op {
	case .Arrive:
		if t.queued.device != .None || (s.input.device != .A && s.input.device != .B) {
			return report(t, "invalid queued arrival", .Infrastructure)
		}
		t.connection += 1
		t.pending_changes = {}
		t.queued = s.input
		hits.leave_arrive |= t.rows[t.index - 1].op == .Leave
	case .Leave:
		if t.queued != s.input || t.queued.device == .None {
			return report(t, "leave did not name a queued connection", .Infrastructure)
		}
		t.queued = {}
	case .Edit:
		if !probe_lock(t, false) || !save_value(t, !t.drift) do return false
		t.drift = !t.drift
		if t.queued.device != .None do t.pending_changes += {.Edit}
	case .Revoke:
		if !probe_lock(t, false) || !check(t, peer.revoke(&t.host, NAME), "revoke peer") do return false
		t.named = .None
		if t.queued.device != .None do t.pending_changes += {.Revoke}
	case .Allow:
		if (s.input.device != .A && s.input.device != .C) || t.named != .None {
			return report(t, "invalid relisting step", .Infrastructure)
		}
		if !probe_lock(t, false) || !allow(t, s.input.device) do return false
		t.named = s.input.device
		if t.queued.device != .None {
			t.pending_changes += {.Allow_A} if t.named == .A else {.Allow_C}
		}
	case .Block:
		if !probe_lock(t, false) ||
		   !check(t, storage.acquire_mutation_lock(&t.editor, t.dir, &t.other_lock, t.a), "hold competing lock") {
			return false
		}
	case .Free:
		if !t.other_lock.held do return report(t, "no competing lock to release", .Infrastructure)
		storage.release_lock(&t.other_lock)
	case:
		return report(t, "unexpected model step while reading", .Infrastructure)
	}
	return compare_step(t)
}

compare_step :: proc(t: ^Trace) -> bool {
	s := t.rows[t.index]
	return (s.releases == t.releases && s.queued == t.queued && s.named == t.named &&
		s.drift == t.drift && s.busy == t.other_lock.held && probe_lock(t, s.busy)) ||
		report(t, "release count, queued connection, permission, value or lock differed")
}

probe_lock :: proc(t: ^Trace, held: bool) -> bool {
	_, err := os.lstat(t.lock_path, t.a)
	return (err == nil) == held || report(t, "mutation lock differed")
}

compare_answer :: proc(t: ^Trace) -> bool {
	s := t.rows[t.index]
	valid := false
	switch s.reply {
	case .Refuse:
		valid = t.refusals == 1 && t.content == 0 && t.ends == 0
		hits.refused_stranger |= s.input.device == .B
		hits.refused_old |= s.input.device == .A && s.input.send == 0
	case .Release:
		valid = t.refusals == 0 && t.content == 1 && t.ends == int(!t.failed_first)
	case .Stop:
		valid = t.refusals == 0 && t.content == 0 && t.ends == 0
		hits.busy |= s.busy
		hits.changed |= !s.busy && s.named == .A && s.drift
		hits.revoked |= !s.busy && s.named == .None
		hits.relisted |= !s.busy && s.named == .C
	case .None:
	}
	if !valid do return report(t, "missing or extra answer or content frame")
	hits.answers[s.reply] = true
	hits.pending_edit |= .Edit in t.pending_changes
	hits.pending_revoke |= .Revoke in t.pending_changes
	hits.pending_allow_a |= .Allow_A in t.pending_changes
	hits.pending_allow_c |= .Allow_C in t.pending_changes
	t.pending_answer = false
	return compare_step(t)
}

finish_write_loss :: proc(t: ^Trace) -> bool {
	for t.index + 1 < len(t.rows) {
		t.index += 1
		s := t.rows[t.index]
		hits.steps[s.op] = true
		if s.op == .Lost do return compare_step(t)
		if !act(t, s) do return false
	}
	return report(t, "lost write did not reach the model's loss step")
}

compare_output :: proc(t: ^Trace, s: Step, err: fault.Error) {
	ticket, ticket_err := iroh.encode_ticket(&t.contact, t.a)
	if !check(t, ticket_err, "encode reference ticket") do return
	line := "delivered=true\n" if s.result == .Delivered else ""
	want, ae := strings.concatenate({PREVIEW, "ticket=", ticket, "\n", line}, t.a)
	if ae != nil {
		report(t, "allocate reference output", .Infrastructure)
		return
	}
	stdout, stderr := strings.to_string(t.output), strings.to_string(t.diagnostic)
	if stdout != want || strings.contains(stderr, ticket) || strings.contains(stderr, VALUE) ||
	   strings.contains(stderr, CHANGED) || strings.contains(stderr, PASSWORD) {
		report(t, "command output differed")
		return
	}
	if s.result == .Pending do return
	code := 16
	message := ""
	switch s.result {
	case .Delivered: code = 0
	case .Unclear:
		message = "The connection ended before \"laptop\" confirmed. It may have the secrets. Start a new send to try again."
	case .Nothing:
		#partial switch s.op {
		case .Timeout: message = "\"laptop\" did not connect in time. Nothing was sent."
		case .Lost: message = "The peer connection could not be prepared. Nothing was sent."
		case .Answer:
			if s.busy {
				code, message = 12, "The vault is busy. Nothing was sent."
			} else if s.named != .A {
				code, message = 11, "\"laptop\" is no longer allowed. Nothing was sent."
			} else {
				code, message = 11, "The selected secrets changed while waiting. Nothing was sent."
			}
		case:
			report(t, "unexpected unsent result", .Infrastructure)
			return
		}
	case .Pending: unreachable()
	}
	if fault.exit_status(err) != code || err.text != message || err.cause != "" {
		report(t, "command exit status or error text differed")
		return
	}
	hits.results[s.result] = true
	hits.lost_read |= t.lost_by_read && s.result == .Unclear
	hits.lost_write |= t.failed_first
}
