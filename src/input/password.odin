package input

import "core:strings"
import "core:time"

import "../app"
import "../fault"
import "../gostd"
import "../secret"

Change_Options :: struct {
	current_stdin, new_stdin, force_tty: bool,
	current_fd, new_fd: int, // -1 means absent.
}

DEFAULT_FD_TIMEOUT :: 5 * time.Second

fd_read_timeout :: proc(env: ^app.Environment) -> time.Duration {
	if env == nil do return DEFAULT_FD_TIMEOUT
	raw, _ := app.env_lookup(env, "KINKO_PASSWORD_FD_TIMEOUT")
	ns, _, err := gostd.parse_duration(gostd.trim_space(raw))
	if err != .None || ns <= 0 do return DEFAULT_FD_TIMEOUT
	return time.Duration(ns)
}

// Removes one trailing LF or CRLF. The password policy is applied by the caller.
normalize :: proc(value: ^secret.Secret) -> fault.Error {
	line := secret.view(value)
	if strings.has_suffix(line, "\r\n") {
		line = line[:len(line) - 2]
	} else if strings.has_suffix(line, "\n") {
		line = line[:len(line) - 1]
	}
	if strings.index_byte(line, '\r') >= 0 || strings.index_byte(line, '\n') >= 0 {
		return fault.fixed(1, "embedded newline characters are not allowed in password input", .Invalid)
	}
	truncate(value, len(line))
	return {}
}

// Sanitizes both inputs before comparing. On success first holds the normalized password.
normalize_confirmed :: proc(first, second: ^secret.Secret) -> fault.Error {
	if err := secret.sanitize_password(secret.view(first), first); err.kind != .None do return err
	if err := secret.sanitize_password(secret.view(second), second); err.kind != .None do return err
	if secret.view(first) != secret.view(second) {
		return fault.fixed(1, "new password confirmation does not match", .Invalid)
	}
	return {}
}

read_no_trim :: proc(src: ^app.Input, stderr: ^app.Output, prompt: string, out: ^secret.Secret) -> fault.Error {
	truncate(out, 0)
	if err := write_prompt(stderr, prompt); err.kind != .None do return err
	if src == nil || src.file == nil do return fault.fixed(1, "stdin does not expose a file descriptor", .Invalid)
	err := read_no_echo(src.file, out)
	app.write_quiet(stderr, transmute([]byte)string("\n"))
	if err.kind == .None do err = normalize(out)
	if err.kind != .None do truncate(out, 0)
	return err
}

read_password_line :: proc(r: ^Line_Reader, out: ^secret.Secret) -> fault.Error {
	err := read_line(r, out)
	if err.kind == .None || (err.kind == .End_Of_Input && out.used != 0) do err = normalize(out)
	if err.kind != .None do truncate(out, 0)
	return err
}

read_change :: proc(src: ^app.Input, stderr: ^app.Output, env: ^app.Environment, o: Change_Options, current, new: ^secret.Secret) -> fault.Error {
	assert(current != new)
	truncate(current, 0)
	truncate(new, 0)
	err := read_change_inputs(src, stderr, env, o, current, new)
	if err.kind != .None {
		truncate(current, 0)
		truncate(new, 0)
		return fault.recode(err, fault.EXIT_POLICY)
	}
	return {}
}

@(private)
read_change_inputs :: proc(src: ^app.Input, stderr: ^app.Output, env: ^app.Environment, o: Change_Options, current, new: ^secret.Secret) -> fault.Error {
	uses_fd := o.current_fd >= 0 || o.new_fd >= 0
	uses_stdin := o.current_stdin || o.new_stdin
	if uses_fd && uses_stdin do return fault.fixed(11, "mixed stdin/fd password input modes are not supported", .Invalid)
	if uses_fd {
		if o.current_fd < 0 || o.new_fd < 0 do return fault.fixed(11, "both --current-fd and --new-fd are required", .Invalid)
		if err := read_fd(env, o.current_fd, current); err.kind != .None do return err
		return read_fd(env, o.new_fd, new)
	}
	r := Line_Reader{input = src}
	defer line_reader_destroy(&r)
	is_tty := terminal(src)
	if uses_stdin {
		if !o.current_stdin || !o.new_stdin do return fault.fixed(11, "both --current-stdin and --new-stdin are required", .Invalid)
		if is_tty do return fault.fixed(11, "stdin is a TTY; non-interactive stdin mode is not allowed", .Invalid)
		if err := read_password_line(&r, current); err.kind != .None do return fault.wrap(err, "read current password")
		return fault.wrap(read_password_line(&r, new), "read new password")
	}
	if !is_tty && !o.force_tty {
		return fault.fixed(11, "interactive password prompts require a TTY; use --current-stdin/--new-stdin or --current-fd/--new-fd", .Invalid)
	}
	confirmation: secret.Secret
	secret.init(&confirmation, new.allocator)
	defer secret.destroy(&confirmation)
	if err := read_change_prompt(&r, stderr, "Current password: ", is_tty, current); err.kind != .None do return err
	if err := read_change_prompt(&r, stderr, "New password: ", is_tty, new); err.kind != .None do return err
	if err := read_change_prompt(&r, stderr, "Confirm new password: ", is_tty, &confirmation); err.kind != .None do return err
	return normalize_confirmed(new, &confirmation)
}

@(private)
read_change_prompt :: proc(r: ^Line_Reader, stderr: ^app.Output, prompt: string, is_tty: bool, out: ^secret.Secret) -> fault.Error {
	if is_tty do return read_no_trim(r.input, stderr, prompt, out)
	if err := write_prompt(stderr, prompt); err.kind != .None do return err
	return read_password_line(r, out)
}

@(private)
system_error :: proc(code: i32, prefix := "") -> fault.Error {
	buffer: [gostd.ERRNO_TEXT_MIN]byte
	err := fault.fail(1, gostd.errno_text(code, buffer[:]), kind = .Path_Failed)
	return fault.wrap(err, prefix) if prefix != "" else err
}
