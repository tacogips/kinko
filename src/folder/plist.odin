package folder

import "core:encoding/xml"
import "core:fmt"
import "core:mem"
import "core:strings"

import "../fault"
import "../gostd"
import "../storage"

same_mount :: proc(sys: ^storage.System, a, b: string, allocator: mem.Allocator) -> bool {
	match, e := compare_mount(sys, a, b, allocator)
	fault.destroy(&e)
	return match
}

@(private)
compare_mount :: proc(sys: ^storage.System, a, b: string, allocator: mem.Allocator) -> (bool, fault.Error) {
	a_path, b_path := gostd.trim_space(a), gostd.trim_space(b)
	left, le := gostd.clean_path(a_path, allocator)
	if le != nil do return false, fault.out_of_memory()
	defer delete(left, allocator)
	right, re := gostd.clean_path(b_path, allocator)
	if re != nil do return false, fault.out_of_memory()
	defer delete(right, allocator)
	if left == right do return true, {}
	// A blank mount listing cleans to ".". Do not equate it with an
	// absolute mountpoint just because that happens to be the working directory.
	if a_path == "" || b_path == "" do return false, {}
	x, xe := storage.stat(sys, left, allocator)
	if xe.kind == .Out_Of_Memory do return false, xe
	defer fault.destroy(&xe)
	if xe.kind != .None do return false, {}
	y, ye := storage.stat(sys, right, allocator)
	if ye.kind == .Out_Of_Memory do return false, ye
	defer fault.destroy(&ye)
	return ye.kind == .None && x.device == y.device && x.inode == y.inode, {}
}

@(private)
xml_text :: proc(e: ^xml.Element, a: mem.Allocator) -> (string, fault.Error) {
	size := 0
	for part in e.value {
		if text, ok := part.(string); ok do size += len(text)
	}
	bytes, ae := make([]byte, size, a)
	if ae != nil do return "", fault.out_of_memory()
	next := 0
	for part in e.value {
		if text, ok := part.(string); ok do next += copy(bytes[next:], text)
	}
	return string(bytes), {}
}

listed_mount :: proc(sys: ^storage.System, plist: []byte, mountpoint: string, allocator: mem.Allocator) -> (bool, fault.Error) {
	a := allocator
	doc, parse_err := xml.parse_bytes(plist, xml.Options{flags = {}}, error_handler = proc(_: xml.Pos, _: string, _: ..any) {}, allocator = a)
	defer xml.destroy(doc)
	if parse_err == .Allocation_Failed do return false, fault.out_of_memory()
	if parse_err != nil {
		buf: [128]byte
		return false, message(a, "parse hdiutil plist: ", fmt.bprintf(buf[:], "%v", parse_err))
	}
	expect_value := false
	for &e in doc.elements[:int(doc.element_count)] {
		// encoding/xml compares the local name.
		name := e.ident[strings.last_index_byte(e.ident, ':')+1:]
		if name == "key" {
			text, err := xml_text(&e, a)
			if err.kind != .None do return false, err
			expect_value = gostd.trim_space(text) == "mount-point"
			delete(text, a)
		} else {
			match_value := name == "string" && expect_value
			expect_value = false
			if !match_value do continue
			text, err := xml_text(&e, a)
			if err.kind != .None do return false, err
			defer delete(text, a)
			match, compare_err := compare_mount(sys, text, mountpoint, a)
			if match || compare_err.kind != .None do return match, compare_err
		}
	}
	return false, {}
}
