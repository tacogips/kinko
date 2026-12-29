package dbus

import "core:strings"

@(private)
percent_digit :: proc(b: byte) -> int {
	switch b {
	case '0'..='9': return int(b - '0')
	case 'a'..='f': return int(b - 'a') + 10
	case 'A'..='F': return int(b - 'A') + 10
	}
	return -1
}

@(private)
decode_address :: proc(dst: []byte, value: string, allow_nul: bool) -> (int, bool) {
	n := 0
	for i := 0; i < len(value); i += 1 {
		b := value[i]
		if b == '%' {
			if len(value)-i < 3 do return 0, false
			hi, lo := percent_digit(value[i+1]), percent_digit(value[i+2])
			if hi < 0 || lo < 0 do return 0, false
			b = byte(hi * 16 + lo)
			i += 2
		}
		if n == len(dst) || (b == 0 && !allow_nul) do return 0, false
		dst[n] = b
		n += 1
	}
	return n, n != 0
}

// Parses one Unix entry. The returned length includes the path terminator
// or the leading NUL of an abstract name. The buffer is unspecified on failure.
parse_address :: proc(entry: string, sun_path: []byte) -> (int, bool) {
	for &b in sun_path do b = 0
	if len(sun_path) < 2 || !strings.has_prefix(entry, "unix:") do return 0, false
	vars := entry[len("unix:"):]
	path, abstract: string
	for vars != "" {
		pair, _, rest := strings.partition(vars, ",")
		vars = rest
		key, _, value := strings.partition(pair, "=")
		switch key {
		case "path": path = value
		case "abstract": abstract = value
		}
	}
	if path != "" && abstract != "" do return 0, false
	n: int
	ok: bool
	if path != "" {
		n, ok = decode_address(sun_path[:len(sun_path)-1], path, false)
	} else {
		n, ok = decode_address(sun_path[1:], abstract, true)
	}
	if !ok do return 0, false
	return n + 1, true
}
