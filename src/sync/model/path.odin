package model

import "core:mem"
import "core:strings"
import "../../fault"
import "../../gostd"

check_anchor :: proc(anchor: string) -> fault.Error {
	if len(anchor) == 0 || len(anchor) > 63 do return fault.fixed(1, "anchor length must be between 1 and 63 bytes")
	if anchor[0] < 'a' || anchor[0] > 'z' do return fault.fixed(1, "anchor must start with a lowercase ASCII letter")
	for i in 1..<len(anchor) {
		b := anchor[i]
		if !(b >= 'a' && b <= 'z') && !(b >= '0' && b <= '9') && b != '-' {
			return fault.fixed(1, "anchor contains an unsupported character")
		}
	}
	return {}
}

check_logical :: proc(path: string) -> fault.Error {
	if path == "" do return fault.fixed(1, "logical path is empty")
	if strings.contains(path, "\\") || strings.contains(path, "\x00") do return fault.fixed(1, "logical path contains a backslash or NUL")
	if path[0] == '/' || path[len(path)-1] == '/' || strings.contains(path, "//") do return fault.fixed(1, "logical path contains an empty segment")
	anchor, rest := cut_byte(path, '/')
	if err := check_anchor(anchor); err.kind != .None do return err
	for rest != "" {
		part: string
		part, rest = cut_byte(rest, '/')
		if part == "." || part == ".." do return fault.fixed(1, "logical path contains a non-canonical segment")
		if strings.contains(part, ":") do return fault.fixed(1, "logical path contains platform volume syntax")
	}
	return {}
}

// Both parts borrow s. With no delimiter, the second part is empty.
cut_byte :: proc(s: string, b: byte) -> (string, string) {
	i := strings.index_byte(s, b)
	if i < 0 do return s, ""
	return s[:i], s[i+1:]
}

check_local :: proc(path: string, a: mem.Allocator) -> fault.Error {
	if path == "" || strings.contains(path, "\x00") do return fault.fixed(1, "path is empty or contains NUL")
	if (len(path) >= 2 && path[1] == ':' && ((path[0] >= 'a' && path[0] <= 'z') || (path[0] >= 'A' && path[0] <= 'Z'))) || strings.has_prefix(path, "\\\\") {
		return fault.fixed(1, "path uses unsupported platform volume syntax")
	}
	if !gostd.is_abs_path(path) do return fault.fixed(1, "path must be absolute")
	clean, err := gostd.clean_path(path, a)
	if err != nil do return fault.out_of_memory()
	defer delete(clean, a)
	if clean != path do return fault.fixed(1, "path must already be cleaned")
	return {}
}

check_path_selector :: proc(path: string, a: mem.Allocator) -> fault.Error {
	err: fault.Error
	if strings.has_prefix(path, "logical:") {
		err = check_logical(path[len("logical:"):])
	} else if strings.has_prefix(path, "local:") {
		err = check_local(path[len("local:"):], a)
	} else {
		return quoted_error("path selector %s must start with logical: or local:", path, a)
	}
	if err.kind != .None do return quoted_wrap(err, "path selector %s is invalid", path, a)
	return {}
}
