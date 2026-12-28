#+test
package parity_input

import "core:os"
import "core:testing"
import "core:time"

import "../../../src/app"
import "../../../src/fault"
import "../../../src/input"
import "../../../src/secret"

@(test)
TestNormalizeConfirmedPassword_TrimsBeforeComparison :: proc(t: ^testing.T) {
	first, second: secret.Secret
	secret.init(&first, context.allocator)
	defer secret.destroy(&first)
	secret.init(&second, context.allocator)
	defer secret.destroy(&second)
	if !testing.expect(t, secret.add(&first, transmute([]byte)string("  next-password-456  ")) == nil) do return
	if !testing.expect(t, secret.add(&second, transmute([]byte)string("next-password-456")) == nil) do return
	err := input.normalize_confirmed(&first, &second)
	defer fault.destroy(&err)
	testing.expect_value(t, err.kind, fault.Kind.None)
	testing.expect(t, secret.view(&first) == "next-password-456")
}

@(test)
TestReadPasswordFromFD_RejectsOversizedInput :: proc(t: ^testing.T) {
	when ODIN_OS == .Windows {
		check_fd_unsupported(t)
	} else {
		r, w, pipe_err := os.pipe()
		if !testing.expect(t, pipe_err == nil) do return
		defer testing.expect(t, os.close(r) == nil)
		payload: [4097]byte
		for &b in payload do b = 'a'
		written, write_err := os.write(w, payload[:])
		close_err := os.close(w)
		if !testing.expect(t, close_err == nil && write_err == nil && written == len(payload)) do return
		value: secret.Secret
		secret.init(&value, context.allocator)
		defer secret.destroy(&value)
		env := app.Environment{vars = {"KINKO_PASSWORD_FD_TIMEOUT=1s"}}
		err := input.read_fd(&env, int(os.fd(r)), &value)
		defer fault.destroy(&err)
		testing.expect_value(t, err.text, "password input exceeds maximum size (4096 bytes)")
		testing.expect(t, secret.view(&value) == "")
	}
}

@(test)
TestReadPasswordFromFD_TimesOutOnNonEOFStream :: proc(t: ^testing.T) {
	when ODIN_OS == .Windows {
		check_fd_unsupported(t)
	} else {
		r, w, pipe_err := os.pipe()
		if !testing.expect(t, pipe_err == nil) do return
		defer testing.expect(t, os.close(r) == nil)
		defer testing.expect(t, os.close(w) == nil)
		value: secret.Secret
		secret.init(&value, context.allocator)
		defer secret.destroy(&value)
		env := app.Environment{vars = {"KINKO_PASSWORD_FD_TIMEOUT=50ms"}}
		err := input.read_fd(&env, int(os.fd(r)), &value)
		defer fault.destroy(&err)
		testing.expect_value(t, err.text, "password input read timed out after 50ms")
	}
}

when ODIN_OS == .Windows {
	check_fd_unsupported :: proc(t: ^testing.T) {
		r, w, pipe_err := os.pipe()
		if !testing.expect(t, pipe_err == nil) do return
		defer testing.expect(t, os.close(r) == nil)
		defer testing.expect(t, os.close(w) == nil)
		value: secret.Secret
		secret.init(&value, context.allocator)
		defer secret.destroy(&value)
		err := input.read_fd(nil, int(os.fd(r)), &value)
		defer fault.destroy(&err)
		testing.expect_value(t, err.text, "fd password input is not supported on this platform; use --current-stdin/--new-stdin")
	}
}

@(test)
TestPasswordFDReadTimeout_InvalidEnvFallsBackToDefault :: proc(t: ^testing.T) {
	fallbacks := []string{"KINKO_PASSWORD_FD_TIMEOUT=invalid", "KINKO_PASSWORD_FD_TIMEOUT=", "KINKO_PASSWORD_FD_TIMEOUT=0", "KINKO_PASSWORD_FD_TIMEOUT=-10ms"}
	for raw in fallbacks {
		env := app.Environment{vars = {raw}}
		testing.expect_value(t, input.fd_read_timeout(&env), input.DEFAULT_FD_TIMEOUT)
	}
	env := app.Environment{vars = {"KINKO_PASSWORD_FD_TIMEOUT=\t1.5ms "}}
	testing.expect_value(t, input.fd_read_timeout(&env), 1500 * time.Microsecond)
	testing.expect_value(t, input.fd_read_timeout(nil), 5 * time.Second)
}
