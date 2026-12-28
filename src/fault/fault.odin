package fault

import "core:mem"
import "core:strings"

Kind :: enum u8 {
	None, Other, Out_Of_Memory,
	Not_Exist, Exist, Path_Failed,
	Lock_Conflict, Syntax, Metadata_Invalid, Decrypt_Failed, Invalid,
	Not_Found, Credential, Locked, End_Of_Input,
	Secure_Mutation_Unavailable, Empty_Selection, Sync_State_Invalid,
}
Error :: struct {
	kind: Kind,
	code: int,
	text, cause: string,
	allocator: mem.Allocator,
}

EXIT_FAILURE :: 1
EXIT_AUTH :: 10
EXIT_POLICY :: 11
EXIT_LOCK :: 12
EXIT_IO :: 13
EXIT_METADATA :: 14
EXIT_CONFLICT :: 15
EXIT_PROVIDER :: 16

fixed :: proc(code: int, $text: string, kind: Kind = .Other) -> Error {
	return {kind = kind, code = code, text = text}
}

out_of_memory :: proc(code := EXIT_FAILURE) -> Error {
	return fixed(code, "out of memory", .Out_Of_Memory)
}

fail :: proc(code: int, text: string, cause := "", kind: Kind = .Other, allocator := context.allocator) -> Error {
	message, alloc_err := strings.clone(text, allocator)
	if alloc_err != nil do return out_of_memory(code)
	return own_message(code, kind, message, cause, allocator)
}

@(private)
own_message :: proc(code: int, kind: Kind, message, cause: string, allocator: mem.Allocator) -> Error {
	detail, alloc_err := strings.clone(cause, allocator)
	if alloc_err != nil {
		delete(message, allocator)
		return out_of_memory(code)
	}
	return {kind, code, message, detail, allocator}
}

wrap :: proc(err: Error, prefix: string, allocator := context.allocator) -> Error {
	if err.kind == .None || err.kind == .Out_Of_Memory do return err
	source := err
	defer destroy(&source)
	message, alloc_err := strings.concatenate({prefix, ": ", err.text}, allocator)
	if alloc_err != nil do return out_of_memory(err.code)
	return own_message(err.code, err.kind, message, err.cause, allocator)
}

recode :: proc(err: Error, code: int) -> Error {
	result := err
	result.code = code
	return result
}

clone :: proc(err: Error, allocator: mem.Allocator) -> Error {
	if err.allocator.procedure == nil do return err
	return fail(err.code, err.text, err.cause, err.kind, allocator)
}

destroy :: proc(err: ^Error) {
	if err.allocator.procedure != nil {
		delete(err.text, err.allocator)
		delete(err.cause, err.allocator)
	}
	err^ = {}
}

is_path_error :: proc(err: Error) -> bool {
	return err.kind == .Not_Exist || err.kind == .Exist || err.kind == .Path_Failed
}

exit_status :: proc(err: Error) -> int {
	if err.kind == .None do return 0
	return EXIT_FAILURE if err.code == 0 else err.code
}
