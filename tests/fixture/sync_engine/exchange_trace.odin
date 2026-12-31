package sync_engine

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:mem/virtual"
import "core:os"
import "core:strconv"
import "core:strings"
import "../../../src/app"
import "../../../src/fault"
import "../../../src/provider"
import "../../../src/secret"
import "../../../src/session"
import "../../../src/storage"
import "../../../src/sync"
import "../../../src/sync/model"
import "../../../src/sync/run"
import "../../../src/vault"
import "../vaults"
import ".."

Trace_Result :: enum int { Match, Mismatch, Infrastructure }

Trace_Step :: struct {
	op, stage, answer, reported, told, ended, rule: string,
	before_locked, locked, allowed, free, dry, saved: bool,
	vault, content, batch: [3]int,
	access, entry, value: int,
}

Exchange_Trace :: struct {
	path, dir, lock_path: string,
	rows: []Trace_Step,
	index: int,
	sys, editor: storage.System,
	rt: app.Runtime,
	env: session.Env,
	host: run.Host,
	desc: provider.Descriptor,
	fake: Exchange_Fixture,
	input: fixture.Script,
	stdout, stderr: strings.Builder,
	selector: sync.Selector,
	a, backing: mem.Allocator,
	failure: Trace_Result,
	access: int,
	allowed, stale: bool,
}

TRACE_PASSWORDS := [4]string{PASSWORD, "fixture-password-1", "fixture-password-2", "fixture-password-3"}
TRACE_ARGS := [1]provider.Option{{"to", "fixture-device", true}}
TRACE_DEAD_PID :: 2_000_000_001
TRACE_END :: fault.Error{kind = .Other, code = 16, text = "fixture trace ended"}

trace_row :: proc(t: ^Exchange_Trace) -> Trace_Step { return t.rows[t.index] }
trace_previous :: proc(t: ^Exchange_Trace) -> Trace_Step { return t.rows[t.index - 1] }

trace_error :: proc(t: ^Exchange_Trace, why: string, infrastructure := false) -> bool {
	if t.failure == .Match {
		t.failure = .Infrastructure if infrastructure else .Mismatch
		prefix := "[infrastructure]" if infrastructure else "[violation]"
		fmt.eprintf("%s %s state %d (%s): %s\n", prefix, t.path, t.index, trace_row(t).op, why)
	}
	return false
}

trace_ok :: proc(t: ^Exchange_Trace, err: fault.Error, why: string) -> bool {
	source := err
	defer fault.destroy(&source)
	if err.kind == .None do return true
	return trace_error(t, fmt.tprintf("%s: %s (%s)", why, err.text, err.cause), true)
}

trace_more :: proc(t: ^Exchange_Trace) -> bool {
	return t.index + 1 < len(t.rows)
}

trace_call :: proc(t: ^Exchange_Trace, operation: model.Operation, policy: sync.Conflict_Policy = .Fail, dry := false) -> fault.Error {
	t.input = {bytes = fmt.aprintf("%s\n", TRACE_PASSWORDS[t.access], allocator = t.a)}
	fixture.script_input(&t.input, &t.rt.stdin)
	strings.builder_reset(&t.stdout)
	strings.builder_reset(&t.stderr)
	return run.sync_direction(&t.host, {
		common = {provider = EXCHANGE_NAME, args = TRACE_ARGS[:], selector = t.selector},
		operation = operation, policy = policy, dry_run = dry, progress = .None,
	})
}

// Verify the on-disk vault, permission and lock at the current model step.
trace_compare :: proc(t: ^Exchange_Trace) -> bool {
	want := trace_row(t)
	if t.access != want.access || t.allowed != want.allowed do return trace_error(t, "trace access or permission differed")
	_, lock_err := os.lstat(t.lock_path, t.a)
	if (lock_err == nil) != (want.locked || t.stale) {
		return trace_error(t, "vault lock differed")
	}
	s: run.Snapshot
	defer run.close_snapshot(&s)
	err: fault.Error
	s.meta, err = vault.load_meta(&t.editor, t.dir, t.backing)
	if !trace_ok(t, err, "load observed metadata") do return false
	if s.meta.machine_id != MACHINE do return trace_error(t, "vault machine differed")
	if !trace_ok(t, vault.unwrap_dek(&s.meta, TRACE_PASSWORDS[t.access], &s.dek, t.backing), "verify wrapped access") do return false
	s.data, err = vault.load_vault(&t.editor, t.dir, &s.dek, t.backing)
	if !trace_ok(t, err, "load observed vault") do return false
	for key, i in KEYS {
		if value_number(s.data.shared[key]) != want.vault[i] do return trace_error(t, "on-disk value differed")
	}
	s.config, err = vault.load_config(&t.editor, t.dir, &s.dek, t.backing)
	if !trace_ok(t, err, "load observed config") do return false
	sealed := s.config.values[PERMISSION_KEY]
	if want.allowed {
		if len(s.config.values) != 0 do return trace_error(t, "unexpected config write")
	} else {
		if len(s.config.values) != 1 || sealed == "" do return trace_error(t, "permission missing")
		value: secret.Secret
		secret.init(&value, t.backing)
		defer secret.destroy(&value)
		if !trace_ok(t, vault.open_value(&s.dek, PERMISSION_KEY, sealed, &value), "read observed permission") do return false
		if secret.view(&value) != "deny" do return trace_error(t, "permission changed")
	}
	return true
}

trace_edit :: proc(t: ^Exchange_Trace) -> bool {
	err := edit_exchange_disk(&t.editor, t.dir, TRACE_PASSWORDS[t.access], t.backing, t, apply_trace_edit)
	if err.kind == .Lock_Conflict {
		fault.destroy(&err)
		return trace_error(t, "another vault process could not edit while the transfer waited")
	}
	if !trace_ok(t, err, "change fixture on disk") do return false
	t.stale = false
	switch trace_row(t).op {
	case "password": t.access += 1
	case "allow": t.allowed = true
	case "revoke": t.allowed = false
	}
	return trace_compare(t)
}

@(private)
apply_trace_edit :: proc(data: rawptr, sys: ^storage.System, dir: string, s: ^run.Snapshot, a: mem.Allocator) -> fault.Error {
	t := cast(^Exchange_Trace)data
	row := trace_row(t)
	switch row.op {
	case "edit", "init":
		if row.op == "init" {
			for v, i in ([3]int{1, 0, 1}) {
				if err := set_local(&s.data, i, v); err.kind != .None do return err
			}
		} else {
			if err := set_local(&s.data, row.entry, row.value); err.kind != .None do return err
		}
		_, err := vault.save_vault(sys, dir, &s.dek, &s.data, a)
		return err
	case "password":
		return exchange_password(sys, dir, s, TRACE_PASSWORDS[t.access + 1], a)
	case "allow", "revoke":
		return exchange_permission(sys, dir, s, row.op == "allow", a)
	}
	return fault.fixed(1, "unexpected fixture edit")
}

trace_probe_lock :: proc(t: ^Exchange_Trace, expected: bool) -> bool {
	lock: storage.Lock
	defer storage.release_lock(&lock)
	err := storage.acquire_mutation_lock(&t.editor, t.dir, &lock, t.a)
	if err.kind != .None && err.kind != .Lock_Conflict do return trace_ok(t, err, "probe mutation lock")
	actual := err.kind == .Lock_Conflict
	fault.destroy(&err)
	return actual == expected || trace_error(t, "independent writer observed the wrong lock state")
}

trace_crash_lock :: proc(t: ^Exchange_Trace) -> bool {
	if !trace_ok(t, leave_exchange_lock(&t.editor, t.lock_path, t.a), "write dead process lock") do return false
	t.stale = true
	return true
}

trace_run :: proc(path: string, dispatch: proc(t: ^Exchange_Trace) -> bool) -> Trace_Result {
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != nil do return .Infrastructure
	defer virtual.arena_destroy(&arena)
	backing := context.allocator
	a := virtual.arena_allocator(&arena)
	context.allocator = a
	rows, valid := read_exchange_trace(path, a)
	if !valid {
		fmt.eprintf("[infrastructure] %s: invalid one-shot trace\n", path)
		return .Infrastructure
	}
	root, dir_err := os.make_directory_temp("", "kinko-one-shot-replay-*", a)
	if dir_err != nil do return .Infrastructure
	dir, de := storage.join_path(root, "data", a)
	config, ce := storage.join_path(root, "config.toml", a)
	lock_path, le := storage.vault_path(dir, storage.MUTATION_LOCK, a)
	if de != nil || ce != nil || le != nil {
		_ = os.remove_all(root)
		return .Infrastructure
	}
	t := Exchange_Trace{path = path, dir = dir, lock_path = lock_path, rows = rows,
		sys = vaults.quick_system(), editor = vaults.quick_system(), allowed = true, a = a, backing = backing}
	t.editor.process_state = trace_process_state
	t.sys.process_state = trace_process_state
	t.sys.pause = proc(_: rawptr, _: i64) {}
	t.stdout.buf.allocator, t.stderr.buf.allocator = a, a
	t.rt = {opts = {data_dir = dir, config_path = config, data_dir_explicit = true},
		stdout = {stream = strings.to_stream(&t.stdout)}, stderr = {stream = strings.to_stream(&t.stderr)}}
	t.env.sys = &t.sys
	t.desc = exchange_descriptor(&t.fake)
	t.host = {rt = &t.rt, env = &t.env, providers = (cast([^]provider.Descriptor)&t.desc)[:1],
		backing = backing, runner = {data = &t.fake}}
	selection, select_err := sync.make_selector({include_keys = KEYS[:2]}, a)
	t.selector = selection
	if trace_ok(&t, select_err, "build replay selector") &&
	   trace_ok(&t, prepare_disk(&t.sys, dir, backing), "initialize replay vault") &&
	   trace_edit(&t) {
		for trace_more(&t) {
			t.index += 1
			if !dispatch(&t) do break
		}
	}
	if err := os.remove_all(root); err != nil {
		trace_error(&t, "could not remove replay temporary directory", true)
		return .Infrastructure
	}
	return t.failure
}

@(private)
trace_process_state :: proc(_: rawptr, pid: i64) -> storage.Process_State {
	return .Gone if pid == TRACE_DEAD_PID else .Running
}

@(private)
trace_int :: proc(value: json.Value) -> int {
	obj := value.(json.Object) or_else nil
	text := obj["#bigint"].(string) or_else ""
	n, ok := strconv.parse_int(text, 10)
	return n if ok else -1
}

@(private)
trace_values :: proc(value: json.Value) -> [3]int {
	obj := value.(json.Object) or_else nil
	return {trace_int(obj["a"]), trace_int(obj["b"]), trace_int(obj["c"])}
}

@(private)
trace_tag :: proc(value: json.Value) -> string {
	obj := value.(json.Object) or_else nil
	return obj["tag"].(string) or_else ""
}

@(private)
read_exchange_trace :: proc(path: string, a: mem.Allocator) -> ([]Trace_Step, bool) {
	data, re := os.read_entire_file(path, a)
	if re != nil do return nil, false
	decoded, pe := json.parse(data, allocator = a)
	if pe != nil do return nil, false
	obj := decoded.(json.Object) or_else nil
	rows := obj["states"].(json.Array) or_else nil
	if len(rows) == 0 do return nil, false
	steps, ae := make([]Trace_Step, len(rows), a)
	if ae != nil do return nil, false
	for row, i in rows {
		e := row.(json.Object) or_else nil
		last := e["last"].(json.Object) or_else nil
		job := e["job"].(json.Object) or_else nil
		entry, value := trace_int(last["e"]), trace_int(last["v"])
		steps[i] = {
			op = last["op"].(string) or_else "", stage = job["stage"].(string) or_else "",
			answer = trace_tag(last["got"]), reported = trace_tag(last["reported"]), told = trace_tag(e["told"]),
			ended = trace_tag(e["ended"]), rule = trace_tag(last["rule"]),
			before_locked = i > 0 && steps[i - 1].locked, locked = e["locked"].(bool) or_else false,
			allowed = e["allowed"].(bool) or_else true, free = last["free"].(bool) or_else false,
			dry = last["dry"].(bool) or_else false, saved = last["saved"].(bool) or_else false,
			vault = trace_values(e["vault"]), content = trace_values(job["content"]), batch = trace_values(last["batch"]),
			access = trace_int(e["access"]), entry = entry, value = value,
		}
		s := steps[i]
		if s.op == "" || s.stage == "" || s.access < 0 || s.access >= len(TRACE_PASSWORDS) ||
		   (i == 0 && s.op != "init") || (s.op == "edit" && (entry < 0 || entry >= len(KEYS) || value < 0 || value > 2)) {
			return nil, false
		}
		for v in s.vault {
			if v < 0 || v > 2 do return nil, false
		}
	}
	return steps, true
}
