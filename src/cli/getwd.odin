package cli

import "core:mem"
import "core:strings"

import "../fault"
import "../gostd"

@(private)
wd_error :: proc(op: string, code: i32, allocator: mem.Allocator) -> (string, string, fault.Error) {
	buffer: [gostd.ERRNO_TEXT_MIN]byte
	message, err := strings.concatenate({op, ": ", gostd.errno_text(code, buffer[:])}, allocator)
	if err != nil do return "", "", fault.out_of_memory()
	return "", message, {}
}
