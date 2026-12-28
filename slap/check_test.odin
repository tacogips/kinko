#+test
package slap

import "base:runtime"
import "core:flags"
import "core:fmt"
import "core:net"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import "core:time/datetime"

expect_problem :: proc(t: ^testing.T, $T: typeid, part: string, loc := #caller_location) {
	result := check(T)
	testing.expectf(t, strings.contains(result, part), "expected %q in %q", part, result, loc = loc)
}

@(test)
check_reports_non_struct_variant :: proc(t: ^testing.T) {
	Model :: union { int, Add }
	expect_problem(t, Model, "variant int must be a struct")
}

@(test)
check_reports_empty_union :: proc(t: ^testing.T) {
	Model :: union {}
	expect_problem(t, Model, "command union has no variants")
}

@(test)
check_reports_missing_cmd :: proc(t: ^testing.T) {
	No_Marker :: struct { value: int }
	No_Tag :: struct { _: Cmd }
	Model :: union { No_Marker, No_Tag }
	problems := check(Model)
	testing.expect(t, strings.contains(problems, "No_Marker: first field"))
	testing.expect(t, strings.contains(problems, "No_Tag: first field"))
}

@(test)
check_reports_bad_command_name :: proc(t: ^testing.T) {
	Empty :: struct { _: Cmd `cmd:""` }
	Dash :: struct { _: Cmd `cmd:"-add"` }
	Space :: struct { _: Cmd `cmd:"a b"` }
	Model :: union { Empty, Dash, Space }
	problems := check(Model)
	for name in ([?]string{"Empty", "Dash", "Space"}) {
		testing.expect(t, strings.contains(problems, fmt.tprintf("%s._: invalid command name", name)))
	}
}

@(test)
check_reports_duplicate_command :: proc(t: ^testing.T) {
	Duplicate :: struct { _: Cmd `cmd:"add"` }
	Model :: union { Add, Duplicate }
	expect_problem(t, Model, "duplicate command name \"add\"")
}

@(test)
check_reports_unknown_tag :: proc(t: ^testing.T) {
	Model :: struct { value: string `json:"value"` }
	expect_problem(t, Model, "unknown tag `json`")
}

@(test)
check_reports_malformed_tag :: proc(t: ^testing.T) {
	Model :: struct {
		bad: string `args:"hidden`,
		duplicate: string `args:"pos=0" args:"required" args:"hidden"`,
	}
	problems := check(Model)
	testing.expect(t, strings.contains(problems, "bad: malformed struct tag"))
	testing.expect(t, strings.contains(problems, "duplicate: duplicate tag `args`"))
	testing.expect_value(t, strings.count(problems, "duplicate tag `args`"), 1)
}

@(test)
check_reports_unknown_subtag :: proc(t: ^testing.T) {
	Model :: struct {
		typo: string `args:"requird"`,
		space: string `args:"pos=0, required"`,
		pos: string `args:"pos=1,pos=2,pos=3"`,
		name: string `args:"name=a,name=b"`,
		required: [dynamic]int `args:"required,required=2"`,
	}
	problems := check(Model)
	testing.expect(t, strings.contains(problems, "unknown `args` subtag `requird`"))
	testing.expect(t, strings.contains(problems, "unknown `args` subtag ` required`"))
	for key in ([?]string{"pos", "name", "required"}) {
		testing.expect_value(t, strings.count(problems, fmt.tprintf("duplicate `args` subtag `%s`", key)), 1)
	}
}

@(test)
check_reports_misplaced_cmd :: proc(t: ^testing.T) {
	Model :: struct {
		value:  string `cmd:"value"`,
		_:      Cmd `cmd:"run" args:"hidden,name=x" default:"a"`,
	}
	expect_problem(t, Model, "first field and named")
	expect_problem(t, Model, "`cmd` is only allowed on a Cmd field")
	expect_problem(t, Model, "Cmd cannot have a default")
	expect_problem(t, Model, "Cmd cannot have the `name` subtag")
}

@(test)
check_reports_named_cmd :: proc(t: ^testing.T) {
	H :: struct { h: Cmd `cmd:"h"` }
	Help :: struct { help: Cmd `cmd:"help"` }
	Overflow :: struct { overflow: Cmd `cmd:"overflow"` }
	Title :: struct { title: Cmd `cmd:"title"` }
	for result in ([?]string{check(H), check(Help), check(Overflow), check(Title)}) {
		testing.expect(t, strings.contains(result, "first field and named `_`"))
	}
}

@(test)
check_reports_bad_flag_name :: proc(t: ^testing.T) {
	Model :: struct {
		empty: string `args:"name="`,
		dash: string `args:"name=-x"`,
		equal: string `args:"name=x=y"`,
		space: string `args:"name=a b"`,
	}
	testing.expect_value(t, strings.count(check(Model), "invalid flag name"), 4)
}

@(test)
check_reports_duplicate_flag :: proc(t: ^testing.T) {
	Model :: struct {
		some_flag: string,
		other: string `args:"name=some-flag"`,
	}
	expect_problem(t, Model, "duplicate flag name \"some-flag\"")
}

@(test)
check_reports_reserved_name :: proc(t: ^testing.T) {
	Model :: struct {
		help: string,
		other: string `args:"name=h"`,
	}
	testing.expect_value(t, strings.count(check(Model), "reserved flag name"), 2)
}

@(test)
check_reports_renamed_overflow :: proc(t: ^testing.T) {
	Model :: struct {
		overflow: [dynamic]string `args:"name=other"`,
		other: [dynamic]string `args:"name=overflow"`,
	}
	testing.expect_value(t, strings.count(check(Model), "must both be named `overflow`"), 2)
}

@(test)
check_reports_non_array_overflow :: proc(t: ^testing.T) {
	Model :: struct { overflow: string }
	expect_problem(t, Model, "overflow must be an unnamed dynamic array")
	Positional_Overflow :: struct { overflow: [dynamic]string `args:"pos=0"` }
	expect_problem(t, Positional_Overflow, "overflow must be an unnamed dynamic array without `pos`")
}

@(test)
check_reports_bad_positions :: proc(t: ^testing.T) {
	Model :: struct {
		a: string `args:"pos=0"`,
		b: string `args:"pos=0"`,
		c: string `args:"pos=7"`,
		d: string `args:"pos=abc"`,
		e: string `args:"pos=9223372036854775808"`,
	}
	problems := check(Model)
	testing.expect(t, strings.contains(problems, "duplicate position 0"))
	testing.expect(t, strings.contains(problems, "without gaps"))
	testing.expect_value(t, strings.count(problems, "must be a nonnegative base-10 integer"), 2)
}

Choices :: bit_set[Priority]
Named_Choices :: distinct Choices

@(test)
check_reports_positional_bit_set :: proc(t: ^testing.T) {
	Model :: struct {
		a: Choices `args:"pos=0"`,
		b: [dynamic]Choices `args:"pos=1"`,
		c: Named_Choices `args:"pos=2,indistinct"`,
		d: [dynamic]Named_Choices `args:"pos=3,indistinct"`,
		overflow: [dynamic]Choices,
	}
	testing.expect_value(t, strings.count(check(Model), "a bit_set cannot receive positional arguments"), 5)
}

@(test)
check_reports_bad_required :: proc(t: ^testing.T) {
	Model :: struct {
		x: int `args:"required=3"`,
		y: string `args:"required" default:"x"`,
		overflow: [dynamic]string `args:"required"`,
	}
	expect_problem(t, Model, "`required` needs a valid range")
	testing.expect_value(t, strings.count(check(Model), "`required` is not allowed"), 2)
}

@(test)
check_reports_required_boolean :: proc(t: ^testing.T) {
	Named_Bool :: distinct bool
	Model :: struct {
		a: bool `args:"required"`,
		b: b8 `args:"required"`,
		c: Named_Bool `args:"required,indistinct"`,
	}
	testing.expect_value(t, strings.count(check(Model), "`required` is not allowed"), 3)
}

@(test)
check_reports_bad_range :: proc(t: ^testing.T) {
	Model :: struct {
		a: [dynamic]int `args:"required=<"`,
		b: [dynamic]int `args:"required=0"`,
		c: [dynamic]int `args:"required=0<"`,
		d: [dynamic]int `args:"required=0<1"`,
		e: [dynamic]int `args:"required=3<3"`,
		f: [dynamic]int `args:"required=abc"`,
		g: [dynamic]int `args:"required=9223372036854775807"`,
		i: [dynamic]int `args:"required=0<9223372036854775808"`,
	}
	testing.expect_value(t, strings.count(check(Model), "`required` needs a valid range"), 8)
}

@(test)
check_reports_bad_manifold :: proc(t: ^testing.T) {
	Model :: struct {
		a: [dynamic]int `args:"manifold=0"`,
		b: [dynamic]int `args:"manifold=1"`,
		c: [dynamic]int `args:"manifold=abc"`,
		d: [dynamic]int `args:"manifold=9223372036854775808"`,
		e: int `args:"manifold"`,
		f: [dynamic]int `args:"manifold=2,pos=0"`,
		overflow: [dynamic]int `args:"manifold"`,
	}
	testing.expect_value(t, strings.count(check(Model), "`manifold` needs an unnamed dynamic array"), 7)
}

@(test)
check_reports_misplaced_file_and_color :: proc(t: ^testing.T) {
	Model :: struct {
		a: string `args:"file=r,perms=777,color"`,
		b: Owned_File `args:"file=r,indistinct"`,
		c: [dynamic]Owned_File `args:"perms=777,indistinct"`,
	}
	problems := check(Model)
	testing.expect_value(t, strings.count(problems, "`file` requires"), 2)
	testing.expect_value(t, strings.count(problems, "`perms` requires"), 2)
	testing.expect_value(t, strings.count(problems, "`color` requires"), 1)
}

@(test)
check_reports_unsupported_type :: proc(t: ^testing.T) {
	Backing :: distinct u8
	Bad_Enum :: enum Backing { A, B }
	Model :: struct {
		a: [4]int,
		b: []int,
		c: map[string]int,
		d: ^int,
		e: string16,
		f: cstring16,
		g: struct { x: int },
		h: Bad_Enum,
		i: bit_set[Priority; Backing],
	}
	testing.expect_value(t, strings.count(check(Model), "unsupported flag type"), 9)
}

@(test)
check_reports_indistinct_core_type :: proc(t: ^testing.T) {
	Model :: struct {
		a: time.Time `args:"indistinct"`,
		b: datetime.DateTime `args:"indistinct"`,
		c: net.Host_Or_Endpoint `args:"indistinct"`,
		d: [dynamic]time.Time `args:"indistinct"`,
		e: [dynamic]datetime.DateTime `args:"indistinct"`,
		f: [dynamic]net.Host_Or_Endpoint `args:"indistinct"`,
	}
	testing.expect_value(t, strings.count(check(Model), "unsupported flag type"), 6)
}

@(test)
check_reports_nested_array :: proc(t: ^testing.T) {
	List :: distinct [dynamic]int
	Model :: struct {
		a: [dynamic][dynamic]int,
		b: [dynamic]List `args:"indistinct"`,
	}
	testing.expect_value(t, strings.count(check(Model), "unsupported flag type"), 2)
}

@(test)
check_reports_using_field :: proc(t: ^testing.T) {
	Model :: struct { using nested: Copy }
	expect_problem(t, Model, "using fields are not supported")
}

@(test)
check_reports_raw_union_struct :: proc(t: ^testing.T) {
	Model :: struct #raw_union {
		a: string,
		b: cstring,
	}
	Variant :: struct #raw_union {
		_: Cmd `cmd:"raw" args:"hidden"`,
		a: string `default:""`,
		b: cstring,
	}
	Commands_With_Raw :: union { Add, Variant }
	testing.expect_value(t, check(Model), "Model: #raw_union structs are not supported")
	testing.expect_value(t, check(Commands_With_Raw), "Variant: #raw_union structs are not supported")
}

@(test)
check_reports_bad_default :: proc(t: ^testing.T) {
	Model :: struct {
		a: Priority `default:"normal"`,
		b: int `default:"x"`,
		c: string `default:""`,
	}
	testing.expect_value(t, strings.count(check(Model), "invalid default"), 2)
	expect_problem(t, Model, "default is empty")
}

@(test)
check_reports_default_on_owned_type :: proc(t: ^testing.T) {
	Model :: struct {
		a: cstring `default:"abc"`,
		b: ^os.File `default:"/dev/null"`,
		c: [dynamic]int `default:"1"`,
		d: Owned_List `default:"abc" args:"indistinct"`,
	}
	testing.expect_value(t, strings.count(check(Model), "default is not supported"), 4)
}

Custom_Integer :: distinct int

@(test)
check_reports_unhandled_named_type :: proc(t: ^testing.T) {
	Model :: struct {
		a: Custom_Integer,
		b: Owned_File,
		c: [dynamic]Owned_File,
	}
	testing.expect_value(t, strings.count(check(Model), "unsupported named type"), 3)
}

custom_setter :: proc(data: rawptr, type: typeid, input, args_tag: string) -> (string, bool, runtime.Allocator_Error) {
	switch type {
	case Custom_Integer:
		(^Custom_Integer)(data)^ = Custom_Integer(len(input))
		return "", true, nil
	case Owned_File:
		file, err := os.open("/dev/null")
		if err != nil {
			return os.error_string(err), true, nil
		}
		(^Owned_File)(data)^ = Owned_File(file)
		return "", true, nil
	}
	return "", false, nil
}

@(test)
check_accepts_custom_setter :: proc(t: ^testing.T) {
	Model :: struct { length: Custom_Integer `default:"abc"` }
	flags.register_type_setter(custom_setter)
	defer flags.register_type_setter(nil)
	testing.expect_value(t, check(Model), "")
	value, err := parse(Model, {})
	testing.expect(t, err == nil && value.length == 3)
}

@(test)
check_releases_setter_values :: proc(t: ^testing.T) {
	Model :: struct {
		file: Owned_File,
		files: [dynamic]Owned_File,
	}
	flags.register_type_setter(custom_setter)
	defer flags.register_type_setter(nil)
	before := probe_fd(t)
	testing.expect_value(t, check(Model), "")
	testing.expect_value(t, probe_fd(t), before)
}

@(test)
check_accepts_valid_types :: proc(t: ^testing.T) {
	Model :: struct {
		_: Cmd `usage:"Single command."`,
		at: time.Time,
		date: datetime.DateTime,
		host: net.Host_Or_Endpoint,
		choice: Named_Choices `args:"indistinct"`,
		list: Owned_List `args:"indistinct"`,
		file: ^os.File `args:"file=r,perms=644"`,
		color: flags.Color_Mode `args:"color"`,
		name: string `args:"name=_foo"`,
	}
	testing.expect_value(t, check(Model), "")
	testing.expect_value(t, check(Commands), "")
}

@(test)
check_reports_all_problems :: proc(t: ^testing.T) {
	Bad :: struct {
		_: Cmd `cmd:"-bad"`,
		h: bool `args:"required,requird"`,
	}
	Bad_Default :: struct {
		_: Cmd `cmd:"bad-default"`,
		value: int `default:"no"`,
	}
	Model :: union { Bad, Bad_Default }
	for part in ([?]string{"invalid command name", "reserved flag name", "unknown `args` subtag", "`required` is not allowed", "invalid default"}) {
		expect_problem(t, Model, part)
	}
}

@(test)
checked_types_never_panic :: proc(t: ^testing.T) {
	Model :: struct {
		a: string,
		b: cstring,
		c: int,
		d: u128,
		e: f64,
		f: complex128,
		g: quaternion256,
		bool_arg: bool,
		i: b64,
		j: rune,
		k: Priority,
		l: Choices,
		m: Named_Choices `args:"indistinct"`,
		n: ^os.File,
		o: [dynamic]int,
		p: time.Time,
		q: datetime.DateTime,
		r: net.Host_Or_Endpoint,
		s: flags.Color_Mode,
	}
	testing.expect_value(t, check(Model), "")
	for flag in "abcdefghijklmnopqrs" {
		name := "bool-arg" if flag == 'h' else fmt.tprintf("%c", flag)
		for input in ([?]string{"", "-", "+", "\xff", "9999999999999999999999999999999999999999", "Low", "0", "1"}) {
			text := "/dev/null/slap-missing" if flag == 'n' && input != "" else input
			value, _ := parse(Model, {fmt.tprintf("--%s=%s", name, text)})
			destroy(&value)
		}
	}
}

Positional_Model :: struct($Element: typeid) {
	value: Element `args:"pos=0"`,
}

exercise_positional :: proc(t: ^testing.T, $Element: typeid) {
	Model :: Positional_Model(Element)
	testing.expect_value(t, check(Model), "")
	for input in ([?]string{"", "-", "+", "\xff", "9999999999999999999999999999999999999999"}) {
		value, _ := parse(Model, {input})
		destroy(&value)
	}
}

@(test)
checked_empty_positional_never_panics :: proc(t: ^testing.T) {
	exercise_positional(t, string)
	exercise_positional(t, cstring)
	exercise_positional(t, int)
	exercise_positional(t, u128)
	exercise_positional(t, f64)
	exercise_positional(t, complex128)
	exercise_positional(t, quaternion256)
	exercise_positional(t, bool)
	exercise_positional(t, b64)
	exercise_positional(t, rune)
	exercise_positional(t, Priority)
	exercise_positional(t, ^os.File)
	exercise_positional(t, [dynamic]int)
	exercise_positional(t, time.Time)
	exercise_positional(t, datetime.DateTime)
	exercise_positional(t, net.Host_Or_Endpoint)
	exercise_positional(t, flags.Color_Mode)
}
