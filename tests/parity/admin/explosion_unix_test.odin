#+build darwin, linux
#+test
package parity_admin

import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:thread"
import "core:time"

import "../../../src/admin"
import "../../../src/app"
import "../../fixture/pty"

Pty_Job :: struct { pair: pty.Pair, no_echo: ^bool, written: ^bool }

supply_terminal :: proc(job: Pty_Job) {
	fd := posix.FD(os.fd(job.pair.slave))
	deadline := time.tick_now()
	for time.tick_since(deadline) < 5 * time.Second {
		state: posix.termios
		if posix.tcgetattr(fd, &state) != nil do break
		if .ECHO not_in state.c_lflag {
			job.no_echo^ = true
			break
		}
		time.sleep(time.Millisecond)
	}
	line := transmute([]byte)string("pw\rn\r")
	n, err := os.write(job.pair.master, line)
	job.written^ = err == nil && n == len(line)
}

@(test)
TestVerifyExplosionPassword_TerminalPathUsesNoEchoReadSecret :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) do return
	pair: pty.Pair
	pty.open(t, &pair)
	if pair.slave == nil do return
	fd := posix.FD(os.fd(pair.slave))
	prior: posix.termios
	if !testing.expect(t, posix.tcgetattr(fd, &prior) == nil) do return
	prior.c_lflag |= {.ECHO}
	if !testing.expect(t, posix.tcsetattr(fd, .TCSANOW, &prior) == nil) do return
	observed, written: bool
	// lifetime: this test owns the PTY and both result cells until the join.
	worker := thread.create_and_start_with_poly_data(Pty_Job{pair, &observed, &written}, supply_terminal)
	if !testing.expect(t, worker != nil) do return
	f.bench.rt.stdin = app.Input{file = pair.slave}
	err := admin.explosion(&f.host)
	thread.destroy(worker)
	ok(t, err)
	testing.expect(t, written && observed)
	testing.expect_value(t, stdout(&f), "aborted\n")
	testing.expect(t, strings.contains(stderr(&f), "Re-enter password: \nAre you absolutely sure?"))
	restored: posix.termios
	testing.expect(t, posix.tcgetattr(fd, &restored) == nil && restored.c_lflag == prior.c_lflag)
	all_artifacts(t, &f)
}

@(test)
TestExplosionAcceptsRootAsTemporaryBase :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) do return
	f.vars[2] = "TMPDIR=/"
	send(&f, "pw\nn\n")
	ok(t, admin.explosion(&f.host))
	testing.expect_value(t, stdout(&f), "aborted\n")
	all_artifacts(t, &f)
}
