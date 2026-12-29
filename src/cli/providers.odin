package cli

import "core:mem"
import "core:strings"

import "../bws"
import "../iroh"
import "../provider"

PROVIDERS := [?]provider.Descriptor{bws.DESCRIPTOR, iroh.DESCRIPTOR}

// Allocates usage strings in the caller's invocation arena.
provider_names :: proc(table: []provider.Descriptor, a: mem.Allocator) -> (result: Usage_Names, err: mem.Allocator_Error) {
	parts := make([dynamic]string, 0, len(table), a) or_return
	defer delete(parts)
	leaves := [provider.Leaf]^string{
		.Push = &result.push, .Pull = &result.pull, .Bootstrap = &result.bootstrap,
		.Status = &result.status, .Reset = &result.reset, .Reconcile = &result.reconcile, .Prune = &result.prune,
	}
	for dest, leaf in leaves {
		clear(&parts)
		for row in table {
			if leaf in row.leaves {
				_, ae := append(&parts, row.name)
				if ae != nil do return {}, ae
			}
		}
		dest^ = strings.join(parts[:], "|", a) or_return
	}
	clear(&parts)
	for row in table {
		if row.doctor != nil {
			_, ae := append(&parts, row.name)
			if ae != nil do return {}, ae
		}
	}
	result.doctor = strings.join(parts[:], "|", a) or_return
	return result, nil
}
