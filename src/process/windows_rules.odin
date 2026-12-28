package process

import "core:mem"
import "core:slice"
import "core:strings"
import "core:unicode"
import "core:unicode/utf16"

import "../fault"
import "../gostd"

// Writes one escaped argument. dst must have room for 2*len(arg)+2 bytes.
append_escape_arg :: proc(dst: []byte, arg: string) -> int {
	quoted := arg == "" || strings.contains_any(arg, " \t")
	n := 0
	if quoted {
		dst[n] = '"'
		n += 1
	}
	slashes := 0
	for byte in transmute([]u8)arg {
		switch byte {
		case '\\': slashes += 1
		case '"':
			for _ in 0..=slashes {
				dst[n] = '\\'
				n += 1
			}
			slashes = 0
		case: slashes = 0
		}
		dst[n] = byte
		n += 1
	}
	if quoted {
		for _ in 0..<slashes {
			dst[n] = '\\'
			n += 1
		}
		dst[n] = '"'
		n += 1
	}
	return n
}

@(private)
utf16_length :: proc(s: string) -> int {
	size := 0
	for r in s do size += 2 if r > 0xffff else 1
	return size
}

@(private)
windows_wide :: proc(s: string, allocator: mem.Allocator) -> (result: []u16, err: mem.Allocator_Error) {
	size := utf16_length(s)
	if size == max(int) do return nil, .Out_Of_Memory
	out := make([]u16, size + 1, allocator) or_return
	utf16.encode_string(out, s)
	return out, nil
}

// Returns owned, mutable and zero-terminated UTF-16.
windows_command_line :: proc(argv: []string, secret: mem.Allocator) -> (result: []u16, err: mem.Allocator_Error) {
	max_bytes := 0
	for arg in argv {
		if max_bytes > max(int) - 3 || len(arg) > (max(int) - max_bytes - 3) / 2 do return nil, .Out_Of_Memory
		max_bytes += 2 * len(arg) + 3
	}
	bytes := make([]byte, max_bytes, secret) or_return
	defer {
		wipe(bytes)
		delete(bytes, secret)
	}
	n := 0
	for arg, i in argv {
		if i > 0 {
			bytes[n] = ' '
			n += 1
		}
		n += append_escape_arg(bytes[n:], arg)
	}
	return windows_wide(string(bytes[:n]), secret)
}

@(private)
upper_ascii :: proc(b: byte) -> byte { return b - ('a' - 'A') if b >= 'a' && b <= 'z' else b }

@(private)
win_env_less :: proc(a, b: string) -> bool {
	a_end := strings.index_byte(a, '=')
	b_end := strings.index_byte(b, '=')
	if a_end < 0 || b_end < 0 do return a_end < 0 && b_end >= 0
	for i in 0..<min(a_end, b_end) {
		x, y := upper_ascii(a[i]), upper_ascii(b[i])
		if x != y do return x < y
	}
	return a_end < b_end
}

// Returns a sorted environment block owned by secret. The caller validates NUL.
windows_env_block :: proc(entries: []string, secret: mem.Allocator) -> (result: []u16, err: mem.Allocator_Error) {
	if len(entries) == 0 do return make([]u16, 2, secret)
	size := 1
	for entry in entries {
		length := utf16_length(entry)
		if length >= max(int) - size do return nil, .Out_Of_Memory
		size += length + 1
	}
	sorted := entries
	unsorted := !slice.is_sorted_by(entries, win_env_less)
	if unsorted {
		sorted = slice.clone(entries, secret) or_return
		slice.stable_sort_by(sorted, win_env_less)
	}
	defer if unsorted do delete(sorted, secret)
	out := make([]u16, size, secret) or_return
	at := 0
	for entry in sorted do at += utf16.encode_string(out[at:], entry) + 1
	return out, nil
}

Windows_Path_Stat :: struct {
	directory: bool,
	operation: string,
	code: i32,
}

Windows_Path_Ops :: struct {
	ctx: rawptr,
	stat: proc(ctx: rawptr, path: string, allocator: mem.Allocator) -> (Windows_Path_Stat, mem.Allocator_Error),
	same_file: proc(ctx: rawptr, a, b: string, allocator: mem.Allocator) -> (bool, mem.Allocator_Error),
}

@(private)
WINDOWS_NOT_FOUND :: "executable file not found in %PATH%"
@(private)
WINDOWS_RELATIVE :: "cannot run executable found relative to current directory"

@(private)
WIN_EXTENSIONS := [?]string{".com", ".exe", ".bat", ".cmd"}

@(private)
windows_extension :: proc(path: string) -> string {
	for i := len(path) - 1; i >= 0; i -= 1 {
		switch path[i] {
		case '.': return path[i:]
		case ':', '\\', '/': return ""
		}
	}
	return ""
}

@(private)
Windows_Match :: struct { path, detail: string, stat: Windows_Path_Stat }

@(private)
windows_file :: proc(info: Windows_Path_Stat) -> bool {
	return !info.directory && info.code == 0
}

@(private)
find_windows_executable :: proc(path, exts: string, ops: Windows_Path_Ops, allocator: mem.Allocator) -> (match: Windows_Match, err: mem.Allocator_Error) {
	// A nonempty PATHEXT made of separators selects no extensions. In this
	// case Go exposes chkStat's own error for explicit paths.
	has_extensions := exts == "" || strings.trim(exts, ";") != ""
	has_ext := windows_extension(path) != ""
	if has_ext || !has_extensions {
		info := ops.stat(ops.ctx, path, allocator) or_return
		if windows_file(info) {
			match.path = strings.clone(path, allocator) or_return
			return
		}
		if !has_extensions {
			if info.directory do return {detail = "permission denied"}, nil
			return {stat = info}, nil
		}
	}
	if exts == "" {
		for ext in WIN_EXTENSIONS {
			match = try_windows_extension(path, "", ext, ops, allocator) or_return
			if match.path != "" do return
		}
	} else {
		remaining := exts
		for ext in strings.split_iterator(&remaining, ";") {
			if ext == "" do continue
			prefix := "." if ext[0] != '.' else ""
			match = try_windows_extension(path, prefix, ext, ops, allocator) or_return
			if match.path != "" do return
		}
	}
	return {detail = "file does not exist" if has_ext else WINDOWS_NOT_FOUND}, nil
}

@(private)
try_windows_extension :: proc(path, prefix, ext: string, ops: Windows_Path_Ops, allocator: mem.Allocator) -> (match: Windows_Match, err: mem.Allocator_Error) {
	candidate := strings.concatenate({path, prefix, ext}, allocator) or_return
	info, stat_err := ops.stat(ops.ctx, candidate, allocator)
	if stat_err == nil && windows_file(info) do return {path = candidate}, nil
	delete(candidate, allocator)
	return {}, stat_err
}

@(private)
windows_join_command :: proc(dir, name: string, allocator: mem.Allocator) -> (result: string, err: mem.Allocator_Error) {
	last := dir[len(dir) - 1]
	sep := "\\"
	if last == ':' || last == '/' || last == '\\' do sep = ""
	if len(dir) == 1 && (last == '/' || last == '\\') && name == "??" do sep = ".\\"
	path := strings.concatenate({dir, sep, name}, allocator) or_return
	defer delete(path, allocator)
	return gostd.clean_path_windows(path, allocator)
}

// Consumes one PATH component, removing quotes and keeping quoted semicolons.
@(private)
windows_path_entry :: proc(path: ^string, allocator: mem.Allocator) -> (result: string, err: mem.Allocator_Error) {
	end := len(path^)
	quoted := false
	for ch, i in transmute([]byte)path^ {
		if ch == '"' do quoted = !quoted
		if ch == ';' && !quoted {
			end = i
			break
		}
	}
	part := path^[:end]
	path^ = path^[min(end + 1, len(path^)):]
	count := 0
	for ch in transmute([]byte)part {
		if ch != '"' do count += 1
	}
	out := make([]byte, count, allocator) or_return
	n := 0
	for ch in transmute([]byte)part {
		if ch == '"' do continue
		out[n] = ch
		n += 1
	}
	return string(out), nil
}

@(private)
recognized_extension :: proc(path, exts: string) -> bool {
	ext := windows_extension(path)
	if ext == "" do return false
	if exts == "" {
		for supported in WIN_EXTENSIONS {
			if lower_equal(ext, supported) do return true
		}
		return false
	}
	remaining := exts
	for supported in strings.split_iterator(&remaining, ";") {
		if supported == "" do continue
		if supported[0] == '.' {
			if lower_equal(ext, supported) do return true
		} else if lower_equal(ext[1:], supported) {
			return true
		}
	}
	return false
}

// Implements lookup and lookExtensions independently of the host OS.
// check_explicit makes find_program check a qualified path even with a known extension.
windows_lookup :: proc(name: string, inherited: []string, ops: Windows_Path_Ops, check_explicit: bool, allocator: mem.Allocator) -> (string, fault.Error) {
	if name == "" do return "", fault.fixed(1, "exec: no command", .Invalid)
	if name == "." || name == ".." || has_nul(name) do return "", lookup_error(name, WINDOWS_NOT_FOUND, allocator)
	exts, _ := env_value(inherited, "PATHEXT", true)
	ext_builder: strings.Builder
	strings.builder_init_none(&ext_builder, allocator)
	defer strings.builder_destroy(&ext_builder)
	for r in exts {
		if _, err := strings.write_rune(&ext_builder, unicode.to_lower(r)); err != nil {
			return "", fault.out_of_memory()
		}
	}
	lower_exts := strings.to_string(ext_builder)
	if strings.contains_any(name, ":\\/") {
		if !check_explicit && recognized_extension(name, lower_exts) {
			path, alloc_err := strings.clone(name, allocator)
			if alloc_err != nil do return "", fault.out_of_memory()
			return path, {}
		}
		match, err := find_windows_executable(name, lower_exts, ops, allocator)
		if err != nil do return "", fault.out_of_memory()
		if match.path != "" do return match.path, {}
		if match.stat.code != 0 {
			buffer: [1024]byte
			system := gostd.errno_text(match.stat.code, buffer[:])
			message, alloc_err := strings.concatenate({match.stat.operation, " ", name, ": ", system}, allocator)
			if alloc_err != nil do return "", fault.out_of_memory()
			defer delete(message, allocator)
			return "", lookup_error(name, message, allocator)
		}
		return "", lookup_error(name, match.detail, allocator)
	}

	relative := ""
	defer delete(relative, allocator)
	if _, disabled := env_value(inherited, "NoDefaultCurrentDirectoryInExePath", true); !disabled {
		match, err := find_windows_executable(name, lower_exts, ops, allocator)
		if err != nil do return "", fault.out_of_memory()
		relative = match.path
	}
	path_env, _ := env_value(inherited, "PATH", true)
	for path_env != "" {
		dir, dir_err := windows_path_entry(&path_env, allocator)
		if dir_err != nil do return "", fault.out_of_memory()
		if dir == "" do continue
		defer delete(dir, allocator)
		candidate, join_err := windows_join_command(dir, name, allocator)
		if join_err != nil do return "", fault.out_of_memory()
		defer delete(candidate, allocator)
		match, err := find_windows_executable(candidate, lower_exts, ops, allocator)
		if err != nil do return "", fault.out_of_memory()
		found := match.path
		if found == "" do continue
		if relative != "" {
			same, stat_err := ops.same_file(ops.ctx, relative, found, allocator)
			if stat_err != nil {
				delete(found, allocator)
				return "", fault.out_of_memory()
			}
			if !same {
				delete(found, allocator)
				return "", lookup_error(name, WINDOWS_RELATIVE, allocator)
			}
		}
		if gostd.is_abs_path_windows(found) do return found, {}
		if relative == "" {
			relative = found
		} else {
			delete(found, allocator)
		}
	}
	return "", lookup_error(name, WINDOWS_RELATIVE if relative != "" else WINDOWS_NOT_FOUND, allocator)
}

windows_pause_ms :: proc(pause_ns, remaining_ns: i64) -> u32 {
	return u32(clamp(min(pause_ns, remaining_ns), 0, 10 * NS_PER_MS) / NS_PER_MS)
}
