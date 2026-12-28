#+private
package cli

import "core:fmt"

import "../fault"

flag_error :: proc(text: string) -> fault.Error {
	return fault.fail(1, text, kind = .Syntax)
}

migration_flag_error :: proc(text: string) -> fault.Error {
	return fault.fail(11, "Invalid migration arguments.", text, .Syntax)
}

sync_push_flag_error :: proc(text: string) -> fault.Error {
	return fault.fail(11, fmt.tprintf("Invalid sync push flag: %s", text), text, .Syntax)
}

sync_pull_flag_error :: proc(text: string) -> fault.Error {
	return fault.fail(11, fmt.tprintf("Invalid sync pull flag: %s", text), text, .Syntax)
}
