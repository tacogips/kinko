#+private
package slap

import "base:runtime"
import "core:flags"
import "core:fmt"
import "core:io"
import "core:os"
import "core:reflect"
import "core:strings"
import "core:unicode/utf8"

write_type_help :: proc(w: io.Writer, type: typeid, program, command: string) -> io.Error {
	builder, err := strings.builder_make(context.temp_allocator)
	if err != nil {
		return .Buffer_Full
	}
	defer strings.builder_destroy(&builder)

	base := runtime.type_info_base(type_info_of(type))
	if union_info, ok := base.variant.(^runtime.Type_Info_Union); ok {
		selected: typeid
		description: string
		if command != "" {
			for variant in union_info.variants {
				if name, usage, valid := command_of(variant.id); valid && name == command {
					selected = variant.id
					description = usage
					break
				}
			}
		}
		if selected == nil {
			command_list(&builder, union_info.variants, program) or_return
		} else {
			command_help(&builder, selected, program, command, description) or_return
		}
	} else {
		_, description, _ := command_of(type)
		command_help(&builder, type, program, "", description) or_return
	}

	text := strings.to_string(builder)
	written, write_err := io.write_string(w, text)
	if write_err == nil && written != len(text) {
		return .Short_Write
	}
	return write_err
}

help_write :: proc(builder: ^strings.Builder, parts: ..string) -> io.Error {
	for part in parts {
		if _, err := strings.write_string(builder, part); err != nil {
			return .Buffer_Full
		}
	}
	return nil
}

command_list :: proc(builder: ^strings.Builder, variants: []^runtime.Type_Info, program: string) -> io.Error {
	help_write(builder, "Usage: ", program, " <command> [flags]\n\nCommands:\n") or_return
	width := 0
	for variant in variants {
		if name, _, ok := command_of(variant.id); ok {
			width = max(width, utf8.rune_count(name))
		}
	}
	for variant in variants {
		if name, usage, ok := command_of(variant.id); ok {
			help_row(builder, name, width, usage, "") or_return
		}
	}
	return help_write(builder, "\nRun `", program, " <command> --help` for the flags of a command.\n")
}

Help_Field :: struct {
	name:     string,
	label:    string,
	position: int,
	required: bool,
	overflow: bool,
}

command_help :: proc(builder: ^strings.Builder, type: typeid, program, command, description: string) -> io.Error {
	fields := reflect.struct_fields_zipped(type)
	rows, alloc_err := make([]Help_Field, len(fields), context.temp_allocator)
	if alloc_err != nil {
		return .Buffer_Full
	}
	defer delete(rows, context.temp_allocator)
	help_label :: "-h, --help"
	width := len(help_label)
	overflow_label: string
	for field, i in fields {
		if _, hidden := subtag(field, "hidden"); hidden || field.type.id == Cmd {
			continue
		}
		row := &rows[i]
		name, name_err := flag_name(field)
		if name_err != nil {
			return .Buffer_Full
		}
		row.name = name
		_, unnamed_bool := field.type.variant.(^runtime.Type_Info_Boolean)
		_, has_default := reflect.struct_tag_lookup(field.tag, "default")
		value_type, _ := help_value_type(field)
		type_name := fmt.tprintf("%v", value_type.id) if value_type.id != ^os.File else "file"
		row.overflow = field.name == flags.INTERNAL_OVERFLOW_FLAG
		row.position = -1
		if pos, ok := subtag(field, "pos"); ok {
			if number, valid := parse_number(pos); valid {
				row.position = number
			}
		}
		if required, ok := subtag(field, "required"); ok {
			if minimum, _, valid := parse_range(required); valid {
				row.required = minimum >= 1
			}
		}
		if row.overflow {
			row.label = fmt.tprintf("[<%s>...]", type_name)
			overflow_label = row.label
		} else if unnamed_bool {
			row.label = fmt.tprintf("--%s", name) if !has_default else fmt.tprintf("--%s=<bool>", name)
		} else {
			row.label = fmt.tprintf("--%s <%s>", name, type_name)
		}
		if row.position >= 0 {
			row.label = fmt.tprintf("<%s>, %s", name, row.label)
		}
		width = max(width, utf8.rune_count(row.label))
	}

	help_write(builder, "Usage: ", program) or_return
	if command != "" {
		help_write(builder, " ", command) or_return
	}
	for pos in 0 ..< len(rows) {
		for row in rows {
			if row.label != "" && row.position == pos {
				if row.required {
					help_write(builder, " <", row.name, ">") or_return
				} else {
					help_write(builder, " [<", row.name, ">]") or_return
				}
				break
			}
		}
	}
	for row in rows {
		if row.label != "" && row.position < 0 && row.required && !row.overflow {
			help_write(builder, " ", row.label) or_return
		}
	}
	help_write(builder, " [flags]") or_return
	if overflow_label != "" {
		help_write(builder, " ", overflow_label) or_return
	}
	if description != "" {
		help_write(builder, "\n\n", description) or_return
	}
	help_write(builder, "\n\nFlags:\n") or_return
	for row, i in rows {
		if row.label != "" {
			field := fields[i]
			suffix := help_details(field, row.overflow) or_return
			help_row(builder, row.label, width, reflect.struct_tag_get(field.tag, "usage"), suffix) or_return
		}
	}
	return help_row(builder, help_label, width, "Show this help.", "")
}

help_row :: proc(builder: ^strings.Builder, label: string, width: int, usage, suffix: string) -> io.Error {
	help_write(builder, "  ", label) or_return
	padding := width + 2 - utf8.rune_count(label)
	description := strings.trim_space(usage)
	if description != "" {
		for line in strings.split_lines_iterator(&description) {
			help_spaces(builder, padding) or_return
			help_write(builder, strings.trim_space(line)) or_return
			if description != "" {
				help_write(builder, "\n") or_return
				padding = width + 4
			}
		}
		if suffix != "" {
			help_write(builder, " ") or_return
		}
	} else if suffix != "" {
		help_spaces(builder, padding) or_return
	}
	if suffix != "" {
		help_write(builder, "(", suffix, ")") or_return
	}
	return help_write(builder, "\n")
}

help_spaces :: proc(builder: ^strings.Builder, count: int) -> io.Error {
	spaces := "                                "
	for remaining := count; remaining > 0; remaining -= len(spaces) {
		help_write(builder, spaces[:min(remaining, len(spaces))]) or_return
	}
	return nil
}

help_value_type :: proc(field: reflect.Struct_Field) -> (type: ^runtime.Type_Info, repeatable: bool) {
	type = field.type
	if _, indistinct := subtag(field, "indistinct"); indistinct {
		type = runtime.type_info_base(type)
	}
	if array, ok := type.variant.(^runtime.Type_Info_Dynamic_Array); ok {
		return array.elem, true
	}
	return field.type, false
}

help_details :: proc(field: reflect.Struct_Field, overflow: bool) -> (string, io.Error) {
	parts: [5]string
	value_type, repeatable := help_value_type(field)
	if !overflow {
		if requirement, ok := subtag(field, "required"); ok {
			if minimum, maximum, valid := parse_range(requirement); valid {
				_, separator, upper := strings.partition(requirement, "<")
				switch {
				case requirement == "":
					parts[0] = "required"
				case minimum == 0:
					parts[0] = fmt.tprintf("at most %d", maximum - 1)
				case separator == "" || upper == "":
					parts[0] = fmt.tprintf("required, at least %d", minimum)
				case minimum == maximum - 1:
					parts[0] = fmt.tprintf("required, exactly %d", minimum)
				case:
					parts[0] = fmt.tprintf("required, %d to %d", minimum, maximum - 1)
				}
			}
		}
		if manifold, ok := subtag(field, "manifold"); ok {
			if manifold == "" {
				parts[1] = "takes all following arguments"
			} else if count, valid := parse_count(manifold); valid {
				parts[1] = fmt.tprintf("takes %d values", count)
			}
		}
		if repeatable {
			parts[2] = "repeatable"
		}
		if text, ok := reflect.struct_tag_lookup(field.tag, "default"); ok {
			parts[3] = fmt.tprintf("default: %s", text)
		}
	}

	type := runtime.type_info_base(value_type)
	prefix := "one of: "
	if bits, ok := type.variant.(^runtime.Type_Info_Bit_Set); ok {
		prefix = "comma-separated list of: "
		type = runtime.type_info_base(bits.elem)
	}
	if info, ok := type.variant.(^runtime.Type_Info_Enum); ok {
		names, err := strings.join(info.names, ", ", context.temp_allocator)
		if err != nil {
			return "", .Buffer_Full
		}
		parts[4] = fmt.tprintf("%s%s", prefix, names)
	}

	count := 0
	for part in parts {
		if part != "" {
			parts[count] = part
			count += 1
		}
	}
	text, err := strings.join(parts[:count], "; ", context.temp_allocator)
	return text, .Buffer_Full if err != nil else nil
}
