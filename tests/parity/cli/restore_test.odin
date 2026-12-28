package parity_cli

import "core:mem/virtual"
import "core:testing"

import "../../../src/cli"

@(test)
restore_password_flag_defaults_and_values :: proc(t: ^testing.T) {
	// T35:33, :55. Dispatch tests exercise arity, invalid flags and restore I/O.
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) do return
	arena: virtual.Arena
	if !testing.expect_value(t, virtual.arena_init_growing(&arena), nil) do return
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	for row in ([?]struct { args: []string, fd: int, toggled: bool }{
		{{"restore", "archive.zip"}, -1, false},
		{{"restore", "--current-stdin", "--current-fd", "3", "--force-tty", "--include-bootstrap", "archive.zip"}, 3, true},
	}) {
		i := cli.Invocation{args = row.args, env = &f.bench.rt.env}
		p: cli.Parsed
		next, err := cli.parse(&i, &p, &f.bench.rt.stdout, &f.bench.rt.stderr)
		if !expect(t, err, 0) || !testing.expect_value(t, next, cli.Next.Run) do continue
		o, restored := p.command.(cli.Restore)
		if !testing.expect(t, restored) do continue
		testing.expect_value(t, o.archive, "archive.zip")
		testing.expect_value(t, o.current_fd, row.fd)
		testing.expect_value(t, o.current_stdin, row.toggled)
		testing.expect_value(t, o.force_tty, row.toggled)
		testing.expect_value(t, o.include_bootstrap, row.toggled)
	}
}
