package main

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import coverage "../coverage"
import "../../src/fault"
import "../../src/provider"
import "../../src/storage"
import engine "../../tests/fixture/sync_engine"

Coverage :: struct {
	init, start, edit, password, allow, revoke, ask, first, finish, crash: bool,
	release, spent, no_lock, access, revoked, changed: bool,
	not_started, unclear, delivered: bool,
	ask_held, ask_started, edit_off, edit_waiting, edit_started, edit_closing: bool,
}

hits: Coverage

Send_Trace :: struct {
	t: ^engine.Exchange_Trace,
	terminal, truncated, crashed, crash_lock: bool,
	items: []provider.Mutation,
	values: [3]int,
}

main :: proc() {
	if len(os.args) < 2 do os.exit(2)
	for path in os.args[1:] {
		result := engine.trace_run(path, outside_send)
		if result != .Match do os.exit(int(result))
		hits.init = true
		free_all(context.temp_allocator)
	}
	if !coverage.check({
		{"init", hits.init}, {"start", hits.start}, {"edit", hits.edit},
		{"password", hits.password}, {"allow", hits.allow}, {"revoke", hits.revoke},
		{"ask", hits.ask}, {"first", hits.first}, {"finish", hits.finish}, {"crash", hits.crash},
		{"release", hits.release}, {"spent", hits.spent}, {"no_lock", hits.no_lock},
		{"access", hits.access}, {"revoked", hits.revoked}, {"changed", hits.changed},
		{"not_started", hits.not_started}, {"unclear", hits.unclear}, {"delivered", hits.delivered},
		{"ask_held", hits.ask_held}, {"ask_started", hits.ask_started},
		{"edit_off", hits.edit_off}, {"edit_waiting", hits.edit_waiting},
		{"edit_started", hits.edit_started}, {"edit_closing", hits.edit_closing},
	}) {
		os.exit(2)
	}
	fmt.printf("Replayed %d send traces\n", len(os.args) - 1)
}

outside_send :: proc(t: ^engine.Exchange_Trace) -> bool {
	switch row := engine.trace_row(t); row.op {
	case "start": return start_send(t)
	case "edit", "password", "allow", "revoke": return send_edit(t, "off")
	}
	return engine.trace_error(t, "unexpected step outside send")
}

send_edit :: proc(t: ^engine.Exchange_Trace, stage: string) -> bool {
	switch engine.trace_row(t).op {
	case "edit":
		hits.edit = true
		switch stage {
		case "off": hits.edit_off = true
		case "waiting": hits.edit_waiting = true
		case "started": hits.edit_started = true
		case "closing": hits.edit_closing = true
		}
	case "password": hits.password = true
	case "allow": hits.allow = true
	case "revoke": hits.revoke = true
	}
	return engine.trace_edit(t)
}

start_send :: proc(t: ^engine.Exchange_Trace) -> bool {
	x := Send_Trace{t = t}
	t.fake.data, t.fake.sending = &x, send_steps
	defer t.fake.data = nil
	err := engine.trace_call(t, .Push)
	defer fault.destroy(&err)
	if t.failure != .Match do return false
	if x.truncated do return true
	if !x.terminal do return engine.trace_error(t, "command ended before the next send step")
	if x.crash_lock && !engine.trace_crash_lock(t) do return false
	if !x.crashed {
		stdout := strings.to_string(t.stdout)
		told := engine.trace_row(t).told
		delivered := strings.has_suffix(stdout, "delivered=true\n")
		if !strings.contains(stdout, "ticket="+engine.TICKET+"\n") ||
		   delivered != (told == "Sent_Delivered") {
			return engine.trace_error(t, "send output differed")
		}
		switch told {
		case "Sent_Delivered":
			if err.kind != .None do return engine.trace_error(t, "delivery returned an error")
			hits.delivered = true
		case "Sent_Unclear":
			expected := "The result of the transfer is unknown. The other device may have the secrets."
			if engine.trace_row(t).reported == "Sent_Unclear" do expected = "fixture confirmation lost"
			if err.code != 16 || err.text != expected do return engine.trace_error(t, "unclear result differed")
			hits.unclear = true
		case "Sent_Not_Started":
			expected := "The transfer failed. Nothing was sent."
			if engine.trace_row(t).reported == "Sent_Not_Started" do expected = "fixture transfer rejected"
			if err.code != 16 || err.text != expected do return engine.trace_error(t, "unsent result differed")
			hits.not_started = true
		case: return engine.trace_error(t, "unknown send result", true)
		}
	}
	return engine.trace_compare(t)
}

send_steps :: proc(data: rawptr, offer: ^provider.Offer, _: mem.Allocator) -> provider.Fault {
	x := cast(^Send_Trace)data
	t := x.t
	t.stale = false
	if !engine.trace_compare(t) do return {engine.TRACE_END, .Rejected, 0}
	stdout := strings.to_string(t.stdout)
	entries := 0
	local := engine.trace_row(t).vault
	for value, i in local[:2] {
		if value == 0 do continue
		entries += 1
		if !strings.contains(stdout, fmt.tprintf("send shared / %s\n", engine.KEYS[i])) {
			engine.trace_error(t, "send preview omitted a selected item")
			return {engine.TRACE_END, .Rejected, 0}
		}
	}
	if strings.contains(stdout, fmt.tprintf(" / %s", engine.KEYS[2])) ||
	   !strings.has_suffix(stdout, fmt.tprintf("entries=%d\nticket=%s\n", entries, engine.TICKET)) {
		engine.trace_error(t, "send preview or ticket differed")
		return {engine.TRACE_END, .Rejected, 0}
	}
	hits.start = true
	for engine.trace_more(t) {
		t.index += 1
		row := engine.trace_row(t)
		stage := engine.trace_previous(t).stage
		switch row.op {
		case "edit", "password", "allow", "revoke":
			if !send_edit(t, stage) do return {engine.TRACE_END, .Rejected, 0}
			continue
		case "ask":
			if !ask(x, offer, row) do return {engine.TRACE_END, .Rejected, 0}
			hits.ask = true
		case "first":
			if !engine.trace_probe_lock(t, true) do return {engine.TRACE_END, .Rejected, 0}
			if !matches_items(x.items, x.values) {
				engine.trace_error(t, "released items changed before done")
				return {engine.TRACE_END, .Bad_Response, 0}
			}
			offer.done(offer.data)
			x.items = nil
			hits.first = true
		case "finish":
			x.terminal = true
			hits.finish = true
			switch row.reported {
			case "Sent_Delivered": return {}
			case "Sent_Unclear": return {fault.fixed(16, "fixture confirmation lost"), .Timeout, 0}
			case "Sent_Not_Started": return {fault.fixed(16, "fixture transfer rejected"), .Rejected, 0}
			case: engine.trace_error(t, "unknown provider report", true)
			}
			return {engine.TRACE_END, .Rejected, 0}
		case "crash":
			x.terminal, x.crashed, x.crash_lock = true, true, row.before_locked
			hits.crash = true
			return {engine.TRACE_END, .Rejected, 0}
		case:
			engine.trace_error(t, "unexpected step inside send")
			return {engine.TRACE_END, .Rejected, 0}
		}
		if !engine.trace_compare(t) do return {engine.TRACE_END, .Rejected, 0}
	}
	x.truncated = true
	return {engine.TRACE_END, .Rejected, 0}
}

ask :: proc(x: ^Send_Trace, offer: ^provider.Offer, row: engine.Trace_Step) -> bool {
	t := x.t
	other: storage.Lock
	defer storage.release_lock(&other)
	if !row.free {
		if !engine.trace_ok(t, storage.acquire_mutation_lock(&t.editor, t.dir, &other, t.a), "hold competing lock") do return false
	}
	t.stale = false
	items := x.items // A second commit must leave the first borrowed view alone.
	got, err := offer.commit(offer.data, {&t.fake, engine.approve_exchange}, &items)
	defer fault.destroy(&err)
	expected: provider.Vault_Check
	code: int
	switch row.answer {
	case "Answer_Release": expected = .Same; hits.release = true
	case "Answer_Spent": expected, code = .Failed, 16; hits.spent = true
	case "Answer_No_Lock": expected, code = .Failed, 12; hits.no_lock = true
	case "Answer_Other_Access": expected, code = .Failed, 10; hits.access = true
	case "Answer_Revoked": expected = .Revoked; hits.revoked = true
	case "Answer_Changed": expected, code = .Changed, 11; hits.changed = true
	case: return engine.trace_error(t, "unknown commit answer", true)
	}
	if got != expected || fault.exit_status(err) != code {
		return engine.trace_error(t, fmt.tprintf("commit expected %s/%d, got %v/%d", row.answer, code, got, err.code))
	}
	if got == .Same {
		if !matches_items(items, row.content) do return engine.trace_error(t, "released items differed from the model")
		x.items, x.values = items, row.content
	} else if row.answer == "Answer_Spent" {
		if raw_data(items) != raw_data(x.items) || len(items) != len(x.items) {
			return engine.trace_error(t, "second commit altered the borrowed view")
		}
		switch engine.trace_previous(t).stage {
		case "held": hits.ask_held = true
		case "started": hits.ask_started = true
		}
	} else if len(items) != 0 {
		return engine.trace_error(t, "refused commit published items")
	}
	return true
}

matches_items :: proc(items: []provider.Mutation, values: [3]int) -> bool {
	seen: [3]int
	for item in items {
		entry := -1
		for key, i in engine.KEYS {
			if key == item.identity.key do entry = i
		}
		if entry < 0 || seen[entry] != 0 || item != engine.exchange_record(entry, values[entry]) do return false
		seen[entry] = engine.value_number(item.value)
	}
	return seen == values
}
