#+test
package slap

import "core:flags"
import "core:fmt"
import "core:mem"
import "core:net"
import "core:os"
import "core:reflect"
import "core:strings"
import "core:testing"

Priority :: enum { Low, Normal, High }
Add :: struct {
	_:        Cmd              `cmd:"add" args:"hidden" usage:"Add a task."`,
	title:    string           `args:"pos=0,required" usage:"Task title."`,
	priority: Priority         `default:"Normal" usage:"Task priority."`,
	tag:      [dynamic]string  `usage:"Tag to attach. Repeatable."`,
}
Done :: struct {
	_:  Cmd `cmd:"done" args:"hidden" usage:"Mark a task as done."`,
	id: int `args:"pos=0,required" usage:"Task id."`,
}
Commands :: union { Add, Done }
Copy :: struct {
	to:       string `args:"required"`,
	overflow: [dynamic]string,
}
Copy_With_Cmd :: struct {
	_:        Cmd `cmd:"copy" args:"hidden" usage:"Copy files."`,
	to:       string `args:"required" usage:"Destination."`,
	overflow: [dynamic]string `usage:"Files to copy."`,
}

expect_usage :: proc(t: ^testing.T, err: Error, message: string, command := "", loc := #caller_location) {
	detail, ok := err.(Usage_Error)
	if testing.expect(t, ok, loc = loc) {
		testing.expect_value(t, detail.message, message, loc = loc)
		testing.expect_value(t, detail.command, command, loc = loc)
	}
}

@(test)
selects_variant_by_exact_name :: proc(t: ^testing.T) {
	value, err := parse(Commands, {"done", "42"})
	defer destroy(&value)
	testing.expect(t, err == nil)
	done, ok := value.(Done)
	testing.expect(t, ok)
	testing.expect_value(t, done.id, 42)
}

@(test)
rejects_unknown_command :: proc(t: ^testing.T) {
	for name in ([?]string{"a", "Add", "add ", "delete"}) {
		value, err := parse(Commands, {name})
		testing.expect(t, value == nil)
		detail, ok := err.(Usage_Error)
		testing.expect(t, ok && detail.cause == nil)
		testing.expect(t, strings.has_prefix(detail.message, "Unknown command"))
	}
}

@(test)
no_nil_union_selects_variant :: proc(t: ^testing.T) {
	No_Nil :: union #no_nil { Add, Done }
	value, err := parse(No_Nil, {"done", "7"})
	testing.expect(t, err == nil)
	done, ok := value.(Done)
	testing.expect(t, ok && done.id == 7)
	destroy(&value)
	destroy(&value)
	add, reset := value.(Add)
	testing.expect(t, reset && add.title == "" && add.tag == nil)
}

@(test)
last_repeated_flag_wins :: proc(t: ^testing.T) {
	value, err := parse(Add, {"Read", "--priority=High", "--priority", "Low"})
	defer destroy(&value)
	testing.expect(t, err == nil)
	testing.expect_value(t, value.priority, Priority.Low)
}

@(test)
argument_overrides_default :: proc(t: ^testing.T) {
	value, err := parse(Add, {"Read", "--priority=High", "--tag", "a", "--tag=b"})
	defer destroy(&value)
	testing.expect(t, err == nil)
	testing.expect_value(t, value.priority, Priority.High)
	testing.expect(t, len(value.tag) == 2)
	if len(value.tag) == 2 {
		testing.expect_value(t, value.tag[0], "a")
		testing.expect_value(t, value.tag[1], "b")
	}
	unchanged, default_err := parse(Add, {"Read"})
	defer destroy(&unchanged)
	testing.expect(t, default_err == nil)
	testing.expect_value(t, unchanged.priority, Priority.Normal)
}

@(test)
false_overrides_true_default :: proc(t: ^testing.T) {
	Switch :: distinct bool
	Model :: struct {
		enabled: bool   `default:"true"`,
		other:   Switch `args:"indistinct" default:"true"`,
	}
	initial, initial_err := parse(Model, {})
	testing.expect(t, initial_err == nil && initial.enabled && bool(initial.other))
	value, err := parse(Model, {"--enabled=false", "--other", "false"})
	testing.expect(t, err == nil && !value.enabled && !bool(value.other))
}

@(test)
string_default_points_to_tag :: proc(t: ^testing.T) {
	Model :: struct {
		text: string `default:"--value"`,
		host: net.Host_Or_Endpoint `default:"localhost"`,
	}
	value, err := parse(Model, {})
	testing.expect(t, err == nil)
	text := reflect.struct_tag_get(reflect.struct_field_at(Model, 0).tag, "default")
	host := reflect.struct_tag_get(reflect.struct_field_at(Model, 1).tag, "default")
	host_value, ok := value.host.(net.Host)
	testing.expect(t, value.text == "--value" && raw_data(value.text) == raw_data(text))
	testing.expect(t, ok && host_value.hostname == "localhost" && raw_data(host_value.hostname) == raw_data(host))
	input := "argument"
	overridden, input_err := parse(Model, {"--text", input})
	testing.expect(t, input_err == nil && raw_data(overridden.text) == raw_data(input))
}

@(test)
help_wins_over_required :: proc(t: ^testing.T) {
	for spelling in ([?]string{"-h", "--h", "-help", "--help"}) {
		value, err := parse(Commands, {"add", spelling})
		request, ok := err.(Help_Request)
		testing.expect(t, value == nil && ok && request.command == "add")
	}
}

@(test)
help_without_command :: proc(t: ^testing.T) {
	for spelling in ([?]string{"-h", "--h", "-help", "--help"}) {
		value, err := parse(Commands, {spelling})
		request, ok := err.(Help_Request)
		testing.expect(t, value == nil && ok && request.command == "")
	}
}

@(test)
command_error_messages :: proc(t: ^testing.T) {
	_, missing := parse(Commands, {})
	_, unknown := parse(Commands, {"delete"})
	_, misplaced := parse(Commands, {"--title"})
	_, required := parse(Commands, {"add"})
	expect_usage(t, missing, "No command was given.")
	expect_usage(t, unknown, "Unknown command `delete`.")
	expect_usage(t, misplaced, "Expected a command but got `--title`.")
	expect_usage(t, required, "The required flag `title` was not set.", "add")
}

@(test)
first_required_flag_with_overflow :: proc(t: ^testing.T) {
	testing.expect_value(t, check(Copy), "")
	for args in ([?][]string{{"a.txt"}, {"--", "a.txt"}, {"--", "--to"}}) {
		value, err := parse(Copy, args)
		testing.expect(t, value.to == "" && value.overflow == nil)
		expect_usage(t, err, "The required flag `to` was not set.")
		usage, _ := err.(Usage_Error)
		_, validation := usage.cause.(flags.Validation_Error)
		testing.expect(t, validation)
	}
	for args in ([?][]string{{"--to", "d", "a.txt"}, {"a.txt", "--to=d"}}) {
		value, err := parse(Copy, args)
		defer destroy(&value)
		testing.expect(t, err == nil && value.to == "d" && len(value.overflow) == 1)
	}
	_, help_err := parse(Copy, {"a.txt", "--help"})
	_, help := help_err.(Help_Request)
	testing.expect(t, help)

	Tagged :: struct {
		to:       string `args:"required"`,
		tag:      [dynamic]string,
		overflow: [dynamic]string,
	}
	_, tag_err := parse(Tagged, {"a.txt", "--tag", "--to"})
	expect_usage(t, tag_err, "The required flag `to` was not set.")

	Positional :: struct {
		to:       string `args:"pos=0,required"`,
		overflow: [dynamic]string,
	}
	pos, pos_err := parse(Positional, {"d", "a.txt"})
	defer destroy(&pos)
	testing.expect(t, pos_err == nil && pos.to == "d" && len(pos.overflow) == 1)

	Array :: struct {
		to:       [dynamic]string `args:"required"`,
		overflow: [dynamic]string,
	}
	array, array_err := parse(Array, {"a.txt", "--to", "d"})
	defer destroy(&array)
	testing.expect(t, array_err == nil && len(array.to) == 1 && len(array.overflow) == 1)

	Optional_Array :: struct {
		to:       [dynamic]string `args:"required=<4"`,
		overflow: [dynamic]string,
	}
	optional, optional_err := parse(Optional_Array, {"a.txt"})
	defer destroy(&optional)
	testing.expect(t, optional_err == nil && len(optional.to) == 0)
	testing.expect(t, len(optional.overflow) == 1 && optional.overflow[0] == "a.txt")
}

@(test)
first_required_flag_after_bool_or_manifold :: proc(t: ^testing.T) {
	Model :: struct {
		to:       string `args:"required"`,
		p:        [dynamic]string `args:"manifold=2"`,
		v:        bool,
		overflow: [dynamic]string,
	}
	value, err := parse(Model, {"x", "--v", "--to", "d"})
	defer destroy(&value)
	testing.expect(t, err == nil && value.v && value.to == "d")
	testing.expect(t, len(value.overflow) == 1 && value.overflow[0] == "x")

	missing, missing_err := parse(Model, {"x", "--p", "a", "--to"})
	defer destroy(&missing)
	expect_usage(t, missing_err, "The required flag `to` was not set.")
}

@(test)
values_taken_matches_unix_flags :: proc(t: ^testing.T) {
	Model :: struct {
		v: bool,
		p: [dynamic]string `args:"manifold=2"`,
		all: [dynamic]string `args:"manifold"`,
		plain: string,
	}
	for count, index in ([?]int{0, 2, max(int), 1}) {
		testing.expect_value(t, values_taken(reflect.struct_field_at(Model, index)), count)
	}
}

@(test)
first_required_flag_matches_cmd_form :: proc(t: ^testing.T) {
	tokens := [?]string{"a.txt", "", "--", "--to", "--to=d", "--overflow", "--overflow=x", "--help"}
	combinations := 1
	for length in 0 ..= 3 {
		for index in 0 ..< combinations {
			args: [3]string
			number := index
			for i in 0 ..< length {
				args[i] = tokens[number % len(tokens)]
				number /= len(tokens)
			}
			plain, err := parse(Copy, args[:length])
			marked, marked_err := parse(Copy_With_Cmd, args[:length])
			testing.expectf(t, (err == nil) == (marked_err == nil), "args %q, plain %v, marked %v", args[:length], err, marked_err)
			destroy(&plain)
			destroy(&marked)
		}
		combinations *= len(tokens)
	}
}

@(test)
name_subtag_is_verbatim :: proc(t: ^testing.T) {
	Model :: struct {
		x:       string `args:"name=my_flag" default:"v"`,
		my_flag: string,
	}
	testing.expect_value(t, check(Model), "")
	initial, initial_err := parse(Model, {})
	testing.expect(t, initial_err == nil && initial.x == "v")
	value, err := parse(Model, {"--my_flag", "a", "--my-flag", "b"})
	testing.expect(t, err == nil && value.x == "a" && value.my_flag == "b")
	text := help_text(t, Model, "app")
	testing.expect(t, strings.contains(text, "--my_flag <string>"))
	testing.expect(t, strings.contains(text, "--my-flag <string>"))
	separator, separator_err := parse(Model, {"--my_flag", "--"})
	testing.expect(t, separator_err == nil && separator.x == "--")
	_, trailing_err := parse(Model, {"--my_flag", "a", "--"})
	expect_usage(t, trailing_err, separator_unsupported)
}

@(test)
special_arg_matches_flags_without_temporary_allocations :: proc(t: ^testing.T) {
	Model :: struct {
		other_flag: string,
		explicit:   string `args:"name=verbatim_flag"`,
		to:         string,
	}
	context.temp_allocator = mem.panic_allocator()
	kind, index := special_arg(Model, {"--other-flag", "x", "--verbatim_flag=y", "--to=z"}, "to")
	testing.expect(t, kind == .Wanted && index == 3)
	kind, index = special_arg(Model, {"--other_flag", "x", "--"})
	testing.expect(t, kind == .None && index == -1)
}

separator_unsupported :: "`--` is not supported here. Use `--name=value` for a value that starts with `-`."

@(test)
separator_without_overflow :: proc(t: ^testing.T) {
	for args in ([?][]string{{"--"}, {"--", "a"}}) {
		_, err := parse(Add, args)
		expect_usage(t, err, separator_unsupported)
	}
	Model :: struct { v: bool }
	_, err := parse(Model, {"--v", "--"})
	expect_usage(t, err, separator_unsupported)
}

@(test)
separator_as_value :: proc(t: ^testing.T) {
	value, err := parse(Add, {"--title", "--"})
	testing.expect(t, err == nil && value.title == "--")
}

@(test)
typed_overflow_flag :: proc(t: ^testing.T) {
	_, err := parse(Add, {"--overflow", "a"})
	expect_usage(t, err, "Unable to find any flag named `overflow`.")
}

@(test)
empty_value_before_separator :: proc(t: ^testing.T) {
	for args in ([?][]string{{"--title=", "--"}, {"--title", "", "--"}}) {
		_, err := parse(Add, args)
		expect_usage(t, err, "Setting `title` to an empty value is meaningless.")
	}
}

@(test)
trailing_separator :: proc(t: ^testing.T) {
	_, err := parse(Copy, {"--to", "dest", "--"})
	expect_usage(t, err, "Expected an argument after `--` but none was given.")
	_, empty_err := parse(Copy, {"--to", "d", "--", ""})
	expect_usage(t, empty_err, "Setting `overflow` to an empty value is meaningless.")
}

@(test)
usage_error_trims_trailing_newline :: proc(t: ^testing.T) {
	cause := flags.Validation_Error{message = "Invalid value.\r\n"}
	err := to_error(Copy, nil, "copy", cause)
	expect_usage(t, err, "Invalid value.", "copy")
	if usage, ok := err.(Usage_Error); ok {
		original, is_validation := usage.cause.(flags.Validation_Error)
		testing.expect(t, is_validation)
		testing.expect_value(t, original.message, cause.message)
	}
}

@(test)
cmd_marker_is_unknown_flag :: proc(t: ^testing.T) {
	for args in ([?][]string{{"---"}, {"---", "x"}, {"---=x"}, {"---="}}) {
		_, err := parse(Add, args)
		expect_usage(t, err, "Unable to find any flag named `-`.")
	}
}

@(test)
cmd_marker_as_value :: proc(t: ^testing.T) {
	value, err := parse(Add, {"--title", "---"})
	testing.expect(t, err == nil && value.title == "---")
}

@(test)
open_file_error_message :: proc(t: ^testing.T) {
	Model :: struct { file: ^os.File }
	path :: "/dev/null/slap-missing"
	_, err := parse(Model, {"--file", path})
	usage, ok := err.(Usage_Error)
	cause, open_err := usage.cause.(flags.Open_File_Error)
	testing.expect(t, ok && open_err && cause.filename == path)
	testing.expect_value(t, usage.message, fmt.tprintf("Unable to open `%s`: %s.", path, os.error_string(cause.errno)))
}
