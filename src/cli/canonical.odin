package cli

import "base:runtime"
import "core:flags"
import "core:reflect"
import "core:strings"

import "../../slap"
import "../app"
import "../fault"

Written :: map[string]bool

// Remove the leading '=' from the canonical text parsed by slap.
restore_text :: proc(address: any, written: Written) {
	model := reflect.deref(address)
	for field in reflect.struct_fields_zipped(model.id) {
		base := runtime.type_info_base(field.type)
		addr := uintptr(model.data) + field.offset
		if base.id == string && written[field.name] {
			text := cast(^string)addr
			assert(strings.has_prefix(text^, "="))
			text^ = text^[1:]
		}
		if array, ok := base.variant.(^runtime.Type_Info_Dynamic_Array); ok &&
			runtime.type_info_base(array.elem).id == string {
			for &text in (cast(^[dynamic]string)addr)^ {
				assert(strings.has_prefix(text, "="))
				text = text[1:]
			}
		}
	}
}

@(private)
canonical_arg :: proc(list: ^[dynamic]string, name, prefix, raw: string) -> runtime.Allocator_Error {
	value := strings.concatenate({"--", name, "=", prefix, raw}, context.allocator) or_return
	_, err := append(list, value)
	return err
}

@(private)
record_written :: proc(written: ^Written, name: string) -> runtime.Allocator_Error {
	written^[name] = true
	if !written^[name] do return .Out_Of_Memory
	return nil
}

@(private)
materialize :: proc(path: Walk_Path, node: ^Node, scan: ^Scan, flags: []Flag, defaults: app.Global_Options) -> (Parsed, fault.Error) {
	result := Parsed{node = node}
	parse_lists: [Flag_Scope][dynamic]string
	for &list in parse_lists do list.allocator = context.temp_allocator
	written, memory_err := make(Written, len(flags), context.temp_allocator)
	if memory_err != nil do return {}, fault.out_of_memory()
	changed, changed_err := make(map[string]bool, len(flags), context.allocator)
	if changed_err != nil do return {}, fault.out_of_memory()
	for flag in flags {
		name, alloc_err := strings.clone(flag.name, context.allocator)
		if alloc_err != nil do return {}, fault.out_of_memory()
		changed[name] = flag.scope == .Help && scan.help_changed
		if _, ok := changed[name]; !ok do return {}, fault.out_of_memory()
	}
	// Give slap an empty prefixed string for each sensitive value. The scanned
	// text borrows argv, including occurrences superseded by a later flag.
	set_key_value: string
	for item in scan.values {
		flag := item.flag
		changed[flag.name] = true
		if flag.kind == .Csv && item.text == "" do continue
		prefix := "=" if flag.kind == .String || flag.kind == .String_Array else ""
		raw := item.text
		if node.type == Set_Key && flag.scope == .Local && flag.field == "value" {
			set_key_value = raw
			raw = ""
		}
		if canonical_arg(&parse_lists[flag.scope], flag.name, prefix, raw) != nil ||
			record_written(&written, flag.field) != nil {
			return {}, fault.out_of_memory()
		}
	}

	positional_count := 0
	for field in reflect.struct_fields_zipped(node.type) {
		i, positional := position(field)
		if !positional do continue
		positional_count = max(positional_count, i + 1)
		if i >= len(scan.operands) do continue
		name, name_err := long_name(field.name)
		if name_err != nil ||
			canonical_arg(&parse_lists[.Local], name, "=", scan.operands[i]) != nil ||
			record_written(&written, field.name) != nil {
			return {}, fault.out_of_memory()
		}
	}
	borrow_overflow := node.type == Set || node.type == Set_Key || node.type == Config_Set
	overflow := scan.operands[min(positional_count, len(scan.operands)):]
	if len(overflow) > 0 && !node.stop_at_operand {
		_, sep_err := append(&parse_lists[.Local], "--")
		if sep_err != nil do return {}, fault.out_of_memory()
		for word in overflow {
			value := "="
			if !borrow_overflow {
				prefixed, alloc_err := strings.concatenate({"=", word}, context.allocator)
				if alloc_err != nil do return {}, fault.out_of_memory()
				value = prefixed
			}
			_, append_err := append(&parse_lists[.Local], value)
			if append_err != nil do return {}, fault.out_of_memory()
		}
	}

	command, command_err := node.parse(parse_lists[.Local][:], written)
	if command_err != nil do return {}, canonical_error(command_err)
	// Replace the placeholders with string views before publishing the command.
	if set, is_set := &command.(Set); is_set {
		copy(set.overflow[:], overflow)
	} else if config, is_config_set := &command.(Config_Set); is_config_set {
		copy(config.overflow[:], overflow)
	} else if key, is_set_key := &command.(Set_Key); is_set_key {
		copy(key.overflow[:], overflow)
		if changed["value"] do key.value = set_key_value
	}
	globals, global_err := slap.parse(Global_Flags, parse_lists[.Global][:])
	if global_err != nil do return {}, canonical_error(global_err)
	restore_text(&globals, written)
	if !changed["profile"] do globals.profile = defaults.profile
	if !changed["path"] do globals.path = defaults.path
	if !changed["kinko-dir"] do globals.kinko_dir = defaults.data_dir
	if !changed["config"] do globals.config = defaults.config_path
	if !changed["keychain-preflight"] do globals.keychain_preflight = defaults.keychain_preflight
	if !changed["confirm"] do globals.confirm = defaults.confirm
	if !changed["force"] do globals.force = defaults.force

	common: Sync_Common
	if node.common != nil {
		value, err := slap.parse(Sync_Common, parse_lists[.Common][:])
		if err != nil do return {}, canonical_error(err)
		common = value
		restore_text(&common, written)
	}
	path_copy, path_err := make([]^Node, path.len, context.allocator)
	if path_err != nil do return {}, fault.out_of_memory()
	for i in 0..<path.len do path_copy[i] = path.nodes[i]

	operands := scan.operands
	if len(operands) > 0 && !scan.borrows_operands {
		words, err := make([]string, len(operands), context.allocator)
		if err != nil do return {}, fault.out_of_memory()
		copy(words, operands)
		operands = words
	}
	result.path = path_copy
	result.operands = operands
	result.command = command
	result.globals = globals
	result.sync = common
	result.changed = changed
	return result, {}
}

@(private)
canonical_error :: proc(err: slap.Error) -> fault.Error {
	if usage, ok := err.(slap.Usage_Error); ok {
		if failure, parse_error := usage.cause.(flags.Parse_Error); parse_error {
			if _, allocation := failure.reason.(runtime.Allocator_Error); allocation do return fault.out_of_memory()
		}
	}
	return fault.fixed(1, "could not parse canonical arguments", .Syntax)
}
