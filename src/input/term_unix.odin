#+build darwin, linux
package input

import "core:os"
import "core:sys/posix"

import "../fault"
import "../secret"

@(private)
read_no_echo :: proc(file: ^os.File, out: ^secret.Secret) -> fault.Error {
	fd := posix.FD(os.fd(file))
	prior: posix.termios
	if posix.tcgetattr(fd, &prior) != nil do return system_error(i32(posix.errno()))
	state := prior
	state.c_lflag &~= {.ECHO}
	state.c_lflag |= {.ICANON, .ISIG}
	state.c_iflag |= {.ICRNL}
	if code := set_terminal(fd, &state); code != nil do return system_error(i32(code))
	err := read_terminal_line(file, out)
	if code := set_terminal(fd, &prior); code != nil && err.kind == .None do return system_error(i32(code))
	return err
}

@(private)
set_terminal :: proc(fd: posix.FD, state: ^posix.termios) -> posix.Errno {
	for posix.tcsetattr(fd, .TCSANOW, state) != nil {
		code := posix.errno()
		if code != .EINTR do return code
	}
	return nil
}

@(private)
terminal_read_byte :: proc(file: ^os.File, byte_: ^byte) -> (int, fault.Error) {
	for {
		n := posix.read(posix.FD(os.fd(file)), byte_, 1)
		if n >= 0 do return int(n), {}
		code := posix.errno()
		if code != .EINTR do return 0, system_error(i32(code))
	}
}
