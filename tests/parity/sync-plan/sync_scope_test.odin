package parity_sync_plan

import "core:mem"
import "core:mem/virtual"
import "core:strings"
import "core:testing"
import "../../../src/bws/format"
import "../../../src/fault"
import "../../../src/sync/model"

@(test)
TestDeriveScopeHashFixedVectorsAndSeparation :: proc(t: ^testing.T) {
	hash := format.scope_hash(1, "", "shared", "")
	testing.expect_value(t, string(hash[:]), "402883a7")
	when ODIN_OS != .Windows {
		path := format.scope_hash(1, "p<1>", "path", "/w/é&")
		other := format.scope_hash(1, "p<2>", "path", "/w/é&")
		testing.expect_value(t, string(path[:]), "d238664a")
		testing.expect(t, path != other && other != hash)
	}
}

@(test)
TestDeriveScopeHashNormalizesTrailingSlash :: proc(t: ^testing.T) {
	when ODIN_OS != .Windows {
		testing.expect(t, format.scope_hash(1, "profile", "path", "/fixture/project/") == format.scope_hash(1, "profile", "path", "/fixture/project"))
	}
}

@(test)
TestBWSSecretNameRoundTrip :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	c := context_for(&format.FORMAT, a)
	id := id_for(c, "_KEY_2")
	name := format.build_name(1, id, a)
	hash, key, ok := format.parse_name(MACHINE, name)
	testing.expect(t, ok)
	testing.expect_value(t, hash, "402883a7")
	testing.expect_value(t, key, "_KEY_2")
	invalid := [?]string{"0123456789abcdef_402883A7_KEY", "0123456789abcdef_402883a7_2KEY", "0123456789abcdef_402883a7_", "fedcba9876543210_402883a7_KEY"}
	for value in invalid {
		_, _, valid := format.parse_name(MACHINE, value)
		testing.expect(t, !valid)
	}
}

@(test)
TestDetectScopeHashCollisions :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	left, right := "/x", "/y"
	when ODIN_OS == .Windows {
		left, right = `\??\c:\x`, `\??\c:\y`
	}
	scopes := [?]model.Scope{{profile = "p", path = left}, {profile = "p", path = right}}
	testing.expect_value(t, format.check_scopes(scopes[:], a).text, "")
	err := format.check_scopes_with_hash(scopes[:], a, fake_scope_hash)
	testing.expect_value(t, err.code, 11)
	testing.expect(t, strings.has_prefix(err.text, "Scope hash collision 00000000 between"))
	when ODIN_OS != .Windows {
		testing.expect_value(t, err.text, `Scope hash collision 00000000 between profile="p" path="/x" and profile="p" path="/y".`)
	}
}


fake_scope_hash :: proc(_: int, _: string, _: string, _: string) -> [8]u8 {
	return {'0', '0', '0', '0', '0', '0', '0', '0'}
}

@(test)
check_scopes_preserves_invalid_scope_cause :: proc(t: ^testing.T) {
	err := format.check_scopes({{path = "/fixture"}}, context.allocator)
	defer fault.destroy(&err)
	testing.expect_value(t, err.code, fault.EXIT_POLICY)
	testing.expect_value(t, err.text, "Invalid sync scope.")
	testing.expect_value(t, err.cause, "path scope profile is required")
}

@(test)
check_name_error_survives_temp_allocator_reset :: proc(t: ^testing.T) {
	scratch: [1024]byte
	temp: mem.Arena
	mem.arena_init(&temp, scratch[:])
	context.temp_allocator = mem.arena_allocator(&temp)

	err := format.check_name(MACHINE, "0123456789abcdef_402883a7_KEY", {99, MACHINE, "", "shared", "", "KEY"})
	defer fault.destroy(&err)
	testing.expect_value(t, err.code, fault.EXIT_FAILURE)
	if !testing.expect_value(t, mem.free_all(context.temp_allocator), nil) do return
	reused, alloc_err := make([]byte, 512, context.temp_allocator)
	if !testing.expect_value(t, alloc_err, nil) do return
	for &b in reused do b = 'x'

	testing.expect_value(t, err.text, "unsupported kinko sync note format 99")
}

@(test)
TestBWSNoteEncodeParseAndVerify :: proc(t: ^testing.T) {
	when ODIN_OS != .Windows {
		arena: virtual.Arena
		a := arena_for(t, &arena)
		defer virtual.arena_destroy(&arena)
		n := format.Note{1, MACHINE, "p<1>", "path", "/w/é&/", "K1"}
		text, err := format.encode_note(n, a)
		testing.expect_value(t, err.text, "")
		testing.expect_value(t, text, `{"kinko_sync_format":1,"machine_id":"0123456789abcdef","profile":"p\u003c1\u003e","scope":"path","path":"/w/é\u0026","key":"K1"}`)
		got, parse_err := format.parse_note(text, a)
		testing.expect_value(t, parse_err.text, "")
		testing.expect_value(t, got.path, "/w/é&")
		testing.expect_value(t, format.check_name(MACHINE, "0123456789abcdef_d238664a_K1", n).text, "")
		testing.expect_value(t, format.check_name(MACHINE, "0123456789abcdef_d238664a_K2", got).text, "BWS note key does not match secret name")
		testing.expect_value(t, format.check_name(MACHINE, "0123456789abcdef_a238664a_K1", got).text, "BWS note scope does not match secret name")
		failure := Fail_Allocator{backing = context.allocator, fail_at = 0}
		failing := mem.Allocator{fail_allocation, &failure}
		testing.expect_value(t, format.check_name(MACHINE, "0123456789abcdef_d238664a_K1", n, failing).kind, .Out_Of_Memory)
	}
}

@(test)
TestBWSSharedNoteOmitsPathAndProfile :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	want :: `{"kinko_sync_format":1,"machine_id":"0123456789abcdef","scope":"shared","key":"KEY"}`
	text, err := format.encode_note({1, MACHINE, "", "shared", "", "KEY"}, a)
	testing.expect_value(t, err.text, "")
	testing.expect_value(t, text, want)
	_, err = format.encode_note({1, MACHINE, "bad", "shared", "", "KEY"}, a)
	testing.expect(t, strings.contains(err.text, "shared scope must not include"))
	parsed, parse_err := format.parse_note(`{"KINKO_SYNC_FORMAT":1,"Machine_ID":"0123456789abcdef","KEY":"OTHER","key":"KEY","scope":"shared"}`, a)
	testing.expect_value(t, parse_err.text, "")
	testing.expect_value(t, parsed.key, "KEY")
}

@(test)
TestParseBWSNoteRejectsMissingNote :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	_, err := format.parse_note(" \n\t ", a)
	testing.expect_value(t, err.text, "BWS note is missing")
	_, err = format.parse_note(`{"kinko_sync_format":2,"machine_id":"0123456789abcdef","scope":"shared","key":"KEY","zz":1}`, a)
	testing.expect_value(t, err.text, `parse BWS format-2 note: json: unknown field "zz"`)
	_, err = format.parse_note(`{"kinko_sync_format":1,"machine_id":"0123456789abcdef","scope":"shared","key":"KEY"}{}`, a)
	testing.expect_value(t, err.text, "parse BWS note: multiple JSON values")
}
