#+test
package parity_shell_codec

import "core:mem"
import "core:strings"
import "core:testing"

import "../../../src/fault"
import "../../../src/secret"
import "../../../src/shell"

expect_import :: proc(t: ^testing.T, mode: shell.Shell, content, key, value: string, label := "") {
	arena: secret.Arena
	secret.arena_init(&arena, context.allocator)
	defer secret.arena_destroy(&arena)
	got, err := shell.parse_import(mode, content, true, secret.arena_allocator(&arena), context.allocator)
	defer fault.destroy(&err)
	testing.expect_value(t, err.text, "")
	got_value, found := got.repo[key]
	testing.expectf(t, found && got_value == value, "%s: repository value differs for %s", label, key)
}

round_trip :: proc(t: ^testing.T, mode: shell.Shell, key, value: string, label := "") {
	arena: secret.Arena
	secret.arena_init(&arena, context.allocator)
	defer secret.arena_destroy(&arena)
	a := secret.arena_allocator(&arena)
	b, err := strings.builder_make(a)
	if !testing.expect_value(t, err, nil) do return
	defer strings.builder_destroy(&b)
	render_err := shell.render_assignment(&b, mode, key, value)
	defer fault.destroy(&render_err)
	if !testing.expect_value(t, render_err.text, "") do return
	if _, alloc_err := strings.write_byte(&b, '\n'); !testing.expect_value(t, alloc_err, nil) do return
	expect_import(t, mode, strings.to_string(b), key, value, label)
}

expect_import_error :: proc(t: ^testing.T, mode: shell.Shell, content, reason: string, line := "1", label := "") {
	arena: secret.Arena
	secret.arena_init(&arena, context.allocator)
	defer secret.arena_destroy(&arena)
	parsed, err := shell.parse_import(mode, content, true, secret.arena_allocator(&arena), context.allocator)
	defer fault.destroy(&err)
	testing.expect_value(t, err.kind, fault.Kind.Syntax)
	testing.expect_value(t, err.code, fault.EXIT_POLICY)
	reported := err.text
	_, found := strings.split_iterator(&reported, ", line=")
	line_text, suffix_found := strings.split_iterator(&reported, "): ")
	testing.expect(t, found && suffix_found && line_text == line, "wrong starting line")
	testing.expectf(t, reported == reason, "%s: wrong error reason", label)
	testing.expect_value(t, err.cause, "")
	testing.expect(t, parsed.shared == nil && parsed.repo == nil, "published partial import")
}

@(test)
TestParseImportAssignments_PosixRoundTrip :: proc(t: ^testing.T) {
	round_trip(t, .Posix, "API_KEY", "a'b")
}

@(test)
TestParseImportAssignments_FishRoundTrip :: proc(t: ^testing.T) {
	round_trip(t, .Fish, "DB_URL", "postgres://a b")
}

@(test)
TestParseImportAssignments_FishEscapes :: proc(t: ^testing.T) {
	cases := [?]struct { name, value: string }{
		{"trailing backslash", `C:\path\`},
		{"doubled backslash", `C:\\path`},
		{"embedded single quote", "can't"},
	}
	for tc in cases do round_trip(t, .Fish, "VALUE", tc.value, tc.name)
}

@(test)
TestParseImportAssignments_FishRejectsInvalidEscapes :: proc(t: ^testing.T) {
	expect_import_error(t, .Fish, "set -gx VALUE 'abc\\';\n", "unterminated quoted value", label="trailing backslash")
	expect_import_error(t, .Fish, "set -gx VALUE 'abc\\n';\n", "unsupported escape sequence", label="unsupported escape")
}

@(test)
TestParseImportAssignments_NuRoundTrip :: proc(t: ^testing.T) {
	round_trip(t, .Nu, "MSG", "hi\nthere")
}

@(test)
TestParseImportAssignments_RedactsRawInput :: proc(t: ^testing.T) {
	arena: secret.Arena
	secret.arena_init(&arena, context.allocator)
	defer secret.arena_destroy(&arena)
	payload :: "export API_KEY=TOPSECRET trailing-token\n"
	_, err := shell.parse_import(.Posix, payload, true, secret.arena_allocator(&arena), context.allocator)
	defer fault.destroy(&err)
	testing.expect_value(t, err.code, fault.EXIT_POLICY)
	testing.expect(t, strings.has_prefix(err.text, "import parse error (shell=posix, line=1): "))
	testing.expect(t, !strings.contains(err.text, "TOPSECRET") && !strings.contains(err.text, "export API_KEY="))
	testing.expect_value(t, err.cause, "")
}

@(test)
TestParseImportAssignments_PosixCommonFormats :: proc(t: ^testing.T) {
	cases := [?]struct { name, line, key, value: string }{
		{"export unquoted", "export AWS_PROFILE=my-profile\n", "AWS_PROFILE", "my-profile"},
		{"export single quoted", "export API_KEY='abc123'\n", "API_KEY", "abc123"},
		{"export double quoted", "export API_KEY=\"abc123\"\n", "API_KEY", "abc123"},
		{"plain assignment", "PLAIN_KEY=plain\n", "PLAIN_KEY", "plain"},
		{"empty value", "export EMPTY=\n", "EMPTY", ""},
	}
	for tc in cases do expect_import(t, .Posix, tc.line, tc.key, tc.value, tc.name)
}

@(test)
TestParseImportAssignments_PreservesQuotedWhitespace :: proc(t: ^testing.T) {
	expect_import(t, .Posix, "export SPACED='  value  '\n", "SPACED", "  value  ")
}

@(test)
TestParseImportAssignments_LongLine :: proc(t: ^testing.T) {
	value, err := make([]byte, 11 * 1024 * 1024, context.allocator)
	if !testing.expect_value(t, err, nil) do return
	defer delete(value, context.allocator)
	mem.set(raw_data(value), 'a', len(value))
	round_trip(t, .Posix, "BIG", string(value))
}

@(test)
TestParseImportAssignments_IgnoresCommentLines :: proc(t: ^testing.T) {
	expect_import(t, .Posix,
		"# shared keys\nexport API_KEY='shared'\n# repository-specific keys\nexport API_KEY='repo'\n",
		"API_KEY", "repo")
}

@(test)
TestParseImportScopes_OnlyExplicitMarkersSwitchScope :: proc(t: ^testing.T) {
	arena: secret.Arena
	secret.arena_init(&arena, context.allocator)
	defer secret.arena_destroy(&arena)
	doc :: "# shared keys\nexport K='plain-comment'\n# kinko:scope=shared\nexport K='shared'\n" +
	       "# repository-specific keys\nexport K='still-shared'\n# kinko:scope=repo\nexport K='repo'\n"
	got, err := shell.parse_import(.Posix, doc, true, secret.arena_allocator(&arena), context.allocator)
	defer fault.destroy(&err)
	testing.expect_value(t, err.text, "")
	testing.expect_value(t, got.shared["K"], "still-shared")
	testing.expect_value(t, got.repo["K"], "repo")
}
