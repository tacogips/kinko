package main

import "core:os"
import "core:strings"
import coverage_check "../coverage"
import "../../src/fault"
import "../../src/gostd"
import "../../src/storage"
import "../../tests/fixture/vaults"
import q "../../quint-odin"

Replay :: struct {
	root, path, intent: string,
	fake: [3]vaults.Fake_System,
	sys: [3]storage.System,
	attempts: [3]storage.Lock_Attempt,
	disposition: [3]string,
	gone: map[i64]bool,
	injected: storage.Step,
	injecting, taken: bool,
}

Coverage :: struct { init: [4]bool, fault, crash, takeover, orphan, takeover_failure: bool }
coverage: Coverage

inject_failure :: proc(data: rawptr, step: storage.Step, _: string) -> storage.Os_Code {
	s := (^Replay)(data)
	if s.injecting && s.injected == step do return 5
	return 0
}

apply_init :: proc(s: ^Replay, action: Action) -> bool {
	act, ok := action.(Action_Init)
	if !ok || act.value < 0 || act.value > 3 do return false
	a := context.allocator
	root, err := os.make_directory_temp("", "kinko-replay-lock-*", a)
	if err != nil do return false
	s.root = root
	path, ae := storage.join_path(root, "lock", a)
	if ae != nil do return false
	s.path = path
	intent, ie := storage.join_path(root, "lock.takeover", a)
	if ie != nil do return false
	s.intent = intent
	gone, ge := make(map[i64]bool, 4, a)
	if ge != nil do return false
	s.gone = gone
	for p in 0..<4 do s.gone[1000+i64(p)] = p == 3
	for &f, p in s.fake {
		f = {now = i64(p)*17, pid = 1000+i64(p), gone = s.gone, fault = inject_failure, fault_data = s}
		s.sys[p] = vaults.fake_system(&f)
		e := storage.begin_lock_attempt(&s.sys[p], path, &s.attempts[p], 2, a)
		defer fault.destroy(&e)
		if e.kind != .None do return false
	}
	payload := ""
	if act.value == 1 || act.value == 3 {
		payload = `{"pid":1003,"hostname":"test-host","created_at":"1970-01-01T00:00:00Z"}`
	}
	if act.value != 0 {
		e := storage.write_private(&s.sys[0], path, transmute([]byte)payload, a)
		defer fault.destroy(&e)
		if e.kind != .None do return false
	}
	if act.value == 3 {
		e := storage.write_private(&s.sys[0], intent, nil, a)
		defer fault.destroy(&e)
		if e.kind != .None do return false
	}
	coverage.init[act.value] = true
	return true
}

fault_step :: proc(phase: storage.Lock_Phase) -> (storage.Step, bool) {
	switch phase {
	case .Try, .Intent, .Recreate: return .Create, true
	case .Read, .Recheck: return .Open, true
	case .Remove: return .Remove, true
	case .Write, .Write_Taken: return .Write, true
	case .Drop, .Hold, .Failed: return .Stat, false
	}
	unreachable()
}

apply_step :: proc(s: ^Replay, action: Action) -> bool {
	switch act in action {
	case Action_Init: return false
	case Action_Step:
		p := act.value
		if p < 0 || p >= len(s.attempts) do return false
		op := &s.attempts[p]
		if op.phase == .Hold {
			lock := storage.Lock{path = op.path, handle = op.handle, held = true, allocator = op.allocator}
			op.path = ""
			op.handle = storage.NO_HANDLE
			storage.release_lock(&lock)
			s.disposition[p] = "Released"
		} else {
			phase := op.phase
			storage.lock_step(&s.sys[p], op)
			if phase == .Write_Taken && op.after_drop == .Hold {
				s.taken = true
				coverage.takeover = true
			}
			if op.phase == .Failed && op.blocked_by_intent do coverage.orphan = true
			if op.phase == .Drop && op.after_drop == .Failed do coverage.takeover_failure = true
		}
	case Action_Fault:
		p := act.value
		if p < 0 || p >= len(s.attempts) do return false
		op := &s.attempts[p]
		step, ok := fault_step(op.phase)
		if !ok do return false
		s.injected, s.injecting = step, true
		storage.lock_step(&s.sys[p], op)
		s.injecting = false
		coverage.fault = true
		if op.phase == .Drop && op.after_drop == .Failed do coverage.takeover_failure = true
	case Action_Crash:
		p := act.value
		if p < 0 || p >= len(s.attempts) do return false
		// Keep the last retry count and observed stale owner as trace observables.
		op := &s.attempts[p]
		saved_stale, retries := op.stale.pid, op.retries
		storage.destroy_lock_attempt(op)
		op.stale.pid, op.retries = saved_stale, retries
		s.gone[1000+p] = true
		s.disposition[p] = "Crashed"
		coverage.crash = true
	}
	return true
}

actual_file :: proc(s: ^Replay) -> i64 {
	a := context.temp_allocator
	data, err := storage.read_file(nil, s.path, a)
	defer fault.destroy(&err)
	if err.kind == .Not_Exist do return 0
	if err.kind != .None do return -10
	if len(data) == 0 do return -1
	doc: gostd.Json_Document
	defer gostd.json_destroy(&doc)
	je := gostd.json_parse(&doc, data, a)
	defer gostd.json_error_destroy(&je)
	if je.kind != .None do return -10
	for m in doc.root.members {
		if m.name == "pid" {
			switch m.value.raw {
			case "1000": return 1
			case "1001": return 2
			case "1002": return 3
			case "1003": return 4
			}
		}
	}
	return -10
}

phase_name :: proc(phase: storage.Lock_Phase, blocked: bool) -> string {
	switch phase {
	case .Try: return "Try"
	case .Write: return "Write"
	case .Read: return "Read"
	case .Intent: return "Intent"
	case .Recheck: return "Recheck"
	case .Remove: return "Remove"
	case .Recreate: return "Recreate"
	case .Write_Taken: return "Write_Taken"
	case .Drop: return "Drop"
	case .Hold: return "Hold"
	case .Failed: return "Intent_Conflict" if blocked else "Failed"
	}
	unreachable()
}

compare :: proc(s: ^Replay, expected: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	e := expected.state
	file := actual_file(s)
	intent := storage.file_exists(s.intent)
	ok := q.check_field(diffs, "lockFile", max(-1, e.lockFile), file)
	ok = q.check_field(diffs, "intentPresent", e.intentFile != 0, intent) && ok
	ok = q.check_field(diffs, "taken", e.taken, s.taken) && ok
	for entry in e.attempts {
		p := entry.key
		if p < 0 || p >= len(s.attempts) do return false
		a := entry.value
		op := &s.attempts[p]
		phase := s.disposition[p]
		if phase == "" do phase = phase_name(op.phase, op.err.kind == .Lock_Conflict && op.blocked_by_intent && strings.contains(op.err.text, s.intent))
		ok = q.check_field(diffs, "attempt.phase", a.phase, phase) && ok
		ok = q.check_field(diffs, "attempt.retry", a.retry, i64(op.retries)) && ok
		ok = q.check_field(diffs, "attempt.stale", a.stale, max(0, op.stale.pid-999)) && ok
		if phase == "Drop" do ok = q.check_field(diffs, "attempt.afterDrop", a.afterDrop, phase_name(op.after_drop, false)) && ok
	}
	return ok
}

cleanup :: proc(s: ^Replay) {
	for &op in s.attempts do storage.destroy_lock_attempt(&op)
	delete(s.gone)
	if s.root != "" {
		err := storage.remove_tree(nil, s.root, context.allocator)
		fault.destroy(&err)
	}
	delete(s.path)
	delete(s.intent)
	delete(s.root)
}

main :: proc() {
	driver := q.Driver(Replay, Expected, Action){
		name = "vault_lock", decode_action = decode_action, decode_expected = decode_expected,
		apply_init = apply_init, apply_step = apply_step, compare = compare, cleanup = cleanup,
	}
	code := q.run_cli(driver)
	if code == 0 && !coverage_check.check({
		{"init_clean", coverage.init[0]}, {"init_1", coverage.init[1]},
		{"init_2", coverage.init[2]}, {"init_3", coverage.init[3]}, {"fault", coverage.fault},
		{"crash", coverage.crash}, {"takeover", coverage.takeover}, {"orphan", coverage.orphan},
		{"takeover_failure", coverage.takeover_failure},
	}) {
		code = 2
	}
	os.exit(code)
}
