package main

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:mem/virtual"
import "core:os"
import "core:strconv"
import "core:strings"
import coverage_check "../coverage"
import "../../src/app"
import "../../src/bws"
import "../../src/fault"
import "../../src/provider"
import "../../src/session"
import "../../src/storage"
import "../../src/sync"
import "../../src/sync/kernel"
import "../../src/sync/model"
import "../../src/sync/run"
import "../../src/sync/run/durable"
import "../../src/vault"
import "../../tests/fixture"
import engine "../../tests/fixture/sync_engine"
import "../../tests/fixture/vaults"

Coverage :: struct {
	create, update, delete, pull, delete_local, continued, same: int,
	settled_with, settled_without, settled_deleted: int,
	crash: [durable.Do]int,
}
coverage: Coverage

Replay_Result :: enum int {
	Match = 0,
	Mismatch = 1,
	Infrastructure = 2,
}

State_View :: struct {
	check, mem, last: json.Object,
	here, there, base, owned, copies: [3]int,
}
Replay :: struct {
	path: string,
	states: []json.Value,
	at: int,
	sys: storage.System,
	env: session.Env,
	rt: app.Runtime,
	host: run.Host,
	desc: provider.Descriptor,
	remote: engine.Remote,
	p: provider.Provider,
	selector: sync.Selector,
	rule_used: bool,
	failure: Replay_Result,
	input: fixture.Script,
}

number :: proc(v: json.Value) -> int {
	big, ok := v.(json.Object)
	if !ok do return -1
	text, has := big["#bigint"].(string)
	if !has do return -1
	n, valid := strconv.parse_int(text, 10)
	return n if valid else -1
}

tag :: proc(v: json.Value) -> string {
	o, ok := v.(json.Object)
	if !ok do return ""
	return o["tag"].(string) or_else ""
}

vector :: proc(v: json.Value) -> [3]int {
	o, ok := v.(json.Object)
	if !ok do return {-1, -1, -1}
	rows, valid := o["#map"].(json.Array)
	if !valid || len(rows) != 3 do return {-1, -1, -1}
	result := [3]int{-1, -1, -1}
	for row in rows {
		pair, is_pair := row.(json.Array)
		if !is_pair || len(pair) != 2 do return {-1, -1, -1}
		i := number(pair[0])
		if i < 0 || i >= 3 || result[i] != -1 do return {-1, -1, -1}
		result[i] = number(pair[1])
		if result[i] < 0 do return {-1, -1, -1}
	}
	return result
}

view :: proc(data: json.Value) -> State_View {
	o := data.(json.Object) or_else nil
	return {
		check = o["check"].(json.Object) or_else nil,
		mem = o["mem"].(json.Object) or_else nil,
		last = o["last"].(json.Object) or_else nil,
		here = vector(o["here"]), there = vector(o["there"]), base = vector(o["base"]),
		owned = vector(o["owned"]), copies = vector(o["copies"]),
	}
}

diagnose :: proc(r: ^Replay, message: string) -> bool {
	fmt.eprintf("%s state %d: %s\n", r.path, r.at, message)
	r.failure = .Mismatch
	return false
}

infrastructure :: proc(path: string, message: string) -> Replay_Result {
	fmt.eprintf("%s: %s\n", path, message)
	return .Infrastructure
}

check_error :: proc(r: ^Replay, err: fault.Error, operation: string, fixture_io := false) -> bool {
	f := err
	defer fault.destroy(&f)
	if f.kind == .None do return true
	message := fmt.tprintf("%s: %s (%s)", operation, f.text, f.cause)
	if fixture_io || f.kind == .Out_Of_Memory || fault.is_path_error(f) {
		r.failure = infrastructure(r.path, fmt.tprintf("state %d: %s", r.at, message))
		return false
	}
	return diagnose(r, message)
}

key_index :: proc(key: string) -> int {
	for candidate, i in engine.KEYS {
		if candidate == key do return i
	}
	return -1
}

kind_tag :: proc(kind: kernel.Kind) -> string {
	labels := [?]string{"Kind_Create", "Kind_Update", "Kind_Delete", "Kind_Adopt", "Kind_Unchanged", "Kind_Conflict", "Kind_Ignore"}
	return labels[kind]
}

rule_tag :: proc(rule: kernel.Resolution) -> string {
	labels := [?]string{"Resolution_None", "Resolution_Local", "Resolution_Remote", "Resolution_Delete_Local", "Resolution_Delete_Remote", "Resolution_Skip"}
	return labels[rule]
}

step_tag :: proc(step: durable.Do) -> string {
	labels := [?]string{"Do_Save_Vault", "Do_Save_State", "Do_Send", "Do_Take", "Do_Finish"}
	return labels[step]
}

matches_actions :: proc(want: json.Value, actions: []model.Action) -> bool {
	rows, ok := want.(json.Array)
	if !ok || len(rows) != len(actions) do return false
	for &action, i in actions {
		row := rows[i].(json.Object) or_else nil
		if number(row["e"]) != key_index(action.identity.key) || tag(row["kind"]) != kind_tag(action.kind) ||
		   tag(row["by"]) != rule_tag(action.resolution) ||
		   number(row["here"]) != engine.digest_number(action.intended_value_sha256) ||
		   number(row["there"]) != engine.digest_number(action.pin.value_sha256) ||
		   (row["base"].(bool) or_else false) != action.baseline ||
		   (row["proof"].(bool) or_else false) != action.remote_delete_allowed {
			return false
		}
	}
	return true
}

read_disk :: proc(r: ^Replay, s: ^run.Snapshot) -> bool {
	if !check_error(r, engine.load_disk(&r.sys, r.rt.opts.data_dir, s, r.host.backing), "could not load replay vault") do return false
	return check_error(r, run.open_state(s, &r.desc, r.desc.state_key), "could not open replay state")
}

compare :: proc(r: ^Replay) -> bool {
	expected := view(r.states[r.at])
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != nil {
		r.failure = infrastructure(r.path, "could not allocate comparison arena")
		return false
	}
	defer virtual.arena_destroy(&arena)
	a := virtual.arena_allocator(&arena)
	context.allocator = a
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !read_disk(r, &disk) do return false
	for key, i in engine.KEYS {
		got := engine.value_number(disk.data.shared[key])
		if got != expected.here[i] {
			return diagnose(r, fmt.tprintf("vault entry %d expected %d, got %d", i, expected.here[i], got))
		}
	}
	if r.remote.there != expected.there || r.remote.copies != expected.copies {
		return diagnose(r, fmt.tprintf("remote values/counts expected %v/%v, got %v/%v", expected.there, expected.copies, r.remote.there, r.remote.copies))
	}
	state, err := r.desc.format.read_state(&disk.stored, &r.remote.ctx, a)
	if !check_error(r, err, "could not decode replay state") do return false
	base, owned: [3]int
	for entry in state.baselines {
		i := key_index(entry.identity.key)
		if i < 0 do return diagnose(r, "unknown baseline entry")
		base[i] = engine.digest_number(entry.value_sha256)
	}
	for entry in state.owners {
		i := key_index(entry.identity.key)
		if i < 0 do return diagnose(r, "unknown owner entry")
		for value, rev in engine.REVISIONS {
			if entry.revision == value do owned[i] = rev
		}
	}
	if base != expected.base || owned != expected.owned {
		return diagnose(r, fmt.tprintf("baseline/ownership expected %v/%v, got %v/%v", expected.base, expected.owned, base, owned))
	}
	want_phase := tag(expected.check["phase"])
	if c, exists := state.checkpoint.?; exists {
		phases := [?]string{"Stored_Prepared", "Stored_Executing", "Stored_Complete"}
		if want_phase != phases[c.phase] || number(expected.check["done"]) != len(c.confirmed) || !matches_actions(expected.check["acts"], c.actions) {
			return diagnose(r, fmt.tprintf("checkpoint expected %s with %d confirmations; got %s with %d", want_phase, number(expected.check["done"]), phases[c.phase], len(c.confirmed)))
		}
	} else if want_phase != "Stored_None" {
		return diagnose(r, "checkpoint is absent")
	}
	return true
}

apply_local_edit :: proc(r: ^Replay, entry, value: int) -> bool {
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !check_error(r, engine.load_disk(&r.sys, r.rt.opts.data_dir, &disk, r.host.backing), "could not load replay vault for fixture edit", true) do return false
	if !check_error(r, engine.set_local(&disk.data, entry, value), "could not edit replay vault fixture", true) do return false
	_, err := vault.save_vault(&r.sys, r.rt.opts.data_dir, &disk.dek, &disk.data, r.host.backing)
	return check_error(r, err, "could not save replay vault fixture", true)
}

before :: proc(data: rawptr, step: durable.Do) -> bool {
	r := cast(^Replay)data
	if !compare(r) do return false
	if !(view(r.states[r.at]).mem["on"].(bool) or_else false) {
		return diagnose(r, "executor continued after modeled stop")
	}
	for r.at + 1 < len(r.states) {
		last := view(r.states[r.at + 1]).last
		op := last["op"].(string) or_else ""
		if op == "edit_there" {
			entry, value := number(last["e"]), number(last["v"])
			engine.set_remote(&r.remote, entry, value)
			if entry == 2 do r.rule_used = false
			r.at += 1
			if !compare(r) do return false
			continue
		}
		if op != "tick" && op != "crash" do return diagnose(r, "expected tick or crash during execution")
		task := tag(last["task"])
		if task != step_tag(step) do return diagnose(r, fmt.tprintf("expected %s, got %v", task, step))
		r.at += 1
		if op == "crash" {
			coverage.crash[step] += 1
			return false
		}
		r.remote.reply = .Ok
		switch last["reply"].(string) or_else "" {
		case "", "ok":
		case "refused": r.remote.reply = .Refused
		case "lost": r.remote.reply = .Lost
		case "dropped": r.remote.reply = .Dropped
		}
		if step == .Save_Vault {
			old := view(r.states[r.at - 1])
			now := view(r.states[r.at])
			if old.here[2] != now.here[2] {
				if now.here[2] == 0 { coverage.delete_local += 1 } else { coverage.pull += 1 }
			}
		}
		return true
	}
	return false
}

start :: proc(r: ^Replay, mode: durable.Resume, a: mem.Allocator) -> bool {
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !read_disk(r, &disk) do return false
	f := r.desc.format
	state, state_err := f.read_state(&disk.stored, &r.remote.ctx, a)
	if !check_error(r, state_err, "could not decode replay state at start") do return false
	local, err := run.collect_local(&disk.data, f, a)
	if !check_error(r, err, "could not collect replay vault entries") do return false
	batch, problem := r.p.list(r.p.data, r.host.backing)
	defer provider.destroy_batch(&batch)
	if !check_error(r, problem.err, "could not list fixture records", true) do return false
	p, plan_err := sync.build_plan({.Push, local, batch.records, &disk.stored, &r.selector, &r.remote.ctx, f}, a)
	if !check_error(r, plan_err, "could not build replay plan") do return false
	provider.destroy_batch(&batch)
	rule_id := model.entry_id(engine.identity(&r.remote, 2))
	has_conflict := false
	for conflict in p.conflicts do has_conflict = has_conflict || conflict.entry_id == rule_id
	rule := [1]sync.Rule{{model.digest_text(&rule_id), .Remote}}
	rules := rule[:] if has_conflict || r.rule_used else nil
	rules, err = run.drop_settled(rules, &p, state.checkpoint, a)
	if !check_error(r, err, "could not drop settled rules") do return false
	if !has_conflict && r.rule_used && len(rules) == 0 {
		if _, had := state.checkpoint.?; had { coverage.settled_with += 1 } else { coverage.settled_without += 1 }
		if disk.data.shared[engine.KEYS[2]] == "" do coverage.settled_deleted += 1
	}
	if !check_error(r, sync.resolve_conflicts(&p, f, .Fail, rules, false, a), "could not resolve replay conflicts") do return false
	if !check_error(r, sync.limit_deletions(&p, f, .Auto, true, a), "could not apply replay deletion policy") do return false
	active := view(r.states[r.at]).mem["on"].(bool) or_else false
	if active && !matches_actions(view(r.states[r.at]).mem["acts"], p.actions) do return diagnose(r, "planned actions differ")
	if active && has_conflict do r.rule_used = true
	if c, exists := state.checkpoint.?; active && exists {
		if c.plan_digest == p.digest {
			coverage.same += 1
		} else if c.phase != .Complete {
			coverage.continued += 1
		}
	}
	w := run.Work{
		host = &r.host, provider = &r.p, format = f, ctx = &r.remote.ctx, plan = &p,
		snapshot = &disk, state = &state, resume = mode, progress = {mode = .None},
	}
	applied := r.remote.applied
	start_index := r.at
	got := run.execute(&w, a)
	defer fault.destroy(&got.err)
	if r.failure != .Match do return false
	if got.err.kind == .Out_Of_Memory || fault.is_path_error(got.err) {
		r.failure = infrastructure(r.path, fmt.tprintf("state %d: executor could not run: %s (%s)", r.at, got.err.text, got.err.cause))
		return false
	}
	if got.failed == .None do r.rule_used = false
	if r.at == start_index {
		if active && r.at + 1 < len(r.states) do return diagnose(r, fmt.tprintf("active run stopped at start: %s", got.err.text))
		if !active && got.failed == .None do return diagnose(r, "executor started a refused run")
	} else {
		last := view(r.states[r.at]).last
		if (last["op"].(string) or_else "") == "tick" && tag(last["task"]) == step_tag(.Finish) {
			if got.failed != .None || got.err.kind != .None {
				return diagnose(r, fmt.tprintf("modeled finish succeeded but executor returned %v: %s", got.failed, got.err.text))
			}
		}
		coverage.create += r.remote.applied.create - applied.create
		coverage.update += r.remote.applied.update - applied.update
		coverage.delete += r.remote.applied.remove - applied.remove
		if (view(r.states[r.at]).mem["on"].(bool) or_else false) && r.at + 1 < len(r.states) {
			return diagnose(r, fmt.tprintf("active executor exited: %s", got.err.text))
		}
	}
	return compare(r)
}

reset :: proc(r: ^Replay) -> bool {
	r.input = {bytes = engine.PASSWORD + "\n"}
	fixture.script_input(&r.input, &r.rt.stdin)
	return check_error(r, run.sync_reset(&r.host, {
		common = {provider = r.desc.name, selector = r.selector}, checkpoint = true, yes = true,
	}), "could not reset replay checkpoint")
}

replay :: proc(path: string) -> Replay_Result {
	arena: virtual.Arena
	if err := virtual.arena_init_growing(&arena); err != nil {
		return infrastructure(path, fmt.tprintf("could not allocate replay arena: %v", err))
	}
	defer virtual.arena_destroy(&arena)
	backing := context.allocator
	a := virtual.arena_allocator(&arena)
	context.allocator = a
	data, read_err := os.read_entire_file(path, a)
	if read_err != nil do return infrastructure(path, fmt.tprintf("could not read trace: %v", read_err))
	value, decode_err := json.parse(data, allocator = a)
	if decode_err != nil do return infrastructure(path, fmt.tprintf("could not parse trace: %v", decode_err))
	object := value.(json.Object) or_else nil
	states := object["states"].(json.Array) or_else nil
	if len(states) == 0 do return infrastructure(path, "trace has no states")
	active := false
	for row, i in states {
		v := view(row)
		if !valid_state(&v, i == 0, active) {
			return infrastructure(path, fmt.tprintf("invalid trace state %d", i))
		}
		active = v.mem["on"].(bool) or_else false
	}
	root, dir_err := os.make_directory_temp("", "kinko-sync-run-replay-*", a)
	if dir_err != nil do return infrastructure(path, fmt.tprintf("could not create replay temporary directory: %v", dir_err))
	result := replay_states(path, states[:], root, a, backing)
	if err := os.remove_all(root); err != nil {
		return infrastructure(path, fmt.tprintf("could not remove replay temporary directory: %v", err))
	}
	return result
}

replay_states :: proc(path: string, states: []json.Value, root: string, a, backing: mem.Allocator) -> Replay_Result {
	dir, join_err := storage.join_path(root, "data", a)
	if join_err != nil do return infrastructure(path, "could not construct replay vault path")
	config, config_err := storage.join_path(root, "config.toml", a)
	if config_err != nil do return infrastructure(path, "could not construct replay config path")
	out: strings.Builder
	out.buf.allocator = a
	r := Replay{path = path, states = states, sys = vaults.quick_system(), desc = bws.DESCRIPTOR}
	r.env.sys = &r.sys
	r.rt = {opts = {data_dir = dir, config_path = config}, stdout = {stream = strings.to_stream(&out)}, stderr = {stream = strings.to_stream(&out)}}
	r.host = {
		rt = &r.rt, env = &r.env, backing = backing, hook = {&r, before},
		providers = (cast([^]provider.Descriptor)&r.desc)[:1],
	}
	r.p = engine.bind(&r.remote, r.desc.format, r.desc.state_key, {.Read, .Reread, .Write, .Delete}, backing)
	init := view(states[0])
	if !check_error(&r, engine.prepare_disk(&r.sys, dir, backing), "could not initialize replay vault", true) do return r.failure
	for v, entry in init.there {
		engine.set_remote(&r.remote, entry, v)
		if !apply_local_edit(&r, entry, init.here[entry]) do return r.failure
	}
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !check_error(&r, engine.load_disk(&r.sys, dir, &disk, backing), "could not load initial replay vault", true) do return r.failure
	if !check_error(&r, engine.seed_state(&r.host, &r.remote, &disk, r.desc.state_key, init.base, a), "could not seed replay state", true) do return r.failure
	run.close_snapshot(&disk)
	selector, select_err := sync.make_selector({}, a)
	if !check_error(&r, select_err, "could not construct replay selector", true) do return r.failure
	r.selector = selector
	if !compare(&r) do return r.failure
	for r.at + 1 < len(states) {
		r.at += 1
		last := view(states[r.at]).last
		op := last["op"].(string) or_else ""
		switch op {
		case "start":
			mode, _ := resume_mode(last["mode"])
			if !start(&r, mode, a) do return r.failure
		case "reset":
			if !reset(&r) do return r.failure
			r.rule_used = false
		case "edit_here", "edit_there":
			entry, v := number(last["e"]), number(last["v"])
			if op == "edit_here" {
				if !apply_local_edit(&r, entry, v) do return r.failure
			} else {
				engine.set_remote(&r.remote, entry, v)
			}
			if entry == 2 do r.rule_used = false
		case:
			diagnose(&r, "unexpected operation outside a run")
			return r.failure
		}
		if !compare(&r) do return r.failure
	}
	return .Match
}

main :: proc() {
	if len(os.args) < 2 {
		fmt.eprintln("usage: sync_run TRACE ...")
		os.exit(int(Replay_Result.Infrastructure))
	}
	for path in os.args[1:] {
		switch replay(path) {
		case .Match:
		case .Mismatch:
			fmt.eprintln("sync replay differs:", path)
			os.exit(int(Replay_Result.Mismatch))
		case .Infrastructure:
			fmt.eprintln("sync replay infrastructure failure:", path)
			os.exit(int(Replay_Result.Infrastructure))
		}
		free_all(context.temp_allocator)
	}
	if !coverage_check.check({
		{"create", coverage.create > 0}, {"update", coverage.update > 0}, {"delete", coverage.delete > 0},
		{"pull", coverage.pull > 0}, {"delete_local", coverage.delete_local > 0},
		{"continued", coverage.continued > 0}, {"same", coverage.same > 0},
		{"settled_with", coverage.settled_with > 0}, {"settled_without", coverage.settled_without > 0},
		{"settled_deleted", coverage.settled_deleted > 0},
		{"crash_save_vault", coverage.crash[.Save_Vault] > 0}, {"crash_save_state", coverage.crash[.Save_State] > 0},
		{"crash_send", coverage.crash[.Send] > 0}, {"crash_take", coverage.crash[.Take] > 0},
		{"crash_finish", coverage.crash[.Finish] > 0},
	}, "sync replay coverage incomplete") {
		os.exit(int(Replay_Result.Infrastructure))
	}
	fmt.printf("Replayed %d sync traces\n", len(os.args) - 1)
}
