package kinko_sync

import "core:strings"
import "core:unicode/utf8"

// path.Match of Go 1.27.3. bad: the pattern is malformed.
glob_match :: proc(pattern, name: string) -> (matched, bad: bool) {
	pattern, name := pattern, name
	outer: for len(pattern) > 0 {
		star: bool
		chunk: string
		star, chunk, pattern = scan_chunk(pattern)
		if star && chunk == "" { return strings.index_byte(name, '/') < 0, false }
		rest, ok, broken := match_chunk(chunk, name)
		if ok && (len(rest) == 0 || len(pattern) > 0) { name = rest; continue }
		if broken { return false, true }
		if star {
			for i := 0; i < len(name) && name[i] != '/'; i += 1 {
				rest, ok, broken = match_chunk(chunk, name[i+1:])
				if ok {
					if len(pattern) == 0 && len(rest) > 0 { continue }
					name = rest
					continue outer
				}
				if broken { return false, true }
			}
		}
		for len(pattern) > 0 {
			_, chunk, pattern = scan_chunk(pattern)
			if _, _, broken = match_chunk(chunk, ""); broken { return false, true }
		}
		return false, false
	}
	return len(name) == 0, false
}

scan_chunk :: proc(pattern: string) -> (star: bool, chunk, rest: string) {
	p := pattern
	for len(p) > 0 && p[0] == '*' { p = p[1:]; star = true }
	in_range := false
	for i := 0; i < len(p); i += 1 {
		switch p[i] {
		case '\\': if i+1 < len(p) { i += 1 }
		case '[': in_range = true
		case ']': in_range = false
		case '*': if !in_range { return star, p[:i], p[i:] }
		}
	}
	return star, p, ""
}

match_chunk :: proc(chunk, s: string) -> (rest: string, ok, bad: bool) {
	chunk, s := chunk, s
	failed := false
	for len(chunk) > 0 {
		failed = failed || len(s) == 0
		switch chunk[0] {
		case '[':
			r: rune
			if !failed { n: int; r, n = utf8.decode_rune_in_string(s); s = s[n:] }
			chunk = chunk[1:]
			negated := len(chunk) > 0 && chunk[0] == '^'
			if negated { chunk = chunk[1:] }
			hit := false
			for count := 0; ; count += 1 {
				if len(chunk) > 0 && chunk[0] == ']' && count > 0 { chunk = chunk[1:]; break }
				lo, hi: rune
				lo, chunk, bad = class_rune(chunk)
				if bad { return "", false, true }
				hi = lo
				if chunk[0] == '-' {
					hi, chunk, bad = class_rune(chunk[1:])
					if bad { return "", false, true }
				}
				hit = hit || (lo <= r && r <= hi)
			}
			failed = failed || hit == negated
		case '?':
			if !failed {
				failed = s[0] == '/'
				_, n := utf8.decode_rune_in_string(s)
				s = s[n:]
			}
			chunk = chunk[1:]
		case:
			if chunk[0] == '\\' {
				chunk = chunk[1:]
				if len(chunk) == 0 { return "", false, true }
			}
			if !failed { failed = chunk[0] != s[0]; s = s[1:] }
			chunk = chunk[1:]
		}
	}
	if failed { return "", false, false }
	return s, true, false
}

class_rune :: proc(chunk: string) -> (r: rune, rest: string, bad: bool) {
	chunk := chunk
	if len(chunk) == 0 || chunk[0] == '-' || chunk[0] == ']' { return 0, "", true }
	if chunk[0] == '\\' {
		chunk = chunk[1:]
		if len(chunk) == 0 { return 0, "", true }
	}
	n: int
	r, n = utf8.decode_rune_in_string(chunk)
	rest = chunk[n:]
	return r, rest, (r == utf8.RUNE_ERROR && n == 1) || len(rest) == 0
}
