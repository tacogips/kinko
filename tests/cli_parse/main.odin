package main

import "core:encoding/json"
import "core:flags"
import "core:mem/virtual"
import "core:os"
import "core:reflect"
import "core:strings"

import "../../src/app"
import "../../src/cli"
import "../../src/fault"

Handler_Required :: 90

Inventory_Node :: struct {
	path: []string,
	flags: []string,
}

inventory :: proc(out: ^[dynamic]Inventory_Node, node: ^cli.Node, parent: []string) {
	path: []string
	if len(parent) != 0 || node != &cli.ROOT_NODE {
		path, _ = make([]string, len(parent) + 1)
		copy(path, parent)
		path[len(parent)] = cli.node_name(node)
	}
	names: [dynamic]string
	append(&names, "--help")
	types := [?]typeid{node.type, node.common, cli.Global_Flags}
	for T in types {
		if T == nil do continue
		for field in reflect.struct_fields_zipped(T) {
			if field.name == "_" || field.name == "overflow" do continue
			tag := reflect.struct_tag_get(field.tag, "args")
			if _, positional := flags.get_subtag(tag, "pos"); positional do continue
			name, _ := strings.replace_all(field.name, "_", "-")
			name, _ = strings.concatenate({"--", name})
			append(&names, name)
		}
	}
	append(out, Inventory_Node{path, names[:]})
	for &kid in node.kids do inventory(out, &kid, path)
}

print_json :: proc(out: ^app.Output, value: any) -> bool {
	text, err := json.marshal(value)
	if err != nil do return false
	app.write_quiet(out, text)
	app.write_quiet(out, []byte{'\n'})
	return true
}

main :: proc() {
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != nil do os.exit(1)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	stdout := app.Output{file = os.stdout, name = "/dev/stdout"}
	stderr := app.Output{file = os.stderr, name = "/dev/stderr"}
	cli.install_sigpipe()
	if len(os.args) == 6 && os.args[5] == "__cli_parse_inventory" {
		tree: [dynamic]Inventory_Node
		inventory(&tree, &cli.ROOT_NODE, nil)
		if !print_json(&stdout, tree) do os.exit(1)
		return
	}

	names, names_err := cli.provider_names(cli.PROVIDERS[:], context.allocator)
	if names_err != nil do os.exit(1)

	env, err := cli.capture_environment(context.allocator)
	if err.kind == .None {
		defaults: app.Global_Options
		defaults, err = cli.default_options(&env, context.allocator)
		if err.kind == .None {
			result: cli.Parsed
			next: cli.Next
			invocation := cli.Invocation{os.args[1:], defaults, names, &env}
			next, err = cli.parse(&invocation, &result, &stdout, &stderr)
			if next == .Run {
				if _, is_version := result.command.(cli.Version); is_version {
					app.write_quiet(&stdout, transmute([]byte)cli.version())
					app.write_quiet(&stdout, []byte{'\n'})
					return
				}
				Report :: struct {
					name: string,
					command: cli.Command,
					globals: cli.Global_Flags,
					sync: cli.Sync_Common,
					changed: map[string]bool,
					operands: []string,
				}
				if !print_json(&stdout, Report{
					cli.node_name(result.node), result.command, result.globals, result.sync, result.changed, result.operands,
				}) {
					os.exit(1)
				}
				os.exit(Handler_Required)
			}
		}
	}
	if err.kind != .None {
		app.write_quiet(&stderr, transmute([]byte)err.text)
		app.write_quiet(&stderr, []byte{'\n'})
		os.exit(fault.exit_status(err))
	}
}
