#+build darwin, linux
#+test
package parity_input

import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"

import "../../../src/app"
import "../../../src/fault"
import "../../../src/input"
import "../../../src/secret"
import "../../fixture"
import "../../fixture/pty"

@(test)
pty_descriptors_close_on_exec :: proc(t: ^testing.T) {
	pair: pty.Pair
	pty.open(t, &pair)
	if pair.slave == nil do return
	files := [2]^os.File{pair.master, pair.slave}
	for file in files {
		flags := posix.fcntl(posix.FD(os.fd(file)), .GETFD)
		testing.expect(t, flags != -1 && flags & posix.FD_CLOEXEC != 0, "PTY descriptor must close on exec")
	}
}

@(test)
terminal_password_wiped_after_allocation_failure :: proc(t: ^testing.T) {
	pair: pty.Pair
	pty.open(t, &pair)
	if pair.slave == nil do return
	// 80 bytes exceed the first allocation and fit in the private PTY's input queue.
	line :: "fixture-fixture-fixture-fixture-fixture-fixture-fixture-fixture-fixture-fixture-\n"
	n, write_err := os.write(pair.master, transmute([]byte)string(line))
	if !testing.expect(t, write_err == nil && n == len(line), "write private terminal input") do return
	src := app.Input{file = pair.slave, name = "pty slave"}
	stderr := strings.builder_make()
	defer strings.builder_destroy(&stderr)
	out := app.Output{stream = strings.to_stream(&stderr)}
	wiping: fixture.Wiping
	needles := [][]byte{transmute([]byte)string("fixture-")}
	backing := fixture.wiping_allocator(&wiping, needles)
	failing := Failing{backing, 1}
	value: secret.Secret
	secret.init(&value, {fail_after, &failing})
	defer secret.destroy(&value)
	err := input.read_secret(&src, &out, "Password: ", &value)
	defer fault.destroy(&err)
	testing.expect_value(t, err.kind, fault.Kind.Out_Of_Memory)
	testing.expect_value(t, value.used, 0)
	testing.expect(t, len(value.data) > 0, "the first allocation must succeed")
	for b in value.data do testing.expect_value(t, b, byte(0))
	secret.destroy(&value)
	testing.expect(t, wiping.blocks == nil && !wiping.failed)
	testing.expect_value(t, wiping.freed, 1)
	testing.expect_value(t, strings.to_string(stderr), "Password: \n")
}

@(test)
pty_uses_its_terminal_instead_of_the_shared_reader :: proc(t: ^testing.T) {
	pair: pty.Pair
	pty.open(t, &pair)
	if pair.slave == nil do return
	src := app.Input{file = pair.slave, name = "pty slave"}
	r: input.Line_Reader
	defer input.line_reader_destroy(&r)
	a := input.answers(&src, &r)
	testing.expect(t, a.reader == nil)
	current, next: secret.Secret
	secret.init(&current, context.allocator)
	defer secret.destroy(&current)
	secret.init(&next, context.allocator)
	defer secret.destroy(&next)
	opts := input.Change_Options{current_stdin = true, new_stdin = true, current_fd = -1, new_fd = -1}
	err := input.read_change(&src, nil, nil, opts, &current, &next)
	defer fault.destroy(&err)
	testing.expect_value(t, err.code, 11)
	testing.expect_value(t, err.text, "stdin is a TTY; non-interactive stdin mode is not allowed")
}
