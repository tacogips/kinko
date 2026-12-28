#+build darwin, linux
package main

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import coverage_check "../coverage"
import "../../src/bws"
import "../../src/fault"
import "../../src/process"
import "../../src/provider"
import "../../src/storage"

VALUE :: "fixture-replay-value"
TOKEN :: "fixture-replay-token"
PROJECT :: "fixture-project"

State :: struct {
	event, op, result: string,
	legacy, exact, active, directory, ambiguous, exposed: bool,
	warnings, kills: int,
}
Coverage :: struct { exposed, timeout, held_pipe, limit_write, warned_again, refused, bad_json, nonzero, read_error, start_failed: bool }
Replay_Result :: enum int { Match = 0, Mismatch = 1, Infrastructure = 2 }

read_state :: proc(node: json.Value) -> (State, bool) {
	obj, ok := node.(json.Object)
	if !ok do return {}, false
	s: State
	for field in ([?]string{"event", "op", "result", "legacy", "exact", "active", "directory", "ambiguous", "exposed", "warnings", "kills"}) {
		value, exists := obj[field]
		if !exists do return {}, false
		switch field {
		case "event": s.event, ok = value.(string)
		case "op": s.op, ok = tag(value)
		case "result": s.result, ok = tag(value)
		case "legacy": s.legacy, ok = value.(bool)
		case "exact": s.exact, ok = value.(bool)
		case "active": s.active, ok = value.(bool)
		case "directory": s.directory, ok = value.(bool)
		case "ambiguous": s.ambiguous, ok = value.(bool)
		case "exposed": s.exposed, ok = value.(bool)
		case "warnings": s.warnings, ok = count(value)
		case "kills": s.kills, ok = count(value)
		}
		if !ok do return {}, false
	}
	return s, true
}

count :: proc(v: json.Value) -> (int, bool) {
	o, ok := v.(json.Object)
	if !ok do return 0, false
	s, found := o["#bigint"].(string)
	if !found do return 0, false
	return strconv.parse_int(s, 10)
}

tag :: proc(v: json.Value) -> (string, bool) {
	o, ok := v.(json.Object)
	if !ok do return "", false
	return o["tag"].(string)
}

observed_result :: proc(f: provider.Fault) -> string {
	switch f.class {
	case .None: return "Good"
	case .Refused: return "Refused"
	case .Timeout: return "Timed_Out"
	case .Bad_Response: return "Bad_Response"
	case .Rejected, .Transient, .Not_Found: return "Failed"
	}
	return ""
}

replay :: proc(path, root, executable: string, cov: ^Coverage, a: mem.Allocator) -> Replay_Result {
	data, io := os.read_entire_file(path, a)
	if io != nil do return .Infrastructure
	defer delete(data, a)
	value, err := json.parse(data, allocator = a)
	if err != .None do return .Infrastructure
	defer json.destroy_value(value, a)
	obj, ok := value.(json.Object)
	if !ok do return .Infrastructure
	rows, found := obj["states"].(json.Array)
	if !found || len(rows) == 0 do return .Infrastructure
	states, ae := make([]State, len(rows), a)
	if ae != nil do return .Infrastructure
	defer delete(states, a)
	for row, i in rows {
		s, valid := read_state(row)
		if !valid do return .Infrastructure
		states[i] = s
	}
	start := states[0]
	if start.event != "init" || start.active || start.directory || start.exposed || start.warnings != 0 || start.kills != 0 do return .Infrastructure
	script := Sim{root = root, version_exact = start.exact}
	table := simulated_ops(&script)
	output := strings.builder_make(a)
	defer strings.builder_destroy(&output)
	tmp := fmt.aprintf("TMPDIR=%s", root, allocator = a)
	bin := fmt.aprintf("KINKO_BWS_BIN=%s", executable, allocator = a)
	defer delete(tmp, a)
	defer delete(bin, a)
	settings := provider.Settings{
		env = {vars = {tmp, bin, "KINKO_BWS_ACCESS_TOKEN=" + TOKEN, "KINKO_BWS_PROJECT_ID=" + PROJECT}},
		stderr = {stream = strings.to_stream(&output)},
		runner = process.unix_runner(&table), backing = a,
	}
	if start.legacy do settings.options = {{"bws-transport", "cli-legacy", true}, {"allow-secret-argv", "true", true}}
	p, open_fault := bws.open(&settings, .Transfer, a)
	defer fault.destroy(&open_fault.err)
	if open_fault.err.kind != .None {
		if !script.version_started || open_fault.err.kind == .Out_Of_Memory do return .Infrastructure
		fmt.eprintln("[violation] BWS open rejected the scripted successful version probe")
		return .Mismatch
	}
	defer p.close(p.data)
	clean := observe_cleanup(&script)
	if clean == .Infrastructure do return clean
	if !script.version_started || script.invalid || clean != .Match {
		fmt.eprintln("[violation] BWS version probe disagrees with the model's initial state")
		return .Mismatch
	}
	script.started = false
	(^bws.Adapter)(p.data).client.stdout_limit = 1024
	for i := 1; i < len(states); {
		begin := states[i]
		if begin.event != "begin" do return .Infrastructure
		end := i
		for end < len(states) && states[end].active do end += 1
		if end == len(states) do break
		last := states[end]
		script.steps, script.at, script.op = states[i + 1:end + 1], 0, begin.op
		script.clock = 0
		previous_warnings := strings.count(strings.to_string(output), bws.ARGV_WARNING)
		batch: provider.Batch
		f: provider.Fault
		switch begin.op {
		case "Read": batch, f = p.list(p.data, a)
		case "Write": batch, f = p.create(p.data, {name = "ITEM", value = VALUE, metadata = "note"}, a)
		case "Delete": f = p.remove(p.data, "item", a)
		case: return .Infrastructure
		}
		result := observed_result(f)
		ambiguous := begin.op != "Read" && provider.outcome_unknown(f)
		if result == "Good" && begin.op == "Write" {
			if len(batch.records) != 1 || batch.records[0].value != VALUE do script.invalid = true
		}
		allocation_failed := f.err.kind == .Out_Of_Memory
		provider.destroy_batch(&batch)
		fault.destroy(&f.err)
		if allocation_failed do return .Infrastructure
		warnings := strings.count(strings.to_string(output), bws.ARGV_WARNING)
		clean = observe_cleanup(&script)
		if clean == .Infrastructure do return clean
		if result != last.result || ambiguous != last.ambiguous || script.invalid || clean != .Match ||
		   warnings != last.warnings || script.kills != last.kills || script.exposed != last.exposed ||
		   (result == "Refused" && script.started) || (result != "Refused" && !script.at_end) {
			fmt.eprintf("call at state %d (%s): result %s/%s, kills %d/%d, warnings %d/%d, invalid %v\n",
				i, begin.op, result, last.result, script.kills, last.kills, warnings, last.warnings, script.invalid)
			return .Mismatch
		}
		cov.exposed |= script.exposed
		cov.timeout |= result == "Timed_Out"
		cov.held_pipe |= result == "Timed_Out" && script.status == 0 && script.kills == 0
		cov.limit_write |= begin.op == "Write" && ambiguous && script.output_limit
		cov.warned_again |= begin.op == "Write" && script.started && previous_warnings == 1
		cov.refused |= result == "Refused"
		cov.bad_json |= result == "Bad_Response" && script.json_bad && !script.output_limit
		cov.nonzero |= result == "Failed" && script.status == 0x100
		cov.read_error |= script.read_error
		cov.start_failed |= last.event == "start_fails"
		i = end + 1
		script.kills, script.started = 0, false
	}
	return .Match
}

observe_cleanup :: proc(sim: ^Sim) -> Replay_Result {
	if sim.home_len == 0 do return .Match
	_, e := storage.lstat(nil, string(sim.home[:sim.home_len]), context.allocator)
	defer fault.destroy(&e)
	if e.kind != .None && e.kind != .Not_Exist do return .Infrastructure
	if e.kind != .Not_Exist || (sim.started && !sim.waited) || sim.open_fds != {} do return .Mismatch
	return .Match
}

main :: proc() {
	a := context.allocator
	root, e := os.make_directory_temp("", "kinko-bws-replay-*", a)
	if e != nil do os.exit(2)
	bin := os.args[0]
	cov: Coverage
	result := Replay_Result.Match if len(os.args) > 1 else Replay_Result.Infrastructure
	for path in os.args[1:] {
		result = replay(path, root, bin, &cov, a)
		if result != .Match {
			fmt.eprintf("BWS replay %v on %s\n", result, path)
			break
		}
	}
	if result == .Match && !coverage_check.check({
		{"exposed", cov.exposed}, {"timeout", cov.timeout}, {"held_pipe", cov.held_pipe},
		{"limit_write", cov.limit_write}, {"warned_again", cov.warned_again}, {"refused", cov.refused},
		{"bad_json", cov.bad_json}, {"nonzero", cov.nonzero}, {"read_error", cov.read_error},
		{"start_failed", cov.start_failed},
	}) {
		result = .Infrastructure
	}
	if os.remove_all(root) != nil do result = .Infrastructure
	delete(root, a)
	if result != .Match do os.exit(int(result))
}
