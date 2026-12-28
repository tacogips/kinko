package parity_process

import "core:os"
import "core:strings"
import "core:testing"

import "../../../src/process"
import "../../fixture"

@(test)
TestMissingSecretChild :: proc(t: ^testing.T) {
	a := context.temp_allocator
	path := helper_path(t)
	b: fixture.Bench
	fixture.make_runtime(t, &b)
	out := strings.concatenate({b.root, "/marker"}, a) or_else ""
	for item in ([3]struct { env: []string, expected: string }{
		{nil, "unset"},
		{{"MIGRATION_CHILD="}, "set:"},
		{{"MIGRATION_CHILD=synthetic"}, "set:synthetic"},
	}) {
		child, start := process.start_child(path, {path, "env", out, "MIGRATION_CHILD"}, item.env, a, a)
		if !testing.expect(t, start.kind == .None, start.text) do return
		status, wait := process.wait_child(child, a)
		testing.expect(t, wait.kind == .None, wait.text)
		testing.expect_value(t, status.code, 0)
		got, err := os.read_entire_file(out, a)
		testing.expect(t, err == nil)
		testing.expect_value(t, string(got), item.expected)
		testing.expect(t, os.remove(out) == nil)
	}
}
