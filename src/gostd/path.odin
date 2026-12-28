package gostd

import "core:mem"
import "core:strings"

Abs_Error :: enum u8 { None, Out_Of_Memory, Invalid }

volume_name_len_posix :: proc(_: string) -> int { return 0 }
is_abs_path_posix :: proc(path: string) -> bool { return len(path) > 0 && path[0] == '/' }

@(private)
separator :: proc(b: byte, windows: bool) -> bool {
	return b == '/' || (windows && b == '\\')
}

@(private)
prefix_fold :: proc(path, prefix: string) -> bool {
	if len(path) < len(prefix) do return false
	for i in 0..<len(prefix) {
		a, b := path[i], prefix[i]
		if separator(b, true) {
			if !separator(a, true) do return false
		} else {
			if a >= 'a' && a <= 'z' do a -= 'a' - 'A'
			if a != b do return false
		}
	}
	return len(path) == len(prefix) || separator(path[len(prefix)], true)
}

@(private)
unc_end :: proc(path: string, start: int) -> int {
	count := 0
	for i := start; i < len(path); i += 1 {
		if separator(path[i], true) {
			count += 1
			if count == 2 do return i
		}
	}
	return len(path)
}

volume_name_len_windows :: proc(path: string) -> int {
	if len(path) >= 2 && path[1] == ':' do return 2
	if len(path) < 2 || !separator(path[0], true) do return 0
	n := 0
	if prefix_fold(path, `\\.`) || prefix_fold(path, `\\?`) || prefix_fold(path, `\??`) {
		if len(path) == 3 do return 3
		if prefix_fold(path[4:], "UNC") {
			n = unc_end(path, 8)
		} else {
			n = 4
			for n < len(path) && !separator(path[n], true) do n += 1
		}
	} else if separator(path[1], true) {
		n = unc_end(path, 2)
	}
	start := 0
	for i in 0..=n {
		if i == n || separator(path[i], true) {
			if path[start:i] == ".." do return 0
			start = i + 1
		}
	}
	return n
}

is_abs_path_windows :: proc(path: string) -> bool {
	n := volume_name_len_windows(path)
	if n == 0 do return false
	return (separator(path[0], true) && separator(path[1], true)) ||
	       (n < len(path) && separator(path[n], true))
}

@(private)
Clean_Buffer :: struct {
	path: string,
	bytes: []byte,
	used: int,
	allocator: mem.Allocator,
}

@(private)
clean_append :: proc(out: ^Clean_Buffer, part: string) -> mem.Allocator_Error {
	// A nonempty tail always fits in its original length before postClean.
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

@(private)
windows_clean_prefix :: proc(buffer: []byte) -> string {
	// Go's postClean sees the entire allocated buffer, including bytes left
	// behind by "..". A result that still aliases the input has no buffer.
	for b in buffer {
		if separator(b, true) do break
		if b == ':' do return ".\\"
	}
	if len(buffer) >= 3 && separator(buffer[0], true) && buffer[1] == '?' && buffer[2] == '?' {
		return "\\."
	}
	return ""
}

@(private)
normalize_slashes :: proc(owned: string, count: int) {
	for &b in (transmute([]byte)owned)[:count] {
		if b == '/' do b = '\\'
	}
}

@(private)
clean :: proc(original: string, windows: bool, allocator: mem.Allocator) -> (string, mem.Allocator_Error) {
	if len(original) > max(int) - 2 do return "", .Out_Of_Memory
	volume := volume_name_len_windows(original) if windows else 0
	path := original[volume:]
	if path == "" {
		if volume >= 2 && separator(original[0], true) && separator(original[1], true) {
			result, err := strings.clone(original, allocator)
			if err != nil do return "", err
			normalize_slashes(result, volume)
			return result, nil
		}
		return strings.concatenate({original, "."}, allocator)
	}
	out := Clean_Buffer{path = path, allocator = allocator}
	defer delete(out.bytes, allocator)
	sep := "\\" if windows else "/"
	rooted := separator(path[0], windows)
	if rooted {
		if err := clean_append(&out, sep); err != nil do return "", err
	}
	root_end := out.used
	barrier := root_end
	for start := root_end; start < len(path); {
		end := start
		for end < len(path) && !separator(path[end], windows) do end += 1
		part := path[start:end]
		start = end + 1
		if part == "" || part == "." do continue
		if part == ".." && out.used > barrier {
			out.used -= 1
			for out.used > barrier && !separator(clean_buffer_index(&out, out.used), windows) {
				out.used -= 1
			}
			continue
		}
		if part == ".." && rooted do continue
		if out.used > root_end {
			if err := clean_append(&out, sep); err != nil do return "", err
		}
		if err := clean_append(&out, part); err != nil do return "", err
		if part == ".." do barrier = out.used
	}
	if out.used == 0 {
		if err := clean_append(&out, "."); err != nil do return "", err
	}
	tail := string(out.bytes[:out.used]) if out.bytes != nil else path[:out.used]
	prefix := windows_clean_prefix(out.bytes) if windows && volume == 0 else ""
	result, err := strings.concatenate({original[:volume], prefix, tail}, allocator)
	if err != nil do return "", err
	if windows do normalize_slashes(result, volume)
	return result, nil
}

clean_path_posix :: proc(path: string, allocator: mem.Allocator) -> (string, mem.Allocator_Error) {
	return clean(path, false, allocator)
}

clean_slash_path :: clean_path_posix

clean_path_windows :: proc(path: string, allocator: mem.Allocator) -> (string, mem.Allocator_Error) {
	return clean(path, true, allocator)
}

@(private)
dir :: proc(path: string, windows: bool, allocator: mem.Allocator) -> (string, mem.Allocator_Error) {
	volume := volume_name_len_windows(path) if windows else 0
	i := len(path)
	for i > volume && !separator(path[i - 1], windows) do i -= 1
	tail, err := clean(path[volume:i], windows, allocator)
	if err != nil do return "", err
	if volume == 0 do return tail, nil
	defer delete(tail, allocator)
	suffix := "" if volume > 2 && tail == "." else tail
	result, join_err := strings.concatenate({path[:volume], suffix}, allocator)
	if join_err != nil do return "", join_err
	normalize_slashes(result, volume)
	return result, nil
}

dir_path_posix :: proc(path: string, allocator: mem.Allocator) -> (string, mem.Allocator_Error) {
	return dir(path, false, allocator)
}

dir_path_windows :: proc(path: string, allocator: mem.Allocator) -> (string, mem.Allocator_Error) {
	return dir(path, true, allocator)
}

when ODIN_OS == .Windows {
	volume_name_len :: volume_name_len_windows
	is_abs_path :: is_abs_path_windows
	clean_path :: clean_path_windows
	dir_path :: dir_path_windows
} else {
	volume_name_len :: volume_name_len_posix
	is_abs_path :: is_abs_path_posix
	clean_path :: clean_path_posix
	dir_path :: dir_path_posix

	abs_path :: proc(cwd, path: string, allocator: mem.Allocator) -> (string, Abs_Error) {
		input := path
		if !is_abs_path(path) {
			joined, err := strings.concatenate({cwd, "/", path}, allocator)
			if err != nil do return "", .Out_Of_Memory
			input = joined
		}
		defer if !is_abs_path(path) do delete(input, allocator)
		result, err := clean_path(input, allocator)
		if err != nil do return "", .Out_Of_Memory
		return result, .None
	}
}
