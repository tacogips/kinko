#+build darwin, linux
#+test
package parity_input

import "core:os"
import "core:sys/posix"
import "core:testing"

import "../../../src/app"
import "../../../src/fault"
import "../../../src/input"
import "../../../src/secret"
import "../../fixture"

@(test)
TestReadPasswordBytesFromFD_DoesNotLeaveOriginalFDNonblocking :: proc(t: ^testing.T) {
	r, w, pipe_err := os.pipe()
	if !testing.expect(t, pipe_err == nil) do return
	defer testing.expect(t, os.close(r) == nil)
	fd := posix.FD(os.fd(r))
	before := posix.fcntl(fd, .GETFL)
	payload: string = "secret-password\r\n"
	written, write_err := os.write(w, transmute([]byte)payload)
	close_err := os.close(w)
	if !testing.expect(t, close_err == nil && write_err == nil && written == len(payload)) do return
	if !testing.expect(t, before >= 0 && before & posix.O_NONBLOCK == 0) do return
	wiping: fixture.Wiping
	value: secret.Secret
	secret.init(&value, fixture.wiping_allocator(&wiping, {transmute([]byte)string("secret-password")}))
	defer testing.expect(t, !wiping.failed && wiping.blocks == nil && wiping.freed > 0)
	defer secret.destroy(&value)
	env := app.Environment{vars = {"KINKO_PASSWORD_FD_TIMEOUT=1s"}}
	err := input.read_fd(&env, int(fd), &value)
	defer fault.destroy(&err)
	testing.expect_value(t, err.kind, fault.Kind.None)
	testing.expect(t, secret.view(&value) == "secret-password")
	testing.expect_value(t, posix.fcntl(fd, .GETFL), before)
}

@(test)
TestReadPasswordBytesFromFD_RestoresBlockingModeOnTimeout :: proc(t: ^testing.T) {
	r, w, pipe_err := os.pipe()
	if !testing.expect(t, pipe_err == nil) do return
	defer testing.expect(t, os.close(r) == nil)
	defer testing.expect(t, os.close(w) == nil)
	value: secret.Secret
	secret.init(&value, context.allocator)
	defer secret.destroy(&value)
	env := app.Environment{vars = {"KINKO_PASSWORD_FD_TIMEOUT=50ms"}}
	fd := posix.FD(os.fd(r))
	flags := posix.fcntl(fd, .GETFL)
	if !testing.expect(t, flags >= 0 && flags & posix.O_NONBLOCK == 0) do return
	initial_flags := []i32{flags, flags | posix.O_NONBLOCK}
	for before in initial_flags {
		if !testing.expect(t, posix.fcntl(fd, .SETFL, before) == 0) do return
		err := input.read_fd(&env, int(fd), &value)
		defer fault.destroy(&err)
		testing.expect_value(t, err.text, "password input read timed out after 50ms")
		testing.expect_value(t, posix.fcntl(fd, .GETFL), before)
	}
}

@(test)
fd_size_limit_and_descriptor_range :: proc(t: ^testing.T) {
	r, w, pipe_err := os.pipe()
	if !testing.expect(t, pipe_err == nil) do return
	defer testing.expect(t, os.close(r) == nil)
	payload: [4096]byte
	for &b in payload do b = 'z'
	payload[len(payload) - 1] = '\n'
	written, write_err := os.write(w, payload[:])
	close_err := os.close(w)
	if !testing.expect(t, close_err == nil && write_err == nil && written == len(payload)) do return
	value: secret.Secret
	secret.init(&value, context.allocator)
	defer secret.destroy(&value)
	env := app.Environment{vars = {"KINKO_PASSWORD_FD_TIMEOUT=1s"}}
	err := input.read_fd(&env, int(os.fd(r)), &value)
	defer fault.destroy(&err)
	testing.expect_value(t, err.kind, fault.Kind.None)
	testing.expect(t, secret.view(&value) == string(payload[:len(payload) - 1]))
	when size_of(int) > size_of(i32) {
		out_of_range := input.read_fd(&env, int(os.fd(r)) + 1 << 32, &value)
		defer fault.destroy(&out_of_range)
		testing.expect_value(t, out_of_range.text, "dup file descriptor: bad file descriptor")
	}
}

@(test)
change_reads_both_descriptors_and_clears_current_on_second_failure :: proc(t: ^testing.T) {
	first_text: string = " fixture-current \r\n"
	second_text: string = " fixture-next \n"
	first := filled_pipe(t, first_text)
	if first == nil do return
	defer testing.expect(t, os.close(first) == nil)
	second := filled_pipe(t, second_text)
	if second == nil do return
	defer testing.expect(t, os.close(second) == nil)
	env := app.Environment{vars = {"KINKO_PASSWORD_FD_TIMEOUT=1s"}}
	wiping: fixture.Wiping
	allocator := fixture.wiping_allocator(&wiping, {transmute([]byte)string("fixture-current"), transmute([]byte)string("fixture-next")})
	defer testing.expect(t, !wiping.failed && wiping.blocks == nil && wiping.freed == 2)
	current, next: secret.Secret
	secret.init(&current, allocator)
	defer secret.destroy(&current)
	secret.init(&next, allocator)
	defer secret.destroy(&next)
	o := input.Change_Options{current_fd = int(os.fd(first)), new_fd = int(os.fd(second))}
	err := input.read_change(nil, nil, &env, o, &current, &next)
	defer fault.destroy(&err)
	testing.expect_value(t, err.kind, fault.Kind.None)
	testing.expect(t, secret.view(&current) == " fixture-current ")
	testing.expect(t, secret.view(&next) == " fixture-next ")

	third := filled_pipe(t, first_text)
	if third == nil do return
	defer testing.expect(t, os.close(third) == nil)
	o.current_fd = int(os.fd(third))
	o.new_fd = int(max(i32))
	invalid := input.read_change(nil, nil, &env, o, &current, &next)
	defer fault.destroy(&invalid)
	testing.expect_value(t, invalid.code, fault.EXIT_POLICY)
	testing.expect_value(t, invalid.text, "dup file descriptor: bad file descriptor")
	testing.expect(t, secret.view(&current) == "" && secret.view(&next) == "")
}

filled_pipe :: proc(t: ^testing.T, payload: string) -> ^os.File {
	r, w, pipe_err := os.pipe()
	if !testing.expect(t, pipe_err == nil) do return nil
	written, write_err := os.write(w, transmute([]byte)payload)
	close_err := os.close(w)
	if !testing.expect(t, close_err == nil && write_err == nil && written == len(payload)) {
		testing.expect(t, os.close(r) == nil)
		return nil
	}
	return r
}
