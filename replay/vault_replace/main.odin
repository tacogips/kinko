package main

import coverage_check "../coverage"

import "core:os"
import "../../src/fault"
import "../../src/storage"
import q "../../quint-odin"

Replay :: struct {
	root, target: string,
	sys: storage.System,
	op: storage.Replace_Op,
	injected: storage.Step,
	injecting, crashed, power_loss: bool,
	file_synced, dir_synced, windows_committed: bool,
}

Coverage :: struct { next_action, failure, crash, loss, unsynced: bool }
coverage: Coverage

fail_current :: proc(data: rawptr, step: storage.Step, _: string) -> storage.Os_Code {
	s := (^Replay)(data)
	if s.injecting && s.injected == step do return 5
	return 0
}

apply_init :: proc(s: ^Replay, action: Action) -> bool {
	if _, ok := action.(Action_Init); !ok do return false
	a := context.allocator
	root, err := os.make_directory_temp("", "kinko-replay-replace-*", a)
	if err != nil do return false
	s.root = root
	path, ae := storage.join_path(root, "target", a)
	if ae != nil do return false
	s.target = path
	s.sys = storage.system()
	e := storage.write_private(&s.sys, path, transmute([]byte)string("old"), a)
	defer fault.destroy(&e)
	if e.kind != .None do return false
	s.op = {dir = root, prefix = "target.", suffix = ".tmp", target = path,
		data = transmute([]byte)string("new"), allocator = a}
	// System callbacks share one data pointer. Production callbacks ignore it.
	s.sys.data = s
	s.sys.fault = fail_current
	return true
}

failure_step :: proc(phase: storage.Replace_Phase) -> storage.Step {
	switch phase {
	case .Create: return .Create
	case .Chmod: return .Chmod
	case .Write: return .Write
	case .Sync_File: return .Sync_File
	case .Close: return .Close
	case .Staged, .Rename: return .Rename
	case .Open_Dir: return .Open_Dir
	case .Sync_Dir: return .Sync_Dir
	case .Done, .Failed: return .Stat
	}
	unreachable()
}

apply_step :: proc(s: ^Replay, action: Action) -> bool {
	if s.power_loss do return false
	if s.windows_committed {
		if _, loss := action.(Action_PowerLoss); loss {
			s.power_loss = true
			coverage.loss = true
		}
		return true
	}
	switch act in action {
	case Action_Init: return false
	case Action_PowerLoss:
		s.power_loss = true
		coverage.loss = true
		// The trace ends here. A real filesystem cannot be made to run this action.
		return true
	case Action_Crash:
		coverage.crash = true
		s.crashed = true
		storage.abandon_replace(&s.op)
	case Action_Next:
		coverage.next_action = true
		phase := s.op.phase
		if phase == .Create {
			storage.replace_step(&s.sys, &s.op)
			storage.replace_step(&s.sys, &s.op)
			s.op.write_limit = 2
		} else {
			if phase == .Staged do s.op.phase = .Rename
			storage.replace_step(&s.sys, &s.op)
		}
		when ODIN_OS == .Windows {
			// Write-through rename is the final production step on Windows.
			s.windows_committed = s.op.phase == .Done
		}
		if phase == .Sync_File && s.op.err.kind == .None do s.file_synced = true
		if phase == .Sync_Dir && s.op.err.kind == .None do s.dir_synced = true
	case Action_Fail:
		coverage.failure = true
		if s.op.phase == .Create && act.value == 1 do storage.replace_step(&s.sys, &s.op)
		if s.op.phase == .Staged do s.op.phase = .Rename
		s.injected, s.injecting = failure_step(s.op.phase), true
		storage.replace_step(&s.sys, &s.op)
		s.injecting = false
		if s.op.outcome == .Replaced_Unsynced do coverage.unsynced = true
	}
	return true
}

read_actual :: proc(s: ^Replay, path: string) -> string {
	data, err := storage.read_file(&s.sys, path, context.temp_allocator)
	defer fault.destroy(&err)
	#partial switch err.kind {
	case .None:
		switch string(data) {
		case "": return "empty"
		case "ne": return "half"
		case "new": return "new"
		case "old": return "old"
		}
	case .Not_Exist: return "absent"
	case: return "io error"
	}
	return "unexpected file bytes"
}

model_outcome :: proc(outcome: storage.Replace_Outcome) -> string {
	switch outcome {
	case .Not_Replaced: return "notReplaced"
	case .Replaced_Unsynced: return "unsynced"
	case .Replaced: return "replaced"
	}
	unreachable()
}

compare :: proc(s: ^Replay, expected: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	e := expected.state
	if s.power_loss do return q.check_field(diffs, "phase", e.phase, "powerLoss")
	phase, outcome := "", "pending"
	switch s.op.phase {
	case .Create: phase = "create"
	case .Write: phase = "half" if s.op.written == 0 else "write"
	case .Sync_File: phase = "sync"
	case .Close: phase = "close"
	case .Staged, .Rename: phase = "rename"
	case .Open_Dir: phase = "openDir"
	case .Sync_Dir: phase = "syncDir"
	case .Done: phase = "done"
	case .Failed: phase = "failed"
	case .Chmod: phase = "chmod"
	}
	if s.crashed {
		phase = "crashed"
	} else if s.op.phase == .Done || s.op.phase == .Failed {
		outcome = model_outcome(s.op.outcome)
	}

	names, err := storage.list_dir(&s.sys, s.root, context.allocator)
	defer fault.destroy(&err)
	defer storage.destroy_names(names, context.allocator)
	if err.kind != .None do return false
	staged := "absent"
	for name in names {
		if name == "target" do continue
		if staged != "absent" {
			staged = "multiple"
			break
		}
		p, ae := storage.join_path(s.root, name, context.temp_allocator)
		if ae != nil do return false
		staged = read_actual(s, p)
	}
	if s.windows_committed {
		ok := q.check_field(diffs, "target", e.target, read_actual(s, s.target))
		ok = q.check_field(diffs, "staged", e.staged, staged) && ok
		// The model still has POSIX directory steps, including possible
		// failures there. Windows has already reported its final outcome.
		return q.check_field(diffs, "write-through outcome", "replaced", outcome) && ok
	}
	ok := q.check_field(diffs, "phase", e.phase, phase)
	ok = q.check_field(diffs, "target", e.target, read_actual(s, s.target)) && ok
	ok = q.check_field(diffs, "staged", e.staged, staged) && ok
	ok = q.check_field(diffs, "fileSynced", e.fileSynced, s.file_synced) && ok
	ok = q.check_field(diffs, "dirSynced", e.dirSynced, s.dir_synced) && ok
	ok = q.check_field(diffs, "outcome", e.outcome, outcome) && ok
	ok = q.check_field(diffs, "stopped", e.stopped, s.crashed || s.op.phase == .Failed) && ok
	return ok
}

cleanup :: proc(s: ^Replay) {
	storage.abandon_replace(&s.op)
	if s.root != "" {
		err := storage.remove_tree(nil, s.root, context.allocator)
		fault.destroy(&err)
	}
	delete(s.target)
	delete(s.root)
}

main :: proc() {
	driver := q.Driver(Replay, Expected, Action){
		name = "vault_replace", decode_action = decode_action, decode_expected = decode_expected,
		apply_init = apply_init, apply_step = apply_step, compare = compare, cleanup = cleanup,
	}
	code := q.run_cli(driver)
	if code == 0 && !coverage_check.check({
		{"next_action", coverage.next_action}, {"failure", coverage.failure}, {"crash", coverage.crash},
		{"loss", coverage.loss}, {"unsynced", coverage.unsynced || ODIN_OS == .Windows},
	}) {
		code = 2
	}
	os.exit(code)
}
