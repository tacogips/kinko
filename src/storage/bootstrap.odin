package storage

import "core:mem"
import "core:strconv"
import "core:strings"
import "../fault"
import "../gostd"

@(private)
bootstrap_line_error :: proc(line: int, prefix, reason: string, a: mem.Allocator) -> Error {
	buf: [22]byte
	n, _ := strconv.write_int(buf[:], i64(line), 10)
	return message_error({prefix, n, ": ", reason}, .Syntax, a)
}

@(private)
bootstrap_value :: proc(value: string, line: int, a: mem.Allocator) -> (string, Error) {
	raw := value
	if len(raw) >= 2 && raw[0] == '"' && raw[len(raw)-1] == '"' {
		raw = raw[1:len(raw)-1]
		// First remove backslashes before quotes, then collapse pairs of backslashes.
		buf, ae := make([]byte, len(raw), a)
		if ae != nil do return "", fault.out_of_memory()
		defer delete(buf, a)
		n := 0
		for i := 0; i < len(raw); i += 1 {
			if raw[i] == '\\' && i+1 < len(raw) && raw[i+1] == '"' do i += 1
			buf[n] = raw[i]
			n += 1
		}
		m := 0
		for i := 0; i < n; i += 1 {
			if buf[i] == '\\' && i+1 < n && buf[i+1] == '\\' do i += 1
			buf[m] = buf[i]
			m += 1
		}
		return clean_bootstrap_value(string(buf[:m]), line, a)
	}
	if strings.contains_any(raw, "\"'") {
		return "", bootstrap_line_error(line, "invalid bootstrap kinko_dir line ", "quoted values must use a complete double-quoted string", a)
	}
	return clean_bootstrap_value(raw, line, a)
}

@(private)
clean_bootstrap_value :: proc(raw: string, line: int, a: mem.Allocator) -> (string, Error) {
	if gostd.trim_space(raw) == "" {
		return "", bootstrap_line_error(line, "invalid bootstrap kinko_dir line ", "empty value", a)
	}
	clean, ae := gostd.clean_path(raw, a)
	if ae != nil do return "", fault.out_of_memory()
	return clean, {}
}

@(private)
bootstrap_key_error :: proc(key: string, line: int, a: mem.Allocator) -> Error {
	buf: [22]byte
	n, _ := strconv.write_int(buf[:], i64(line), 10)
	if key == "" do return bootstrap_line_error(line, "invalid bootstrap config line ", "empty key", a)
	lower, ae := strings.to_lower(key, a)
	if ae != nil do return fault.out_of_memory()
	defer delete(lower, a)
	label, qe := gostd.quote(key, a)
	if qe != nil do return fault.out_of_memory()
	defer delete(label, a)
	for fragment in ([7]string{"secret", "password", "passphrase", "private", "token", "api_key", "key"}) {
		if strings.contains(lower, fragment) {
			return message_error({"bootstrap config contains sensitive-looking key ", label, " (line ", n, "), which is forbidden"}, .Syntax, a)
		}
	}
	return message_error({"unsupported bootstrap key ", label, " (line ", n, "); bootstrap config must remain minimal and non-secret"}, .Syntax, a)
}

@(private)
bootstrap_line :: proc(text: string, line: int, validating: bool, a: mem.Allocator) -> (string, bool, Error) {
	raw := gostd.trim_space(text)
	if raw == "" || raw[0] == '#' do return "", false, {}
	index := strings.index_byte(raw, '=')
	if index < 0 do return "", false, bootstrap_line_error(line, "invalid bootstrap config line ", "expected key=value", a)
	key := gostd.trim_space(raw[:index])
	if validating {
		if key != "kinko_dir" do return "", false, bootstrap_key_error(key, line, a)
		return "", false, {}
	}
	if key != "kinko_dir" do return "", false, {}
	dir, err := bootstrap_value(gostd.trim_space(raw[index+1:]), line, a)
	return dir, err.kind == .None, err
}

@(private)
scan_bootstrap :: proc(sys: ^System, path: string, validating: bool, a: mem.Allocator) -> (string, bool, Error) {
	if path == "" do return "", false, {}
	file, err := open_file(sys, path, .Read, a)
	if err.kind == .Not_Exist {
		fault.destroy(&err)
		return "", false, {}
	}
	if err.kind != .None do return "", false, fault.wrap(err, "open bootstrap config", a)
	defer {
		close_err := file_close(sys, &file, a)
		fault.destroy(&close_err) // Go's scanners leave close errors to the OS.
	}
	buffer: [65536]byte
	used := 0
	line := 1
	for {
		code := inject(sys, .Read, path)
		n := 0
		if code == 0 do n, code = native_read(file.handle, buffer[used:])
		if code != 0 do return "", false, fault.wrap(path_error(code, "read", path, a), "read bootstrap config", a)
		start := 0
		for i in 0..<used+n {
			if buffer[i] != '\n' do continue
			dir, found, line_err := bootstrap_line(string(buffer[start:i]), line, validating, a)
			if found || line_err.kind != .None do return dir, found, line_err
			start, line = i+1, line+1
		}
		remaining := used+n-start
		if remaining == len(buffer) {
			return "", false, fault.fixed(1, "read bootstrap config: bufio.Scanner: token too long", .Syntax)
		}
		if n == 0 {
			if remaining == 0 do return "", false, {}
			return bootstrap_line(string(buffer[start:start+remaining]), line, validating, a)
		}
		copy(buffer[:remaining], buffer[start:start+remaining])
		used = remaining
	}
}

load_bootstrap_data_dir :: proc(sys: ^System, path: string, allocator: mem.Allocator) -> (string, bool, Error) {
	return scan_bootstrap(sys, path, false, allocator)
}

validate_bootstrap :: proc(sys: ^System, path: string, allocator: mem.Allocator) -> Error {
	_, _, err := scan_bootstrap(sys, path, true, allocator)
	return err
}

write_bootstrap :: proc(sys: ^System, path, data_dir: string, allocator: mem.Allocator) -> Error {
	a := allocator
	parent, pe := gostd.dir_path(path, a)
	if pe != nil do return fault.out_of_memory()
	defer delete(parent, a)
	err := make_dirs(sys, parent, a)
	if err.kind != .None do return fault.wrap(err, "create config dir", a)
	quoted, qe := gostd.quote(data_dir, a)
	if qe != nil do return fault.out_of_memory()
	defer delete(quoted, a)
	payload, ae := strings.concatenate({"kinko_dir=", quoted, "\n"}, a)
	if ae != nil do return fault.out_of_memory()
	defer delete(payload, a)
	return fault.wrap(write_private(sys, path, transmute([]byte)payload, a), "write bootstrap config", a)
}

write_bootstrap_after_init :: proc(sys: ^System, path, data_dir: string, explicit: bool, allocator: mem.Allocator) -> (string, Error) {
	existing, found, err := load_bootstrap_data_dir(sys, path, allocator)
	if err.kind != .None do return "", err
	defer delete(existing, allocator)
	if found && explicit && existing != data_dir {
		notice, ae := strings.concatenate({"NOTICE: bootstrap config ", path, " still points to ", existing,
			"; pass --kinko-dir to use the new vault, or edit the config to change the default.\n"}, allocator)
		if ae != nil do return "", fault.out_of_memory()
		return notice, {}
	}
	return "", write_bootstrap(sys, path, data_dir, allocator)
}
