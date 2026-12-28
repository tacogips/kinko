#+private
package slap

import "base:intrinsics"
import "base:runtime"
import "core:flags"
import "core:fmt"
import "core:os"
import "core:reflect"
import "core:strings"
import "kernel"

parse_variant :: proc($T: typeid, $I: int, args: []string, allocator: runtime.Allocator, loc: runtime.Source_Code_Location) -> (value: T, err: Error) {
	when I < intrinsics.type_union_variant_count(T) {
		V :: intrinsics.type_variant_type_of(T, I)
		#assert(intrinsics.type_is_struct(V), "slap: every variant of a command union must be a struct")
		if name, _, ok := command_of(V); ok && name == args[0] {
			variant, variant_err := parse_struct(V, args[1:], name, allocator, loc)
			if variant_err != nil {
				return {}, variant_err
			}
			return T(variant), nil
		}
		return parse_variant(T, I + 1, args, allocator, loc)
	} else {
		if strings.has_prefix(args[0], "-") {
			return {}, Usage_Error{message = fmt.tprintf("Expected a command but got `%s`.", args[0])}
		}
		return {}, Usage_Error{message = fmt.tprintf("Unknown command `%s`.", args[0])}
	}
}

parse_struct :: proc($V: typeid, args: []string, command: string, allocator: runtime.Allocator, loc: runtime.Source_Code_Location) -> (V, Error) {
	model: V
	published := false
	defer if !published {
		release_value(&model, type_info_of(V), allocator)
	}

	for field in reflect.struct_fields_zipped(V) {
		text := reflect.struct_tag_lookup(field.tag, "default") or_continue
		if problem := default_problem(field.type, text); problem != "" {
			bad_default(V, field, text, problem, loc)
		}
		if err := apply_default(&model, field, text, allocator, loc); err != nil {
			if detail, ok := err.(flags.Parse_Error); ok {
				if _, allocator_error := detail.reason.(runtime.Allocator_Error); allocator_error {
					return {}, to_error(V, nil, command, err)
				}
			}
			bad_default(V, field, text, to_error(V, nil, command, err).(Usage_Error).message, loc)
		}
	}

	if err := flags.parse(&model, args, .Unix, true, true, allocator, loc); err != nil {
		return {}, to_error(V, args, command, err)
	}
	name, missing, name_err := missing_first_flag(V, args)
	if name_err != nil {
		return {}, to_error(V, nil, command, flags.Parse_Error{name_err, "Failed to allocate a flag name."})
	}
	if missing {
		message := fmt.tprintf("The required flag `%s` was not set.", name)
		return {}, Usage_Error{command, message, flags.Validation_Error{message}}
	}

	published = true
	return model, nil
}

bad_default :: proc(type: typeid, field: reflect.Struct_Field, text, problem: string, loc: runtime.Source_Code_Location) {
	fmt.panicf("%v.%s has an invalid default %q: %s. Run slap.check on the type.", type, field.name, text, problem, loc = loc)
}

apply_default :: proc(model: ^$V, field: reflect.Struct_Field, text: string, allocator: runtime.Allocator, loc: runtime.Source_Code_Location) -> flags.Error {
	flag, name_err := flag_name(field)
	if name_err != nil {
		return flags.Parse_Error{name_err, "Failed to allocate a flag name."}
	}
	parts := [?]string{"--", flag, "=", text}
	_, is_bool := field.type.variant.(^runtime.Type_Info_Boolean)
	name, alloc_err := strings.concatenate(parts[:4 if is_bool else 2], context.temp_allocator)
	if alloc_err != nil {
		return flags.Parse_Error{alloc_err, "Failed to allocate a default value."}
	}
	pair := [?]string{name, text}
	return flags.parse(model, pair[:1 if is_bool else 2], .Unix, false, true, allocator, loc)
}

missing_first_flag :: proc(type: typeid, args: []string) -> (name: string, missing: bool, err: runtime.Allocator_Error) {
	if reflect.struct_field_by_name(type, flags.INTERNAL_OVERFLOW_FLAG).type == nil {
		return "", false, nil
	}
	first := reflect.struct_field_at(type, 0)
	_, required := subtag(first, "required")
	_, positional := subtag(first, "pos")
	_, array := first.type.variant.(^runtime.Type_Info_Dynamic_Array)
	if !required || positional || array {
		return "", false, nil
	}
	name = flag_name(first) or_return
	kind, _ := special_arg(type, args, name)
	return name, kind != .Wanted, nil
}

to_error :: proc(type: typeid, args: []string, command: string, cause: flags.Error) -> Error {
	message: string
	switch detail in cause {
	case flags.Help_Request:
		return Help_Request{command}
	case flags.Validation_Error:
		message = detail.message
	case flags.Open_File_Error:
		message = fmt.tprintf("Unable to open `%s`: %s.", detail.filename, os.error_string(detail.errno))
	case flags.Parse_Error:
		message = detail.message
		if reason, ok := detail.reason.(flags.Parse_Error_Reason); ok {
			#partial switch reason {
			case .Missing_Flag, .No_Value, .Unsupported_Type:
				kind, index := special_arg(type, args)
				if kind == .Cmd_Marker {
					message = "Unable to find any flag named `-`."
				} else if kind == .Separator {
					if reflect.struct_field_by_name(type, flags.INTERNAL_OVERFLOW_FLAG).type == nil {
						message = "`--` is not supported here. Use `--name=value` for a value that starts with `-`."
					} else if index == len(args) - 1 {
						message = "Expected an argument after `--` but none was given."
					}
				}
			case:
			}
		}
	}
	return Usage_Error{command, strings.trim_right(message, "\r\n"), cause}
}

Special_Arg :: enum { None, Separator, Cmd_Marker, Wanted }

// Follow Unix option boundaries without allocating or parsing the values.
special_arg :: proc(type: typeid, args: []string, wanted := "") -> (Special_Arg, int) {
	for i := 0; i < len(args); i += 1 {
		arg := args[i]
		if arg == "--" {
			return .Separator, i
		}
		if !strings.has_prefix(arg, "-") {
			continue
		}
		arg = strings.trim_prefix(strings.trim_prefix(arg, "-"), "-")
		name, assignment, value := strings.partition(arg, "=")
		field: reflect.Struct_Field
		for candidate in reflect.struct_fields_zipped(type) {
			if flag_name_matches(candidate, name) {
				field = candidate
				break
			}
		}
		if field.type == nil {
			return .None, -1
		}
		if field.type.id == Cmd {
			return .Cmd_Marker, i
		}
		if wanted != "" && name == wanted {
			return .Wanted, i
		}
		if assignment != "" {
			if value == "" {
				return .None, -1
			}
			continue
		}
		count := int(kernel.values_present(i64(i), i64(values_taken(field)), i64(len(args))))
		for value_arg in args[i + 1 : i + 1 + count] {
			if value_arg == "" {
				return .None, -1
			}
		}
		i += count
	}
	return .None, -1
}

values_taken :: proc(field: reflect.Struct_Field) -> int {
	#partial switch _ in field.type.variant {
	case ^runtime.Type_Info_Boolean:
		return 0
	case ^runtime.Type_Info_Dynamic_Array:
		if text, ok := subtag(field, "manifold"); ok {
			if text == "" {
				return max(int)
			}
			if count, valid := parse_count(text); valid {
				return count
			}
		}
	}
	return 1
}
