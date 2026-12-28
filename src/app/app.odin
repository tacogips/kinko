package app

import "core:fmt"
import "core:io"
import "core:os"
import "core:strings"

import "../fault"
import "../gostd"

Global_Options :: struct {
	profile, path, data_dir, config_path: string,
	data_dir_explicit, force, confirm: bool,
	keychain_preflight: string,
}
Input :: struct {
	file: ^os.File,
	stream: io.Stream,
	name: string,
	console: Console_Input,
	stream_eof: bool,
}
Output :: struct {
	file: ^os.File,
	stream: io.Stream,
	name: string,
}
Environment :: struct {
	vars: []string,
	cwd, cwd_err: string,
}
Runtime :: struct {
	stdin: Input,
	stdout, stderr: Output,
	env: Environment,
	opts: Global_Options,
	raw_args: []string,
}

// Values borrow the environment snapshot.
env_lookup :: proc(env: ^Environment, name: string) -> (string, bool) {
	for item in env.vars {
		split := strings.index_byte(item, '=')
		if split < 0 do continue
		key, value := item[:split], item[split + 1:]
		when ODIN_OS == .Windows {
			if strings.equal_fold(key, name) do return value, true
		} else {
			if key == name do return value, true
		}
	}
	return "", false
}

home_dir :: proc(env: ^Environment) -> (string, fault.Error) {
	when ODIN_OS == .Windows {
		key :: "USERPROFILE"
		missing :: "%userprofile% is not defined"
	} else {
		key :: "HOME"
		missing :: "$HOME is not defined"
	}
	home, _ := env_lookup(env, key)
	if home == "" do return "", fault.fixed(1, missing, .Invalid)
	return home, {}
}

// The result borrows path.
normalize_path_input :: proc(path: string) -> string {
	result := gostd.trim_space(path)
	return result[1:] if strings.has_prefix(result, "-/") else result
}

destroy_input :: proc(in_: ^Input) {
	clear_console(&in_.console)
	in_^ = {}
}

@(private)
stream_error :: proc(op, name, reason: string) -> fault.Error {
	if name == "" {
		return fault.wrap(fault.fail(1, reason, kind = .Path_Failed), op)
	}
	text, alloc_err := strings.concatenate({op, " ", name, ": ", reason}, context.allocator)
	if alloc_err != nil do return fault.out_of_memory()
	return {kind = .Path_Failed, code = 1, text = text, allocator = context.allocator}
}

@(private)
system_error :: proc(op, name: string, code: i32) -> fault.Error {
	buffer: [gostd.ERRNO_TEXT_MIN]byte
	return stream_error(op, name, gostd.errno_text(code, buffer[:]))
}

read :: proc(in_: ^Input, buffer: []byte) -> (n: int, err: fault.Error) {
	assert(len(buffer) != 0)
	if in_ == nil do return 0, stream_error("read", "", "invalid argument")
	if in_.file != nil do return read_file(in_, buffer[:min(len(buffer), 1 << 30)])
	if in_.stream.procedure == nil do return 0, stream_error("read", in_.name, "invalid argument")
	if in_.stream_eof {
		in_.stream_eof = false
		return 0, {}
	}
	count, io_err := io.read(in_.stream, buffer)
	if io_err == .EOF {
		in_.stream_eof = count > 0
		return count, {}
	}
	if io_err != nil do return count, stream_error("read", in_.name, fmt.tprintf("%v", io_err))
	if count == 0 do return 0, stream_error("read", in_.name, "multiple Read calls return no data or error")
	return count, {}
}

write :: proc(out: ^Output, bytes: []byte) -> fault.Error {
	return write_impl(out, bytes, false)
}

write_quiet :: proc(out: ^Output, bytes: []byte) {
	err := write_impl(out, bytes, true)
	fault.destroy(&err)
}

@(private)
write_impl :: proc(out: ^Output, bytes: []byte, quiet: bool) -> fault.Error {
	if out == nil do return stream_error("write", "", "invalid argument")
	if out.file != nil do return write_file(out, bytes, quiet)
	if out.stream.procedure == nil do return stream_error("write", out.name, "invalid argument")
	_, err := io.write_full(out.stream, bytes)
	if err != nil do return stream_error("write", out.name, fmt.tprintf("%v", err))
	return {}
}
