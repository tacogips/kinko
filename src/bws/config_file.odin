package bws

import "core:fmt"
import "core:mem"
import "core:strings"
import "../fault"
import "../gostd"
import "../provider"

CONFIG_LINE_LIMIT :: 65_536

config_path_error :: proc(heading, op, path: string, code: i32, a: mem.Allocator) -> fault.Error {
	buf: [gostd.ERRNO_TEXT_MIN]byte
	return provider.message(1, {heading, ": ", op, " ", path, ": ", gostd.errno_text(code, buf[:])}, a)
}

parse_config :: proc(data: rawptr, read: proc(data: rawptr, buf: []byte) -> (int, i32), selected: string, a: mem.Allocator) -> (map[string]string, fault.Error) {
	values, ae := make(map[string]string, 16, a)
	if ae != nil do return nil, fault.out_of_memory()
	profile := "default"
	buf: [CONFIG_LINE_LIMIT]byte
	used, line_number := 0, 0
	for {
		n, code := read(data, buf[used:])
		if code != 0 {
			errbuf: [gostd.ERRNO_TEXT_MIN]byte
			return nil, provider.message(1, {"read BWS config: ", gostd.errno_text(code, errbuf[:])}, a)
		}
		eof := n == 0
		used += n
		start := 0
		for start < used {
			available := string(buf[start:used])
			lf := strings.index_byte(available, '\n')
			if lf < 0 {
				if used - start >= CONFIG_LINE_LIMIT {
					return nil, fault.fixed(1, "read BWS config: bufio.Scanner: token too long")
				}
				if !eof do break
				lf = len(available)
			}
			line_number += 1
			start += lf + 1
			line := gostd.trim_space(available[:lf])
			if line == "" || line[0] == '#' || line[0] == ';' do continue
			if line[0] == '[' && line[len(line) - 1] == ']' {
				p := strings.trim(gostd.trim_space(line[1:len(line) - 1]), "\"'")
				if strings.has_prefix(p, "profiles.") do p = p[len("profiles."):]
				cloned, err := strings.clone(p, a)
				if err != nil do return nil, fault.out_of_memory()
				profile = cloned
				continue
			}
			key, raw, found := cut(line, '=')
			if !found do return nil, config_line_error(line_number, "expected key=value", a)
			if selected != profile do continue
			key = gostd.trim_space(key)
			if _, exists := values[key]; exists {
				k, ke := gostd.quote(key, a)
				p, pe := gostd.quote(selected, a)
				if ke != nil || pe != nil do return nil, fault.out_of_memory()
				message, me := strings.concatenate({"duplicate key ", k, " in profile ", p}, a)
				if me != nil do return nil, fault.out_of_memory()
				return nil, config_line_error(line_number, message, a)
			}
			value := gostd.trim_space(raw)
			if len(value) >= 2 && (value[0] == '"' || value[0] == '\'') && value[0] == value[len(value) - 1] {
				value = value[1:len(value) - 1]
			}
			k, ke := strings.clone(key, a)
			v, ve := strings.clone(value, a)
			if ke != nil || ve != nil do return nil, fault.out_of_memory()
			if _, err := map_insert(&values, k, v); err != nil do return nil, fault.out_of_memory()
		}
		if eof do return values, {}
		if start > 0 {
			copy(buf[:], buf[start:used])
			used -= start
		}
	}
}

config_line_error :: proc(line: int, message: string, a: mem.Allocator) -> fault.Error {
	buf: [32]byte
	return provider.message(1, {"parse BWS config line ", fmt.bprintf(buf[:], "%d", line), ": ", message}, a)
}
