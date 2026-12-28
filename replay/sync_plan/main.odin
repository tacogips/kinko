package main

import coverage_check "../coverage"

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:mem/virtual"
import "core:os"
import "core:strconv"
import "core:strings"
import "../../src/bws/format"
import "../../src/fault"
import "../../src/sync"
import "../../src/sync/kernel"
import "../../src/sync/model"
import peer "../../tests/fixture/sync_plan"

PROVIDER :: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
MACHINE :: "0123456789abcdef"
KEY :: "ITEM"
VALUES :: [?]string{"", "fixture-one", "fixture-two"}

value_text :: proc(v: int) -> string {
	values := VALUES
	return values[v]
}

Copy :: struct { value, record, revision: int }
Step :: struct { op: string, value: int, side: kernel.Side, by: kernel.Resolution, keep, key_out: bool }
Simulation :: struct {
	here, clock: int,
	there: Copy,
	history: [64]int,
	text: string,
	deleted: bool,
}
Coverage :: struct { pull, push, excluded, conflict, owner_only, remote_write, local_write, deleted: bool }
coverage: Coverage

read_number :: proc(value: json.Value) -> int {
	o, ok := value.(json.Object)
	if !ok do return -1
	text, is_string := o["#bigint"].(string)
	if !is_string do return -1
	n, valid := strconv.parse_int(text, 10)
	return n if valid && n >= 0 else -1
}

read_tag :: proc(v: json.Value) -> string {
	o, ok := v.(json.Object)
	if !ok do return ""
	return o["tag"].(string) or_else ""
}

read_copy :: proc(v: json.Value) -> Copy {
	o, ok := v.(json.Object)
	if !ok do return {-1, -1, -1}
	return {read_number(o["v"]), read_number(o["id"]), read_number(o["rev"])}
}

read_step :: proc(v: json.Value) -> (Step, bool) {
	o, ok := v.(json.Object)
	if !ok do return {}, false
	step: Step
	step.op, ok = o["op"].(string)
	if !ok do return {}, false
	step.key_out, ok = o["key_out"].(bool)
	if !ok do return {}, false
	step.value = read_number(o["v"])
	if step.value < 0 || step.value >= len(VALUES) do return {}, false
	switch read_tag(o["side"]) {
	case "Side_Local": step.side = .Local
	case "Side_Remote": step.side = .Remote
	case: return {}, false
	}
	switch read_tag(o["mode"]) {
	case "Delete_Mode_Auto":
	case "Delete_Mode_Keep": step.keep = true
	case: return {}, false
	}
	switch read_tag(o["by"]) {
	case "Resolution_None":
	case "Resolution_Local": step.by = .Local
	case "Resolution_Remote": step.by = .Remote
	case "Resolution_Delete_Local": step.by = .Delete_Local
	case "Resolution_Delete_Remote": step.by = .Delete_Remote
	case "Resolution_Skip": step.by = .Skip
	case: return {}, false
	}
	return step, true
}

record_edit :: proc(s: ^Simulation, value: int) -> bool {
	if s.clock >= len(s.history)-1 do return false
	s.clock += 1
	s.history[s.clock] = value
	if value == 0 {
		s.there = {}
	} else {
		if s.there.record == 0 do s.there.record = s.clock
		s.there.value, s.there.revision = value, s.clock
	}
	return true
}

make_record :: proc(id: model.Identity, c: Copy, f: ^model.Format, a: mem.Allocator) -> (model.Record, bool) {
	if c.value == 0 do return {}, false
	r: model.Record
	if f.has_metadata {
		name, note, err := f.intended(id, a)
		if err.kind != .None do return {}, false
		attrs, alloc_err := make([]model.Attribute, 2, a)
		if alloc_err != nil do return {}, false
		attrs[0] = {format.PROJECT, id.realm}
		attrs[1] = {format.ORGANIZATION, "fixture-org"}
		r = {name = name, metadata = note, value = value_text(c.value), attributes = attrs}
	} else {
		r = peer.peer_record(id, value_text(c.value), a)
	}
	r.id, r.revision = fmt.tprintf("%d", c.record), fmt.tprintf("%d", c.revision)
	return r, true
}

read_stored :: proc(s: ^Simulation, f: ^model.Format, a: mem.Allocator) -> (model.Stored, fault.Error) {
	if s.text == "" do return {}, {}
	return f.open_state(s.text, a)
}

apply_sync :: proc(s: ^Simulation, input: Step, f: ^model.Format, persistent: mem.Allocator, a: mem.Allocator) -> bool {
	c := model.Context{boundary = {identity = PROVIDER}, machine = MACHINE}
	if f.has_metadata {
		c.boundary.realm = "fixture-realm"
		c.boundary.attributes = {{format.ENDPOINT, "https://example.invalid"}, {format.PROJECT, c.boundary.realm}}
	}
	id := model.Identity{provider = PROVIDER, machine = MACHINE, realm = c.boundary.realm, scope = model.SCOPE_SHARED, key = KEY}
	options: sync.Selector_Options
	if input.key_out do options.exclude_keys = {KEY}
	selector, err := sync.make_selector(options, a)
	if err.kind != .None do return false
	stored, stored_err := read_stored(s, f, a)
	if stored_err.kind != .None {
		fmt.eprintln("open state:", stored_err.text)
		return false
	}
	local_array := [1]sync.Local{{scope = {shared = true}, key = KEY, value = value_text(s.here)}}
	remote_array: [1]model.Record
	remote_array[0], _ = make_record(id, s.there, f, a)
	op := model.Operation.Pull if input.side == .Local else .Push
	coverage.pull = coverage.pull || op == .Pull
	coverage.push = coverage.push || op == .Push
	plan, plan_err := sync.build_plan({
		operation = op, ctx = &c, format = f, selector = &selector, stored = &stored,
		local = local_array[:int(s.here != 0)], records = remote_array[:int(s.there.value != 0)],
	}, a)
	if plan_err.kind == .Empty_Selection {
		coverage.excluded = coverage.excluded || input.key_out
		return true
	}
	if plan_err.kind != .None {
		fmt.eprintln("build plan:", plan_err.text)
		return false
	}
	coverage.conflict = coverage.conflict || len(plan.conflicts) != 0
	before := plan
	entry := model.entry_id(id)
	rule := [1]sync.Rule{{model.digest_text(&entry), input.by}}
	policy: sync.Conflict_Policy
	var_rules: []sync.Rule
	switch input.by {
	case .None:
	case .Local: policy = .Local
	case .Remote: policy = .Remote
	case .Skip: policy = .Skip
	case .Delete_Local, .Delete_Remote: var_rules = rule[:]
	}
	policy_err := sync.resolve_conflicts(&plan, f, policy, var_rules, false, a)
	if policy != .Fail && len(before.conflicts) != 0 {
		as_rule := before
		rule_err := sync.resolve_conflicts(&as_rule, f, .Fail, rule[:], false, a)
		if policy_err.kind != rule_err.kind || policy_err.text != rule_err.text || plan.digest != as_rule.digest {
			fmt.eprintln("conflict policy and equivalent rule disagree")
			return false
		}
	}
	if policy_err.kind != .None {
		return strings.has_prefix(policy_err.text, "resolution rule ") || strings.has_prefix(policy_err.text, "resolve conflict ")
	}
	mode := kernel.Delete_Mode.Keep if input.keep else .Auto
	if invalid := sync.limit_deletions(&plan, f, mode, true, a); invalid.kind != .None {
		return strings.has_prefix(invalid.text, "remote deletion ")
	}
	if invalid := model.check_plan(&plan, f, a); invalid.kind != .None {
		fmt.eprintln("check plan:", invalid.text)
		return false
	}
	if len(plan.actions) != 1 do return false
	action := &plan.actions[0]
	effect := kernel.effect(input.side, action.kind, action.resolution)
	change := model.Change{id = entry, what = kernel.baseline_after(action.kind, effect, action.remote)}
	switch effect {
	case .None:
	case .Write_Local:
		coverage.local_write = true
		s.here = s.there.value
	case .Write_Remote:
		coverage.remote_write = true
		if !record_edit(s, s.here) do return false
	case .Delete_Local:
		s.deleted = s.deleted || s.here != 0
		s.here = 0
	case .Delete_Remote:
		s.deleted = s.deleted || s.there.value != 0
		s.there = {}
	}
	coverage.deleted = coverage.deleted || s.deleted
	if change.what == .Record {
		if s.there.value == 0 do return false
		remote, ok := make_record(id, s.there, f, a)
		if !ok do return false
		rows := [1]model.Record{remote}
		observed, observe_err := f.observe(&c, rows[:], a)
		if observe_err.kind != .None || len(observed) != 1 do return false
		pin := observed[0].pin
		change.baseline = {
			id = entry, identity = id, boundary = pin.boundary, record_id = pin.id,
			name = pin.name, revision = pin.revision, value_sha256 = pin.value_sha256,
		}
		change.owner = model.Owner{id = entry, identity = id, provider_identity = id.provider, record_id = pin.id, revision = pin.revision}
	}
	changes := [1]model.Change{change}
	text, write_err := f.write_state(&stored, &model.Edit{ctx = &c, changes = changes[:]}, a)
	if write_err.kind != .None {
		fmt.eprintln("write state:", write_err.text)
		return false
	}
	cloned, alloc_err := strings.clone(text, persistent)
	if alloc_err != nil do return false
	delete(s.text, persistent)
	s.text = cloned
	return true
}

actual_state :: proc(s: ^Simulation, f: ^model.Format, a: mem.Allocator) -> (base, owner: Copy, ok: bool) {
	stored, err := read_stored(s, f, a)
	if err.kind != .None {
		fmt.eprintln("open persisted state:", err.text)
		return {}, {}, false
	}
	state, failure := f.read_state(&stored, nil, a)
	if failure.kind != .None || len(state.baselines) > 1 || len(state.owners) > 1 {
		fmt.eprintln("read persisted state:", failure.text)
		return {}, {}, false
	}
	for &b in state.baselines {
		base.record, ok = strconv.parse_int(b.record_id, 10)
		if !ok do return {}, {}, false
		base.revision, ok = strconv.parse_int(b.revision, 10)
		if !ok do return {}, {}, false
		for v in 1..<len(VALUES) {
			if model.sha256_hex(value_text(v)) == b.value_sha256 do base.value = v
		}
	}
	for &o in state.owners {
		owner.record, ok = strconv.parse_int(o.record_id, 10)
		if !ok do return {}, {}, false
		owner.revision, ok = strconv.parse_int(o.revision, 10)
		if !ok || owner.revision <= 0 || owner.revision > s.clock do return {}, {}, false
		owner.value = s.history[owner.revision]
	}
	coverage.owner_only = coverage.owner_only || (owner.value != 0 && base.value == 0)
	return base, owner, true
}

replay_format :: proc(path: string, rows: json.Array, f: ^model.Format, persistent: mem.Allocator) -> bool {
	s: Simulation
	for entry, i in rows {
		row, ok := entry.(json.Object)
		if !ok do return false
		step, valid := read_step(row["last"])
		if !valid do return false
		scratch: virtual.Arena
		if virtual.arena_init_growing(&scratch) != nil do return false
		defer virtual.arena_destroy(&scratch)
		a := virtual.arena_allocator(&scratch)
		switch step.op {
		case "init": valid = i == 0
		case "edit_here": s.here = step.value
		case "edit_there": valid = record_edit(&s, step.value)
		case "sync": valid = apply_sync(&s, step, f, persistent, a)
		case: valid = false
		}
		b, o, read_ok := actual_state(&s, f, a)
		deleted, has_deleted := row["deleted"].(bool)
		if !valid || !read_ok || !has_deleted || deleted != s.deleted ||
		   read_number(row["here"]) != s.here || read_number(row["clock"]) != s.clock ||
		   read_copy(row["there"]) != s.there || read_copy(row["base"]) != b || read_copy(row["owner"]) != o {
			fmt.eprintln(path, "step", i, step, "format metadata", f.has_metadata, "here", s.here, "there", s.there, "base", b, "owner", o, "deleted", s.deleted)
			return false
		}
		free_all(context.temp_allocator)
	}
	return true
}

replay :: proc(path: string) -> bool {
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != nil do return false
	defer virtual.arena_destroy(&arena)
	a := virtual.arena_allocator(&arena)
	bytes, err := os.read_entire_file(path, a)
	if err != nil do return false
	value, parse_err := json.parse(bytes, .JSON, allocator = a)
	if parse_err != nil do return false
	trace, ok := value.(json.Object)
	if !ok do return false
	rows, is_array := trace["states"].(json.Array)
	if !is_array || len(rows) == 0 do return false
	return replay_format(path, rows, &format.FORMAT, a) && replay_format(path, rows, &peer.PEER_FORMAT, a)
}

main :: proc() {
	if len(os.args) < 2 do os.exit(2)
	for path in os.args[1:] {
		if !replay(path) do os.exit(1)
	}
	if !coverage_check.check({
		{"pull", coverage.pull}, {"push", coverage.push}, {"excluded", coverage.excluded},
		{"conflict", coverage.conflict}, {"owner_only", coverage.owner_only}, {"remote_write", coverage.remote_write},
		{"local_write", coverage.local_write}, {"deleted", coverage.deleted},
	}) {
		os.exit(2)
	}
	fmt.println("Replayed", len(os.args)-1, "sync planning traces with both formats")
}
