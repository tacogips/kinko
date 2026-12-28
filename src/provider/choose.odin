package provider

import "core:mem"
import "core:strings"
import "../fault"
import "../gostd"

Choice_Source :: enum u8 { Flag, Config, Only_Configured }

choose_provider :: proc(table: []Descriptor, leaf: Leaf, flag, stored: string, configured: []string, allocator: mem.Allocator) -> (index: int, source: Choice_Source, err: fault.Error) {
	name := flag
	source = .Flag
	if name == "" {
		name = gostd.trim_space(stored)
		source = .Config
	}
	if name == "" && len(configured) == 1 {
		name = configured[0]
		source = .Only_Configured
	}
	for row, i in table {
		if name != "" && row.name == name {
			if leaf in row.leaves do return i, source, {}
			return -1, source, leaf_error(table, leaf, allocator)
		}
	}
	if name != "" && source != .Config do return -1, source, leaf_error(table, leaf, allocator)
	names, ae := choices(table, leaf, false, allocator)
	if ae != nil do return -1, source, fault.out_of_memory(11)
	defer delete(names, allocator)
	if name == "" {
		return -1, source, message(11, {"No sync provider selected. Use --provider or set sync.provider; choices: ", names, "."}, allocator)
	}
	q, qe := gostd.quote(name, allocator)
	if qe != nil do return -1, source, fault.out_of_memory(11)
	defer delete(q, allocator)
	return -1, source, message(11, {"Unsupported sync provider ", q, " in sync.provider; choices: ", names, "."}, allocator)
}

choose :: proc(table: []Descriptor, leaf: Leaf, flag: string, s: ^Settings, allocator: mem.Allocator) -> (^Descriptor, Choice_Source, fault.Error) {
	stored, only: string
	count := 0
	if flag == "" && s != nil {
		stored = gostd.trim_space(s.config["sync.provider"])
		if stored == "" {
			for row in table {
				if row.configured != nil && row.configured(s) {
					only = row.name
					count += 1
				}
			}
		}
	}
	configured: [1]string = {only}
	names := configured[:] if count == 1 else nil
	index, source, err := choose_provider(table, leaf, flag, stored, names, allocator)
	if err.kind != .None do return nil, source, err
	return &table[index], source, {}
}

leaf_error :: proc(table: []Descriptor, leaf: Leaf, allocator: mem.Allocator) -> fault.Error {
	names, ae := choices(table, leaf, true, allocator)
	if ae != nil do return fault.out_of_memory(11)
	defer delete(names, allocator)
	prefixes := [Leaf]string{
		.Push = "Completion sync requires ", .Pull = "Completion sync requires ",
		.Bootstrap = "Bootstrap requires ", .Status = "Online status requires ",
		.Reset = "Reset supports only ", .Reconcile = "Reconcile requires ", .Prune = "Prune requires ",
	}
	return message(11, {prefixes[leaf], names, "."}, allocator)
}

choices :: proc(table: []Descriptor, leaf: Leaf, flags: bool, allocator: mem.Allocator) -> (result: string, err: mem.Allocator_Error) {
	parts := make([dynamic]string, 0, 3 * len(table), allocator) or_return
	defer delete(parts)
	for row in table {
		if leaf not_in row.leaves do continue
		if len(parts) > 0 {
			_, ae := append(&parts, " or " if flags else ", ")
			if ae != nil do return "", ae
		}
		if flags {
			_, ae := append(&parts, "--provider=")
			if ae != nil do return "", ae
		}
		_, ae := append(&parts, row.name)
		if ae != nil do return "", ae
	}
	return strings.concatenate(parts[:], allocator)
}

check_foreign_args :: proc(table: []Descriptor, index: int, args: []Option, allocator: mem.Allocator) -> fault.Error {
	if index < 0 || index >= len(table) do return fault.fixed(11, "No sync provider selected.")
	row := table[index]
	for arg in args {
		if !arg.changed do continue
		found := false
		for flag in row.flags {
			if flag == arg.name do found = true
		}
		if !found do return message(11, {"--", arg.name, " does not apply to --provider=", row.name, "."}, allocator)
	}
	return {}
}
