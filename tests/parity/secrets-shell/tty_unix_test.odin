#+test
#+build darwin, linux
package parity_secrets_shell

import "core:os"
import "core:strings"
import "core:testing"

import "../../../src/app"
import "../../../src/input"
import "../../../src/shell"
import "../../fixture/pty"

@(test)
TestPasswordVerificationInputForUsesTerminalSecretReader :: proc(t: ^testing.T) {
	pair: pty.Pair
	pty.open(t, &pair)
	if pair.slave == nil do return
	src := app.Input{file = pair.slave}
	defer app.destroy_input(&src)
	reader: input.Line_Reader
	defer input.line_reader_destroy(&reader)
	answers := input.answers(&src, &reader)
	testing.expect(t, answers.input == &src)
	testing.expect(t, answers.reader == nil)
	testing.expect(t, reader.input == nil)
}

@(test)
hook_enter_skips_confirmation_on_a_terminal :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "SAFE", VALUE)
	pair: pty.Pair
	pty.open(t, &pair)
	if pair.slave == nil do return
	reply := "no\n"
	n, err := os.write(pair.master, transmute([]byte)reply)
	if !testing.expect(t, err == nil && n == len(reply)) do return
	r.host.rt.stdin = {file = pair.slave}
	r.host.rt.stdout = {file = pair.slave}
	r.host.rt.opts.confirm = true
	check(t, shell.hook_enter(&r.host, {"bash"}))
	testing.expect_value(t, err_out(&r), "")
}

@(test)
import_uses_terminal_confirmation_with_file_input :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	file := filename(t, &r, "fixture.env", "A=" + VALUE + "\n")
	defer delete(file)
	pair: pty.Pair
	pty.open(t, &pair)
	if pair.slave == nil do return
	r.host.rt.stdin = {file = pair.slave}
	r.host.rt.opts.force = true
	reply := "no\n"
	n, err := os.write(pair.master, transmute([]byte)reply)
	if !testing.expect(t, err == nil && n == len(reply)) do return
	check(t, shell.import_scopes(&r.host, {shell = "posix", file = file}), 11, "aborted")
	testing.expect(t, strings.contains(err_out(&r), "Planned import:") &&
		strings.contains(err_out(&r), "repository-specific keys (1): A") &&
		strings.contains(err_out(&r), "Import 1 assignments"))
	expect_local_scope(t, &r, false, profile_present = false)
	audit_output(t, &r)

	reset_output(&r)
	reply = "yes\n"
	n, err = os.write(pair.master, transmute([]byte)reply)
	if !testing.expect(t, err == nil && n == len(reply)) do return
	check(t, shell.import_scopes(&r.host, {shell = "posix", file = file, confirm_with_values = true}))
	testing.expect(t, strings.contains(err_out(&r), "  [repository] A=" + VALUE + "\n"))
	testing.expect(t, value_free(out(&r)) && !strings.contains(err_out(&r), PASSWORD))
	expect_secret(t, &r, "A", VALUE)
}
