#+vet explicit-allocators
package shell

import "core:mem"
import "core:strconv"
import "core:strings"

import "../fault"
import "../gostd"
import "../secrets/keys"

// Both maps, their keys and their values live until the caller wipes its arena.
Import_Scopes :: struct {
	shared, repo: map[string]string,
}

@(private)
UNTERMINATED :: "unterminated quoted value"
@(private)
ASSIGNMENT_FORMAT :: "unsupported assignment format"
@(private)
POSIX_FORMAT :: ASSIGNMENT_FORMAT + " (expected export KEY=value, export KEY='value', export KEY=\"value\", or KEY=value)"
@(private)
SINGLE_ESCAPE :: "\"'\""

// The content is borrowed only during the call. The secret allocator owns all
// parsed data, including any partial work on failure. Errors use allocator.
parse_import :: proc(shell: Shell, content: string, allow_shared: bool, secret, allocator: mem.Allocator) -> (Import_Scopes, fault.Error) {
	assert(secret.procedure != nil && allocator.procedure != nil)
	out: Import_Scopes
	scope := Scope.Repo
	offset, line_no := 0, 1
	for offset < len(content) {
		line_start := line_no
		first_end := offset + physical_line_len(content[offset:])
		line := gostd.trim_space(content[offset:first_end])
		end := first_end
		switch {
		case line == "":
		case line[0] == '#':
			reason := read_scope_marker(line[1:], allow_shared, &scope)
			if reason != "" do return {}, import_error(shell, line_start, reason, allocator)
		case:
			key, raw, reason := assignment_fields(shell, line)
			if reason != "" do return {}, import_error(shell, line_start, reason, allocator)
			value, consumed, value_reason, alloc_err := read_value(shell, raw, content[first_end:], secret)
			if alloc_err != nil do return {}, fault.out_of_memory(fault.EXIT_POLICY)
			if value_reason != "" do return {}, import_error(shell, line_start, value_reason, allocator)
			if consumed != 0 {
				line_no += strings.count(content[first_end:first_end+consumed], "\n")
				end = first_end + consumed + physical_line_len(content[first_end+consumed:])
			}
			target := &out.shared if scope == .Shared else &out.repo
			if target^ == nil {
				target^ = make(map[string]string, secret)
			}
			owned_key, key_err := strings.clone(key, secret)
			if key_err != nil do return {}, fault.out_of_memory(fault.EXIT_POLICY)
			if _, insert_err := map_insert(target, owned_key, value); insert_err != nil {
				return {}, fault.out_of_memory(fault.EXIT_POLICY)
			}
		}
		if end == len(content) do break
		offset = end + 1
		line_no += 1
	}
	return out, {}
}

@(private)
physical_line_len :: proc(text: string) -> int {
	end := strings.index_byte(text, '\n')
	return len(text) if end < 0 else end
}

@(private)
import_error :: proc(shell: Shell, line: int, reason: string, allocator: mem.Allocator) -> fault.Error {
	digits: [24]byte
	number, ok := strconv.write_int(digits[:], i64(line), 10)
	assert(ok)
	message, err := strings.concatenate({"import parse error (shell=", shell_name(shell), ", line=", number, "): ", reason}, allocator)
	if err != nil do return fault.out_of_memory(fault.EXIT_POLICY)
	return {kind = .Syntax, code = fault.EXIT_POLICY, text = message, allocator = allocator}
}

@(private)
read_scope_marker :: proc(comment: string, allow_shared: bool, scope: ^Scope) -> string {
	trimmed := gostd.trim_space(comment)
	n, marker := lower_prefix(trimmed, SCOPE_PREFIX)
	if !marker do return ""
	value := trimmed[n:]
	switch {
	case lower_equals(value, "shared"):
		if !allow_shared do return "shared scope markers require --allow-shared"
		scope^ = .Shared
	case lower_equals(value, "repo"):
		scope^ = .Repo
	case:
		return "invalid scope marker"
	}
	return ""
}

@(private)
assignment_fields :: proc(shell: Shell, line: string) -> (key, raw, reason: string) {
	body := line
	format := ASSIGNMENT_FORMAT
	#partial switch shell {
	case .Posix:
		format = POSIX_FORMAT
		if strings.has_prefix(body, "export") && (len(body) == 6 || is_ascii_space(body[6])) {
			body = gostd.trim_space(body[6:])
		}
	case .Fish:
		prefix :: "set -gx "
		if !strings.has_prefix(body, prefix) do return "", "", format
		body = strings.trim_left(body[len(prefix):], " \t")
		sep := 0
		for sep < len(body) && body[sep] != ' ' && body[sep] != '\t' do sep += 1
		if sep == len(body) do return "", "", format
		if !keys.is_env_key(body[:sep]) do return "", "", "invalid key syntax"
		return body[:sep], strings.trim_left(body[sep+1:], " \t"), ""
	case .Nu:
		prefix :: "$env."
		if !strings.has_prefix(body, prefix) do return "", "", format
		body = body[len(prefix):]
	case:
		return "", "", "unsupported shell parser"
	}
	eq := strings.index_byte(body, '=')
	if eq <= 0 do return "", "", format
	key = gostd.trim_space(body[:eq])
	if !keys.is_env_key(key) do return "", "", "invalid key syntax"
	return key, gostd.trim_space(body[eq+1:]), ""
}

@(private)
is_ascii_space :: proc(b: byte) -> bool {
	return b == ' ' || b == '\t' || b == '\n' || b == '\r'
}

@(private)
Quote_Form :: enum { Posix_Single, Posix_Double, Fish, Nu }

@(private)
read_value :: proc(shell: Shell, raw, continuation: string, secret: mem.Allocator) -> (string, int, string, mem.Allocator_Error) {
	form: Quote_Form
	first := raw
	tail := continuation
	#partial switch shell {
	case .Posix:
		switch {
		case raw != "" && raw[0] == '\'': form = .Posix_Single
		case raw != "" && raw[0] == '"': form = .Posix_Double
		case:
			for i in 0..<len(raw) {
				if raw[i] == ' ' || raw[i] == '\t' do return "", 0, POSIX_FORMAT, nil
			}
			value, err := strings.clone(raw, secret)
			return value, 0, "", err
		}
	case .Fish:
		if raw == "" || raw[0] != '\'' do return "", 0, UNTERMINATED, nil
		form = .Fish
	case .Nu:
		if len(raw) < 2 || raw[0] != '"' || raw[len(raw)-1] != '"' {
			return "", 0, UNTERMINATED, nil
		}
		form = .Nu
		first = raw[:len(raw)-1]
		tail = ""
	}
	size, consumed, reason := scan_quoted(form, first[1:], tail, nil)
	if reason != "" do return "", 0, reason, nil
	if size == 0 do return "", consumed, "", nil
	value, err := make([]byte, size, secret)
	if err != nil do return "", 0, "", err
	scan_quoted(form, first[1:], tail, value)
	return string(value), consumed, "", nil
}

// The first span is trimmed by the line parser. The second starts at the
// first physical LF and retains all subsequent raw bytes. Each pass only
// visits the current token and its trailer. A nil destination sizes the token.
@(private)
scan_quoted :: proc(form: Quote_Form, first, tail: string, output: []byte) -> (size, consumed: int, reason: string) {
	single := form == .Posix_Single
	quote: byte = '\'' if single || form == .Fish else '"'
	span := first
	in_tail := false
	for {
		if span == "" {
			if form == .Nu do return size, 0, ""
			if in_tail || tail == "" do return 0, 0, UNTERMINATED
			span = tail
			in_tail = true
		}
		// Copy literal stretches together, including embedded LF and CR.
		run := len(span)
		if single {
			if index := strings.index_byte(span, quote); index >= 0 do run = index
		} else {
			run = 0
			for run < len(span) && span[run] != quote && span[run] != '\\' do run += 1
		}
		if output != nil do copy(output[size:], span[:run])
		size += run
		span = span[run:]
		if span == "" do continue

		b := span[0]
		span = span[1:]
		if b == quote {
			if form == .Nu do return 0, 0, ASSIGNMENT_FORMAT
			if single && strings.has_prefix(span, SINGLE_ESCAPE) {
				if len(span) <= len(SINGLE_ESCAPE) || span[len(SINGLE_ESCAPE)] != '\'' {
					return 0, 0, POSIX_FORMAT
				}
				if output != nil do output[size] = '\''
				size += 1
				span = span[len(SINGLE_ESCAPE)+1:]
				continue
			}
			if in_tail do consumed = len(tail) - len(span)
			remaining := tail if !in_tail else ""
			return size, consumed, quoted_trailer(form, span, remaining)
		}

		if span == "" {
			if form == .Nu do return 0, 0, "invalid escape sequence"
			if in_tail || tail == "" do return 0, 0, UNTERMINATED
			span = tail
			in_tail = true
		}
		next := span[0]
		span = span[1:]
		decoded, valid := decode_escape(form, next)
		if !valid {
			switch form {
			case .Fish: return 0, 0, "unsupported escape sequence"
			case .Nu: return 0, 0, "invalid escape sequence"
			case .Posix_Double:
				if output != nil do output[size] = '\\'
				size += 1
				decoded = next
			case .Posix_Single: unreachable()
			}
		}
		if output != nil do output[size] = decoded
		size += 1
	}
}

@(private)
quoted_trailer :: proc(form: Quote_Form, span, continuation: string) -> string {
	end := physical_line_len(span)
	line := span[:end]
	if form == .Posix_Single {
		trailer := strings.trim_right_proc(line, gostd.is_space)
		if trailer == "" do return ""
		if strings.has_prefix(SINGLE_ESCAPE, trailer) &&
		   gostd.trim_space(span[end:]) == "" && gostd.trim_space(continuation) == "" {
			return UNTERMINATED
		}
		return "invalid single-quote sequence"
	}
	if form == .Fish {
		return "" if strings.trim(line, " \t\r") == ";" else ASSIGNMENT_FORMAT
	}
	return "" if gostd.trim_space(line) == "" else POSIX_FORMAT
}

@(private)
decode_escape :: proc(form: Quote_Form, escaped: byte) -> (byte, bool) {
	if escaped == '\\' do return escaped, true
	#partial switch form {
	case .Fish: return escaped, escaped == '\''
	case .Posix_Double: return escaped, escaped == '"' || escaped == '$' || escaped == 0x60
	case .Nu:
		switch escaped {
		case '"': return '"', true
		case 'n': return '\n', true
		case 'r': return '\r', true
		case 't': return '\t', true
		}
	}
	return 0, false
}
