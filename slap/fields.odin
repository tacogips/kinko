#+private
package slap

import "base:runtime"
import "core:flags"
import "core:mem"
import "core:os"
import "core:reflect"
import "core:strconv"
import "core:strings"
import "kernel"

command_of :: proc(type: typeid) -> (name, usage: string, ok: bool) {
	field := reflect.struct_field_at(type, 0)
	if field.type == nil || field.type.id != Cmd {
		return "", "", false
	}
	name, ok = reflect.struct_tag_lookup(field.tag, "cmd")
	return name, reflect.struct_tag_get(field.tag, "usage"), ok
}

subtag :: proc(field: reflect.Struct_Field, key: string) -> (string, bool) {
	return flags.get_subtag(reflect.struct_tag_get(field.tag, "args"), key)
}

// Returns a name borrowed from RTTI, or one valid until the temp allocator resets.
flag_name :: proc(field: reflect.Struct_Field) -> (string, runtime.Allocator_Error) {
	if name, ok := subtag(field, "name"); ok {
		return name, nil
	}
	if strings.index_byte(field.name, '_') < 0 {
		return field.name, nil
	}
	name, err := make([]byte, len(field.name), context.temp_allocator)
	if err != nil {
		return "", err
	}
	for b, i in transmute([]byte)field.name {
		name[i] = kernel.flag_byte(b)
	}
	return string(name), nil
}

flag_name_matches :: proc(field: reflect.Struct_Field, name: string) -> bool {
	if explicit, ok := subtag(field, "name"); ok {
		return explicit == name
	}
	if len(field.name) != len(name) {
		return false
	}
	for b, i in transmute([]byte)field.name {
		if kernel.flag_byte(b) != name[i] {
			return false
		}
	}
	return true
}

parse_number :: proc(text: string) -> (int, bool) {
	number, ok := strconv.parse_u64_of_base(text, 10)
	if !ok || number > u64(max(int)) {
		return 0, false
	}
	return int(number), true
}

parse_count :: proc(text: string) -> (int, bool) {
	count, ok := parse_number(text)
	return count, ok && count >= 2
}

parse_range :: proc(text: string) -> (minimum, maximum: int, ok: bool) {
	if text == "" {
		return 1, max(int), true
	}
	maximum = max(int)
	if left, separator, right := strings.partition(text, "<"); separator != "" {
		if left == "" && right == "" {
			return 0, 0, false
		}
		if left != "" {
			minimum = parse_number(left) or_return
		}
		if right != "" {
			maximum = parse_number(right) or_return
		}
	} else {
		minimum = parse_number(text) or_return
	}
	ok = kernel.range_ok(i64(minimum), i64(maximum))
	return
}

default_problem :: proc(type: ^runtime.Type_Info, text: string) -> string {
	base := runtime.type_info_base(type)
	_, is_map := base.variant.(^runtime.Type_Info_Map)
	if base.id == cstring || base.id == ^os.File || reflect.is_dynamic_array(base) || is_map {
		return "default is not supported on an owning type"
	}
	return "default is empty" if text == "" else ""
}

release_value :: proc(ptr: rawptr, type: ^runtime.Type_Info, allocator: runtime.Allocator) {
	type_id := type.id
	if info, is_union := runtime.type_info_base(type).variant.(^runtime.Type_Info_Union); is_union {
		if len(info.variants) == 0 {
			return
		}
		type_id = reflect.union_variant_typeid(any{ptr, type_id})
		if type_id == nil {
			return
		}
	}
	for field in reflect.struct_fields_zipped(type_id) {
		release_field(rawptr(uintptr(ptr) + field.offset), field.type, allocator)
	}
}

release_field :: proc(ptr: rawptr, type: ^runtime.Type_Info, allocator: runtime.Allocator) {
	base := runtime.type_info_base(type)
	switch base.id {
	case cstring:
		delete((^cstring)(ptr)^, allocator)
		return
	case ^os.File:
		if file := (^^os.File)(ptr)^; file != nil {
			_ = os.close(file)
		}
		return
	}

	#partial switch info in base.variant {
	case ^runtime.Type_Info_Dynamic_Array:
		array := (^runtime.Raw_Dynamic_Array)(ptr)
		for i in 0 ..< array.len {
			elem := rawptr(uintptr(array.data) + uintptr(i * info.elem.size))
			release_field(elem, info.elem, allocator)
		}
		if array.data != nil {
			_ = mem.free_with_size(array.data, array.cap * info.elem.size, array.allocator)
		}
	}
}
