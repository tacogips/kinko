#+test
package parity_shell_codec

import "core:log"
import "core:strings"
import "core:testing"
import "core:time"

import "../../../src/fault"
import "../../../src/secret"
import "../../../src/shell"

@(test)
TestParseImportAssignments_MultilineQuotedValueRoundTrip :: proc(t: ^testing.T) {
	modes := [2]shell.Shell{.Posix, .Fish}
	cases := [?]struct{ name, value: string }{
		{"single embedded newline", "line1\nline2"},
		{"embedded newline and single quote", "line1's\nline2"},
		{"trailing newline", "line1\nline2\n"},
		{"value is only a trailing newline", "value\n"},
	}
	for mode in modes {
		for tc in cases do round_trip(t, mode, "SOME_KEY", tc.value, tc.name)
	}
}

@(test)
TestParseImportAssignments_MultilineQuotedValueRoundTrip_MultiKeyDocument :: proc(t: ^testing.T) {
	modes := [2]shell.Shell{.Posix, .Fish}
	entries := [3]struct{key, value: string}{{"BEFORE", "plain"}, {"MULTI", "line1's\nline2"}, {"AFTER", "plain2"}}
	for mode in modes {
		arena: secret.Arena
		secret.arena_init(&arena, context.allocator)
		defer secret.arena_destroy(&arena)
		a := secret.arena_allocator(&arena)
		b, build_err := strings.builder_make(a)
		if !testing.expect_value(t, build_err, nil) do return
		defer strings.builder_destroy(&b)
		for entry in entries {
			err := shell.render_assignment(&b, mode, entry.key, entry.value)
			defer fault.destroy(&err)
			if !testing.expect_value(t, err.text, "") do return
			if _, alloc_err := strings.write_byte(&b, '\n'); !testing.expect_value(t, alloc_err, nil) do return
		}
		got, err := shell.parse_import(mode, strings.to_string(b), true, a, context.allocator)
		defer fault.destroy(&err)
		testing.expect_value(t, err.text, "")
		testing.expect_value(t, len(got.repo), 3)
		for entry in entries do testing.expect_value(t, got.repo[entry.key], entry.value)
	}
}

@(test)
TestParseImportAssignments_CRLFInsideQuotesUnchanged :: proc(t: ^testing.T) {
	expect_import(t, .Posix, "export CRLF='a\rb'\n", "CRLF", "a\rb")
	expect_import(t, .Fish, "set -gx CRLF 'a\rb';\n", "CRLF", "a\rb")
	expect_import(t, .Posix, "export CRLF=\"a\rb\"\n", "CRLF", "a\rb")
}

@(test)
TestParseImportScopes_UnterminatedMultilineValueCitesOriginalStartLine :: proc(t: ^testing.T) {
	tail :: "opening line four\nmore content\nmore content again\n"
	expect_import_error(t, .Posix, "export A=1\nexport B=2\n\nexport BROKEN='" + tail, "unterminated quoted value", "4", "posix single-quoted, EOF before closing quote")
	expect_import_error(t, .Fish, "set -gx A 'ok';\nset -gx B 'ok';\n\nset -gx BROKEN '" + tail, "unterminated quoted value", "4", "fish single-quoted, EOF before closing quote")
	expect_import_error(t, .Posix, "export A=1\nexport B=2\n\nexport BROKEN=\"" + tail, "unterminated quoted value", "4", "posix double-quoted, EOF before closing quote")
}

@(test)
TestParseImportAssignments_PosixDoubleQuoteEscapes :: proc(t: ^testing.T) {
	expect_import(t, .Posix, "export K=\"a\\\\b\\\"c\\$d\\`e\"\n", "K", "a\\b\"c$d`e")
}

@(test)
TestParseImportAssignments_PosixDoubleQuoteTrailingContentIsParseError :: proc(t: ^testing.T) {
	expect_import_error(t, .Posix, "K=\"a\"b\"\n",
		"unsupported assignment format (expected export KEY=value, export KEY='value', export KEY=\"value\", or KEY=value)")
}

@(test)
TestParseImportAssignments_PosixDoubleQuoteEscapedTrailingQuoteIsUnterminated :: proc(t: ^testing.T) {
	expect_import_error(t, .Posix, "K=\"abc\\\"\n", "unterminated quoted value")
}

measure_multiline :: proc(t: ^testing.T, lines: int) -> time.Duration {
	backing := context.allocator
	input, err := make([]byte, 2 * lines + 4, backing)
	if !testing.expect_value(t, err, nil) do return 0
	defer delete(input, backing)
	copy(input, "K='")
	for i in 0..<lines do copy(input[3+2*i:], "x\n")
	input[len(input)-1] = '\''
	arena: secret.Arena
	secret.arena_init(&arena, backing)
	defer secret.arena_destroy(&arena)

	start := time.tick_now()
	got, parse_err := shell.parse_import(.Posix, string(input), true, secret.arena_allocator(&arena), backing)
	elapsed := time.tick_since(start)
	defer fault.destroy(&parse_err)
	testing.expect_value(t, parse_err.text, "")
	testing.expect(t, got.repo["K"] == string(input[3:len(input)-1]), "incorrect long multiline value")
	return elapsed
}

@(test)
TestImportMultilineScaling :: proc(t: ^testing.T) {
	// Use the fastest of five interleaved pairs to reduce scheduling noise.
	small, large := time.Duration(max(i64)), time.Duration(max(i64))
	for _ in 0..<5 {
		small = min(small, measure_multiline(t, 10_000))
		large = min(large, measure_multiline(t, 100_000))
	}
	log.infof("10,000 lines %v, 100,000 lines %v", small, large)
	testing.expect(t, small > 0 && large > 0 && large <= 25 * small + 500 * time.Microsecond,
		"100,000 lines scaled much worse than linearly")
}
