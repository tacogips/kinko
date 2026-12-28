package parity_process

import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"

import "../../../src/fault"
import "../../../src/process"
import "../../../src/secret"
import "../../fixture"

helper_path :: proc(t: ^testing.T) -> string {
	path := os.get_env("KINKO_TEST_CHILD_HELPER", context.temp_allocator)
	testing.expect(t, path != "", "package_checks must build child_helper")
	return path
}

run_helper :: proc(t: ^testing.T, a: mem.Allocator, limit: int, timeout: i64, stdin: []byte, words: ..string) -> process.Result {
	args, err := make([]string, 1 + len(words), a)
	if !testing.expect(t, err == nil) do return {failure = .Start}
	args[0] = helper_path(t)
	copy(args[1:], words)
	return process.run_captured(nil, {path = args[0], argv = args, stdin = stdin, timeout_ns = timeout, stdout_limit = limit}, a, a)
}

@(test)
exec_environment_and_words :: proc(t: ^testing.T) {
	a := context.temp_allocator
	path := helper_path(t)
	b: fixture.Bench
	fixture.make_runtime(t, &b)
	out := strings.concatenate({b.root, "/arguments"}, a) or_else ""
	env, merge := process.child_env({"OLD=parent", "OLD=ignored", "KEEP=yes"}, {{"OLD", "new"}}, a)
	if !testing.expect(t, merge.kind == .None, merge.text) do return
	child, err := process.start_child(path, {"synthetic argv0", "args", out, "--", "", "sp ace", "a\"b", "a \\"}, env, a, a)
	if !testing.expect(t, err.kind == .None, err.text) do return
	status, wait := process.wait_child(child, a)
	testing.expect(t, wait.kind == .None && status.code == 0, wait.text)
	bytes, read := os.read_entire_file(out, a)
	testing.expect(t, read == nil)
	testing.expect_value(t, string(bytes), "synthetic argv0\x00--\x00\x00sp ace\x00a\"b\x00a \\\x00")

	child, err = process.start_child(path, {path, "environ", out}, env, a, a)
	if !testing.expect(t, err.kind == .None, err.text) do return
	status, wait = process.wait_child(child, a)
	testing.expect(t, wait.kind == .None && status.code == 0, wait.text)
	bytes, read = os.read_entire_file(out, a)
	testing.expect(t, read == nil)
	testing.expect(t, strings.contains(string(bytes), "KEEP=yes\x00"))
	testing.expect(t, strings.contains(string(bytes), "OLD=new\x00"))
	testing.expect(t, !strings.contains(string(bytes), "OLD=parent\x00"))
}

@(test)
merge_env_rules :: proc(t: ^testing.T) {
	a := context.allocator
	inherited := []string{"B=parent", "A=parent", "A=ignored", "B=ignored", "", "raw", "raw", "=c:=p", "=C:=q", "sysTemRoot=/system", "Ä=before", "\xff=before"}
	selected := []process.Env_Pair{{"b", "superseded"}, {"c", "3"}, {"ä", "after"}, {"b", "selected b"}, {"\uFFFD", "utf8"}, {"B", "selected B"}}
	expected_unix := []string{"A=parent", "raw", "raw", "=c:=p", "=C:=q", "sysTemRoot=/system", "Ä=before", "\xff=before", "B=selected B", "b=selected b", "c=3", "ä=after", "\uFFFD=utf8"}
	expected_windows := []string{"A=parent", "raw", "raw", "=c:=p", "sysTemRoot=/system", "b=selected b", "c=3", "ä=after", "\uFFFD=utf8"}
	for windows in ([2]bool{false, true}) {
		env, err := process.merge_env(inherited, selected, windows, a)
		defer {
			for s in env do delete(s, a)
			delete(env, a)
			fault.destroy(&err)
		}
		testing.expect(t, err.kind == .None, err.text)
		testing.expect(t, slice.equal(env, expected_windows if windows else expected_unix))
	}
	env, err := process.merge_env(nil, nil, true, a)
	defer {
		for s in env do delete(s, a)
		delete(env, a)
		fault.destroy(&err)
	}
	testing.expect(t, err.kind == .None && slice.equal(env, []string{"SYSTEMROOT="}))

	_, err = process.merge_env({"A=bad\x00value", "A=clean"}, nil, false, a)
	testing.expect_value(t, err.text, "exec: environment variable contains NUL")
	_, err = process.merge_env(nil, {{"A", "bad\x00value"}, {"A", "clean"}}, true, a)
	testing.expect_value(t, err.text, "exec: environment variable contains NUL")
}

@(test)
capture_streams_status_and_limits :: proc(t: ^testing.T) {
	a := context.temp_allocator
	result := run_helper(t, a, 20 << 20, 10_000_000_000, nil, "streams", "20971520", "20971520", "7")
	testing.expect(t, result.failure == .None, result.text)
	testing.expect_value(t, result.code, 7)
	testing.expect_value(t, result.text, "exit status 7")
	testing.expect_value(t, len(result.stdout), 20 << 20)
	testing.expect_value(t, len(result.stderr), 1 << 20)
	testing.expect(t, result.stderr_truncated)
	for b in result.stdout {
		if b != 'o' {
			testing.expect(t, false, "wrong stdout byte")
			break
		}
	}
	for b in result.stderr {
		if b != 'e' {
			testing.expect(t, false, "wrong stderr byte")
			break
		}
	}

	for limit in ([2]int{128, 127}) {
		result = run_helper(t, a, limit, 5_000_000_000, nil, "streams", "128", "0", "0")
		testing.expect_value(t, result.failure, .None if limit == 128 else .Too_Large)
	}
}

@(test)
capture_deadline :: proc(t: ^testing.T) {
	for form in ([2]string{"sleep", "close-streams"}) {
		result := run_helper(t, context.temp_allocator, 64, 80_000_000, nil, form)
		testing.expect_value(t, result.failure, .Timeout)
	}
}

@(test)
start_validation :: proc(t: ^testing.T) {
	a := context.temp_allocator
	path := helper_path(t)
	nul_path := strings.concatenate({path, "\x00suffix"}, a) or_else ""
	invalid_nul := strings.concatenate({"fork/exec ", nul_path, ": invalid argument"}, a) or_else ""
	invalid_arg := strings.concatenate({"fork/exec ", path, ": invalid argument"}, a) or_else ""
	for c in ([3]struct { path: string, argv, env: []string, text: string }{
		{nul_path, {path}, nil, invalid_nul},
		{path, {path, "exit\x00ignored"}, nil, invalid_arg},
		{path, {path, "exit", "0"}, {"X=a\x00b"}, "exec: environment variable contains NUL"},
	}) {
		_, err := process.start_child(c.path, c.argv, c.env, a, a)
		testing.expect_value(t, err.text, c.text)
		result := process.run_captured(nil, {path = c.path, argv = c.argv, env = c.env}, a, a)
		testing.expect_value(t, result.failure, .Start)
		testing.expect_value(t, result.text, c.text)
	}
}

@(test)
native_args_are_wiped :: proc(t: ^testing.T) {
	a := context.allocator
	path := helper_path(t)
	needle := []byte{'m', 'a', 'r', 'k', 'e', 'r', '5', '6', '1'}
	// For Windows the native strings contain UTF-16 units.
	wide := [18]byte{}
	for b, i in needle do wide[2 * i] = b
	w: fixture.Wiping
	backing := fixture.wiping_allocator(&w, {needle, wide[:]})
	child, err := process.start_child(path, {path, "exit", "0", "marker561"}, {"KEY=marker561"}, backing, a)
	defer fault.destroy(&err)
	if testing.expect(t, err.kind == .None, err.text) {
		status, wait := process.wait_child(child, a)
		defer fault.destroy(&wait)
		defer delete(status.text, a)
		testing.expect(t, wait.kind == .None, wait.text)
	}
	testing.expect(t, !w.failed && w.blocks == nil && w.freed > 0)
}

Fail_Allocator :: struct {
	backing: mem.Allocator,
	seen, fail_at: int,
}

fail_alloc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	f := (^Fail_Allocator)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.seen += 1
		if f.seen == f.fail_at do return nil, .Out_Of_Memory
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old, old_size, loc)
}

@(test)
allocation_failure_cleanup :: proc(t: ^testing.T) {
	a := context.allocator
	path := helper_path(t)
	// Each underlying native allocation fails in turn, then one succeeds.
	saw_success := false
	for i in 1..=24 {
		f := Fail_Allocator{a, 0, i}
		backing := mem.Allocator{fail_alloc, &f}
		child, start := process.start_child(path, {path, "exit", "0"}, {"KEY=test"}, backing, a)
		if start.kind != .None {
			fault.destroy(&start)
			continue
		}
		status, wait := process.wait_child(child, a)
		testing.expect(t, wait.kind == .None && status.code == 0, wait.text)
		fault.destroy(&wait)
		delete(status.text, a)
		saw_success = true
		break
	}
	testing.expect(t, saw_success)

	saw_success = false
	for i in 1..=16 {
		f := Fail_Allocator{a, 0, i}
		backing := mem.Allocator{fail_alloc, &f}
		env, err := process.merge_env({"A=before"}, {{"A", "after"}, {"B", "yes"}}, true, backing)
		if err.kind == .None {
			testing.expect(t, slice.equal(env, []string{"A=after", "B=yes", "SYSTEMROOT="}))
			for s in env do delete(s, backing)
			delete(env, backing)
			saw_success = true
			break
		}
		testing.expect(t, err.kind == .Out_Of_Memory && env == nil)
		fault.destroy(&err)
	}
	testing.expect(t, saw_success)
}

@(test)
capture_result_uses_secret_allocator :: proc(t: ^testing.T) {
	arena: secret.Arena
	secret.arena_init(&arena, context.allocator)
	defer secret.arena_destroy(&arena)
	a := secret.arena_allocator(&arena)
	result := run_helper(t, a, 32, 5_000_000_000, nil, "streams", "4", "3", "0")
	testing.expect(t, result.failure == .None, result.text)
	testing.expect_value(t, string(result.stdout), "oooo")
	testing.expect_value(t, string(result.stderr), "eee")
}
