#+build windows
package input

import "../app"
import "../fault"
import "../secret"

read_fd :: proc(env: ^app.Environment, fd: int, out: ^secret.Secret) -> fault.Error {
	truncate(out, 0)
	if fd < 0 do return fault.fixed(1, "invalid file descriptor", .Invalid)
	return fault.fixed(1, "fd password input is not supported on this platform; use --current-stdin/--new-stdin")
}
