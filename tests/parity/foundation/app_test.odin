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
