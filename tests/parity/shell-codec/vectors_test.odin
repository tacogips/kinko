#+test
package parity_shell_codec

import "core:mem"
import "core:strings"
import "core:testing"

import "../../../src/fault"
import "../../../src/gostd"
import "../../../src/secret"
import "../../../src/shell"

decode_vector :: proc(raw: string, allocator: mem.Allocator) -> string {
	if raw == "-" do return ""
	data, _, err := gostd.base64_decode(raw, allocator)
	assert(err == .None)
	return string(data)
}

check_entries :: proc(t: ^testing.T, got: map[string]string, packed: string, allocator: mem.Allocator) -> bool {
	expected := 0
	rest := "" if packed == "-" else packed
	for field in strings.split_iterator(&rest, ",") {
		entry := field
		key, _ := strings.split_iterator(&entry, ":")
		value := decode_vector(entry, allocator)
		got_value, found := got[key]
		if !testing.expect(t, found && got_value == value, "import differs from Go") do return false
		expected += 1
	}
	return testing.expect_value(t, len(got), expected)
}

@(test)
TestGoImportVectors :: proc(t: ^testing.T) {
	table := #load("../../vectors/shell-codec/go_import.tsv", string)
	row_number := 0
	for record in strings.split_iterator(&table, "\n") {
		row := record
		row_number += 1
		fields: [6]string
		for &field in fields do field, _ = strings.split_iterator(&row, "\t")
		arena: secret.Arena
		secret.arena_init(&arena, context.allocator)
		defer secret.arena_destroy(&arena)
		a := secret.arena_allocator(&arena)
		mode, name_err := shell.normalize_shell(fields[0], context.allocator)
		assert(name_err.kind == .None)
		content := decode_vector(fields[2], a)
		expected_error := decode_vector(fields[3], a)
		got, err := shell.parse_import(mode, content, fields[1] == "true", a, context.allocator)
		defer fault.destroy(&err)
		if !testing.expectf(t, err.text == expected_error, "Go scanner vector %d, want error %q, got %q",
			row_number, expected_error, err.text) {
			continue
		}
		if expected_error != "" {
			testing.expect_value(t, err.code, fault.EXIT_POLICY)
			testing.expect(t, got.shared == nil && got.repo == nil)
		} else {
			testing.expectf(t, check_entries(t, got.shared, fields[4], a) &&
				check_entries(t, got.repo, fields[5], a), "Go scanner vector %d", row_number)
		}
	}
	testing.expect_value(t, row_number, 1035)
}

@(test)
TestGoCodecVectors :: proc(t: ^testing.T) {
	table := #load("../../vectors/shell-codec/go_codecs.tsv", string)
	row_number := 0
	for record in strings.split_iterator(&table, "\n") {
		row := record
		row_number += 1
		fields: [5]string
		for &field in fields do field, _ = strings.split_iterator(&row, "\t")
		arena: secret.Arena
		secret.arena_init(&arena, context.allocator)
		defer secret.arena_destroy(&arena)
		a := secret.arena_allocator(&arena)
		left, right, expected := decode_vector(fields[2], a), decode_vector(fields[3], a), decode_vector(fields[4], a)
		if fields[0] == "normalize" {
			mode, err := shell.normalize_shell(left, context.allocator)
			defer fault.destroy(&err)
			testing.expect_value(t, err.text, right)
			testing.expect_value(t, err.code, fault.EXIT_POLICY if right != "" else 0)
			if right == "" {
				switch expected {
				case "posix": testing.expect_value(t, mode, shell.Shell.Posix)
				case "fish": testing.expect_value(t, mode, shell.Shell.Fish)
				case "nu": testing.expect_value(t, mode, shell.Shell.Nu)
				case: testing.expect(t, false, "bad normalization vector")
				}
			}
			continue
		}
		b, alloc_err := strings.builder_make(a)
		assert(alloc_err == nil)
		defer strings.builder_destroy(&b)
		err: fault.Error
		defer fault.destroy(&err)
		switch fields[0] {
		case "assignment":
			mode, name_err := shell.normalize_shell(fields[1], context.allocator)
			assert(name_err.kind == .None)
			err = shell.render_assignment(&b, mode, left, right)
		case "scope":
			err = shell.render_scope_comments(&b, .Repo, left, right)
		case:
			testing.expect(t, false, "bad codec vector")
		}
		testing.expect_value(t, err.text, "")
		testing.expectf(t, strings.to_string(b) == expected, "Go codec vector %d", row_number)
	}
	testing.expect_value(t, row_number, 51)
}
