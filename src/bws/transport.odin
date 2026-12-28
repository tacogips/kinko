package bws

import "core:mem"
import "../fault"
import "../gostd"
import "../provider"
import transport "kernel"

Mode :: enum u8 { Auto, Cli_Legacy }
SECURE_UNAVAILABLE :: "value-safe BWS mutation transport is unavailable"

transport_mode :: proc(mode: string) -> u8 {
	switch mode {
	case "", "auto": return transport.AUTO
	case "cli-legacy": return transport.CLI_LEGACY
	case: return max(u8)
	}
}

validate_transport_selection :: proc(mode: string, allow_secret_argv: bool, allocator: mem.Allocator) -> fault.Error {
	switch transport.choose(transport_mode(mode), allow_secret_argv, false, true) {
	case transport.ACK_MISSING:
		return fault.fixed(1, "value-safe BWS mutation transport is unavailable: cli-legacy also requires --allow-secret-argv", .Secure_Mutation_Unavailable)
	case transport.UNSUPPORTED:
		q, ae := gostd.quote(mode, allocator)
		if ae != nil do return fault.out_of_memory()
		defer delete(q, allocator)
		return provider.message(1, {"unsupported BWS transport mode ", q}, allocator)
	}
	return {}
}

select_transport :: proc(mode: string, allow_secret_argv: bool, safe, cli: ^provider.Provider, allocator: mem.Allocator) -> (provider.Provider, u8, fault.Error) {
	e := validate_transport_selection(mode, allow_secret_argv, allocator)
	if e.kind != .None do return {}, transport.READ_ONLY, e
	has_safe := safe != nil && .Write in safe.capabilities
	available := cli != nil || (safe != nil && transport_mode(mode) == transport.AUTO)
	selected := transport.choose(transport_mode(mode), allow_secret_argv, has_safe, available)
	switch selected {
	case transport.ARGV:
		out := cli^
		out.capabilities += {.Write}
		return out, selected, {}
	case transport.VALUE_SAFE:
		return safe^, selected, {}
	case transport.READ_ONLY:
		out := cli^ if cli != nil else safe^
		out.capabilities -= {.Write}
		out.create, out.update = refuse_mutation, refuse_mutation
		return out, selected, {}
	case:
		if transport_mode(mode) == transport.CLI_LEGACY {
			return {}, selected, fault.fixed(1, "legacy BWS CLI transport is unavailable")
		}
		return {}, selected, fault.fixed(1, SECURE_UNAVAILABLE, .Secure_Mutation_Unavailable)
	}
}

refuse_mutation :: proc(_: rawptr, _: provider.Mutation, _: mem.Allocator) -> (provider.Batch, provider.Fault) {
	return {}, {err = fault.fixed(1, SECURE_UNAVAILABLE, .Secure_Mutation_Unavailable), class = .Refused}
}
