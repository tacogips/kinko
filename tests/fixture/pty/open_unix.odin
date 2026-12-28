#+build darwin, linux
package pty

import "core:c"
import "core:os"
import "core:sys/posix"
import "core:testing"

when ODIN_OS == .Darwin {
	foreign import pty_library "system:c"
} else {
	foreign import pty_library "system:util"
}

@(private)
foreign pty_library {
	openpty :: proc "c" (master, slave: ^posix.FD, name: [^]byte, state: ^posix.termios, size: rawptr) -> c.int ---
}

open :: proc(t: ^testing.T, p: ^Pair) {
	p^ = {}
	master, slave: posix.FD
	if !testing.expect(t, openpty(&master, &slave, nil, nil, nil) == 0, "allocate private pseudo-terminal") do return
	if !testing.expect(t, posix.fcntl(master, .SETFD, c.int(posix.FD_CLOEXEC)) != -1 &&
		posix.fcntl(slave, .SETFD, c.int(posix.FD_CLOEXEC)) != -1, "set close-on-exec on pseudo-terminal") {
		testing.expect(t, posix.close(master) == nil, "close pseudo-terminal master")
		testing.expect(t, posix.close(slave) == nil, "close pseudo-terminal slave")
		return
	}
	p.master = os.new_file(uintptr(master), "pty master")
	testing.cleanup(t, close_file, p.master)
	p.slave = os.new_file(uintptr(slave), "pty slave")
	testing.cleanup(t, close_file, p.slave)
}

@(private)
close_file :: proc(data: rawptr) {
	assert(os.close((^os.File)(data)) == nil)
}
