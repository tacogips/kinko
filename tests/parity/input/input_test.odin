#+test
package parity_input

import "core:io"
import "core:mem"
import "core:strings"
import "core:testing"

import "../../../src/app"
import "../../../src/fault"
import "../../../src/input"
import "../../../src/secret"
import "../../fixture"

@(test)
shared_password_and_answers :: proc(t: ^testing.T) {
	source := fixture.Script{bytes = " \tfixture-password \r\n YEs\n yeſ\nno\ny"}
	in_: app.Input
	fixture.script_input(&source, &in_)
	reader := input.Line_Reader{}
	defer input.line_reader_destroy(&reader)
	a := input.answers(&in_, &reader)
	stderr := strings.builder_make()
	defer strings.builder_destroy(&stderr)
	out := app.Output{stream = strings.to_stream(&stderr)}
	value: secret.Secret
	secret.init(&value, context.allocator)
	defer secret.destroy(&value)
	err := input.read_answer_secret(&a, &out, "Password: ", &value)
	defer fault.destroy(&err)
	testing.expect_value(t, err.kind, fault.Kind.None)
	testing.expect(t, secret.view(&value) == "fixture-password")
	decisions := []bool{true, false, false, true, false}
	for expected in decisions {
		yes, result := input.confirm_answer(&a, &out, "Continue? ")
		defer fault.destroy(&result)
		testing.expect_value(t, yes, expected)
		testing.expect_value(t, result.kind, fault.Kind.None)
	}
	testing.expect_value(t, strings.to_string(stderr), "Password: Continue? Continue? Continue? Continue? Continue? ")
}

@(test)
line_reader_eof_and_read_ahead :: proc(t: ^testing.T) {
	source := fixture.Script{bytes = "first\r\npartial"}
	in_: app.Input
	fixture.script_input(&source, &in_)
	reader := input.Line_Reader{input = &in_}
	defer input.line_reader_destroy(&reader)
	value: secret.Secret
	secret.init(&value, context.allocator)
	defer secret.destroy(&value)
	err := input.read_line(&reader, &value)
	defer fault.destroy(&err)
	testing.expect_value(t, err.kind, fault.Kind.None)
	testing.expect(t, secret.view(&value) == "first\r\n")
	for b in reader.data[:7] do testing.expect_value(t, b, byte(0))
	testing.expect_value(t, source.used, len(source.bytes))
	partial := input.read_line(&reader, &value)
	defer fault.destroy(&partial)
	testing.expect_value(t, partial.kind, fault.Kind.End_Of_Input)
	testing.expect(t, secret.view(&value) == "partial")
	source.bytes = "first\r\npartialresumed\n"
	resumed := input.read_line(&reader, &value)
	defer fault.destroy(&resumed)
	testing.expect_value(t, resumed.kind, fault.Kind.None)
	testing.expect(t, secret.view(&value) == "resumed\n")
	input.line_reader_destroy(&reader)
	zeros: [4096]byte
	testing.expect(t, reader.data == zeros)
}

read_once_with_error :: proc(data: rawptr, mode: io.Stream_Mode, bytes: []byte, offset: i64, whence: io.Seek_From) -> (i64, io.Error) {
	done := (^bool)(data)
	if mode != .Read do return 0, .Unsupported
	if done^ do return 0, .EOF
	done^ = true
	return i64(copy(bytes, "first\nsecond")), .Unexpected_EOF
}

@(test)
line_reader_defers_error_until_buffer_is_consumed :: proc(t: ^testing.T) {
	done: bool
	in_ := app.Input{stream = {read_once_with_error, &done}}
	reader := input.Line_Reader{input = &in_}
	defer input.line_reader_destroy(&reader)
	value: secret.Secret
	secret.init(&value, context.allocator)
	defer secret.destroy(&value)
	err := input.read_line(&reader, &value)
	defer fault.destroy(&err)
	testing.expect_value(t, err.kind, fault.Kind.None)
	testing.expect(t, secret.view(&value) == "first\n")
	deferred := input.read_line(&reader, &value)
	defer fault.destroy(&deferred)
	testing.expect_value(t, deferred.kind, fault.Kind.Path_Failed)
	testing.expect(t, secret.view(&value) == "second")
}

@(test)
with_confirm_keeps_shared_read_ahead :: proc(t: ^testing.T) {
	source := fixture.Script{bytes = " fixture-password \nfixture-password\r\ny\n"}
	in_: app.Input
	fixture.script_input(&source, &in_)
	r := input.Line_Reader{input = &in_}
	defer input.line_reader_destroy(&r)
	stderr := strings.builder_make()
	defer strings.builder_destroy(&stderr)
	out := app.Output{stream = strings.to_stream(&stderr)}
	value: secret.Secret
	secret.init(&value, context.allocator)
	defer secret.destroy(&value)
	err := input.read_with_confirm(&in_, &r, &out, &value)
	defer fault.destroy(&err)
	testing.expect_value(t, err.kind, fault.Kind.None)
	testing.expect(t, secret.view(&value) == "fixture-password")
	yes, confirm_err := input.confirm(&r, &out, "Continue? ")
	defer fault.destroy(&confirm_err)
	testing.expect_value(t, confirm_err.kind, fault.Kind.None)
	testing.expect(t, yes)
	testing.expect_value(t, strings.to_string(stderr), "New password: Confirm password: Continue? ")
}

@(test)
read_secret_from_stream_without_descriptor :: proc(t: ^testing.T) {
	source := fixture.Script{bytes = " \tfixture-password \r\n"}
	in_: app.Input
	fixture.script_input(&source, &in_)
	stderr := strings.builder_make()
	defer strings.builder_destroy(&stderr)
	out := app.Output{stream = strings.to_stream(&stderr)}
	value: secret.Secret
	secret.init(&value, context.allocator)
	defer secret.destroy(&value)
	err := input.read_secret(&in_, &out, "Password: ", &value)
	defer fault.destroy(&err)
	testing.expect_value(t, err.kind, fault.Kind.None)
	testing.expect(t, secret.view(&value) == "fixture-password")
	testing.expect_value(t, strings.to_string(stderr), "Password: ")
}

@(test)
buffered_password_rejects_whitespace_only :: proc(t: ^testing.T) {
	source := fixture.Script{bytes = " \t\r\n"}
	in_: app.Input
	fixture.script_input(&source, &in_)
	reader := input.Line_Reader{input = &in_}
	defer input.line_reader_destroy(&reader)
	stderr := strings.builder_make()
	defer strings.builder_destroy(&stderr)
	out := app.Output{stream = strings.to_stream(&stderr)}
	value: secret.Secret
	secret.init(&value, context.allocator)
	defer secret.destroy(&value)
	err := input.read_secret_buffered(&reader, &out, "Password: ", &value)
	defer fault.destroy(&err)
	testing.expect_value(t, err.kind, fault.Kind.Invalid)
	testing.expect_value(t, err.text, "empty secret not allowed")
	testing.expect_value(t, value.used, 0)
	testing.expect_value(t, strings.to_string(stderr), "Password: ")
}

@(test)
with_confirm_rejects_whitespace_only_in_either_answer :: proc(t: ^testing.T) {
	Case :: struct { bytes, prompts: string }
	cases := []Case{
		{" \t\r\nfixture-password\n", "New password: "},
		{"fixture-password\n \t\r\n", "New password: Confirm password: "},
	}
	for c in cases {
		source := fixture.Script{bytes = c.bytes}
		in_: app.Input
		fixture.script_input(&source, &in_)
		stderr := strings.builder_make()
		defer strings.builder_destroy(&stderr)
		out := app.Output{stream = strings.to_stream(&stderr)}
		value: secret.Secret
		secret.init(&value, context.allocator)
		defer secret.destroy(&value)
		err := input.read_with_confirm(&in_, nil, &out, &value)
		defer fault.destroy(&err)
		testing.expect_value(t, err.kind, fault.Kind.Invalid)
		testing.expect_value(t, err.text, "empty secret not allowed")
		testing.expect_value(t, value.used, 0)
		testing.expect_value(t, strings.to_string(stderr), c.prompts)
	}
}

@(test)
scripted_password_modes_and_normalization :: proc(t: ^testing.T) {
	Case :: struct { data: string, force: bool, first, next, error: string }
	cases := []Case{
		{" raw current \r\n raw next ", false, " raw current ", " raw next ", ""},
		{"\n\n", false, "", "", ""},
		{"old\n", false, "", "", "read new password: EOF"},
		{"old\rnew\nnext\n", false, "", "", "read current password: embedded newline characters are not allowed in password input"},
		{" raw current \n\tnew value \nnew value\n", true, " raw current ", "new value", ""},
		{"old\nnew\nother\n", true, "", "", "new password confirmation does not match"},
		{"old\n  \n  \n", true, "", "", "password must not be empty after trimming whitespace"},
		{"old\n\xff\n\xff\n", true, "", "", "password must be valid UTF-8"},
		{"old\nno\x00\nno\x00\n", true, "", "", "control characters are not allowed in password"},
	}
	for c in cases {
		source := fixture.Script{bytes = c.data, chunk = 2}
		in_: app.Input
		fixture.script_input(&source, &in_)
		stderr := strings.builder_make()
		defer strings.builder_destroy(&stderr)
		out := app.Output{stream = strings.to_stream(&stderr)}
		current, next: secret.Secret
		secret.init(&current, context.allocator)
		defer secret.destroy(&current)
		secret.init(&next, context.allocator)
		defer secret.destroy(&next)
		opts := input.Change_Options{!c.force, !c.force, c.force, -1, -1}
		err := input.read_change(&in_, &out, nil, opts, &current, &next)
		defer fault.destroy(&err)
		testing.expect_value(t, err.text, c.error)
		testing.expect_value(t, err.code, 0 if c.error == "" else 11)
		testing.expect(t, secret.view(&current) == c.first && secret.view(&next) == c.next)
		if c.force do testing.expect_value(t, strings.to_string(stderr), "Current password: New password: Confirm new password: ")
	}
}

@(test)
no_trim_requires_descriptor_and_write_failures_do_not_read :: proc(t: ^testing.T) {
	source := fixture.Script{bytes = "a fixture secret"}
	in_: app.Input
	fixture.script_input(&source, &in_)
	stderr := strings.builder_make()
	defer strings.builder_destroy(&stderr)
	out := app.Output{stream = strings.to_stream(&stderr)}
	value: secret.Secret
	secret.init(&value, context.allocator)
	defer secret.destroy(&value)
	err := input.read_no_trim(&in_, &out, "Password: ", &value)
	defer fault.destroy(&err)
	testing.expect_value(t, err.text, "stdin does not expose a file descriptor")
	testing.expect_value(t, strings.to_string(stderr), "Password: ")
	bad_out := app.Output{}
	write_err := input.read_secret(&in_, &bad_out, "Password: ", &value)
	defer fault.destroy(&write_err)
	testing.expect_value(t, write_err.kind, fault.Kind.Path_Failed)
	testing.expect(t, !source.fired)
}

Failing :: struct { allocator: mem.Allocator, remaining: int }

fail_after :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	f := (^Failing)(data)
	if mode == .Alloc || mode == .Alloc_Non_Zeroed {
		if f.remaining == 0 do return nil, .Out_Of_Memory
		f.remaining -= 1
	}
	return f.allocator.procedure(f.allocator.data, mode, size, alignment, old, old_size, loc)
}

@(test)
password_blocks_are_wiped_on_growth_mismatch_and_allocation_failure :: proc(t: ^testing.T) {
	// A short stream chunk forces repeated growth on the first line before it is confirmed.
	raw: string = "fixture-password fixture-password fixture-password fixture-password fixture-password\nother-password\n"
	for limit in 0..<5 {
		source := fixture.Script{bytes = raw, chunk = 32}
		in_: app.Input
		fixture.script_input(&source, &in_)
		stderr := strings.builder_make()
		defer strings.builder_destroy(&stderr)
		out := app.Output{stream = strings.to_stream(&stderr)}
		wiping: fixture.Wiping
		needles := [][]byte{transmute([]byte)string("fixture-password"), transmute([]byte)string("other-password")}
		allocator := fixture.wiping_allocator(&wiping, needles)
		failing := Failing{allocator, limit}
		value: secret.Secret
		secret.init(&value, {fail_after, &failing})
		err := input.read_with_confirm(&in_, nil, &out, &value)
		defer fault.destroy(&err)
		testing.expect_value(t, err.kind, fault.Kind.Out_Of_Memory if limit < 3 else fault.Kind.Invalid)
		if limit >= 3 do testing.expect_value(t, err.text, "password mismatch")
		testing.expect(t, secret.view(&value) == "")
		secret.destroy(&value)
		testing.expect(t, wiping.blocks == nil && !wiping.failed)
		testing.expect_value(t, wiping.freed, min(limit, 3))
	}
}
