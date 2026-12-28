package fixture

import "core:bytes"
import "core:mem"

Wiping :: struct {
	backing: mem.Allocator,
	needles: [][]byte,
	freed: int,
	failed: bool,
	blocks: ^Wiping_Block,
}

@(private)
Wiping_Block :: struct {
	bytes: []byte,
	next: ^Wiping_Block,
}

// w and needles must outlive every allocation. Use the allocator from a single thread.
wiping_allocator :: proc(w: ^Wiping, needles: [][]byte) -> mem.Allocator {
	w^ = {backing = context.allocator, needles = needles}
	return {wiping_proc, w}
}

@(private)
wiping_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	w := (^Wiping)(data)
	backing := w.backing
	#partial switch mode {
	case .Free_All:
		return nil, .Mode_Not_Implemented
	case .Query_Features, .Query_Info:
		return backing.procedure(backing.data, mode, size, alignment, old, old_size, loc)
	}
	if mode == .Free && old == nil do return nil, nil

	link := &w.blocks
	block: ^Wiping_Block
	prior_size := 0
	if old == nil {
		tracked, err := new(Wiping_Block, backing)
		if err != nil do return nil, err
		block = tracked
	} else {
		for link^ != nil && raw_data(link^.bytes) != old do link = &link^.next
		if link^ == nil do return nil, .Invalid_Pointer
		block = link^
		// free(ptr) supplies no size. The tracked slice also covers a shortened view.
		prior_size = len(block.bytes)
		for needle in w.needles {
			if len(needle) != 0 && bytes.index(block.bytes, needle) >= 0 do w.failed = true
		}
	}

	result, err := backing.procedure(backing.data, mode, size, alignment, old, prior_size, loc)
	if err != nil {
		if old == nil do mem.free_with_size(block, size_of(Wiping_Block), backing)
		return nil, err
	}
	if old != nil do w.freed += 1
	if mode == .Free || raw_data(result) == nil {
		if old != nil do link^ = block.next
		mem.free_with_size(block, size_of(Wiping_Block), backing)
	} else {
		block.bytes = result
		if old == nil {
			block.next = link^
			link^ = block
		}
	}
	if w.failed && mode == .Free do return nil, .Invalid_Argument
	return result, nil
}
