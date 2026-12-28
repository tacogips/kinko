#+test
package slap

import "base:runtime"
import "core:flags"
import "core:mem"
import "core:os"
import "core:reflect"
import "core:testing"

Owned_String :: distinct cstring
Owned_File :: distinct ^os.File
Owned_List :: distinct [dynamic]cstring

Owned_Values :: struct {
	_:        Cmd `cmd:"owned"`,
	name:     Owned_String `args:"indistinct"`,
	tag:      Owned_List `args:"indistinct"`,
	file:     Owned_File `args:"indistinct"`,
	files:    [dynamic]^os.File,
	required: int `args:"required"`,
}

owned_args := [?]string{
	"--name", "old", "--name=new", "--tag", "a", "--tag=b",
	"--file", "/dev/null", "--file=/dev/null",
	"--files", "/dev/null", "--files=/dev/null", "--required=1",
}

probe_fd :: proc(t: ^testing.T) -> uintptr {
	file, err := os.open("/dev/null")
	if !testing.expect(t, err == nil) {
		return ~uintptr(0)
	}
	fd := os.fd(file)
	testing.expect(t, os.close(file) == nil)
	return fd
}

@(test)
destroy_releases_everything :: proc(t: ^testing.T) {
	Owned_Commands :: union { Owned_Values, Done }
	before := probe_fd(t)
	value, err := parse(Owned_Commands, {"owned", "--name=x", "--tag=y", "--file=/dev/null", "--files=/dev/null", "--required=1"})
	owned, ok := value.(Owned_Values)
	testing.expect(t, err == nil && ok)
	testing.expect(t, owned.name != nil && len(owned.tag) == 1 && owned.file != nil && len(owned.files) == 1)
	destroy(&value)
	testing.expect(t, value == nil)
	testing.expect_value(t, probe_fd(t), before)
}

@(test)
destroy_twice_is_safe :: proc(t: ^testing.T) {
	value, err := parse(Owned_Values, owned_args[:])
	testing.expect(t, err == nil)
	destroy(&value)
	destroy(&value)
	testing.expect(t, value.name == nil && value.tag == nil && value.file == nil && value.files == nil && value.required == 0)
}

@(test)
failure_returns_empty_and_releases :: proc(t: ^testing.T) {
	value, err := parse(Owned_Values, owned_args[:len(owned_args) - 1])
	expect_usage(t, err, "The required flag `required` was not set.")
	testing.expect(t, value.name == nil && value.tag == nil && value.file == nil && value.files == nil && value.required == 0)
}

@(test)
failure_closes_files :: proc(t: ^testing.T) {
	before := probe_fd(t)
	value, err := parse(Owned_Values, owned_args[:len(owned_args) - 1])
	testing.expect(t, err != nil && value.file == nil && value.files == nil)
	testing.expect_value(t, probe_fd(t), before)
}

@(test)
help_after_partial_values_releases :: proc(t: ^testing.T) {
	Model :: struct {
		tag: [dynamic]cstring,
		file: ^os.File,
		other: string `args:"required"`,
	}
	before := probe_fd(t)
	value, err := parse(Model, {"--tag", "foo", "--file", "/dev/null", "--help"})
	_, ok := err.(Help_Request)
	testing.expect(t, ok && value.tag == nil && value.file == nil)
	testing.expect_value(t, probe_fd(t), before)
}

Fail_Allocator :: struct {
	backing: mem.Allocator,
	count:   int,
	fail_at: int,
}

fail_allocation :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	state := (^Fail_Allocator)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		index := state.count
		state.count += 1
		if index == state.fail_at {
			return nil, .Out_Of_Memory
		}
	}
	return state.backing.procedure(state.backing.data, mode, size, alignment, old, old_size, loc)
}

@(test)
every_allocation_failure_releases :: proc(t: ^testing.T) {
	tracking: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracking, context.allocator)
	defer mem.tracking_allocator_destroy(&tracking)
	backing := mem.tracking_allocator(&tracking)
	before := probe_fd(t)
	for fail_at in 0 ..< 100 {
		state := Fail_Allocator{backing, 0, fail_at}
		allocator := mem.Allocator{fail_allocation, &state}
		value, err := parse(Owned_Values, owned_args[:], allocator)
		if err == nil {
			testing.expect(t, fail_at >= state.count && fail_at > 0)
			testing.expect(t, value.name != nil && len(value.tag) == 2 && value.file != nil && len(value.files) == 2)
			destroy(&value, allocator)
		} else {
			usage, ok := err.(Usage_Error)
			testing.expect(t, ok)
			detail, parse_err := usage.cause.(flags.Parse_Error)
			_, allocation_err := detail.reason.(runtime.Allocator_Error)
			_, file_err := usage.cause.(flags.Open_File_Error)
			testing.expect(t, (parse_err && allocation_err) || file_err)
			testing.expect(t, value.name == nil && value.tag == nil && value.file == nil && value.files == nil)
		}
		testing.expect_value(t, len(tracking.allocation_map), 0)
		testing.expect_value(t, len(tracking.bad_free_array), 0)
		testing.expect_value(t, probe_fd(t), before)
		if err == nil {
			return
		}
	}
	testing.fail(t)
}

@(test)
flag_name_reports_allocation_failure :: proc(t: ^testing.T) {
	Model :: struct {
		other_flag: string,
		explicit:   string `args:"name=my_flag"`,
	}
	context.temp_allocator = runtime.nil_allocator()
	name, err := flag_name(reflect.struct_field_at(Model, 0))
	testing.expect(t, err != nil && name == "")
	explicit, explicit_err := flag_name(reflect.struct_field_at(Model, 1))
	testing.expect(t, explicit_err == nil && explicit == "my_flag")
}

@(test)
default_problem_covers_owned_types :: proc(t: ^testing.T) {
	Owned_Map :: distinct map[string]int
	for type in ([?]typeid{cstring, ^os.File, [dynamic]string, map[string]int, Owned_String, Owned_File, Owned_List, Owned_Map}) {
		testing.expect(t, default_problem(type_info_of(type), "x") != "")
	}
	testing.expect(t, default_problem(type_info_of(string), "") != "")
}
