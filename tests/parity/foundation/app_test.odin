package parity_foundation

import "core:io"
import "core:strings"
import "core:testing"

import "../../../src/app"
import "../../../src/fault"
import "../../fixture"

@(test)
TestNormalizePathInput_DirenvPrefix :: proc(t: ^testing.T) {
	testing.expect_value(t, app.normalize_path_input("-/tmp/project"), "/tmp/project")
	testing.expect_value(t, app.normalize_path_input(" \t-/a/../b/ \r\n"), "/a/../b/")
	testing.expect_value(t, app.normalize_path_input("-relative"), "-relative")
	testing.expect_value(t, app.normalize_path_input("\u200b/a"), "\u200b/a")
}

@(test)
stream_io :: proc(t: ^testing.T) {
	b: fixture.Bench
	fixture.make_runtime(t, &b, "EXTRA=first", "EXTRA=second")
	value, found := app.env_lookup(&b.rt.env, "EXTRA")
	testing.expect(t, found)
	testing.expect_value(t, value, "first")
	home, home_err := app.home_dir(&b.rt.env)
	defer fault.destroy(&home_err)
	testing.expect(t, home_err.kind == .None && strings.has_prefix(home, b.root))
	buffer: [10]byte
	n, err := app.read(&b.rt.stdin, buffer[:])
	defer fault.destroy(&err)
	testing.expect(t, n == 0 && err.kind == .None)
	script := fixture.Script{bytes = "hello", chunk = 3}
	fixture.script_input(&script, &b.rt.stdin)
	n, err = app.read(&b.rt.stdin, buffer[:])
	testing.expect(t, n == 3 && err.kind == .None)
	testing.expect_value(t, string(buffer[:n]), "hel")
	n, err = app.read(&b.rt.stdin, buffer[:])
	testing.expect(t, n == 2 && err.kind == .None)
	testing.expect_value(t, string(buffer[:n]), "lo")
	err = app.write(&b.rt.stdout, transmute([]byte)string("rendered"))
	testing.expect(t, err.kind == .None)
	testing.expect_value(t, strings.to_string(b.stdout), "rendered")
	testing.expect(t, !app.is_terminal(nil))
}

@(private)
eof_source :: proc(data: rawptr, mode: io.Stream_Mode, buffer: []byte, offset: i64, whence: io.Seek_From) -> (i64, io.Error) {
	count := (^int)(data)
	count^ += 1
	if count^ == 1 {
		buffer[0] = 'X'
		return 1, .EOF
	}
	return 0, nil
}

@(test)
stream_eof_and_no_progress :: proc(t: ^testing.T) {
	count := 0
	in_ := app.Input{stream = {eof_source, &count}}
	defer app.destroy_input(&in_)
	buffer: [8]byte
	n, first := app.read(&in_, buffer[:])
	defer fault.destroy(&first)
	testing.expect(t, n == 1 && buffer[0] == 'X' && first.kind == .None)
	eof_n, eof := app.read(&in_, buffer[:])
	defer fault.destroy(&eof)
	testing.expect(t, eof_n == 0 && count == 1 && eof.kind == .None)
	_, failure := app.read(&in_, buffer[:])
	defer fault.destroy(&failure)
	testing.expect_value(t, failure.text, "read: multiple Read calls return no data or error")
	_, missing := app.read(nil, buffer[:])
	defer fault.destroy(&missing)
	testing.expect_value(t, missing.text, "read: invalid argument")
}

Console_Script :: struct {
	next: []u16,
	max_read: int,
	fail: u32,
}

@(private)
console_source :: proc(data: rawptr, units: []u16) -> (int, u32) {
	script := (^Console_Script)(data)
	if script.fail != 0 do return 0, script.fail
	count := min(len(script.next), len(units), script.max_read)
	copy(units[:count], script.next[:count])
	script.next = script.next[count:]
	return count, 0
}

@(test)
console_read_matches_go :: proc(t: ^testing.T) {
	state: app.Console_Input
	script := Console_Script{next = {0xd83d, 0xde00, 'A', 26, 26, 'B', 0xdc00}, max_read = 1}
	source := app.Console_Source{&script, console_source}
	buffer: [12]byte
	want := transmute([]byte)string("😀A\x1a\x1aB�")
	for b in want {
		n, err := app.console_read(&state, source, buffer[:1])
		testing.expect(t, err == 0)
		if b == 26 {
			testing.expect_value(t, n, 0)
		} else {
			testing.expect(t, n == 1 && buffer[0] == b)
		}
	}
	n, err := app.console_read(&state, source, buffer[:])
	testing.expect(t, n == 0 && err == 0)
	for b in state.bytes do testing.expect_value(t, b, 0)
	script.next = { 'x', 26, 'y' }
	script.max_read = 3
	n, err = app.console_read(&state, source, buffer[:])
	testing.expect(t, n == 1 && buffer[0] == 'x' && err == 0)
	n, err = app.console_read(&state, source, buffer[:])
	testing.expect(t, n == 0 && err == 0)
	n, err = app.console_read(&state, source, buffer[:])
	testing.expect(t, n == 1 && buffer[0] == 'y' && err == 0)
	script.fail = 17
	n, err = app.console_read(&state, source, buffer[:])
	testing.expect(t, n == 0 && err == 17)

	line: [app.CONSOLE_UNITS + 3]u16
	for &unit in line[:app.CONSOLE_UNITS - 1] do unit = 'x'
	copy(line[app.CONSOLE_UNITS - 1:], []u16{0xd83d, 0xde00, 'y', '\n'})
	script = {next = line[:], max_read = app.CONSOLE_UNITS}
	decoded: [app.CONSOLE_UNITS + 5]byte
	n, err = app.console_read(&state, source, decoded[:])
	if !testing.expect(t, n == app.CONSOLE_UNITS - 1 && err == 0) do return
	for b in decoded[:n] do testing.expect_value(t, b, 'x')
	n, err = app.console_read(&state, source, decoded[app.CONSOLE_UNITS - 1:])
	testing.expect(t, n == 6 && err == 0)
	testing.expect_value(t, string(decoded[app.CONSOLE_UNITS - 1:]), "\U0001f600y\n")
	n, err = app.console_read(&state, source, decoded[:])
	testing.expect(t, n == 0 && err == 0)
	testing.expect_value(t, state.bytes, [len(state.bytes)]byte{})
}
