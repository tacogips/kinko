package slap

import "base:intrinsics"
import "core:flags"
@require import "core:fmt"
import "core:io"
@require import "core:os"

// Cmd marks the first field of a command struct and carries its cmd and usage tags.
Cmd :: struct {}

Help_Request :: struct {
	command: string,
}

Usage_Error :: struct {
	command: string,
	message: string,
	cause:   flags.Error,
}

Error :: union { Help_Request, Usage_Error }

// parse takes arguments after the executable name. Result strings borrow
// from args or static tags. The error message and cause last until the caller
// resets the temporary allocator. Release a successful value with destroy.
parse :: proc($T: typeid, args: []string, allocator := context.allocator, loc := #caller_location) -> (value: T, err: Error)
	where intrinsics.type_is_struct(T) || intrinsics.type_is_union(T) {
	when intrinsics.type_is_struct(T) {
		return parse_struct(T, args, "", allocator, loc)
	} else {
		if len(args) == 0 {
			return {}, Usage_Error{message = "No command was given."}
		}
		switch args[0] {
		case "-h", "--h", "-help", "--help":
			return {}, Help_Request{}
		}
		return parse_variant(T, 0, args, allocator, loc)
	}
}

// parse_or_exit takes the full argument list, including the executable name.
// The returned value has the same ownership and lifetimes as a parse result.
parse_or_exit :: proc($T: typeid, args: []string, allocator := context.allocator, loc := #caller_location) -> T
	where intrinsics.type_is_struct(T) || intrinsics.type_is_union(T) {
	assert(len(args) > 0, "slap.parse_or_exit needs the executable name", loc)
	value, err := parse(T, args[1:], allocator, loc)
	if err != nil {
		report_and_exit(T, os.base(args[0]), err)
	}
	return value
}

// write_help writes the help for a command or the command list to w.
write_help :: proc(w: io.Writer, $T: typeid, program: string, command := "") -> io.Error
	where intrinsics.type_is_struct(T) || intrinsics.type_is_union(T) {
	return write_type_help(w, T, program, command)
}

// check returns one diagnostic per line. The result lasts until the caller
// resets the temporary allocator. An empty result means the definition passed.
check :: proc($T: typeid) -> string
	where intrinsics.type_is_struct(T) || intrinsics.type_is_union(T) {
	return check_type(T)
}

// destroy releases a parsed value using the allocator passed to parse and
// clears it. Call it on the sole owner. Restore any fields you replaced with
// borrowed handles or pointers before calling destroy.
destroy :: proc(value: ^$T, allocator := context.allocator)
	where intrinsics.type_is_struct(T) || intrinsics.type_is_union(T) {
	release_value(value, type_info_of(T), allocator)
	value^ = {}
}

@(private)
report_and_exit :: proc($T: typeid, program: string, err: Error) {
	switch detail in err {
	case Help_Request:
		_ = write_help(os.to_writer(os.stdout), T, program, detail.command)
		os.exit(0)
	case Usage_Error:
		fmt.eprintf("error: %s\n", detail.message)
		if detail.command == "" {
			fmt.eprintf("hint: run `%s --help`\n", program)
		} else {
			fmt.eprintf("hint: run `%s %s --help`\n", program, detail.command)
		}
		os.exit(2)
	}
}
