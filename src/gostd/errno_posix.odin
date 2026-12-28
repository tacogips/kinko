#+build darwin, linux
package gostd

import "core:fmt"

errno_text :: proc(code: i32, buffer: []byte) -> string {
	assert(len(buffer) >= ERRNO_TEXT_MIN)
	when ODIN_OS == .Darwin {
		table := DARWIN_ERRORS[:]
	} else {
		table := LINUX_ERRORS[:]
	}
	limit := len(table)
	when ODIN_ARCH != .arm64 do limit -= 1
	if code >= 0 && int(code) < limit && table[code] != "" do return table[code]
	return fmt.bprintf(buffer, "errno %d", code)
}
