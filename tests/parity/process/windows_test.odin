package parity_process

import "core:mem"
import "core:slice"
import "core:testing"

import "../../../src/process"

@(test)
windows_blocks_and_quotes :: proc(t: ^testing.T) {
	a := context.allocator
	empty_block, empty_err := process.windows_env_block(nil, a)
	testing.expect(t, empty_err == nil && slice.equal(empty_block, []u16{0, 0}))
	delete(empty_block, a)

	block, err := process.windows_env_block({"z=k", "raw", "b=😀", "A=\xff", "=C:=C:\\work"}, a)
	defer delete(block, a)
	expected := []u16{'r', 'a', 'w', 0, '=', 'C', ':', '=', 'C', ':', '\\', 'w', 'o', 'r', 'k', 0, 'A', '=', 0xfffd, 0, 'b', '=', 0xd83d, 0xde00, 0, 'z', '=', 'k', 0, 0}
	testing.expect(t, err == nil && slice.equal(block, expected))

	sorted, sorted_err := process.windows_env_block({"raw", "=C:=C:\\work", "A=\xff", "b=\U0001F600", "z=k"}, a)
	defer delete(sorted, a)
	testing.expect(t, sorted_err == nil && slice.equal(sorted, expected))

	for row in ([?]struct { arg, escaped: string }{
		{"", `""`},
		{"plain", "plain"},
		{"two words", `"two words"`},
		{"has\ttab", "\"has\ttab\""},
		{"line\nbreak", "line\nbreak"},
		{`a\`, `a\`},
		{`a b\`, `"a b\\"`},
		{`a\"b`, `a\\\"b`},
		{`a "b"\`, `"a \"b\"\\"`},
	}) {
		buffer: [128]byte
		n := process.append_escape_arg(buffer[:], row.arg)
		testing.expect_value(t, string(buffer[:n]), row.escaped)
	}

	line, line_err := process.windows_command_line({"tool", "", "a b", "\xff😀"}, a)
	defer delete(line, a)
	testing.expect(t, line_err == nil && slice.equal(line, []u16{'t', 'o', 'o', 'l', ' ', '"', '"', ' ', '"', 'a', ' ', 'b', '"', ' ', 0xfffd, 0xd83d, 0xde00, 0}))
}

Win_Files :: struct {
	paths: []string,
	same: bool,
}

win_stat :: proc(ctx: rawptr, path: string, _: mem.Allocator) -> (process.Windows_Path_Stat, mem.Allocator_Error) {
	files := (^Win_Files)(ctx)
	for file in files.paths {
		if path == file do return {}, nil
	}
	if path == `C:\directory` do return {directory = true}, nil
	return {operation = "GetFileAttributesEx", code = 2}, nil
}

win_same :: proc(ctx: rawptr, _, _: string, _: mem.Allocator) -> (bool, mem.Allocator_Error) {
	files := (^Win_Files)(ctx)
	return files.same, nil
}

@(test)
windows_lookup_rules :: proc(t: ^testing.T) {
	a := context.allocator
	for row in ([?]struct {
		name: string, paths, env: []string, same, explicit: bool, found, text: string,
	}{
		{"tool", {`C:\has;semi\tool.exe`}, {`pAtH="C:\has;semi";C:\next`, "pAtHeXt=EXE;cmd"}, false, false, `C:\has;semi\tool.exe`, ""},
		{"tool", {`C:\next\tool.exe`, "tool.com"}, {`PATH=C:\next`, "nodefaultcurrentdirectoryinexepath="}, false, false, `C:\next\tool.exe`, ""},
		{"tool", {`C:\next\tool.com`, "tool.com"}, {`PATH=C:\next`}, true, false, `C:\next\tool.com`, ""},
		{"tool", {`C:\next\tool.com`, "tool.com"}, {`PATH=C:\next`}, false, false, "", `exec: "tool": cannot run executable found relative to current directory`},
		{"tool", {`C:tool.exe`}, {`PATH=C:`, "NoDefaultCurrentDirectoryInExePath="}, false, false, "", `exec: "tool": cannot run executable found relative to current directory`},
		{"tool.bat", {`C:\next\tool.bat.exe`}, {`PATH=C:\next`}, false, false, `C:\next\tool.bat.exe`, ""},
		{"tool", {`C:\next\tool`}, {`PATH=C:\next`, "PATHEXT=;;"}, false, false, `C:\next\tool`, ""},
		{`C:\next\known.exe`, {}, nil, false, false, `C:\next\known.exe`, ""},
		{`C:\next\known.exe`, {}, nil, false, true, "", `exec: "C:\\next\\known.exe": file does not exist`},
		{`C:\directory`, {}, {"PATHEXT=;;"}, false, true, "", `exec: "C:\\directory": permission denied`},
		{"missing", {}, {`PATH=C:\next`}, false, false, "", `exec: "missing": executable file not found in %PATH%`},
	}) {
		state := Win_Files{row.paths, row.same}
		ops := process.Windows_Path_Ops{&state, win_stat, win_same}
		found, err := process.windows_lookup(row.name, row.env, ops, row.explicit, a)
		testing.expect_value(t, found, row.found)
		testing.expect_value(t, err.text, row.text)
		delete(found, a)
		if err.allocator.procedure != nil do delete(err.text, err.allocator)
	}
}

@(test)
windows_pause_caps_submillisecond_deadline :: proc(t: ^testing.T) {
	testing.expect_value(t, process.windows_pause_ms(8_000_000, 1_500_000), 1)
	testing.expect_value(t, process.windows_pause_ms(8_000_000, 500_000), 0)
	testing.expect_value(t, process.windows_pause_ms(8_000_000, 80_000_000), 8)
}

when ODIN_OS == .Windows {
	@(test)
	windows_refuses_captured_input_and_preserves_large_exit :: proc(t: ^testing.T) {
		a := context.temp_allocator
		data := []byte{1}
		result := process.run_captured(nil, {path = "not launched", stdin = data}, a, a)
		testing.expect_value(t, result.failure, .Start)
		testing.expect_value(t, result.text, "standard input for a captured child is not supported on Windows")
		result = run_helper(t, a, 0, 5_000_000_000, nil, "exit", "65536")
		testing.expect_value(t, result.failure, .None)
		testing.expect_value(t, result.code, 65536)
		testing.expect_value(t, result.text, "exit status 0x10000")
	}
}
