package cli

import "base:runtime"
import "core:flags"
import "core:fmt"
import "core:mem/virtual"
import "core:reflect"
import "core:strconv"
import "core:strings"
import "core:time"

import "../app"
import "../fault"
import "../gostd"
import "kernel"

@(private)
Flag_Kind :: enum { Bool, Int, Duration, String, String_Array, Csv }

@(private)
Flag_Scope :: enum { Global, Common, Local, Help }

@(private)
Flag :: struct {
	name, field, usage, default: string,
	shorthand: byte,
	kind: Flag_Kind,
	scope: Flag_Scope,
	hidden: bool,
}

@(private)
Flag_Value :: struct { flag: Flag, text: string }

@(private)
Scan :: struct {
	values: [dynamic]Flag_Value,
	operands: []string,
	open, borrows_operands: bool,
	help, help_changed: bool,
}

node_name :: proc(node: ^Node) -> string {
	return reflect.struct_tag_get(reflect.struct_field_at(node.type, 0).tag, "cmd")
}

node_description :: proc(node: ^Node) -> string {
	return reflect.struct_tag_get(reflect.struct_field_at(node.type, 0).tag, "usage")
}

@(private)
long_name :: proc(field: string) -> (name: string, err: runtime.Allocator_Error) {
	if strings.index_byte(field, '_') < 0 do return field, nil
	bytes := make([]byte, len(field), context.temp_allocator) or_return
	for b, i in transmute([]byte)field {
		bytes[i] = '-' if b == '_' else b
	}
	return string(bytes), nil
}

@(private)
position :: proc(field: reflect.Struct_Field) -> (int, bool) {
	tag, ok := flags.get_subtag(reflect.struct_tag_get(field.tag, "args"), "pos")
	if !ok do return 0, false
	value, err := parse_int(tag)
	assert(err == .None && value >= 0)
	return int(value), true
}

@(private)
append_flags :: proc(out: ^[dynamic]Flag, T: typeid, scope: Flag_Scope) -> runtime.Allocator_Error {
	if T == nil do return nil
	for field in reflect.struct_fields_zipped(T) {
		if field.name == "_" || field.name == "overflow" do continue
		if _, positional := position(field); positional do continue
		kind: Flag_Kind
		switch field.type.id {
		case bool: kind = .Bool
		case int: kind = .Int
		case time.Duration: kind = .Duration
		case string: kind = .String
		case [dynamic]string: kind = .String_Array
		case [dynamic]Csv_Item: kind = .Csv
		case: unreachable()
		}
		_, hidden := flags.get_subtag(reflect.struct_tag_get(field.tag, "args"), "hidden")
		name := long_name(field.name) or_return
		shorthand: byte = 'y' if name == "yes" else 0
		_, err := append(out, Flag{
			name, field.name, reflect.struct_tag_get(field.tag, "usage"),
			reflect.struct_tag_get(field.tag, "default"), shorthand, kind, scope, hidden,
		})
		if err != nil do return err
	}
	return nil
}

@(private)
flags_for :: proc(node: ^Node, global, help: bool) -> (result: []Flag, err: runtime.Allocator_Error) {
	all: [dynamic]Flag
	all.allocator = context.temp_allocator
	if global do append_flags(&all, Global_Flags, .Global) or_return
	append_flags(&all, node.common, .Common) or_return
	append_flags(&all, node.type, .Local) or_return
	if help {
		_, append_err := append(&all, Flag{name = "help", shorthand = 'h', scope = .Help})
		if append_err != nil do return nil, append_err
	}
	return all[:], nil // safety: the caller borrows this list until the scratch arena is destroyed
}

@(private)
lookup_flag :: proc(flags: []Flag, name: string) -> (Flag, bool) {
	for flag in flags {
		if flag.name == name do return flag, true
	}
	return {}, false
}

@(private)
lookup_short :: proc(flags: []Flag, shorthand: byte) -> (Flag, bool) {
	if shorthand == 0 do return {}, false
	for flag in flags {
		if flag.shorthand == shorthand do return flag, true
	}
	return {}, false
}

flag_changed :: proc(p: ^Parsed, name: string) -> bool {
	changed, exists := p.changed[name]
	assert(exists, "flag is not defined for the parsed command")
	return changed
}

@(private)
parse_flag_value :: proc(scan: ^Scan, flag: Flag, raw: string) -> fault.Error {
	raw_value := raw
	cause: string
	quote :: proc(s: string) -> (string, runtime.Allocator_Error) {
		return gostd.quote(s, context.temp_allocator)
	}
	switch flag.kind {
	case .Bool:
		value, ok := strconv.parse_bool(raw)
		if !ok {
			q, err := quote(raw)
			if err != nil do return fault.out_of_memory()
			cause = fmt.tprintf("strconv.ParseBool: parsing %s: invalid syntax", q)
		} else if flag.scope == .Help {
			scan.help = value
			scan.help_changed = true
			return {}
		} else {
			raw_value = "true" if value else "false"
		}
	case .Int:
		n, err := parse_int(raw)
		if err == .None && (n < i64(min(int)) || n > i64(max(int))) do err = .Range
		if err != .None {
			q, alloc_err := quote(raw)
			if alloc_err != nil do return fault.out_of_memory()
			cause = fmt.tprintf("strconv.ParseInt: parsing %s: %s", q,
				"value out of range" if err == .Range else "invalid syntax")
		} else {
			raw_value = fmt.tprintf("%d", n)
		}
	case .Duration:
		n, unit, err := gostd.parse_duration(raw)
		if err != .None {
			text, alloc_err := gostd.duration_error_text(raw, unit, err, context.temp_allocator)
			if alloc_err != nil do return fault.out_of_memory()
			cause = text
		} else {
			raw_value = fmt.tprintf("%d", n)
		}
	case .Csv:
		items: [dynamic]string
		items.allocator = context.temp_allocator
		line, column, err := gostd.csv_first_record(raw, &items)
		switch err {
		case .Out_Of_Memory: return fault.out_of_memory()
		case .None:
			if len(items) == 0 {
				if raw != "" {
					cause = "EOF"
					break
				}
				// A present but empty CSV flag still has a Changed bit.
				_, alloc_err := append(&scan.values, Flag_Value{flag, ""})
				if alloc_err != nil do return fault.out_of_memory()
			}
			for item in items {
				prefixed, alloc_err := strings.concatenate({"=", item}, context.temp_allocator)
				if alloc_err != nil do return fault.out_of_memory()
				_, append_err := append(&scan.values, Flag_Value{flag, prefixed})
				if append_err != nil do return fault.out_of_memory()
			}
			return {}
		case .Bare_Quote, .Quote:
			message := "bare \" in non-quoted-field" if err == .Bare_Quote else "extraneous or missing \" in quoted-field"
			cause = fmt.tprintf("parse error on line %d, column %d: %s", line, column, message)
			start_line := 1
			for start := 0; start < len(raw); {
				end := strings.index_byte(raw[start:], '\n')
				if end < 0 do break
				part := raw[start:start + end]
				if part != "" && part != "\r" do break
				start += end + 1
				start_line += 1
			}
			if start_line != line do cause = fmt.tprintf("record on line %d; %s", start_line, cause)
		}
	case .String, .String_Array:
	}
	if cause != "" {
		q, err := quote(raw)
		if err != nil do return fault.out_of_memory()
		label := fmt.tprintf("--%s", flag.name)
		if flag.shorthand != 0 do label = fmt.tprintf("-%c, %s", rune(flag.shorthand), label)
		return flag_error(fmt.tprintf("invalid argument %s for \"%s\" flag: %s", q, label, cause))
	}
	_, err := append(&scan.values, Flag_Value{flag, raw_value})
	if err != nil do return fault.out_of_memory()
	return {}
}

@(private)
word_class :: proc(word: string, open: bool) -> u8 {
	return kernel.classify(open, len(word) > 0 && word[0] == '-',
		len(word) > 1 && word[1] == '-', i64(len(word)))
}

@(private)
scan_flags :: proc(scan: ^Scan, flags: []Flag, args: []string, stop_at_operand: bool) -> fault.Error {
	scan.open = true
	scan.operands = nil
	scan.borrows_operands = false
	scan.values.allocator = context.temp_allocator
	operands: [dynamic]string
	operands.allocator = context.temp_allocator

	for i := 0; i < len(args); i += 1 {
		word := args[i]
		class := word_class(word, scan.open)
		scan.open = kernel.stays_open(scan.open, class, stop_at_operand)
		switch class {
		case 0, 1:
			if stop_at_operand {
				scan.operands = args[i + int(class):]
				scan.borrows_operands = true
				return {}
			}
			if class == 0 {
				_, err := append(&operands, word)
				if err != nil do return fault.out_of_memory()
			}
		case 2:
			name, equals, raw := strings.partition(word[2:], "=")
			if name == "" || name[0] == '-' {
				return flag_error(fmt.tprintf("bad flag syntax: %s", word))
			}
			flag, known := lookup_flag(flags, name)
			if !known {
				if name == "help" do return flag_error("pflag: help requested")
				return flag_error(fmt.tprintf("unknown flag: --%s", name))
			}
			if equals == "" {
				if flag.kind == .Bool {
					raw = "true"
				} else {
					i += 1
					if i == len(args) do return flag_error(fmt.tprintf("flag needs an argument: %s", word))
					raw = args[i]
				}
			}
			err := parse_flag_value(scan, flag, raw)
			if err.kind != .None do return err
		case 3:
			for short := word[1:]; len(short) > 0; short = short[1:] {
				if strings.has_prefix(short, "test.") do break
				flag, known := lookup_short(flags, short[0])
				if !known {
					if short[0] == 'h' do return flag_error("pflag: help requested")
					quoted, err := gostd.quote_rune(rune(short[0]), context.temp_allocator)
					if err != nil do return fault.out_of_memory()
					return flag_error(fmt.tprintf("unknown shorthand flag: %s in -%s", quoted, short))
				}
				equal := len(short) > 2 && short[1] == '='
				raw := short[2:] if equal else "true"
				err := parse_flag_value(scan, flag, raw)
				if err.kind != .None do return err
				if equal do break
			}
		}
	}
	scan.operands = operands[:]
	return {}
}

@(private)
arity_error :: proc(path: Walk_Path, count: int, first: string) -> fault.Error {
	node := path.nodes[path.len - 1]
	switch node.arity.style {
	case .Any:
	case .None:
		if count != 0 {
			q, err := gostd.quote(first, context.temp_allocator)
			if err != nil do return fault.out_of_memory()
			full_name, path_err := command_path(path)
			if path_err != nil do return fault.out_of_memory()
			return flag_error(fmt.tprintf("unknown command %s for \"%s\"", q, full_name))
		}
	case .Exact:
		if count != node.arity.count {
			return flag_error(fmt.tprintf("accepts %d arg(s), received %d", node.arity.count, count))
		}
	case .Max:
		if count > node.arity.count {
			return flag_error(fmt.tprintf("accepts at most %d arg(s), received %d", node.arity.count, count))
		}
	case .Custom:
		if count != 0 do return fault.fail(11, node.arity.message, kind = .Syntax)
	}
	return {}
}

// Successful command values live in context.allocator, which is the run arena.
// The arena and argv must both outlive Parsed. Error and early-output paths
// leave Parsed free of a command, globals, and handler operands.
parse :: proc(in_: ^Invocation, parsed: ^Parsed, stdout, stderr: ^app.Output) -> (Next, fault.Error) {
	parsed^ = {}
	scratch: virtual.Arena
	if virtual.arena_init_growing(&scratch) != nil do return .Done, fault.out_of_memory()
	defer virtual.arena_destroy(&scratch)
	context.temp_allocator = virtual.arena_allocator(&scratch)

	found, find_err := find_walk(in_.args, true)
	if find_err.kind != .None do return .Done, find_err
	completion := found.path.nodes[found.path.len - 1].type == Complete
	scan: Scan
	walk, err := traverse(in_.args, found.path, false, completion, &scan)
	if err.kind != .None do return .Done, err
	node := walk.path.nodes[walk.path.len - 1]
	if node.type == Complete {
		return .Done, complete(in_, walk.rest, walk.called == CMD_COMPLETE_NO_DESC, &scan, stdout, stderr)
	}
	flags, alloc_err := flags_for(node, true, true)
	if alloc_err != nil do return .Done, fault.out_of_memory()
	err = scan_flags(&scan, flags, walk.rest, node.stop_at_operand)
	if err.kind != .None {
		if node.flag_error != nil && err.kind != .Out_Of_Memory {
			replacement := node.flag_error(err.text)
			fault.destroy(&err)
			return .Done, replacement
		}
		return .Done, err
	}
	if scan.help || node.type == Help || (len(node.kids) != 0 && len(scan.operands) == 0) {
		parsed.help = true
		topic := walk.path
		if node.type == Help && !scan.help {
			help_walk, help_err := find_walk(scan.operands, completion)
			if help_err.kind != .None do return .Done, help_err
			topic = help_walk.path
		}
		return .Done, render_help(topic, in_, stdout)
	}
	first := scan.operands[0] if len(scan.operands) > 0 else ""
	err = arity_error(walk.path, len(scan.operands), first)
	if err.kind != .None do return .Done, err
	result, materialize_err := materialize(walk.path, node, &scan, flags, in_.defaults)
	if materialize_err.kind != .None do return .Done, materialize_err
	parsed^ = result
	return .Run, {}
}

// The path prune check uses the original argv, including values that happen
// to spell a flag. Only the explicit "--" terminator ends this scan.
explicit_long_flag :: proc(args: []string, name: string) -> bool {
	for word in args {
		if word == "--" do break
		if !strings.has_prefix(word, "--") do continue
		key, _, _ := strings.partition(word[2:], "=")
		if key == name do return true
	}
	return false
}
