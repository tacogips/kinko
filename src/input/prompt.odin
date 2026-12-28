package input

import "base:runtime"
import "core:os"

import "../app"
import "../fault"
import "../gostd"
import "../secret"

// Borrows the input and any shared reader from the command handler.
Answers :: struct {
	input: ^app.Input,
	reader: ^Line_Reader,
}

read_secret :: proc(src: ^app.Input, stderr: ^app.Output, prompt: string, out: ^secret.Secret) -> fault.Error {
	truncate(out, 0)
	if err := write_prompt(stderr, prompt); err.kind != .None do return err
	if src != nil && src.file != nil {
		err := read_no_echo(src.file, out)
		app.write_quiet(stderr, transmute([]byte)string("\n"))
		if err.kind == .None do return trim_secret(out)
		if err.kind == .Out_Of_Memory do return err
		fault.destroy(&err)
	}
	r := Line_Reader{input = src}
	defer line_reader_destroy(&r)
	return read_trimmed_line(&r, out)
}

read_secret_buffered :: proc(r: ^Line_Reader, stderr: ^app.Output, prompt: string, out: ^secret.Secret) -> fault.Error {
	truncate(out, 0)
	if err := write_prompt(stderr, prompt); err.kind != .None do return err
	return read_trimmed_line(r, out)
}

@(private)
read_trimmed_line :: proc(r: ^Line_Reader, out: ^secret.Secret) -> fault.Error {
	err := read_line(r, out)
	if err.kind != .None && err.kind != .End_Of_Input {
		truncate(out, 0)
		return err
	}
	return trim_secret(out)
}

@(private)
trim_secret :: proc(value: ^secret.Secret) -> fault.Error {
	trimmed := gostd.trim_space(secret.view(value))
	copy(value.data, trimmed)
	truncate(value, len(trimmed))
	if len(trimmed) == 0 do return fault.fixed(1, "empty secret not allowed", .Invalid)
	return {}
}

read_with_confirm :: proc(src: ^app.Input, shared: ^Line_Reader, stderr: ^app.Output, out: ^secret.Secret) -> fault.Error {
	truncate(out, 0)
	local := Line_Reader{input = src}
	defer line_reader_destroy(&local)
	a := answers(src, shared if shared != nil else &local)
	first, second: secret.Secret
	secret.init(&first, out.allocator)
	defer secret.destroy(&first)
	secret.init(&second, out.allocator)
	defer secret.destroy(&second)
	if err := read_answer_secret(&a, stderr, "New password: ", &first); err.kind != .None do return err
	if err := read_answer_secret(&a, stderr, "Confirm password: ", &second); err.kind != .None do return err
	if secret.view(&first) != secret.view(&second) do return fault.fixed(1, "password mismatch", .Invalid)
	move_secret(out, &first)
	return {}
}

answers :: proc(src: ^app.Input, reader: ^Line_Reader) -> Answers {
	if terminal(src) do return {src, nil}
	assert(reader != nil && (reader.input == nil || reader.input == src))
	reader.input = src
	return {src, reader}
}

read_answer_secret :: proc(a: ^Answers, stderr: ^app.Output, prompt: string, out: ^secret.Secret) -> fault.Error {
	if a.reader == nil do return read_secret(a.input, stderr, prompt, out)
	return read_secret_buffered(a.reader, stderr, prompt, out)
}

confirm_answer :: proc(a: ^Answers, stderr: ^app.Output, prompt: string) -> (bool, fault.Error) {
	if a.reader != nil do return confirm(a.reader, stderr, prompt)
	r := Line_Reader{input = a.input}
	defer line_reader_destroy(&r)
	return confirm(&r, stderr, prompt)
}

confirm :: proc(r: ^Line_Reader, stderr: ^app.Output, prompt: string) -> (yes: bool, err: fault.Error) {
	if write_err := write_prompt(stderr, prompt); write_err.kind != .None do return false, write_err
	line: secret.Secret
	secret.init(&line, runtime.heap_allocator())
	defer secret.destroy(&line)
	read_err := read_line(r, &line)
	if read_err.kind != .None && read_err.kind != .End_Of_Input do return false, read_err
	answer := gostd.trim_space(secret.view(&line))
	if len(answer) != 1 && len(answer) != 3 do return false, {}
	if answer[0] | 0x20 != 'y' do return false, {}
	return len(answer) == 1 || (answer[1] | 0x20 == 'e' && answer[2] | 0x20 == 's'), {}
}

confirm_tty :: proc(src: ^app.Input, stderr: ^app.Output, prompt: string) -> (yes: bool, err: fault.Error) {
	if terminal(src) {
		a := Answers{input = src}
		return confirm_answer(&a, stderr, prompt)
	}
	name :: "CONIN$" when ODIN_OS == .Windows else "/dev/tty"
	file, open_err := os.open(name)
	if open_err != nil {
		return false, fault.fixed(1, "interactive confirmation requires tty input (use --yes or --confirm=false)")
	}
	tty := app.Input{file = file, name = name}
	defer app.destroy_input(&tty)
	a := Answers{input = &tty}
	accepted, read_err := confirm_answer(&a, stderr, prompt)
	close_err := os.close(file)
	if read_err.kind == .None && close_err != nil {
		return false, fault.fail(1, os.error_string(close_err), kind = .Path_Failed)
	}
	return accepted, read_err
}

@(private)
terminal :: proc(src: ^app.Input) -> bool {
	return src != nil && app.is_terminal(src.file)
}

@(private)
write_prompt :: proc(stderr: ^app.Output, prompt: string) -> fault.Error {
	return app.write(stderr, transmute([]byte)prompt)
}
