#+test
package parity_cli_parser

import "core:mem"
import "core:strings"
import "core:testing"

import "../../../src/cli"
import "../../../src/fault"

@(private)
SECRET_MARKER :: "cr13-argv-probe-"

@(private)
expect_borrowed :: proc(t: ^testing.T, actual, original: string) {
	testing.expect(t, actual == original, "parsed text differs from argv")
	if original != "" do testing.expect(t, raw_data(actual) == raw_data(original), "parsed text should borrow argv")
}

@(test)
secret_arguments_borrow_argv :: proc(t: ^testing.T) {
	Case :: struct {
		args: []string,
		operands: []int,
		value_arg, value_offset: int,
	}
	cases := [?]Case{
		{{"set", "FIRST=cr13-argv-probe-first", "--shared", "--", "-SECOND=cr13-argv-probe-second=\x00", "EMPTY=", ""}, {1, 4, 5, 6}, -1, 0},
		{{"config", "set", "sync.example", "--", "-=cr13-argv-probe-config\x00"}, {2, 4}, -1, 0},
		{{"config", "set", "sync.empty", ""}, {2, 3}, -1, 0},
		{{"set-key", "KEY", "--value=cr13-argv-probe-earlier", "--value", "-cr13-argv-probe-last=\x00"}, {1}, 4, 0},
		{{"set-key", "--value", "cr13-argv-probe-earlier", "KEY", "--value==cr13-argv-probe-last"}, {3}, 4, len("--value=")},
		{{"set-key", "KEY", "--value=cr13-argv-probe-replaced", "--value="}, {1}, 3, len("--value=")},
		{{"set-key", "KEY", "--value", ""}, {1}, 3, 0},
		{{"set-key", "KEY"}, {1}, -1, 0},
	}
	for case_ in cases {
		buffer: [16 * 1024]byte
		arena: mem.Arena
		mem.arena_init(&arena, buffer[:])
		context.allocator = mem.arena_allocator(&arena)
		p: cli.Parsed
		parse_args(t, case_.args, &p)
		testing.expect(t, !strings.contains(string(buffer[:]), SECRET_MARKER), "secret bytes copied to the run arena")
		overflow: []string
		#partial switch command in p.command {
		case cli.Set:
			overflow = command.overflow[:]
			testing.expect(t, command.shared)
		case cli.Config_Set:
			overflow = command.overflow[:]
		case cli.Set_Key:
			overflow = command.overflow[:]
			given := case_.value_arg >= 0
			testing.expect_value(t, cli.flag_changed(&p, "value"), given)
			expected := case_.args[case_.value_arg][case_.value_offset:] if given else ""
			expect_borrowed(t, command.value, expected)
		case:
			testing.expect(t, false, "expected a command accepting secrets")
		}
		if !testing.expect(t, len(overflow) == len(case_.operands) && len(p.operands) == len(case_.operands)) do continue
		for arg, i in case_.operands {
			expect_borrowed(t, overflow[i], case_.args[arg])
			expect_borrowed(t, p.operands[i], case_.args[arg])
		}
	}
}

@(test)
secret_argument_syntax_errors :: proc(t: ^testing.T) {
	Case :: struct {args: []string, diagnostic: string}
	cases := [?]Case{
		{{"set", "KEY=cr13-argv-probe-set", "--bogus"}, "unknown flag: --bogus"},
		{{"set-key", "KEY", "--value=cr13-argv-probe-first", "--value", "cr13-argv-probe-second", "--value"},
			"flag needs an argument: --value"},
		{{"config", "set", "sync.example", "cr13-argv-probe-config", "extra"}, "accepts 2 arg(s), received 3"},
	}
	for case_ in cases {
		buffer: [16 * 1024]byte
		arena: mem.Arena
		mem.arena_init(&arena, buffer[:])
		context.allocator = mem.arena_allocator(&arena)
		invocation := cli.Invocation{args = case_.args}
		p: cli.Parsed
		next, err := cli.parse(&invocation, &p, nil, nil)
		defer fault.destroy(&err)
		testing.expect(t, next == .Done && err.code == 1 && err.kind == .Syntax)
		testing.expect_value(t, err.text, case_.diagnostic)
		testing.expect(t, p.command == nil && p.node == nil && len(p.operands) == 0)
		testing.expect(t, !strings.contains(string(buffer[:]), SECRET_MARKER), "secret bytes copied on syntax error")
	}
}

@(test)
secret_argument_allocation_failures :: proc(t: ^testing.T) {
	cases := [?][]string{
		{"set", "KEY=cr13-argv-probe-set"},
		{"set-key", "KEY", "--value=cr13-argv-probe-first", "--value", "cr13-argv-probe-second"},
		{"config", "set", "sync.example", "cr13-argv-probe-config"},
	}
	for args in cases {
		buffer: [16 * 1024]byte
		arena: mem.Arena
		mem.arena_init(&arena, buffer[:])
		probe := Failure_Probe{backing = mem.arena_allocator(&arena)}
		context.allocator = mem.Allocator{fail_one, &probe}
		invocation := cli.Invocation{args = args}
		p: cli.Parsed
		next, err := cli.parse(&invocation, &p, nil, nil)
		defer fault.destroy(&err)
		if !testing.expect(t, next == .Run && err.kind == .None && probe.calls > 0) do continue
		allocation_count := probe.calls
		for fail_at in 1..=allocation_count {
			buffer = {}
			mem.arena_init(&arena, buffer[:])
			probe.calls, probe.fail_at = 0, fail_at
			failed_next, failure := cli.parse(&invocation, &p, nil, nil)
			defer fault.destroy(&failure)
			testing.expect(t, failed_next == .Done && failure.kind == .Out_Of_Memory)
			testing.expect(t, p.command == nil && p.node == nil && p.changed == nil && len(p.operands) == 0)
			testing.expect(t, !strings.contains(string(buffer[:]), SECRET_MARKER), "secret bytes copied on allocation failure")
		}
	}
}
