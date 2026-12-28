package provider

import "core:mem"
import "core:strings"
import "core:unicode"
import "../fault"
import "../gostd"

Class :: enum u8 { None, Rejected, Transient, Timeout, Bad_Response, Not_Found, Refused }
Fault :: struct { err: fault.Error, class: Class, retry_after_s: i64 }

retryable :: proc(f: Fault) -> bool { return f.class == .Transient || f.class == .Timeout }
outcome_unknown :: proc(f: Fault) -> bool { return f.class == .Timeout || f.class == .Bad_Response }

require :: proc(p: ^Provider, needed: Capabilities, allocator: mem.Allocator) -> Fault {
	if p == nil {
		return {err = fault.fixed(11, "sync provider capability unavailable: provider is not configured"), class = .Refused}
	}
	for c in Capability {
		if c in needed && c not_in p.capabilities {
			return {err = message(11, {"sync provider capability unavailable: ", capability_name(c)}, allocator), class = .Refused}
		}
	}
	return {}
}

payload_supported :: proc(kind: string, allocator: mem.Allocator) -> fault.Error {
	if kind == "secret-entry/v1" do return {}
	q, ae := gostd.quote(kind, allocator)
	if ae != nil do return fault.out_of_memory()
	defer delete(q, allocator)
	return message(1, {"unsupported sync payload: ", q}, allocator)
}

message :: proc(code: int, parts: []string, allocator: mem.Allocator) -> fault.Error {
	text, ae := strings.concatenate(parts, allocator)
	if ae != nil do return fault.out_of_memory(code)
	return {kind = .Other, code = code, text = text, allocator = allocator}
}

classify_text :: proc(text: string) -> (transient: bool, retry_after_s: i64) {
	// All markers are ASCII. Avoid allocating a copy of captured error output.
	for marker in ([?]string{"authentication", "unauthorized", "forbidden", "permission", "validation", "invalid", "conflict"}) {
		if marker_index(text, marker) >= 0 do return false, 0
	}
	for marker in ([?]string{"rate limit", "too many requests", "status 429", "status code 429"}) {
		if marker_index(text, marker) >= 0 do transient = true
	}
	for marker in ([?]string{"status 5", "status code 5"}) {
		rest := text
		for {
			start := marker_index(rest, marker)
			if start < 0 do break
			rest = rest[start + len(marker):]
			if len(rest) >= 2 && decimal(rest[0]) && decimal(rest[1]) {
				transient = true
				break
			}
		}
	}
	for marker in ([?]string{"retry-after:", "retry after"}) {
		start := marker_index(text, marker)
		if start < 0 do continue
		first := gostd.trim_space(text[start + len(marker):])
		for r, i in first {
			if gostd.is_space(r) {
				first = first[:i]
				break
			}
		}
		seconds, ok := retry_seconds(strings.trim(first, " ,;"))
		if ok do return transient, seconds
	}
	return transient, 0
}

marker_index :: proc(s, marker: string) -> int {
	for i in 0..<len(s) {
		n := i
		for r in s[i:] {
			if unicode.to_lower(r) != rune(marker[n - i]) do break
			n += 1
			if n - i == len(marker) {
				// Retry and status markers end with an ASCII byte.
				return i
			}
		}
	}
	return -1
}

decimal :: proc(b: byte) -> bool { return b >= '0' && b <= '9' }

retry_seconds :: proc(input: string) -> (i64, bool) {
	s := input
	negative := strings.has_prefix(s, "-")
	if negative || strings.has_prefix(s, "+") do s = s[1:]
	if s == "" do return 0, false
	n: i64
	for b in transmute([]byte)s {
		if !decimal(b) do return 0, false
		d := i64(b - '0')
		if n > (max(i64) - d) / 10 do return 0, false
		n = n * 10 + d
	}
	return n, !negative || n == 0
}
