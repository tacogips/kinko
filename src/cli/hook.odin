package cli

import "../fault"
import "../shell"

@(private)
normalize_hook :: proc(command: ^Command) -> fault.Error {
	if enter, ok := &command^.(Hook_Enter); ok {
		name, err := shell.hook_shell(enter.shell, context.allocator)
		if err.kind != .None do return err
		enter.shell = name
	} else if leave, is_leave := &command^.(Hook_Leave); is_leave {
		name, err := shell.hook_shell(leave.shell, context.allocator)
		if err.kind != .None do return err
		leave.shell = name
	}
	return {}
}
