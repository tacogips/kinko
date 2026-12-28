#+test
package parity_shell_codec

import "core:mem"
import "core:strings"
import "core:testing"

import "../../../src/fault"
import "../../../src/secret"
import "../../../src/shell"
import "../../fixture"

@(test)
TestImportOwnsKeysAndValuesUntilArenaWipe :: proc(t: ^testing.T) {
	needle := transmute([]byte)string("PRIVATE_VALUE")
	needles := [1][]byte{needle}
	wiping: fixture.Wiping
	backing := fixture.wiping_allocator(&wiping, needles[:])
	arena: secret.Arena
	secret.arena_init(&arena, backing)
	defer secret.arena_destroy(&arena)

	input: [128]byte
	n := copy(input[:], "UNQUOTED=PRIVATE_VALUE\n# kinko:scope=shared\nQUOTED='PRIVATE_VALUE\ncontinued'\n")
	got, err := shell.parse_import(.Posix, string(input[:n]), true,
		secret.arena_allocator(&arena), context.allocator)
	defer fault.destroy(&err)
	if !testing.expect_value(t, err.text, "") do return
	mem.zero(&input, size_of(input))
	testing.expect_value(t, got.repo["UNQUOTED"], "PRIVATE_VALUE")
	testing.expect_value(t, got.shared["QUOTED"], "PRIVATE_VALUE\ncontinued")
	secret.arena_destroy(&arena)
	testing.expect(t, wiping.freed >= 6 && !wiping.failed, "arena did not wipe the imported strings")
}

Failing :: struct {
	backing: mem.Allocator,
	at, calls: int,
}

fail_allocation :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	state := (^Failing)(data)
	if mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed {
		state.calls += 1
		if state.calls == state.at do return nil, .Out_Of_Memory
	}
	return state.backing.procedure(state.backing.data, mode, size, alignment, old, old_size, loc)
}

@(test)
TestImportAllocationFailures :: proc(t: ^testing.T) {
	input :: "A='one'\nB=\"two\"\n# kinko:scope=shared\nA=three\nB=4\nC=''\n" +
	         "D=1\nE=2\nF=3\nG=4\nH=5\nI=6\nJ=7\nK=8\nL=9\nM=10\nN=11\nO=12\n"
	for at in 1..=100 {
		failing := Failing{context.allocator, at, 0}
		arena: secret.Arena
		secret.arena_init(&arena, {fail_allocation, &failing})
		defer secret.arena_destroy(&arena)
		got, err := shell.parse_import(.Posix, input, true, secret.arena_allocator(&arena), context.allocator)
		defer fault.destroy(&err)
		if err.kind == .None {
			testing.expect_value(t, len(got.repo), 2)
			testing.expect_value(t, len(got.shared), 15)
			testing.expect(t, failing.calls < at, "ignored a failed secret allocation")
			return
		}
		testing.expect_value(t, err.kind, fault.Kind.Out_Of_Memory)
		testing.expect_value(t, err.code, fault.EXIT_POLICY)
		testing.expect(t, got.repo == nil && got.shared == nil, "published partial import after allocation failure")
	}
	testing.expect(t, false, "failed to reach the successful allocation path")
}

@(test)
TestErrorAllocatorIsIndependentOfSecretArena :: proc(t: ^testing.T) {
	arena: secret.Arena
	secret.arena_init(&arena, context.allocator)
	defer secret.arena_destroy(&arena)
	a := secret.arena_allocator(&arena)
	b, alloc_err := strings.builder_make(a)
	assert(alloc_err == nil)

	render_err := shell.render_assignment(&b, .Posix, "BAD KEY", "PRIVATE_VALUE", context.allocator)
	defer fault.destroy(&render_err)
	_, import_err := shell.parse_import(.Posix, "PRIVATE_KEY='good'\n9PRIVATE_KEY=PRIVATE_VALUE", true, a, context.allocator)
	defer fault.destroy(&import_err)
	strings.builder_destroy(&b)
	secret.arena_destroy(&arena)
	testing.expect_value(t, render_err.text, "invalid environment key \"BAD KEY\"")
	testing.expect_value(t, render_err.code, fault.EXIT_IO)
	testing.expect_value(t, import_err.text, "import parse error (shell=posix, line=2): invalid key syntax")
	testing.expect_value(t, import_err.cause, "")

	failing := Failing{context.allocator, 1, 0}
	_, oom := shell.parse_import(.Posix, "9KEY=PRIVATE_VALUE", true, context.allocator, {fail_allocation, &failing})
	defer fault.destroy(&oom)
	testing.expect_value(t, oom.kind, fault.Kind.Out_Of_Memory)
	testing.expect_value(t, oom.code, fault.EXIT_POLICY)
}

@(test)
TestBuilderPublishesWholeLines :: proc(t: ^testing.T) {
	for at in 1..=5 {
		failing := Failing{context.allocator, 0, 0}
		b, err := strings.builder_make({fail_allocation, &failing})
		assert(err == nil)
		defer strings.builder_destroy(&b)
		_, err = strings.write_string(&b, "existing\n")
		assert(err == nil)
		failing.calls, failing.at = 0, at
		comment_err := shell.render_scope_comments(&b, .Repo, "profile", "/repo")
		defer fault.destroy(&comment_err)
		if comment_err.kind == .None {
			testing.expect_value(t, strings.to_string(b), "existing\n# kinko:scope=repo\n# repository-specific keys (profile=profile path=/repo)\n")
		} else {
			testing.expect_value(t, comment_err.kind, fault.Kind.Out_Of_Memory)
			testing.expect_value(t, strings.to_string(b), "existing\n")
		}
	}

	failing := Failing{context.allocator, 0, 0}
	b, err := strings.builder_make({fail_allocation, &failing})
	assert(err == nil)
	defer strings.builder_destroy(&b)
	_, err = strings.write_string(&b, "existing\n")
	assert(err == nil)
	failing.calls, failing.at = 0, 1
	assignment_err := shell.render_assignment(&b, .Nu, "KEY",
		"long value with escapes needed to make the buffer grow\t\n\n more padding than the initial capacity")
	defer fault.destroy(&assignment_err)
	testing.expect_value(t, assignment_err.kind, fault.Kind.Out_Of_Memory)
	testing.expect_value(t, strings.to_string(b), "existing\n")
}

@(test)
TestExcludeSplitsEachDecodedItem :: proc(t: ^testing.T) {
	items := [?]string{"A,B", " A, MISSING ", "", " \t,\u3000,D,\n"}
	got, err := shell.parse_excluded_keys(items[:], context.allocator)
	defer delete(got)
	defer fault.destroy(&err)
	testing.expect_value(t, err.text, "")
	testing.expect_value(t, len(got), 4)
	expected := [?]string{"A", "B", "MISSING", "D"}
	for key in expected {
		_, found := got[key]
		testing.expect(t, found, "missing exclusion")
	}
}

@(test)
TestExcludeValidationAndAllocationFailures :: proc(t: ^testing.T) {
	items := [2]string{"VALID", " A, bad key, C"}
	for at in 1..=10 {
		failing := Failing{context.allocator, at, 0}
		got, err := shell.parse_excluded_keys(items[:], {fail_allocation, &failing})
		defer fault.destroy(&err)
		testing.expect(t, got == nil, "published partial exclusions")
		testing.expect_value(t, err.code, fault.EXIT_POLICY)
		if err.kind == .Out_Of_Memory do continue
		testing.expect_value(t, err.kind, fault.Kind.Invalid)
		testing.expect_value(t, err.text, "invalid --exclude key \"bad key\": invalid environment key \"bad key\"")
		testing.expect(t, failing.calls < at, "ignored a failed exclusion allocation")
		return
	}
	testing.expect(t, false, "failed to reach the exclusion syntax diagnostic")
}

@(test)
TestSharedScopeComments :: proc(t: ^testing.T) {
	arena: secret.Arena
	secret.arena_init(&arena, context.allocator)
	defer secret.arena_destroy(&arena)
	b, build_err := strings.builder_make(secret.arena_allocator(&arena))
	assert(build_err == nil)
	defer strings.builder_destroy(&b)
	err := shell.render_scope_comments(&b, .Shared, "some profile", "/repo")
	defer fault.destroy(&err)
	testing.expect_value(t, err.text, "")
	testing.expect_value(t, strings.to_string(b), "# kinko:scope=shared\n# shared keys\n")
}

@(test)
TestNormalizeShellErrorAllocation :: proc(t: ^testing.T) {
	for at in 1..=3 {
		failing := Failing{context.allocator, at, 0}
		_, err := shell.normalize_shell("nosuchshell", {fail_allocation, &failing})
		defer fault.destroy(&err)
		testing.expect_value(t, err.code, fault.EXIT_POLICY)
		testing.expect_value(t, err.kind, fault.Kind.Out_Of_Memory if at < 3 else .Invalid)
	}
}
