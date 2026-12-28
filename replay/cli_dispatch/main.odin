package main

import coverage_check "../coverage"

import "core:encoding/json"
import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:slice"

import "../../src/app"
import "../../src/cli"
import "../../src/fault"

State :: struct {
	argc: int,
	argv: [6]string,
}

Coverage :: struct {
	help, failure, get, exec, push, verbatim: bool,
}

coverage: Coverage

append_word :: proc(s: ^State, row: json.Object) -> bool {
	word, valid := row["token"].(string)
	if !valid || s.argc >= len(s.argv) do return false
	// The trace arena owns every decoded string until the trace ends.
	s.argv[s.argc] = word
	s.argc += 1
	return true
}

idle :: proc(s: ^State, _: json.Object) -> bool {
	return s.argc == len(s.argv)
}

matches :: proc(s: ^State, row: json.Object) -> bool {
	expected_argv, valid_argv := row["argv"].(json.Array)
	if !valid_argv || len(expected_argv) != s.argc do return false
	for word, i in s.argv[:s.argc] {
		token, is_string := expected_argv[i].(string)
		if !is_string || token != word do return false
	}
	expected, valid := row["result"].(json.Object)
	if !valid do return false
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != nil do return false
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	defaults := app.Global_Options{profile = "default", path = ".", confirm = true}
	invocation := cli.Invocation{args = s.argv[:s.argc], defaults = defaults}
	parsed: cli.Parsed
	sink: app.Output
	next, err := cli.parse(&invocation, &parsed, &sink, &sink)
	defer fault.destroy(&err)

	outcome := "run"
	command, path, env: string
	force, reveal: bool
	words: []string
	if err.kind != .None {
		outcome = "error"
		coverage.failure = true
	} else if next == .Done {
		outcome = "help"
		coverage.help = true
	} else {
		command = cli.node_name(parsed.node)
		path, force = parsed.globals.path, parsed.globals.force
		words = parsed.operands
		#partial switch leaf in parsed.command {
		case cli.Get:
			coverage.get = true
			reveal = leaf.reveal
			if len(words) != 1 || leaf.key != words[0] do return false
		case cli.Exec:
			coverage.exec = true
			env = leaf.env
			coverage.verbatim = coverage.verbatim || (slice.contains(words, "--force") && !force)
		case cli.Sync_Push:
			coverage.push = true
		case:
			return false
		}
	}
	if next != .Run && (parsed.command != nil || parsed.globals.force || len(parsed.operands) != 0) {
		fmt.eprintln("parser published a handler payload for", outcome)
		return false
	}

	expected_words, ok := expected["words"].(json.Array)
	if !ok || len(expected_words) != len(words) {
		fmt.eprintln("operand count differs", words, expected["words"])
		return false
	}
	for word, i in words {
		actual_word, is_string := expected_words[i].(string)
		if !is_string || actual_word != word do return false
	}
	expected_outcome, has_outcome := expected["outcome"].(string)
	expected_command, has_command := expected["command"].(string)
	expected_force, has_force := expected["force"].(bool)
	expected_reveal, has_reveal := expected["reveal"].(bool)
	expected_path, has_path := expected["path"].(string)
	expected_env, has_env := expected["env"].(string)
	if !(has_outcome && has_command && has_force && has_reveal && has_path && has_env) ||
		expected_outcome != outcome || expected_command != command || expected_force != force ||
		expected_reveal != reveal || expected_path != path || expected_env != env {
		fmt.eprintln("actual", outcome, command, force, reveal, path, env, "argv", s.argv[:s.argc])
		return false
	}
	return true
}

replay :: proc(path: string) -> bool {
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != nil do return false
	defer virtual.arena_destroy(&arena)
	allocator := virtual.arena_allocator(&arena)
	bytes, read_err := os.read_entire_file(path, allocator)
	if read_err != nil {
		fmt.eprintln(path, read_err)
		return false
	}
	value, parse_err := json.parse(bytes, .JSON, allocator = allocator)
	if parse_err != nil {
		fmt.eprintln(path, parse_err)
		return false
	}
	trace, is_object := value.(json.Object)
	if !is_object do return false
	rows, is_array := trace["states"].(json.Array)
	if !is_array || len(rows) == 0 do return false
	state: State
	for entry, i in rows {
		row, row_ok := entry.(json.Object)
		if !row_ok do return false
		op, has_op := row["op"].(string)
		valid := false
		if has_op {
			switch op {
			case "init": valid = i == 0
			case "append": valid = i != 0 && append_word(&state, row)
			case "idle": valid = idle(&state, row)
			}
		}
		if !valid || !matches(&state, row) {
			fmt.eprintln(path, "step", i, "operation", op, "expected", row["result"])
			return false
		}
	}
	return true
}

main :: proc() {
	if len(os.args) < 2 do os.exit(2)
	for path in os.args[1:] {
		if !replay(path) do os.exit(1)
		free_all(context.temp_allocator)
	}
	if !coverage_check.check({
		{"help", coverage.help}, {"failure", coverage.failure}, {"get", coverage.get},
		{"exec", coverage.exec}, {"push", coverage.push}, {"verbatim", coverage.verbatim},
	}) {
		os.exit(2)
	}
	fmt.println("Replayed", len(os.args) - 1, "CLI traces")
}
