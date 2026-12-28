package bws

import "core:mem"
import "core:strings"

REDACTED :: "[REDACTED]"

// Both sensitive strings and intermediate replacements stay in the call arena.
redact :: proc(input, token, value: string, a: mem.Allocator) -> (output: string, err: mem.Allocator_Error) {
	s := input
	first, second := token, value
	if len(value) > len(token) do first, second = value, token
	for part in ([?]string{first, second}) {
		if part == "" do continue
		count := strings.count(s, part)
		if count == 0 do continue
		buf := make([]byte, len(s) + count * (len(REDACTED) - len(part)), a) or_return
		rest := s
		n := 0
		for _ in 0..<count {
			i := strings.index(rest, part)
			n += copy(buf[n:], rest[:i])
			n += copy(buf[n:], REDACTED)
			rest = rest[i + len(part):]
		}
		copy(buf[n:], rest)
		s = string(buf)
	}
	return s, nil
}
