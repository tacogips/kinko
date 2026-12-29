package gostd

import "core:mem"
import "core:strings"

is_abs_path :: proc(path: string) -> bool { return len(path) > 0 && path[0] == '/' }

@(private)
Clean_Buffer :: struct {
	path: string,
	bytes: []byte,
	used: int,
	allocator: mem.Allocator,
}

@(private)
clean_append :: proc(out: ^Clean_Buffer, part: string) -> mem.Allocator_Error {
	// A nonempty tail always fits in its original length during cleaning.
	end := out.used + len(part)
	if out.bytes == nil {
		if out.path[out.used:end] == part {
			out.used = end
			return nil
		}
		buffer, err := make([]byte, len(out.path), out.allocator)
		if err != nil do return err
		copy(buffer, out.path[:out.used])
		out.bytes = buffer
	}
	copy(out.bytes[out.used:end], part)
	out.used = end
	return nil
}

@(private)
clean_buffer_index :: proc(out: ^Clean_Buffer, at: int) -> byte {
	return out.bytes[at] if out.bytes != nil else out.path[at]
}

// Returns an owned, lexically cleaned path.
clean_path :: proc(path: string, allocator: mem.Allocator) -> (string, mem.Allocator_Error) {
	if len(path) > max(int) - 2 do return "", .Out_Of_Memory
	if path == "" do return strings.clone(".", allocator)
	out := Clean_Buffer{path = path, allocator = allocator}
	defer delete(out.bytes, allocator)
	rooted := path[0] == '/'
	if rooted {
		if err := clean_append(&out, "/"); err != nil do return "", err
	}
	root_end := out.used
	barrier := root_end
	for start := root_end; start < len(path); {
		end := start
		for end < len(path) && path[end] != '/' do end += 1
		part := path[start:end]
		start = end + 1
		if part == "" || part == "." do continue
		if part == ".." && out.used > barrier {
			out.used -= 1
			for out.used > barrier && clean_buffer_index(&out, out.used) != '/' {
				out.used -= 1
			}
			continue
		}
		if part == ".." && rooted do continue
		if out.used > root_end {
			if err := clean_append(&out, "/"); err != nil do return "", err
		}
		if err := clean_append(&out, part); err != nil do return "", err
		if part == ".." do barrier = out.used
	}
	if out.used == 0 {
		if err := clean_append(&out, "."); err != nil do return "", err
	}
	tail := string(out.bytes[:out.used]) if out.bytes != nil else path[:out.used]
	return strings.clone(tail, allocator)
}

clean_slash_path :: clean_path

dir_path :: proc(path: string, allocator: mem.Allocator) -> (string, mem.Allocator_Error) {
	i := len(path)
	for i > 0 && path[i - 1] != '/' do i -= 1
	return clean_path(path[:i], allocator)
}

abs_path :: proc(cwd, path: string, allocator: mem.Allocator) -> (string, mem.Allocator_Error) {
	if is_abs_path(path) do return clean_path(path, allocator)
	joined, err := strings.concatenate({cwd, "/", path}, allocator)
	if err != nil do return "", err
	defer delete(joined, allocator)
	return clean_path(joined, allocator)
}
