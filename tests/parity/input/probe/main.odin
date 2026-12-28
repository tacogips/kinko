package main

import "core:os"
import "core:strconv"
import "core:strings"

import "../../../../src/app"
import "../../../../src/fault"
import "../../../../src/input"
import "../../../../src/secret"

main :: proc() {
	src := app.Input{file = os.stdin, name = "/dev/stdin"}
	stderr := app.Output{file = os.stderr, name = "/dev/stderr"}
	status := 98
	if len(os.args) == 2 {
		status = terminal_probe(&src, &stderr, os.args[1])
	} else if len(os.args) >= 7 && os.args[1] == "--kinko-dir" && os.args[3] == "--config" &&
	          os.args[5] == "password" && os.args[6] == "change" {
		status = password_change_probe(&src, &stderr, os.args[7:])
	}
	app.destroy_input(&src)
	os.exit(status)
}

terminal_probe :: proc(src: ^app.Input, stderr: ^app.Output, mode: string) -> int {
	value: secret.Secret
	secret.init(&value, context.allocator)
	defer secret.destroy(&value)
	switch mode {
	case "prompt-secret", "prompt-answer-secret":
		err: fault.Error
		if mode == "prompt-secret" {
			err = input.read_secret(src, stderr, "Password: ", &value)
		} else {
			reader: input.Line_Reader
			defer input.line_reader_destroy(&reader)
			a := input.answers(src, &reader)
			err = input.read_answer_secret(&a, stderr, "Password: ", &value)
		}
		defer fault.destroy(&err)
		if err.kind != .None do return report(stderr, err)
		return 0 if secret.view(&value) == "s3cret" else 98
	case "tty-secret":
		err := input.read_no_trim(src, stderr, "Password: ", &value)
		defer fault.destroy(&err)
		if err.kind == .None && secret.view(&value) == " s3cret " do return 0
		return report(stderr, err) if err.kind != .None else 98
	case "tty-eof":
		err := input.read_no_trim(src, stderr, "Password: ", &value)
		defer fault.destroy(&err)
		if err.kind == .End_Of_Input && value.used == 0 do return 0
		return 98
	case "tty-change":
		next: secret.Secret
		secret.init(&next, context.allocator)
		defer secret.destroy(&next)
		opts := input.Change_Options{current_fd = -1, new_fd = -1}
		err := input.read_change(src, stderr, nil, opts, &value, &next)
		defer fault.destroy(&err)
		if err.kind != .None do return report(stderr, err)
		return 0 if secret.view(&value) == " old " && secret.view(&next) == "new" else 98
	case "tty-confirm":
		accepted, err := input.confirm_tty(src, stderr, "Continue? ")
		defer fault.destroy(&err)
		if err.kind != .None do return report(stderr, err)
		return 0 if accepted else 2
	}
	return 98
}

password_change_probe :: proc(src: ^app.Input, stderr: ^app.Output, args: []string) -> int {
	opts := input.Change_Options{current_fd = -1, new_fd = -1}
	for arg in args {
		name, _, value := strings.partition(arg, "=")
		switch name {
		case "--current-stdin": opts.current_stdin = true
		case "--new-stdin": opts.new_stdin = true
		case "--force-tty": opts.force_tty = true
		case "--current-fd", "--new-fd":
			fd, ok := strconv.parse_int(value)
			if !ok do return 98
			if name == "--current-fd" do opts.current_fd = fd
			else do opts.new_fd = fd
		case: return 98
		}
	}
	current, next: secret.Secret
	secret.init(&current, context.allocator)
	defer secret.destroy(&current)
	secret.init(&next, context.allocator)
	defer secret.destroy(&next)
	env: app.Environment
	err := input.read_change(src, stderr, &env, opts, &current, &next)
	defer fault.destroy(&err)
	return report(stderr, err)
}

report :: proc(stderr: ^app.Output, err: fault.Error) -> int {
	if err.kind != .None {
		app.write_quiet(stderr, transmute([]byte)err.text)
		app.write_quiet(stderr, transmute([]byte)string("\n"))
	}
	return fault.exit_status(err)
}
