package input

import "core:os"
import win "core:sys/windows"

import "../fault"
import "../secret"

@(private)
read_no_echo :: proc(file: ^os.File, out: ^secret.Secret) -> fault.Error {
	handle := win.HANDLE(os.fd(file))
	prior: win.DWORD
	if !win.GetConsoleMode(handle, &prior) do return system_error(i32(win.GetLastError()))
	mode := (prior &~ (win.ENABLE_ECHO_INPUT | win.ENABLE_LINE_INPUT)) | win.ENABLE_PROCESSED_INPUT
	if !win.SetConsoleMode(handle, mode) do return system_error(i32(win.GetLastError()))
	err := read_terminal_line(file, out)
	if !win.SetConsoleMode(handle, prior) && err.kind == .None do return system_error(i32(win.GetLastError()))
	return err
}

@(private)
terminal_read_byte :: proc(file: ^os.File, byte_: ^byte) -> (int, fault.Error) {
	n: win.DWORD
	if win.ReadFile(win.HANDLE(os.fd(file)), byte_, 1, &n, nil) do return int(n), {}
	code := win.GetLastError()
	if code == win.ERROR_HANDLE_EOF || code == win.ERROR_BROKEN_PIPE do return 0, {}
	return 0, system_error(i32(code))
}
