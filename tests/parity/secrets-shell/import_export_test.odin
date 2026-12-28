#+test
package parity_secrets_shell

import "core:strings"
import "core:testing"

import "../../../src/fault"
import "../../../src/gostd"
import "../../../src/secret"
import "../../../src/session"
import "../../../src/shell"
import "../../../src/storage"

@(test)
TestNormalizeShell :: proc(t: ^testing.T) {
	Case :: struct { in_: string, want: shell.Shell }
	cases := [?]Case{{"posix", .Posix}, {"bash", .Posix}, {"zsh", .Posix}, {"sh", .Posix}, {"fish", .Fish}, {" NU ", .Nu}}
	for item in cases {
		actual, err := shell.normalize_shell(item.in_, context.allocator)
		check(t, err)
		testing.expect_value(t, actual, item.want)
	}
}

@(test)
TestRenderPosix :: proc(t: ^testing.T) {
	mem_: secret.Arena
	secret.arena_init(&mem_)
	defer secret.arena_destroy(&mem_)
	rendered, ae := strings.builder_make(secret.arena_allocator(&mem_))
	assert(ae == nil)
	check(t, shell.render_assignment(&rendered, .Posix, "API_KEY", "a'b"))
	testing.expect_value(t, strings.to_string(rendered), "export API_KEY='a'\"'\"'b'")
}

@(test)
TestRunImport_YesSkipsSummaryAndPromptsAndImports :: proc(t: ^testing.T) {
	import_without_prompt(t, false)
}

@(test)
TestRunImport_YesConfirmWithValuesWithoutForceSkipsPrompts :: proc(t: ^testing.T) {
	import_without_prompt(t, true)
}

import_without_prompt :: proc(t: ^testing.T, with_values: bool) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	feed(&r, "# kinko:scope=shared\nA=" + VALUE + "\n# kinko:scope=repo\nA=" + OTHER + "\n")
	check(t, shell.import_scopes(&r.host, {shell = "posix", yes = true, confirm_with_values = with_values, allow_shared = true}))
	testing.expect_value(t, out(&r), "imported 2 keys\n")
	testing.expect_value(t, err_out(&r), "")
	expect_secret(t, &r, "A", VALUE, shared = true)
	expect_secret(t, &r, "A", OTHER)
	audit_output(t, &r)
}

@(test)
TestImportPromptPolicy :: proc(t: ^testing.T) {
	Case :: struct { values, yes, tty, force: bool, want: shell.Import_Prompt_Policy }
	cases := [?]Case{
		{true, false, true, false, {false, true, true}},
		{true, true, true, false, {}},
		{true, false, false, true, {false, false, true}},
		{false, false, true, false, {false, false, true}},
		{true, false, false, false, {true, false, true}},
	}
	for item in cases do testing.expect_value(t, shell.import_prompt_policy(item.values, item.yes, item.tty, item.force), item.want)
	r: Rig
	start(t, &r)
	defer finish(&r)
	feed(&r, "A=" + VALUE + "\n")
	check(t, shell.import_scopes(&r.host, {shell = "posix", confirm_with_values = true}), 11, "sensitive output blocked")
	testing.expect_value(t, out(&r), "")
	testing.expect_value(t, err_out(&r), "")
	expect_local_scope(t, &r, false, profile_present = false)
	audit_output(t, &r)
}

@(test)
TestRunExport_EmitsSharedAndRepoSpecificBlocksWithCommentsAndOverride :: proc(t: ^testing.T) {
	export_case(t, .Both)
}

@(test)
TestRunExport_WithScopeCommentsEmitsMarkers :: proc(t: ^testing.T) {
	export_case(t, .Comments)
}

@(test)
TestRunExport_SharedOnlyOmitsRepoSpecificBlock :: proc(t: ^testing.T) {
	export_case(t, .Shared)
}

@(test)
TestRunExport_ExcludeFiltersSharedAndRepoScopes :: proc(t: ^testing.T) {
	export_case(t, .Excluded)
}

@(test)
TestRunExport_ExcludeRepeatableAndWhitespaceAndUnknownKey :: proc(t: ^testing.T) {
	export_case(t, .Exclude_Repeat)
}

@(test)
TestRunExport_ExcludeRejectsInvalidKey :: proc(t: ^testing.T) {
	export_case(t, .Invalid_Exclude)
}

@(test)
TestRunExport_ExcludeScopeCommentBehaviorWhenBlocksBecomeEmpty :: proc(t: ^testing.T) {
	export_case(t, .Exclude_Both)
	export_case(t, .Exclude_Shared)
}

Export_Cases :: bit_set[Export_Case]
Export_Case :: enum { Both, Comments, Shared, Excluded, Exclude_Repeat, Invalid_Exclude, Exclude_Both, Exclude_Shared }

export_case :: proc(t: ^testing.T, mode: Export_Case) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	r.host.rt.opts.force = true
	seed(t, &r, "DUP", VALUE, shared = true)
	seed(t, &r, "DUP", OTHER)
	seed(t, &r, "SHARED", VALUE, shared = true)
	seed(t, &r, "REPO", OTHER)
	opts := shell.Export_Options{shell = "posix", scope_comments = true}
	switch mode {
	case .Both:
	case .Comments: opts.shell = "fish"
	case .Shared: opts.shared_only = true
	case .Excluded: opts.exclude = {"SHARED,REPO"}
	case .Exclude_Repeat: opts.exclude = {"  SHARED, REPO ", "", " MISSING, DUP "}
	case .Invalid_Exclude: opts.exclude = {"bad-key"}
	case .Exclude_Both: opts.exclude = {"SHARED,REPO,DUP"}
	case .Exclude_Shared: opts.exclude = {"SHARED,DUP"}
	}
	if mode == .Invalid_Exclude {
		check(t, shell.export_scopes(&r.host, opts), 11, "invalid --exclude key \"bad-key\": invalid environment key")
		testing.expect_value(t, out(&r), "")
		return
	}
	check(t, shell.export_scopes(&r.host, opts))
	got := out(&r)
	testing.expect_value(t, strings.contains(got, "# kinko:scope=shared\n"), mode not_in Export_Cases{.Exclude_Repeat, .Exclude_Both, .Exclude_Shared})
	testing.expect_value(t, strings.contains(got, "# kinko:scope=repo\n"), mode not_in Export_Cases{.Shared, .Exclude_Repeat, .Exclude_Both})
	testing.expect_value(t, strings.contains(got, "export SHARED="), mode in Export_Cases{.Both, .Shared})
	testing.expect_value(t, strings.contains(got, "export REPO="), mode in Export_Cases{.Both, .Exclude_Shared})
	if mode == .Both || mode == .Excluded {
		testing.expect(t, strings.index(got, "export DUP='" + VALUE + "'") < strings.index(got, "export DUP='" + OTHER + "'"))
		testing.expect_value(t, strings.count(got, "export DUP="), 2)
	}
	if mode == .Comments do testing.expect(t, strings.contains(got, "set -gx REPO '" + OTHER + "';"))
	if mode == .Exclude_Both || mode == .Exclude_Repeat do testing.expect_value(t, got, "")
	audit_output(t, &r, reveal = true)
}

@(test)
TestRunExport_LockedSessionExitCode :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	check(t, session.lock(&r.session_env, r.host.rt.opts.data_dir, &r.host.rt.stderr))
	r.host.rt.opts.force = true
	check(t, shell.export_scopes(&r.host, {shell = "posix"}), 13, "locked")
	testing.expect_value(t, out(&r), "")
	audit_output(t, &r)
}

@(test)
TestRunImport_ExportRoundTripWithExcludeImportsOnlyNonExcludedAssignments :: proc(t: ^testing.T) {
	import_export_roundtrip(t, true)
}

@(test)
TestRunImport_ExportRoundTripPreservesSharedAndRepoSpecificScopesByDefault :: proc(t: ^testing.T) {
	import_export_roundtrip(t, false)
}

import_export_roundtrip :: proc(t: ^testing.T, filtered: bool) {
	src, dst: Rig
	start(t, &src)
	defer finish(&src)
	start(t, &dst)
	defer finish(&dst)
	seed(t, &src, "SHARED", VALUE, shared = true)
	seed(t, &src, "REPO", OTHER)
	seed(t, &src, "DUP", VALUE, shared = true)
	seed(t, &src, "DUP", OTHER)
	src.host.rt.opts.force = true
	opts := shell.Export_Options{shell = "posix", scope_comments = true}
	if filtered do opts.exclude = {"DUP"}
	check(t, shell.export_scopes(&src.host, opts))
	feed(&dst, out(&src))
	check(t, shell.import_scopes(&dst.host, {shell = "posix", yes = true, allow_shared = true}))
	expect_secret(t, &dst, "SHARED", VALUE, shared = true)
	expect_secret(t, &dst, "REPO", OTHER)
	expect_secret(t, &dst, "DUP", VALUE if !filtered else "", exists = !filtered, shared = true)
	expect_secret(t, &dst, "DUP", OTHER if !filtered else "", exists = !filtered)
	testing.expect_value(t, out(&dst), "imported 2 keys\n" if filtered else "imported 4 keys\n")
	audit_output(t, &src, reveal = true)
	audit_output(t, &dst)
}

@(test)
TestRunImport_SharedOnlyDoesNotCreateRepoScope :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	feed(&r, "# kinko:scope=shared\nexport SHARED_ONLY='" + VALUE + "'\n")
	check(t, shell.import_scopes(&r.host, {shell = "posix", yes = true, allow_shared = true}))
	expect_secret(t, &r, "SHARED_ONLY", VALUE, shared = true)
	expect_local_scope(t, &r, false, profile_present = false)
	audit_output(t, &r)
}

@(test)
TestRunImport_AcceptsSharedScopeMarkersWithoutAllowShared :: proc(t: ^testing.T) {
	// The CLI supplies allow_shared=true for the default flag value.
	r: Rig
	start(t, &r)
	defer finish(&r)
	feed(&r, "# kinko:scope=shared\nA=" + VALUE + "\n")
	check(t, shell.import_scopes(&r.host, {shell = "posix", yes = true, allow_shared = true}))
	expect_secret(t, &r, "A", VALUE, shared = true)
	audit_output(t, &r)
}

@(test)
TestRunImport_RejectsFileAndNonEmptyStdin :: proc(t: ^testing.T) {
	import_file_test(t, "A=" + OTHER + "\n", 11)
}

@(test)
TestRunImport_MissingFileExitCode :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	missing := path_at(&r, "missing")
	defer delete(missing)
	expect_import_file_error(t, &r, missing, "open", 2)
}

@(test)
import_file_directory_read_error :: proc(t: ^testing.T) {
	when ODIN_OS != .Windows {
		r: Rig
		start(t, &r)
		defer finish(&r)
		expect_import_file_error(t, &r, r.bench.root, "read", 21) // EISDIR
	}
}

expect_import_file_error :: proc(t: ^testing.T, r: ^Rig, path, operation: string, code: i32) {
	buffer: [gostd.ERRNO_TEXT_MIN]byte
	reason := gostd.errno_text(code, buffer[:])
	want, ae := strings.concatenate({"read --file: ", operation, " ", path, ": ", reason}, context.allocator)
	assert(ae == nil)
	defer delete(want)
	err := shell.import_scopes(&r.host, {shell = "posix", file = path, yes = true})
	defer fault.destroy(&err)
	testing.expect_value(t, fault.exit_status(err), 13)
	testing.expect_value(t, err.text, want)
	testing.expect(t, value_free(err.text) && value_free(err.cause), "diagnostic disclosed a fixture value")
	testing.expect_value(t, out(r), "")
	audit_output(t, r)
}

@(test)
TestRunImport_FileInputAllowsEmptyRedirectedStdin :: proc(t: ^testing.T) {
	import_file_test(t, "", 0)
}

@(test)
TestRunImport_FileInputAllowsLargeWhitespaceStdinUnderBound :: proc(t: ^testing.T) {
	white, ae := strings.repeat(" \n", 2000, context.allocator)
	assert(ae == nil)
	defer delete(white)
	import_file_test(t, white, 0)
}

@(test)
TestRunImport_FileInputDetectsConflictWithinBoundedRead :: proc(t: ^testing.T) {
	prefix, pe := strings.repeat(" ", 2000, context.allocator)
	assert(pe == nil)
	defer delete(prefix)
	suffix, se := strings.repeat(" ", 5000, context.allocator)
	assert(se == nil)
	defer delete(suffix)
	text, te := strings.concatenate({prefix, "A=", MARKER, "\n", suffix}, context.allocator)
	assert(te == nil)
	defer delete(text)
	import_file_test(t, text, 11)
}

import_file_test :: proc(t: ^testing.T, text: string, code: int) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	file := filename(t, &r, "fixture.env", "export A='" + VALUE + "'\n")
	defer delete(file)
	feed(&r, text)
	if code == 0 {
		check(t, shell.import_scopes(&r.host, {shell = "posix", file = file, yes = true}))
		expect_secret(t, &r, "A", VALUE)
	} else {
		check(t, shell.import_scopes(&r.host, {shell = "posix", file = file, yes = true}), code, "either --file or stdin pipe input")
		testing.expect_value(t, out(&r), "")
		expect_local_scope(t, &r, false, profile_present = false)
	}
	testing.expect_value(t, r.script.used, min(len(text), 4096))
	audit_output(t, &r)
}

@(test)
TestRunImport_RejectsInvalidScopeMarker :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	feed(&r, "# kinko:scope=" + MARKER + "\nexport A='" + VALUE + "'\n")
	check(t, shell.import_scopes(&r.host, {shell = "posix", yes = true}), 11, "invalid scope marker")
	testing.expect_value(t, out(&r), "")
	expect_local_scope(t, &r, false, profile_present = false)
	audit_output(t, &r)
}

@(test)
TestRunImport_MutationLockConflictExitCode :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	lock: storage.Lock
	lock_mutation(t, &r, &lock)
	defer storage.release_lock(&lock)
	feed(&r, "export A='" + VALUE + "'\n")
	check(t, shell.import_scopes(&r.host, {shell = "posix", yes = true}), 12, "vault mutation in progress:")
	testing.expect_value(t, out(&r), "")
	expect_local_scope(t, &r, false, profile_present = false)
	audit_output(t, &r)
}

@(test)
export_and_hook_reject_invalid_stored_key_before_writing :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "GOOD", VALUE, shared = true)
	seed(t, &r, "BAD;KEY", OTHER)
	r.host.rt.opts.force = true
	check(t, shell.export_scopes(&r.host, {shell = "posix", scope_comments = true}), 13, "invalid environment key")
	check(t, shell.hook_enter(&r.host, {"bash"}), 13, "invalid environment key")
	testing.expect_value(t, out(&r), "")
	audit_output(t, &r)
}
