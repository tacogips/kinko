#+private
package format

import "base:runtime"
import "core:mem"
import "core:strings"
import "../../fault"
import "../../gostd"

Work :: struct { scratch, a: mem.Allocator }

work_for :: proc(a: mem.Allocator) -> Work {
	return {runtime.heap_allocator(), a}
}

// A container was already validated by the outline. The reopened document
// borrows its raw text and owns any decoded strings in scratch.
open_node :: proc(doc: ^gostd.Json_Document, node: gostd.Json_Value, scratch: mem.Allocator, levels := max(int)) -> fault.Error {
	if node.kind != .Array && node.kind != .Object {
		doc.root = node
		return {}
	}
	err := gostd.json_outline(doc, transmute([]byte)node.raw, scratch, levels)
	if err.kind == .Out_Of_Memory do return fault.out_of_memory()
	assert(err.kind == .None)
	return {}
}

// Keep strings that already borrow source. Copy strings owned by a scratch
// document, including repaired UTF-8, before that document is destroyed.
keep :: proc(source: string, a: mem.Allocator, texts: ..^string) -> fault.Error {
	start := uintptr(raw_data(source))
	for text in texts {
		if text^ == "" {
			text^ = ""
			continue
		}
		at := uintptr(raw_data(text^))
		if at >= start && at - start <= uintptr(len(source)) &&
		   len(text^) <= len(source) - int(at - start) {
			continue
		}
		owned, err := strings.clone(text^, a)
		if err != nil do return fault.out_of_memory()
		text^ = owned
	}
	return {}
}
