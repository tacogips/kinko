package process

import "core:fmt"
import "core:mem"
import "core:strings"

decode_status :: proc "contextless" (status: i32) -> Exit {
	return {int((status >> 8) & 0xff), int(status & 0x7f), (status & 0x80) != 0}
}

@(private)
DARWIN_SIGNALS := [?]string{
	"", "hangup", "interrupt", "quit", "illegal instruction", "trace/BPT trap",
	"abort trap", "EMT trap", "floating point exception", "killed", "bus error",
	"segmentation fault", "bad system call", "broken pipe", "alarm clock", "terminated",
	"urgent I/O condition", "suspended (signal)", "suspended", "continued", "child exited",
	"stopped (tty input)", "stopped (tty output)", "I/O possible", "cputime limit exceeded",
	"filesize limit exceeded", "virtual timer expired", "profiling timer expired",
	"window size changes", "information request", "user defined signal 1", "user defined signal 2",
}

@(private)
LINUX_SIGNALS := [?]string{
	"", "hangup", "interrupt", "quit", "illegal instruction", "trace/breakpoint trap",
	"aborted", "bus error", "floating point exception", "killed", "user defined signal 1",
	"segmentation fault", "user defined signal 2", "broken pipe", "alarm clock",
	"terminated", "stack fault", "child exited", "continued", "stopped (signal)",
	"stopped", "stopped (tty input)", "stopped (tty output)", "urgent I/O condition",
	"CPU time limit exceeded", "file size limit exceeded", "virtual timer expired",
	"profiling timer expired", "window changed", "I/O possible", "power failure",
	"bad system call",
}

@(private)
exit_text :: proc(code: int, windows: bool, allocator: mem.Allocator) -> (string, mem.Allocator_Error) {
	if code == 0 do return "", nil
	buffer: [64]byte
	if windows && code >= 65536 {
		return strings.clone(fmt.bprintf(buffer[:], "exit status 0x%x", code), allocator)
	}
	return strings.clone(fmt.bprintf(buffer[:], "exit status %d", code), allocator)
}

@(private)
unix_status_text :: proc(exit: Exit, allocator: mem.Allocator) -> (string, mem.Allocator_Error) {
	if exit.signal == 0 do return exit_text(exit.code, false, allocator)
	names := DARWIN_SIGNALS[:] if ODIN_OS == .Darwin else LINUX_SIGNALS[:]
	buffer: [32]byte
	name := names[exit.signal] if exit.signal > 0 && exit.signal < len(names) else fmt.bprintf(buffer[:], "signal %d", exit.signal)
	core := " (core dumped)" if exit.core else ""
	return strings.concatenate({"signal: ", name, core}, allocator)
}
