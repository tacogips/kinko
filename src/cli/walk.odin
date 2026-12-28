#+private
package cli

import "base:runtime"
import "core:strings"

import "../../slap"

import "../fault"

Complete :: struct {
	_: slap.Cmd `cmd:"__complete" usage:"Request shell completion choices for the specified command-line"`,
}

COMPLETE_NODE := Node{type = Complete, operands = " [command-line]", hidden = true}

// The root and at most two commands form a path in this tree.
Walk_Path :: struct {
	nodes: [3]^Node,
	len: int,
}

Walk :: struct {
	path: Walk_Path,
	rest: []string,
	called: string,
}

push_node :: proc(path: ^Walk_Path, node: ^Node) {
	path.nodes[path.len] = node
	path.len += 1
}

child_named :: proc(node: ^Node, name: string, completion: bool) -> ^Node {
	for &kid in node.kids {
		if node_name(&kid) == name do return &kid
	}
	if completion && node == &ROOT_NODE && (name == CMD_COMPLETE || name == CMD_COMPLETE_NO_DESC) {
		return &COMPLETE_NODE
	}
	return nil
}

command_path :: proc(path: Walk_Path) -> (string, runtime.Allocator_Error) {
	names: [len(path.nodes)]string
	for i in 0..<path.len do names[i] = node_name(path.nodes[i])
	return strings.join(names[:path.len], " ", context.temp_allocator)
}

// Find strips flags and takes only the first remaining command word. It
// removes that word from the original list before searching the next level.
find_walk :: proc(args: []string, completion: bool) -> (Walk, fault.Error) {
	walk := Walk{rest = args}
	node := &ROOT_NODE
	for {
		push_node(&walk.path, node)
		if len(node.kids) == 0 do return walk, {}
		flags, err := flags_for(node, true, false)
		if err != nil do return {}, fault.out_of_memory()
		next: ^Node
		for i := 0; i < len(walk.rest); i += 1 {
			word := walk.rest[i]
			if word == "--" do break
			if takes_walk_value(word, flags) {
				i += 1
				continue
			}
			if word == "" || word[0] == '-' do continue
			next = child_named(node, word, completion)
			if next != nil {
				remainder, alloc_err := make([]string, len(walk.rest) - 1, context.temp_allocator)
				if alloc_err != nil do return {}, fault.out_of_memory()
				copy(remainder, walk.rest[:i])
				copy(remainder[i:], walk.rest[i + 1:])
				walk.rest = remainder
				walk.called = word
			}
			break
		}
		if next == nil do return walk, {}
		node = next
	}
}

takes_walk_value :: proc(word: string, flags: []Flag) -> bool {
	if strings.index_byte(word, '=') >= 0 do return false
	if strings.has_prefix(word, "--") {
		flag, known := lookup_flag(flags, word[2:])
		return !known || flag.kind != .Bool
	}
	if len(word) == 2 && word[0] == '-' {
		flag, known := lookup_short(flags, word[1])
		return !known || flag.kind != .Bool
	}
	return false
}

// Traverse uses Find's visited groups when deciding which flags take values,
// but all inherited flags are merged when the parent words are actually parsed.
traverse :: proc(args: []string, visited: Walk_Path, root_only, completion: bool, scan: ^Scan) -> (Walk, fault.Error) {
	walk := Walk{rest = args}
	node := &ROOT_NODE
	for {
		push_node(&walk.path, node)
		if len(node.kids) == 0 do return walk, {}
		index := walk.path.len - 1
		knows_globals := index == 0 || (!root_only && index < visited.len && visited.nodes[index] == node)
		flags, alloc_err := flags_for(node, knows_globals, false)
		if alloc_err != nil do return {}, fault.out_of_memory()

		pending := false
		next: ^Node
		for word, i in walk.rest {
			class := word_class(word, true)
			if takes_walk_value(word, flags) {
				pending = true
				continue
			}
			if strings.has_prefix(word, "--") && strings.index_byte(word, '=') < 0 {
				pending = false
				continue
			}
			if pending {
				pending = false
				continue
			}
			if class >= 2 do continue
			next = child_named(node, word, completion)
			if next == nil do return walk, {}
			parent_flags, err := flags_for(node, true, false)
			if err != nil do return {}, fault.out_of_memory()
			if parse_err := scan_flags(scan, parent_flags, walk.rest[:i], false); parse_err.kind != .None {
				return {}, parse_err
			}
			walk.rest = walk.rest[i + 1:]
			walk.called = word
			break
		}
		if next == nil do return walk, {}
		node = next
	}
}
