package gostd

import "core:fmt"
import "core:mem"
import "core:strings"
import win "core:sys/windows"
import "core:unicode/utf16"

errno_text :: proc(code: i32, buffer: []byte) -> string {
	assert(len(buffer) >= ERRNO_TEXT_MIN)
	units: [300]u16
	flags :: win.FORMAT_MESSAGE_FROM_SYSTEM | win.FORMAT_MESSAGE_ARGUMENT_ARRAY | win.FORMAT_MESSAGE_IGNORE_INSERTS
	n := win.FormatMessageW(flags, nil, u32(code), 0x0409, raw_data(units[:]), len(units), nil)
	if n == 0 do n = win.FormatMessageW(flags, nil, u32(code), 0, raw_data(units[:]), len(units), nil)
	if n == 0 do return fmt.bprintf(buffer, "winapi error #%d", int(code))
	for n > 0 && (units[n - 1] == '\n' || units[n - 1] == '\r') do n -= 1
	return win.utf16_to_utf8_buf(buffer, units[:n])
}

abs_path :: proc(cwd, path: string, allocator: mem.Allocator) -> (string, Abs_Error) {
	if strings.index_byte(path, 0) >= 0 do return "", .Invalid
	input := path
	owned := false
	if volume_name_len_windows(path) == 0 && cwd != "" {
		parts: []string
		rooted := len(path) > 0 && separator(path[0], true)
		if rooted {
			parts = {cwd[:volume_name_len_windows(cwd)], path}
		} else {
			parts = {cwd, "\\", path}
		}
		joined, err := strings.concatenate(parts, allocator)
		if err != nil do return "", .Out_Of_Memory
		input, owned = joined, true
	}
	defer if owned do delete(input, allocator)
	if input == "" do input = "."
	if len(input) == max(int) do return "", .Out_Of_Memory
	wide, wide_err := make([]u16, len(input) + 1, allocator)
	if wide_err != nil do return "", .Out_Of_Memory
	defer delete(wide, allocator)
	utf16.encode_string(wide, input)
	n := win.GetFullPathNameW(cast(win.LPCWSTR)raw_data(wide), 0, nil, nil)
	for n > 0 {
		result, alloc_err := make([]u16, int(n), allocator)
		if alloc_err != nil do return "", .Out_Of_Memory
		m := win.GetFullPathNameW(cast(win.LPCWSTR)raw_data(wide), n, cast(win.LPCWSTR)raw_data(result), nil)
		if m > 0 && m < n {
			text, text_err := win.utf16_to_utf8_alloc(result[:m], allocator)
			delete(result, allocator)
			if text_err != nil do return "", .Out_Of_Memory
			defer delete(text, allocator)
			cleaned, clean_err := clean_path_windows(text, allocator)
			if clean_err != nil do return "", .Out_Of_Memory
			return cleaned, .None
		}
		delete(result, allocator)
		n = m
	}
	return "", .Invalid
}
