package main

import "core:fmt"
import "core:os"
import "core:strconv"

import "../../../../src/process"

main :: proc() {
	if len(os.args) < 3 do os.exit(2)
	a := context.temp_allocator
	switch os.args[1] {
	case "helper-path":
		if len(os.args) != 4 || os.set_working_directory(os.args[3]) != nil do os.exit(2)
		path, err := process.helper_path(os.args[2], a)
		if err.kind == .Not_Found do os.exit(1)
		if err.kind != .None do os.exit(2)
		if _, write_err := os.write_string(os.stdout, path); write_err != nil do os.exit(2)
	case "version":
		env, env_err := os.environ(a)
		if env_err != nil do os.exit(2)
		path, lookup := process.find_program(os.args[2], env, a)
		if lookup.kind != .None {
			fmt.eprintln(lookup.text)
			os.exit(1)
		}
		result := process.run_captured(nil, {path = path, argv = {path, "--version"}, timeout_ns = 5_000_000_000, stdout_limit = 1 << 20}, a, a)
		if result.text != "" do fmt.eprintln(result.text)
		if result.failure != .None do os.exit(1)
		os.write(os.stdout, result.stdout)
		os.write(os.stderr, result.stderr)
		os.exit(result.code)
	case "closed":
		if len(os.args) != 4 do os.exit(2)
		mask, ok := strconv.parse_int(os.args[3])
		if !ok do os.exit(2)
		os.exit(closed_streams(os.args[2], mask))
	case:
		os.exit(2)
	}
}
