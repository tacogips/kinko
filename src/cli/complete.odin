#+private
package cli

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"

import "../app"
import "../fault"
import "../gostd"

completion_line :: proc(out: ^Help_Buffer, name, desc: string, prefix: string, no_desc: bool) {
	if !strings.has_prefix(name, prefix) do return
	emit(out, name)
	if !no_desc {
		first, _, _ := strings.partition(desc, "\n")
		first = gostd.trim_space(first)
		if first != "" do emit(out, "\t", first)
	}
	emit(out, "\n")
}

complete_children :: proc(out: ^Help_Buffer, node: ^Node, prefix: string, no_desc: bool) {
	for &child in node.kids {
		if !child.hidden do completion_line(out, node_name(&child), node_description(&child), prefix, no_desc)
	}
}

complete_flags :: proc(out: ^Help_Buffer, node: ^Node, flags: []Flag, scan: ^Scan, prefix: string, no_desc: bool, names: Usage_Names, global: bool) {
	for flag in flags {
		if flag.hidden || (node != &ROOT_NODE && (flag.scope == .Global) != global) do continue
		if flag.kind != .String_Array && flag.kind != .Csv {
			used := false
			for value in scan.values {
				if flag.name == value.flag.name {
					used = true
					break
				}
			}
			if used do continue
		}
		usage := flag_usage(flag, node, names)
		long := fmt.tprintf("--%s", flag.name)
		completion_line(out, long, usage, prefix, no_desc)
		if flag.shorthand != 0 {
			short := [2]byte{'-', flag.shorthand}
			completion_line(out, string(short[:]), usage, prefix, no_desc)
		}
	}
}

pending_flag :: proc(flags: []Flag, args: []string, prefix: string) -> (found: bool, rest: []string, part, unknown: string) {
	rest = args
	part = prefix
	name: string
	with_equal := false
	if len(prefix) > 0 && prefix[0] == '-' {
		before, equals, after := strings.partition(prefix, "=")
		if equals == "" do return
		with_equal = true
		part = after
		if strings.has_prefix(before, "--") {
			name = before[2:]
		} else {
			name = before[len(before) - 1:]
		}
	}
	if name == "" && len(args) > 0 {
		last := args[len(args) - 1]
		class := word_class(last, true)
		if class >= 2 && strings.index_byte(last, '=') < 0 {
			name = last[2:] if class == 2 else last[len(last) - 1:]
			rest = args[:len(args) - 1]
		}
	}
	if name == "" do return
	flag, known := lookup_flag(flags, name)
	if !known && len(name) == 1 do flag, known = lookup_short(flags, name[0])
	if !known do return false, args, prefix, name
	if !with_equal && flag.kind == .Bool do return false, args, part, ""
	return true, rest, part, ""
}

complete :: proc(in_: ^Invocation, args: []string, no_desc: bool, scan: ^Scan, stdout, stderr: ^app.Output) -> fault.Error {
	if len(args) == 0 do return flag_error("requires at least 1 arg(s), only received 0")

	env := in_.env
	empty_env: app.Environment
	if env == nil do env = &empty_env
	describe, _ := app.env_lookup(env, "KINKO_COMPLETION_DESCRIPTIONS")
	if describe == "" do describe, _ = app.env_lookup(env, "COBRA_COMPLETION_DESCRIPTIONS")
	enabled, valid := strconv.parse_bool(describe)
	omit_desc := no_desc || (valid && !enabled)

	buffer := new_output()
	directive, debug, err := complete_items(&buffer, in_.names, args, omit_desc, scan)
	if err.kind != .None do return err

	if debug != "" {
		line := fmt.tprintf("[Debug] [Error] %s\n", debug)
		if path, _ := app.env_lookup(env, "BASH_COMP_DEBUG_FILE"); path != "" {
			if file, open_err := os.open(path, os.O_WRONLY | os.O_CREATE | os.O_APPEND, {.Read_User, .Write_User, .Read_Group, .Read_Other}); open_err == nil {
				debug_file := app.Output{file = file, name = path}
				app.write_quiet(&debug_file, transmute([]byte)line)
				_ = os.close(file)
			}
		}
		write_err := app.write(stderr, transmute([]byte)line)
		fault.destroy(&write_err)
	}

	directive_name := "ShellCompDirectiveDefault"
	if directive {
		directive_name = "ShellCompDirectiveNoFileComp"
		emit(&buffer, ":4\n")
	} else {
		emit(&buffer, ":0\n")
	}
	if out_err := finish_output(&buffer, stdout); out_err.kind != .None do return out_err
	message := fmt.tprintf("Completion ended with directive: %s\n", directive_name)
	write_err := app.write(stderr, transmute([]byte)message)
	fault.destroy(&write_err)
	return {}
}

complete_items :: proc(out: ^Help_Buffer, names: Usage_Names, args: []string, no_desc: bool, scan: ^Scan) -> (bool, string, fault.Error) {
	prefix := args[len(args) - 1]
	words := args[:len(args) - 1]
	walk, traverse_err := traverse(words, {}, true, true, scan)
	if traverse_err.kind != .None {
		if traverse_err.kind == .Out_Of_Memory do return false, "", traverse_err
		fault.destroy(&traverse_err)
		list, alloc_err := completion_words(words)
		if alloc_err != nil do return false, "", fault.out_of_memory()
		return false, fmt.tprintf("unable to find a command for arguments: [%s]", list), {}
	}

	node := walk.path.nodes[walk.path.len - 1]
	flags, alloc_err := flags_for(node, true, true)
	if alloc_err != nil do return false, "", fault.out_of_memory()
	pending, rest, part, unknown := pending_flag(flags, walk.rest, prefix)
	if node.hidden {
		// Completion is itself a hidden command with flag parsing disabled.
		pending, rest, part, unknown = false, walk.rest, prefix, ""
		scan.open = true
		scan.operands = rest
	} else {
		if err := scan_flags(scan, flags, rest, node.stop_at_operand); err.kind != .None {
			if err.kind == .Out_Of_Memory do return false, "", err
			actual := err
			defer fault.destroy(&actual)
			list, list_err := completion_words(rest)
			if list_err != nil do return false, "", fault.out_of_memory()
			return false, fmt.tprintf("Error while parsing flags from args [%s]: %s", list, err.text), {}
		}
	}
	if unknown != "" && scan.open {
		return false, fmt.tprintf("Subcommand '%s' does not support flag '%s'", node_name(node), unknown), {}
	}
	if scan.help_changed do return true, "", {}
	if !pending && scan.open && strings.has_prefix(part, "-") && strings.index_byte(part, '=') < 0 {
		sort_flags(flags)
		if node != &ROOT_NODE do complete_flags(out, node, flags, scan, part, no_desc, names, true)
		complete_flags(out, node, flags, scan, part, no_desc, names, false)
		return true, "", {}
	}
	if node.type == Help && (!pending || !scan.open) {
		topic, err := find_walk(scan.operands, true)
		if err.kind != .None do return false, "", err
		complete_children(out, topic.path.nodes[topic.path.len - 1], part, no_desc)
		return true, "", {}
	}
	if !pending && len(scan.operands) == 0 && len(node.kids) != 0 {
		complete_children(out, node, part, no_desc)
		return true, "", {}
	}
	return false, "", {}
}

completion_words :: proc(words: []string) -> (string, runtime.Allocator_Error) {
	return strings.join(words, " ", context.temp_allocator)
}
