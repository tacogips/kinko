#+private
package cli

import "core:fmt"
import "core:slice"
import "core:strings"

import "../app"
import "../fault"
import "../gostd"

Help_Buffer :: struct {
	builder: strings.Builder,
	failed: bool,
}

emit :: proc(buffer: ^Help_Buffer, parts: ..string) {
	if buffer.failed do return
	for part in parts {
		_, err := strings.write_string(&buffer.builder, part)
		if err != nil {
			buffer.failed = true
			return
		}
	}
}

pad :: proc(buffer: ^Help_Buffer, count: int) {
	spaces := "                                                                "
	for n := count; n > 0; n -= len(spaces) {
		emit(buffer, spaces[:min(n, len(spaces))])
	}
}

finish_output :: proc(buffer: ^Help_Buffer, stdout: ^app.Output) -> fault.Error {
	if buffer.failed do return fault.out_of_memory()
	err := app.write(stdout, transmute([]byte)strings.to_string(buffer.builder))
	// Cobra ignores ordinary write errors for its help and completion streams.
	fault.destroy(&err)
	return {}
}

new_output :: proc() -> Help_Buffer {
	buffer: Help_Buffer
	_, err := strings.builder_init(&buffer.builder, context.temp_allocator)
	buffer.failed = err != nil
	return buffer
}

flag_usage :: proc(flag: Flag, node: ^Node, names: Usage_Names) -> string {
	if flag.scope == .Help do return fmt.tprintf("help for %s", node_name(node))
	if flag.name != "provider" do return flag.usage
	providers: string
	switch node.type {
	case Sync_Push: providers = names.push
	case Sync_Pull: providers = names.pull
	case Sync_Bootstrap: providers = names.bootstrap
	case Sync_Status: providers = names.status
	case Sync_Reset: providers = names.reset
	case Sync_Reconcile: providers = names.reconcile
	case Sync_Prune: providers = names.prune
	case Doctor: providers = names.doctor
	case: unreachable()
	}
	usage, _, tail := strings.partition(flag.usage, "{providers}")
	return fmt.tprintf("%s%s%s", usage, providers, tail)
}

type_word :: proc(kind: Flag_Kind) -> string {
	switch kind {
	case .Bool: return ""
	case .Int: return " int"
	case .Duration: return " duration"
	case .String: return " string"
	case .String_Array: return " stringArray"
	case .Csv: return " strings"
	}
	unreachable()
}

flag_default :: proc(flag: Flag, opts: app.Global_Options) -> string {
	if flag.scope != .Global do return flag.default
	switch flag.name {
	case "profile": return opts.profile
	case "path": return opts.path
	case "config": return opts.config_path
	case "kinko-dir": return opts.data_dir
	case "keychain-preflight": return opts.keychain_preflight
	case "force": return "true" if opts.force else ""
	case "confirm": return "true" if opts.confirm else ""
	case: unreachable()
	}
}

sort_flags :: proc(flags: []Flag) {
	slice.sort_by(flags, proc(a, b: Flag) -> bool { return a.name < b.name })
}

render_flags :: proc(buffer: ^Help_Buffer, node: ^Node, flags: []Flag, in_: ^Invocation, only_globals: bool) {
	width := 0
	for flag in flags {
		if flag.hidden || (node != &ROOT_NODE && (flag.scope == .Global) != only_globals) do continue
		width = max(width, len(flag.name) + len(type_word(flag.kind)))
	}
	for flag in flags {
		if flag.hidden || (node != &ROOT_NODE && (flag.scope == .Global) != only_globals) do continue
		if flag.shorthand != 0 {
			short := [1]byte{flag.shorthand}
			emit(buffer, "  -", string(short[:]), ", --")
		} else {
			emit(buffer, "      --")
		}
		word := type_word(flag.kind)
		emit(buffer, flag.name, word)
		pad(buffer, width - len(flag.name) - len(word) + 3)
		emit(buffer, flag_usage(flag, node, in_.names))
		default := flag_default(flag, in_.defaults)
		if default != "" && (flag.kind != .Bool || default != "false") && (flag.kind != .Int || default != "0") {
			digits: [64]byte
			if flag.kind == .Duration {
				n, err := parse_int(default)
				assert(err == .None)
				default = gostd.format_duration(n, digits[:])
			}
			if flag.kind == .String {
				quoted, err := gostd.quote(default, context.temp_allocator)
				if err != nil {
					buffer.failed = true
					return
				}
				default = quoted
			}
			emit(buffer, " (default ", default, ")")
		}
		emit(buffer, "\n")
	}
}

render_help :: proc(path: Walk_Path, in_: ^Invocation, stdout: ^app.Output) -> fault.Error {
	node := path.nodes[path.len - 1]
	full_name, path_err := command_path(path)
	if path_err != nil do return fault.out_of_memory()
	flags, err := flags_for(node, true, !node.hidden)
	if err != nil do return fault.out_of_memory()
	sort_flags(flags)

	buffer := new_output()
	if node.type == Help {
		emit(&buffer, "Help provides help for any command in the application.\n",
			"Simply type kinko help [path to command] for full details.")
	} else if node.hidden {
		emit(&buffer, "__complete is a special command that is used by the shell completion logic\n",
			"to request completion choices for the specified command-line.")
	} else {
		emit(&buffer, node_description(node))
	}
	emit(&buffer, "\n\nUsage:\n  ", full_name, node.operands)
	if !node.hidden do emit(&buffer, " [flags]")
	emit(&buffer, "\n")
	if len(node.kids) != 0 {
		emit(&buffer, "  ", full_name, " [command]\n\nAvailable Commands:\n")
		width := 11
		for &kid in node.kids {
			if !kid.hidden do width = max(width, len(node_name(&kid)))
		}
		for &kid in node.kids {
			if kid.hidden do continue
			name := node_name(&kid)
			emit(&buffer, "  ", name)
			pad(&buffer, width - len(name) + 1)
			emit(&buffer, node_description(&kid), "\n")
		}
	}
	if !node.hidden {
		emit(&buffer, "\nFlags:\n")
		render_flags(&buffer, node, flags, in_, false)
	}
	if node != &ROOT_NODE {
		emit(&buffer, "\nGlobal Flags:\n")
		render_flags(&buffer, node, flags, in_, true)
	}
	if len(node.kids) != 0 {
		emit(&buffer, "\nUse \"", full_name, " [command] --help\" for more information about a command.\n")
	}
	return finish_output(&buffer, stdout)
}
