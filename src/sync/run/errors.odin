package run

import "core:mem"
import "core:strings"
import "../../fault"
import "../../gostd"

@(private)
load_error :: proc(err: fault.Error, text: string, a := context.allocator) -> fault.Error {
	if err.kind == .Out_Of_Memory do return err
	cause := err
	defer fault.destroy(&cause)
	return fault.fail(13 if fault.is_path_error(err) else 14, text, err.text, err.kind, a)
}

@(private)
provider_error :: proc(err: fault.Error, prefix: []string, a: mem.Allocator) -> fault.Error {
	cause := err
	defer fault.destroy(&cause)
	if err.kind == .Out_Of_Memory do return fault.out_of_memory()
	base, ae := strings.concatenate(prefix, a)
	if ae != nil do return fault.out_of_memory()
	defer delete(base, a)
	text := gostd.trim_space(err.text)
	if text == "" do return fault.fail(16, base, err.text, err.kind, a)
	message, join_err := strings.concatenate({base, " ", text}, a)
	if join_err != nil do return fault.out_of_memory()
	defer delete(message, a)
	return fault.fail(16, message, err.text, err.kind, a)
}

@(private)
command_error :: proc(err: fault.Error, code: int, text: string, a: mem.Allocator) -> fault.Error {
	cause := err
	defer fault.destroy(&cause)
	if err.kind == .Out_Of_Memory do return fault.out_of_memory()
	return fault.fail(code, text, err.text, err.kind, a)
}
