#+vet explicit-allocators
package shell

import "core:mem"
import "core:strings"
import "core:unicode"

import "../fault"
import "../gostd"
import "../secrets/keys"

Shell :: enum u8 { Posix, Fish, Nu }
Scope :: enum u8 { Repo, Shared }

SCOPE_PREFIX :: "kinko:scope="
REPO_MARKER :: SCOPE_PREFIX + "repo"
SHARED_MARKER :: SCOPE_PREFIX + "shared"

normalize_shell :: proc(name: string, allocator: mem.Allocator) -> (Shell, fault.Error) {
	normalized := gostd.trim_space(name)
	aliases := [?]string{"posix", "sh", "bash", "zsh", "fish", "nu", "nushell"}
	for alias in aliases {
		if !lower_equals(normalized, alias) do continue
		switch alias {
		case "fish": return .Fish, {}
		case "nu", "nushell": return .Nu, {}
		case: return .Posix, {}
		}
	}
	quoted, err := gostd.quote(name, allocator)
	if err != nil do return {}, fault.out_of_memory(fault.EXIT_POLICY)
	defer delete(quoted, allocator)
	message, message_err := strings.concatenate({"unsupported shell ", quoted}, allocator)
	if message_err != nil do return {}, fault.out_of_memory(fault.EXIT_POLICY)
	return {}, {kind = .Invalid, code = fault.EXIT_POLICY, text = message, allocator = allocator}
}

@(private)
shell_name :: proc(shell: Shell) -> string {
	#partial switch shell {
	case .Posix: return "posix"
	case .Fish: return "fish"
	case .Nu: return "nu"
	}
	return "unknown"
}

// The builder must use the caller's secret allocator. The inputs must outlive
// the call and may not alias the builder. This appends one line without LF.
// The error allocator must outlive the builder when returning an error from a handler.
render_assignment :: proc(b: ^strings.Builder, shell: Shell, key, value: string, allocator := context.allocator) -> fault.Error {
	assert(b.buf.allocator.procedure != nil && allocator.procedure != nil)
	err := keys.validate_env_key(key, allocator)
	if err.kind != .None do return fault.recode(err, fault.EXIT_IO)

	prefix, separator, suffix: string
	#partial switch shell {
	case .Posix: prefix, separator, suffix = "export ", "='", "'"
	case .Fish: prefix, separator, suffix = "set -gx ", " '", "';"
	case .Nu: prefix, separator, suffix = "$env.", " = \"", "\""
	case: return fault.fixed(fault.EXIT_IO, "unsupported normalized shell", .Invalid)
	}
	used := len(b.buf)
	extra := len(prefix) + len(separator) + len(suffix)
	if len(key) > max(int) - extra do return fault.out_of_memory(fault.EXIT_IO)
	extra += len(key)
	if len(value) > max(int) - extra do return fault.out_of_memory(fault.EXIT_IO)
	extra += len(value)
	for i in 0..<len(value) {
		replacement := escaped_byte(shell, value[i])
		if replacement != "" {
			delta := len(replacement) - 1
			if extra > max(int) - delta do return fault.out_of_memory(fault.EXIT_IO)
			extra += delta
		}
	}
	if extra > max(int) - used do return fault.out_of_memory(fault.EXIT_IO)
	if non_zero_resize(&b.buf, used + extra) != nil do return fault.out_of_memory(fault.EXIT_IO)

	at := used
	head := [3]string{prefix, key, separator}
	for part in head do at += copy(b.buf[at:], part)
	for i in 0..<len(value) {
		replacement := escaped_byte(shell, value[i])
		if replacement == "" {
			b.buf[at] = value[i]
			at += 1
		} else {
			at += copy(b.buf[at:], replacement)
		}
	}
	copy(b.buf[at:], suffix)
	return {}
}

@(private)
escaped_byte :: proc(shell: Shell, c: byte) -> string {
	switch shell {
	case .Posix:
		if c == '\'' do return "'\"'\"'"
	case .Fish:
		switch c {
		case '\\': return "\\\\"
		case '\'': return "\\'"
		}
	case .Nu:
		switch c {
		case '\\': return "\\\\"
		case '"': return "\\\""
		case '\n': return "\\n"
		case '\r': return "\\r"
		case '\t': return "\\t"
		}
	}
	return ""
}

// Appends the marker and title, each terminated by LF. The caller skips empty scopes.
render_scope_comments :: proc(b: ^strings.Builder, scope: Scope, profile, path: string) -> fault.Error {
	allocator := b.buf.allocator
	assert(allocator.procedure != nil)
	if scope == .Shared {
		return append_scope_comment(b, {"# " + SHARED_MARKER + "\n# shared keys\n"})
	}
	title, title_err := strings.concatenate({"repository-specific keys (profile=", profile, " path=", path, ")"}, allocator)
	if title_err != nil do return fault.out_of_memory(fault.EXIT_IO)
	defer delete(title, allocator)
	quoted, quote_err := gostd.quote(title, allocator)
	if quote_err != nil do return fault.out_of_memory(fault.EXIT_IO)
	defer delete(quoted, allocator)

	return append_scope_comment(b, {"# " + REPO_MARKER + "\n# ", quoted[1:len(quoted)-1], "\n"})
}

@(private)
append_scope_comment :: proc(b: ^strings.Builder, parts: []string) -> fault.Error {
	used := len(b.buf)
	end := used
	for part in parts {
		if len(part) > max(int) - end do return fault.out_of_memory(fault.EXIT_IO)
		end += len(part)
	}
	if non_zero_resize(&b.buf, end) != nil do return fault.out_of_memory(fault.EXIT_IO)
	for part in parts do used += copy(b.buf[used:], part)
	return {}
}

// Go lowercases with simple Unicode mappings, including Kelvin sign in a marker.
@(private)
lower_prefix :: proc(text, ascii: string) -> (consumed: int, matched: bool) {
	for r, index in text {
		if consumed == len(ascii) do return index, true
		if unicode.to_lower(r) != rune(ascii[consumed]) do return 0, false
		consumed += 1
	}
	return len(text), consumed == len(ascii)
}

@(private)
lower_equals :: proc(text, ascii: string) -> bool {
	n, ok := lower_prefix(text, ascii)
	return ok && n == len(text)
}
