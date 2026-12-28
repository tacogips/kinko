#+vet explicit-allocators
package shell

import "core:mem"
import "core:strings"

import "../fault"
import "../gostd"
import "../secrets/keys"

// Items are the already-decoded flag CSV fields. Keys borrow those items.
// The caller owns the map on success and releases it with delete.
parse_excluded_keys :: proc(items: []string, allocator: mem.Allocator) -> (map[string]struct{}, fault.Error) {
	assert(allocator.procedure != nil)
	excluded := make(map[string]struct{}, allocator) // safety: this overload only sets the allocator
	published := false
	defer if !published do delete(excluded)
	for item in items {
		rest := item
		for rest != "" {
			comma := strings.index_byte(rest, ',')
			end := len(rest) if comma < 0 else comma
			key := gostd.trim_space(rest[:end])
			rest = "" if comma < 0 else rest[comma+1:]
			if key == "" do continue

			err := keys.validate_env_key(key, allocator)
			if err.kind != .None {
				err = fault.recode(err, fault.EXIT_POLICY)
				if err.kind == .Out_Of_Memory do return nil, err
				quoted, quote_err := gostd.quote(key, allocator)
				if quote_err != nil {
					fault.destroy(&err)
					return nil, fault.out_of_memory(fault.EXIT_POLICY)
				}
				defer delete(quoted, allocator)
				prefix, prefix_err := strings.concatenate({"invalid --exclude key ", quoted}, allocator)
				if prefix_err != nil {
					fault.destroy(&err)
					return nil, fault.out_of_memory(fault.EXIT_POLICY)
				}
				defer delete(prefix, allocator)
				return nil, fault.wrap(err, prefix, allocator)
			}
			if _, err := map_insert(&excluded, key, {}); err != nil {
				return nil, fault.out_of_memory(fault.EXIT_POLICY)
			}
		}
	}
	published = true
	return excluded, {}
}
