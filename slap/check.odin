#+private
package slap

import "base:intrinsics"
import "base:runtime"
import "core:flags"
import "core:fmt"
import "core:os"
import "core:reflect"
import "core:strings"
import "core:unicode"

Diagnostics :: struct {
	text:  strings.Builder,
	count: int,
	err:   runtime.Allocator_Error,
}

diagnose :: proc(d: ^Diagnostics, type: typeid, field, message: string) {
	d.count += 1
	if d.err != nil {
		return
	}
	prefix := fmt.tprintf("%v", type)
	if field != "" {
		prefix = fmt.tprintf("%s.%s", prefix, field)
	}
	_, d.err = strings.write_string(&d.text, fmt.tprintf("%s: %s\n", prefix, message))
}

check_type :: proc($T: typeid) -> string {
	builder, err := strings.builder_make(context.temp_allocator)
	if err != nil {
		return "slap.check: failed to allocate diagnostics"
	}
	d := Diagnostics{text = builder}
	when intrinsics.type_is_union(T) {
		variants := runtime.type_info_base(type_info_of(T)).variant.(^runtime.Type_Info_Union).variants
		check_commands(&d, T, variants)
		valid, alloc_err := make([]bool, len(variants), context.temp_allocator)
		if alloc_err != nil {
			return "slap.check: failed to allocate validation state"
		}
		defer delete(valid, context.temp_allocator)
		for variant, i in variants {
			if reflect.is_struct(variant) || reflect.is_raw_union(variant) {
				valid[i] = check_struct(&d, variant.id)
			}
		}
		probe_variants(&d, T, 0, valid)
	} else {
		if check_struct(&d, T) {
			probe_struct(&d, T)
		}
	}
	if d.err != nil {
		return "slap.check: failed to allocate diagnostics"
	}
	return strings.trim_right(strings.to_string(d.text), "\n")
}

check_commands :: proc(d: ^Diagnostics, type: typeid, variants: []^runtime.Type_Info) {
	if len(variants) == 0 {
		diagnose(d, type, "", "command union has no variants")
	}
	for variant, i in variants {
		if !reflect.is_struct(variant) && !reflect.is_raw_union(variant) {
			diagnose(d, type, "", fmt.tprintf("variant %v must be a struct", variant.id))
			continue
		}
		name, _, ok := command_of(variant.id)
		if !ok {
			diagnose(d, variant.id, "", "first field must be a Cmd with a `cmd` tag")
			continue
		}
		if name == "" || strings.has_prefix(name, "-") || has_space(name) {
			diagnose(d, variant.id, "_", fmt.tprintf("invalid command name %q", name))
		}
		for earlier in variants[:i] {
			if other, _, found := command_of(earlier.id); found && other == name {
				diagnose(d, variant.id, "_", fmt.tprintf("duplicate command name %q", name))
				break
			}
		}
	}
}

probe_variants :: proc(d: ^Diagnostics, $T: typeid, $I: int, valid: []bool) {
	when I < intrinsics.type_union_variant_count(T) {
		V :: intrinsics.type_variant_type_of(T, I)
		when intrinsics.type_is_struct(V) {
			if valid[I] {
				probe_struct(d, V)
			}
		}
		probe_variants(d, T, I + 1, valid)
	}
}

check_struct :: proc(d: ^Diagnostics, V: typeid) -> bool {
	if reflect.is_raw_union(type_info_of(V)) {
		diagnose(d, V, "", "#raw_union structs are not supported")
		return false
	}
	before := d.count
	position_count := 0
	for field in reflect.struct_fields_zipped(V) {
		if pos, ok := subtag(field, "pos"); ok && field.type.id != Cmd {
			if _, valid := parse_number(pos); valid {
				position_count += 1
			}
		}
	}
	for field, i in reflect.struct_fields_zipped(V) {
		check_tags(d, V, field)
		check_subtags(d, V, field)
		if field.type.id == Cmd {
			if i != 0 || field.name != "_" {
				diagnose(d, V, field.name, "Cmd must be the first field and named `_`")
			}
			if _, ok := reflect.struct_tag_lookup(field.tag, "default"); ok {
				diagnose(d, V, field.name, "Cmd cannot have a default")
			}
			continue
		}
		if _, ok := reflect.struct_tag_lookup(field.tag, "cmd"); ok {
			diagnose(d, V, field.name, "`cmd` is only allowed on a Cmd field")
		}
		check_field(d, V, field, i, position_count)
	}
	return d.count == before
}

probe_struct :: proc(d: ^Diagnostics, $V: typeid) {
	for field in reflect.struct_fields_zipped(V) {
		if field.type.id != Cmd {
			probe_field(d, V, field)
		}
	}
}

// Read one tag with the same grammar as reflect.struct_tag_lookup.
next_tag :: proc(rest: ^string) -> (key, value: string, ok: bool) {
	tag := strings.trim_left(rest^, " ")
	end := 0
	find_key: for end < len(tag) {
		switch tag[end] {
		case ':', '"', 0x00 ..< ' ', 0x7f ..= 0x9f:
			break find_key
		}
		end += 1
	}
	if end == 0 || end + 1 >= len(tag) || tag[end:end + 2] != ":\"" {
		return "", "", false
	}
	start := end + 2
	for i := start; i < len(tag); i += 1 {
		switch tag[i] {
		case '\\':
			i += 1
		case '"':
			rest^ = tag[i + 1:]
			return tag[:end], tag[start:i], true
		}
	}
	return "", "", false
}

check_tags :: proc(d: ^Diagnostics, type: typeid, field: reflect.Struct_Field) {
	tag := string(field.tag)
	for rest := tag; strings.trim_left(rest, " ") != ""; {
		earlier := tag[:len(tag) - len(rest)]
		key, _, ok := next_tag(&rest)
		if !ok {
			diagnose(d, type, field.name, "malformed struct tag")
			break
		}
		count := 0
		for prior, _, found := next_tag(&earlier); found; prior, _, found = next_tag(&earlier) {
			if prior == key {
				count += 1
			}
		}
		if count == 1 {
			diagnose(d, type, field.name, fmt.tprintf("duplicate tag `%s`", key))
		}
		if count == 0 {
			switch key {
			case "args", "usage", "cmd", "default":
			case:
				diagnose(d, type, field.name, fmt.tprintf("unknown tag `%s`", key))
			}
		}
	}
}

check_subtags :: proc(d: ^Diagnostics, type: typeid, field: reflect.Struct_Field) {
	tag := reflect.struct_tag_get(field.tag, "args")
	for rest := tag; rest != ""; {
		earlier := tag[:len(tag) - len(rest)]
		item := strings.split_iterator(&rest, ",") or_break
		key, _, _ := strings.partition(item, "=")
		count := 0
		for previous in strings.split_iterator(&earlier, ",") {
			prior, _, _ := strings.partition(previous, "=")
			if prior == key {
				count += 1
			}
		}
		if count == 1 {
			diagnose(d, type, field.name, fmt.tprintf("duplicate `args` subtag `%s`", key))
		}
		if count != 0 {
			continue
		}
		switch key {
		case "name", "pos", "required", "hidden", "manifold", "file", "perms", "indistinct", "color":
		case:
			diagnose(d, type, field.name, fmt.tprintf("unknown `args` subtag `%s`", key))
		}
		if field.type.id == Cmd && key != "hidden" {
			diagnose(d, type, field.name, fmt.tprintf("Cmd cannot have the `%s` subtag", key))
		}
	}
}

has_space :: proc(name: string) -> bool {
	for r in name {
		if unicode.is_space(r) {
			return true
		}
	}
	return false
}

check_field :: proc(d: ^Diagnostics, type: typeid, field: reflect.Struct_Field, index, position_count: int) {
	name, name_err := flag_name(field)
	if name_err != nil {
		diagnose(d, type, field.name, "failed to allocate flag name")
	} else {
		if name == "" || has_space(name) || strings.contains(name, "=") || strings.has_prefix(name, "-") {
			diagnose(d, type, field.name, fmt.tprintf("invalid flag name %q", name))
		}
		if name == "h" || name == "help" {
			diagnose(d, type, field.name, fmt.tprintf("reserved flag name %q", name))
		}
		for earlier in reflect.struct_fields_zipped(type)[:index] {
			if earlier.type.id != Cmd && flag_name_matches(earlier, name) {
				diagnose(d, type, field.name, fmt.tprintf("duplicate flag name %q", name))
				break
			}
		}
		if (field.name == flags.INTERNAL_OVERFLOW_FLAG) != (name == flags.INTERNAL_OVERFLOW_FLAG) {
			diagnose(d, type, field.name, "the overflow field and flag must both be named `overflow`")
		}
	}

	array, is_array := field.type.variant.(^runtime.Type_Info_Dynamic_Array)
	position, positional := subtag(field, "pos")
	_, indistinct := subtag(field, "indistinct")
	overflow := field.name == flags.INTERNAL_OVERFLOW_FLAG
	if overflow && (!is_array || positional) {
		diagnose(d, type, field.name, "overflow must be an unnamed dynamic array without `pos`")
	}
	if positional {
		check_position(d, type, field, index, position, position_count)
	}
	if _, bit_set_type := parsed_type(field.type, indistinct).variant.(^runtime.Type_Info_Bit_Set); (positional || overflow) && bit_set_type {
		diagnose(d, type, field.name, "a bit_set cannot receive positional arguments")
	}
	if required, ok := subtag(field, "required"); ok {
		_, has_default := reflect.struct_tag_lookup(field.tag, "default")
		if reflect.is_boolean(field.type) || overflow || has_default {
			diagnose(d, type, field.name, "`required` is not allowed on a boolean, overflow, or a field with a default")
		}
		if _, _, valid := parse_range(required); required != "" && (!is_array || !valid) {
			diagnose(d, type, field.name, "`required` needs a valid range on an unnamed dynamic array")
		}
	}
	if manifold, ok := subtag(field, "manifold"); ok {
		_, valid := parse_count(manifold)
		if !is_array || positional || overflow || (manifold != "" && !valid) {
			diagnose(d, type, field.name, "`manifold` needs an unnamed dynamic array without `pos` or overflow and a count of at least 2 if supplied")
		}
	}
	file_subtags := [?]string{"file", "perms"}
	for key in file_subtags {
		if _, present := subtag(field, key); present && field.type.id != ^os.File && !(is_array && array.elem.id == ^os.File) {
			diagnose(d, type, field.name, fmt.tprintf("`%s` requires ^os.File or [dynamic]^os.File", key))
		}
	}
	if _, color := subtag(field, "color"); color && field.type.id != flags.Color_Mode {
		diagnose(d, type, field.name, "`color` requires flags.Color_Mode")
	}
	if .Using in field.flags {
		diagnose(d, type, field.name, "using fields are not supported")
	}
	if !usable(field.type, indistinct, false) {
		diagnose(d, type, field.name, fmt.tprintf("unsupported flag type %v", field.type.id))
	}
}

check_position :: proc(d: ^Diagnostics, type: typeid, field: reflect.Struct_Field, index: int, text: string, position_count: int) {
	pos, valid := parse_number(text)
	if !valid {
		diagnose(d, type, field.name, "`pos` must be a nonnegative base-10 integer")
		return
	}
	if pos >= position_count {
		diagnose(d, type, field.name, "`pos` must form a sequence starting at 0 without gaps")
	}
	for earlier in reflect.struct_fields_zipped(type)[:index] {
		prior := subtag(earlier, "pos") or_continue
		if other, ok := parse_number(prior); ok && pos == other {
			diagnose(d, type, field.name, fmt.tprintf("duplicate position %d", pos))
			break
		}
	}
}

// The type reached when flags descends through arrays and indistinct types.
parsed_type :: proc(type: ^runtime.Type_Info, indistinct: bool) -> ^runtime.Type_Info {
	type := type
	for {
		#partial switch info in type.variant {
		case ^runtime.Type_Info_Dynamic_Array:
			type = info.elem
			continue
		case ^runtime.Type_Info_Named:
			if indistinct {
				type = info.base
				continue
			}
		}
		return type
	}
}

integer_backing :: proc(type: ^runtime.Type_Info) -> bool {
	#partial switch _ in type.variant {
	case ^runtime.Type_Info_Integer, ^runtime.Type_Info_Rune:
		return true
	}
	return false
}

usable :: proc(type: ^runtime.Type_Info, indistinct, in_array: bool) -> bool {
	if type.id == ^os.File || type.id == flags.Color_Mode {
		return true
	}
	base := runtime.type_info_base(type)
	if info, enum_type := base.variant.(^runtime.Type_Info_Enum); enum_type {
		return integer_backing(info.base)
	}
	#partial switch info in type.variant {
	case ^runtime.Type_Info_Named:
		return !indistinct || usable(info.base, indistinct, in_array)
	case ^runtime.Type_Info_Bit_Set:
		return info.underlying == nil || integer_backing(info.underlying)
	case ^runtime.Type_Info_Dynamic_Array:
		return !in_array && usable(info.elem, indistinct, true)
	case ^runtime.Type_Info_String:
		return info.encoding == .UTF_8
	case ^runtime.Type_Info_Integer, ^runtime.Type_Info_Rune, ^runtime.Type_Info_Float,
	     ^runtime.Type_Info_Complex, ^runtime.Type_Info_Quaternion, ^runtime.Type_Info_Boolean:
		return true
	}
	return false
}

probe_field :: proc(d: ^Diagnostics, $V: typeid, field: reflect.Struct_Field, loc := #caller_location) {
	text, has_default := reflect.struct_tag_lookup(field.tag, "default")
	type := field.type
	if array, ok := type.variant.(^runtime.Type_Info_Dynamic_Array); ok {
		type = array.elem
	}
	_, named := type.variant.(^runtime.Type_Info_Named)
	_, indistinct := subtag(field, "indistinct")
	check_named := named && !reflect.is_enum(type) && !indistinct
	if !has_default && !check_named {
		return
	}
	if has_default {
		if problem := default_problem(field.type, text); problem != "" {
			diagnose(d, V, field.name, problem)
			return
		}
	}

	model: V
	allocator := context.temp_allocator
	err := apply_default(&model, field, text if has_default else "x", allocator, loc)
	release_value(&model, type_info_of(V), allocator)
	if detail, ok := err.(flags.Parse_Error); ok {
		if reason, parse_error := detail.reason.(flags.Parse_Error_Reason); check_named && parse_error && reason == .Unsupported_Type {
			diagnose(d, V, field.name, "unsupported named type; use `args:\"indistinct\"` or register a setter")
			return
		}
		if _, allocation_error := detail.reason.(runtime.Allocator_Error); allocation_error {
			diagnose(d, V, field.name, "could not allocate storage for trial parsing")
			return
		}
	}
	if has_default && err != nil {
		diagnose(d, V, field.name, fmt.tprintf("invalid default %q", text))
	}
}
