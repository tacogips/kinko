package main

import "core:fmt"
import "core:os"
import "core:strings"
import coverage "../coverage"
import "../../src/fault"
import "../../src/provider"
import "../../src/storage"
import "../../src/sync"
import "../../src/sync/run/durable"
import engine "../../tests/fixture/sync_engine"

Coverage :: struct {
	init, start, edit, password, arrive, lose, plan, save, crash: bool,
	none, lost, refused, empty, conflict, shown, same, saved, unsaved, crashed: bool,
	edit_off, edit_waiting, edit_arrived: bool,
}

hits: Coverage
HINT :: "The send is used up. Ask for a new ticket to pull again.\n"

Receive_Trace :: struct {
	t: ^engine.Exchange_Trace,
	terminal, truncated, crashed, crash_lock, fail_save: bool,
	records: [3]provider.Mutation,
	incoming, local: [3]int,
	policy: sync.Conflict_Policy,
	rename_calls: int,
}

main :: proc() {
	if len(os.args) < 2 do os.exit(2)
	for path in os.args[1:] {
		result := engine.trace_run(path, outside_receive)
		if result != .Match do os.exit(int(result))
		hits.init = true
		free_all(context.temp_allocator)
	}
	if !coverage.check({
		{"init", hits.init}, {"start", hits.start}, {"edit", hits.edit}, {"password", hits.password},
		{"arrive", hits.arrive}, {"lose", hits.lose}, {"plan", hits.plan}, {"save", hits.save}, {"crash", hits.crash},
		{"none", hits.none}, {"lost", hits.lost}, {"refused", hits.refused}, {"empty", hits.empty},
		{"conflict", hits.conflict}, {"shown", hits.shown}, {"same", hits.same},
		{"saved", hits.saved}, {"unsaved", hits.unsaved}, {"crashed", hits.crashed},
		{"edit_off", hits.edit_off}, {"edit_waiting", hits.edit_waiting}, {"edit_arrived", hits.edit_arrived},
	}) {
		os.exit(2)
	}
	fmt.printf("Replayed %d receive traces\n", len(os.args) - 1)
}

outside_receive :: proc(t: ^engine.Exchange_Trace) -> bool {
	switch row := engine.trace_row(t); row.op {
	case "start": return start_receive(t, row)
	case "edit", "password": return receive_edit(t, "off")
	}
	return engine.trace_error(t, "unexpected step outside receive")
}

receive_edit :: proc(t: ^engine.Exchange_Trace, stage: string) -> bool {
	if engine.trace_row(t).op == "password" {
		hits.password = true
	} else {
		hits.edit = true
		switch stage {
		case "off": hits.edit_off = true
		case "waiting": hits.edit_waiting = true
		case "arrived": hits.edit_arrived = true
		}
	}
	return engine.trace_edit(t)
}

start_receive :: proc(t: ^engine.Exchange_Trace, row: engine.Trace_Step) -> bool {
	policy: sync.Conflict_Policy
	switch row.rule {
	case "Fail": policy = .Fail
	case "Remote": policy = .Remote
	case "Skip": policy = .Skip
	case: return engine.trace_error(t, "unknown receive policy", true)
	}
	x := Receive_Trace{t = t, policy = policy}
	t.fake.data, t.fake.receiving = &x, receive_steps
	defer {
		t.fake.data, t.fake.records, t.host.hook = nil, nil, {}
	}
	t.fake.records = nil
	t.host.hook = {&x, before_save}
	t.sys.data, t.sys.fault = &x, inject_save_failure
	err := engine.trace_call(t, .Pull, policy, row.dry)
	defer fault.destroy(&err)
	t.sys.data, t.sys.fault = nil, nil
	if t.failure != .Match do return false
	if x.truncated do return true
	if !x.terminal do return engine.trace_error(t, "command ended before the next receive step")
	if x.crash_lock && !engine.trace_crash_lock(t) do return false
	if x.crashed {
		hits.crashed = true
	} else if !check_end(&x, err) {
		return false
	}
	return engine.trace_compare(t)
}

check_end :: proc(x: ^Receive_Trace, err: fault.Error) -> bool {
	t := x.t
	code, output, hint, renames := 0, false, true, 0
	text := ""
	switch engine.trace_row(t).ended {
	case "Ended_Lost": code, text, hint = 16, "fixture receive lost", false; hits.lost = true
	case "Ended_Refused":
		code, text = 10, "The vault password or identity changed while waiting. Nothing was changed."
		hits.refused = true
	case "Ended_Empty":
		code, text = 11, "None of the received secrets is selected. Nothing was changed."
		hits.empty = true
	case "Ended_Conflict": code, text, output = 15, "Synchronization has unresolved conflicts.", true; hits.conflict = true
	case "Ended_Shown": output = true; hits.shown = true
	case "Ended_Same": output, hint = true, false; hits.same = true
	case "Ended_Saved": output, hint, renames = true, false, 1; hits.saved = true
	case "Ended_Unsaved": code, text, renames = 13, "Could not save the synchronized vault.", 1; hits.unsaved = true
	case: return engine.trace_error(t, "unexpected modeled receive outcome", true)
	}
	if fault.exit_status(err) != code || err.text != text {
		return engine.trace_error(t, fmt.tprintf("receive result expected %d/%s, got %d/%s", code, text, err.code, err.text))
	}
	stdout := strings.to_string(t.stdout)
	if (stdout != "") != output || strings.contains(strings.to_string(t.stderr), HINT) != hint || x.rename_calls != renames {
		return engine.trace_error(t, "receive output, hint or vault writes differed")
	}
	if output {
		created, updated, adopted, conflicts := 0, 0, 0, 0
		for there, i in x.incoming[:2] {
			if there == 0 do continue
			here := x.local[i]
			switch {
			case here == 0: created += 1
			case here == there: adopted += 1
			case x.policy == .Remote: updated += 1
			case x.policy == .Fail: conflicts += 1
			}
		}
		summary := fmt.tprintf("created=%d updated=%d deleted=0 adopted=%d unchanged=0 conflicts=%d partial=false\n",
			created, updated, adopted, conflicts)
		if !strings.has_suffix(stdout, summary) || strings.contains(stdout, fmt.tprintf(" / %s", engine.KEYS[2])) {
			return engine.trace_error(t, "receive summary differed")
		}
	}
	return true
}

receive_steps :: proc(data: rawptr) -> provider.Fault {
	x := cast(^Receive_Trace)data
	t := x.t
	t.stale = false
	if !engine.trace_compare(t) do return {engine.TRACE_END, .Rejected, 0}
	hits.start, hits.none = true, true
	for engine.trace_more(t) {
		t.index += 1
		row := engine.trace_row(t)
		switch row.op {
		case "edit", "password":
			if !receive_edit(t, engine.trace_previous(t).stage) do return {engine.TRACE_END, .Rejected, 0}
			continue
		case "arrive":
			x.incoming = row.batch
			n := 0
			for value, i in row.batch {
				if value < 0 || value > 2 {
					engine.trace_error(t, "invalid batch value", true)
					return {engine.TRACE_END, .Rejected, 0}
				}
				if value == 0 do continue
				x.records[n] = engine.exchange_record(i, value)
				n += 1
			}
			if n == 0 {
				engine.trace_error(t, "empty modeled batch", true)
				return {engine.TRACE_END, .Rejected, 0}
			}
			t.fake.records = x.records[:n]
			hits.arrive = true
		case "lose":
			x.terminal, hits.lose = true, true
			return {fault.fixed(16, "fixture receive lost"), .Transient, 0}
		case "crash":
			x.terminal, x.crashed, hits.crash = true, true, true
			return {engine.TRACE_END, .Rejected, 0}
		case "plan":
			x.local = engine.trace_previous(t).vault
			x.terminal = row.stage != "ready"
			hits.plan = true
			return {}
		case:
			engine.trace_error(t, "unexpected step inside receive")
			return {engine.TRACE_END, .Rejected, 0}
		}
		if !engine.trace_compare(t) do return {engine.TRACE_END, .Rejected, 0}
	}
	x.truncated = true
	return {engine.TRACE_END, .Rejected, 0}
}

before_save :: proc(data: rawptr, step: durable.Do) -> bool {
	x := cast(^Receive_Trace)data
	t := x.t
	if step != .Save_Vault do return true
	if x.terminal || engine.trace_row(t).stage != "ready" {
		return engine.trace_error(t, "command tried to save outside the modeled write")
	}
	if !engine.trace_compare(t) || !engine.trace_probe_lock(t, true) do return false
	if !engine.trace_more(t) {
		x.truncated = true
		return false
	}
	t.index += 1
	switch row := engine.trace_row(t); row.op {
	case "save": x.terminal, x.fail_save, hits.save = true, !row.saved, true; return true
	case "crash": x.terminal, x.crashed, x.crash_lock, hits.crash = true, true, true, true; return false
	}
	return engine.trace_error(t, "unexpected step while vault was locked")
}

inject_save_failure :: proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
	x := cast(^Receive_Trace)data
	if step == .Rename && strings.has_suffix(path, storage.VAULT_FILE) {
		x.rename_calls += 1
		if x.fail_save do return 5
	}
	return 0
}
