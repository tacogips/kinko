package app

import "core:crypto"
import "core:os"
import win "core:sys/windows"
import "core:unicode/utf8"

import "../fault"

is_terminal :: proc(file: ^os.File) -> bool {
	if file == nil do return false
	mode: win.DWORD
	return win.GetConsoleMode(win.HANDLE(os.fd(file)), &mode) != false
}

@(private)
read_console_units :: proc(data: rawptr, units: []u16) -> (int, u32) {
	h := win.HANDLE(data)
	n: win.DWORD
	if win.ReadConsoleW(h, raw_data(units), win.DWORD(len(units)), &n, nil) == false {
		return 0, win.GetLastError()
	}
	return int(n), 0
}

@(private)
read_file :: proc(in_: ^Input, buffer: []byte) -> (int, fault.Error) {
	h := win.HANDLE(os.fd(in_.file))
	if is_terminal(in_.file) {
		n, code := console_read(&in_.console, {rawptr(h), read_console_units}, buffer)
		if code != 0 do return 0, system_error("read", in_.name, i32(code))
		return n, {}
	}
	n: win.DWORD
	if win.ReadFile(h, raw_data(buffer), win.DWORD(len(buffer)), &n, nil) != false do return int(n), {}
	code := win.GetLastError()
	if code == win.ERROR_HANDLE_EOF ||
	   (code == win.ERROR_BROKEN_PIPE && win.GetFileType(h) == win.FILE_TYPE_PIPE) {
		return 0, {}
	}
	return 0, system_error("read", in_.name, i32(code))
}

@(private)
write_file :: proc(out: ^Output, bytes: []byte, _: bool) -> fault.Error {
	h := win.HANDLE(os.fd(out.file))
	if is_terminal(out.file) do return write_console(h, out.name, string(bytes))
	for used := 0; used < len(bytes); {
		part := bytes[used:used + min(len(bytes) - used, 1 << 30)]
		n: win.DWORD
		if win.WriteFile(h, raw_data(part), win.DWORD(len(part)), &n, nil) == false {
			return system_error("write", out.name, i32(win.GetLastError()))
		}
		if n == 0 do return stream_error("write", out.name, "short write")
		used += int(n)
	}
	return {}
}

@(private)
write_console :: proc(h: win.HANDLE, name, text: string) -> fault.Error {
	units: [16000]u16
	defer crypto.zero_explicit(&units, size_of(units))
	for read := 0; read < len(text); {
		used := 0
		for read < len(text) && used + 1 < len(units) {
			r, width := utf8.decode_rune_in_string(text[read:])
			read += width
			if r < 0x10000 {
				units[used] = u16(r)
				used += 1
			} else {
				value := u32(r - 0x10000)
				units[used] = u16(0xd800 + (value >> 10))
				units[used + 1] = u16(0xdc00 + (value & 0x3ff))
				used += 2
			}
		}
		for written := 0; written < used; {
			n: win.DWORD
			if win.WriteConsoleW(h, &units[written], win.DWORD(used - written), &n, nil) == false {
				return system_error("write", name, i32(win.GetLastError()))
			}
			if n == 0 do return stream_error("write", name, "short write")
			written += int(n)
		}
	}
	return {}
}
