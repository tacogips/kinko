#+test
package parity_secrets_shell

import "core:strings"
import "core:testing"

import "../../../src/input"
import "../../../src/secret"
import "../../../src/secrets"
import "../../../src/session"
import "../../../src/storage"

@(test)
TestMaskValue :: proc(t: ^testing.T) {
	testing.expect_value(t, secrets.mask_value("abcd"), "********")
	testing.expect_value(t, secrets.mask_value("abcdefgh"), "********")
}

@(test)
TestRunGet_SameKeyAcrossDirectoriesResolvesBySelectedPath :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	other := path_at(&r, "other")
	defer delete(other)
	seed(t, &r, "K", VALUE)
	seed(t, &r, "K", OTHER, path = other)
	r.host.rt.opts.force = true
	check(t, secrets.get(&r.host, {"K", true}))
	testing.expect(t, out(&r) == VALUE + "\n")
	audit_output(t, &r, reveal = true)
	reset_output(&r)
	r.host.rt.opts.path = other
	check(t, secrets.get(&r.host, {"K", true}))
	testing.expect(t, out(&r) == OTHER + "\n")
	audit_output(t, &r, reveal = true)
}

@(test)
TestRunGet_PrefersDirectoryLocalOverSharedForSameKey :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "K", VALUE)
	seed(t, &r, "K", OTHER, shared = true)
	r.host.rt.opts.force = true
	check(t, secrets.get(&r.host, {"K", true}))
	testing.expect(t, out(&r) == VALUE + "\n")
	audit_output(t, &r, reveal = true)
}

@(test)
TestRunProfile_ListSortedStoredProfiles :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "K", VALUE, profile = "zeta")
	seed(t, &r, "K", VALUE, profile = "alpha")
	seed(t, &r, "K", VALUE)
	check(t, secrets.profile_list(&r.host))
	testing.expect_value(t, out(&r), "alpha\ndefault\nzeta\n")
	audit_output(t, &r)
}

@(test)
TestRunProfile_ListEmptyWhenOnlySharedKeysExist :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "K", VALUE, shared = true)
	check(t, secrets.profile_list(&r.host))
	testing.expect_value(t, out(&r), "")
	audit_output(t, &r)
}

@(test)
TestShowSecrets_MergesSharedAndRepoSpecific :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "A", OTHER, shared = true)
	seed(t, &r, "B", OTHER, shared = true)
	seed(t, &r, "A", VALUE)
	seed(t, &r, "C", VALUE)
	opened: secrets.Opened_Vault
	defer secrets.close_vault(&opened)
	check(t, secrets.open_vault(&r.host, &opened))
	opts := r.host.rt.opts
	merged, err := secrets.merged_view(&opened.data, opts.profile, opts.path, context.allocator)
	if !testing.expect(t, err == nil && len(merged) == 3) do return
	defer delete(merged)
	testing.expect(t, merged[0] == secrets.Entry{"A", VALUE})
	testing.expect(t, merged[1] == secrets.Entry{"B", OTHER})
	testing.expect(t, merged[2] == secrets.Entry{"C", VALUE})
}

@(test)
TestRunShow_DefaultViewGroupsSharedAndResolvedPathScopes :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "DUP", VALUE, shared = true)
	seed(t, &r, "DUP", OTHER)
	seed(t, &r, "SHARED_ONLY", VALUE, shared = true)
	seed(t, &r, "REPO_ONLY", OTHER)
	r.host.rt.opts.force = true
	check(t, secrets.show(&r.host, {true, false}))
	want := "# shared\nDUP=" + VALUE + "\nSHARED_ONLY=" + VALUE + "\n"
	testing.expect(t, strings.has_prefix(out(&r), want))
	testing.expect(t, strings.contains(out(&r), "\n# path=") && strings.contains(out(&r), r.host.rt.opts.path))
	testing.expect(t, strings.has_suffix(out(&r), "\nDUP=" + OTHER + "\nREPO_ONLY=" + OTHER + "\n"))
	audit_output(t, &r, reveal = true)
}

@(test)
TestPasswordVerificationInputForBuffersNonTerminalInput :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	feed(&r, PASSWORD + "\ny\n")
	reader: input.Line_Reader
	defer input.line_reader_destroy(&reader)
	answers := input.answers(&r.host.rt.stdin, &reader)
	testing.expect(t, answers.reader == &reader && answers.input == &r.host.rt.stdin)
	value: secret.Secret
	secret.init(&value, context.allocator)
	defer secret.destroy(&value)
	check(t, input.read_answer_secret(&answers, &r.host.rt.stderr, "Password: ", &value))
	testing.expect(t, secret.view(&value) == PASSWORD)
	yes, err := input.confirm_answer(&answers, &r.host.rt.stderr, "Confirm? ")
	check(t, err)
	testing.expect(t, yes)
	audit_output(t, &r)
}

@(test)
TestRunShow_AllScopes_RequiresPasswordBeforeOutput :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "K", VALUE, shared = true)
	seed(t, &r, "K", OTHER)
	feed(&r, "wrong\n")
	check(t, secrets.show(&r.host, {false, true}), 10, "password verification failed")
	testing.expect_value(t, out(&r), "")
	testing.expect_value(t, err_out(&r), "Re-enter password: ")
	reset_output(&r)
	feed(&r, "")
	check(t, secrets.show(&r.host, {false, true}), 1, "empty secret not allowed")
	testing.expect_value(t, out(&r), "")
	testing.expect_value(t, err_out(&r), "Re-enter password: ")
	audit_output(t, &r)
}

@(test)
TestRunShow_CurrentScopeDoesNotRequirePasswordPrompt :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "K", VALUE)
	check(t, secrets.show(&r.host, {}))
	testing.expect(t, !r.script.fired)
	testing.expect(t, strings.has_suffix(out(&r), "\nK=********\n"))
	testing.expect_value(t, err_out(&r), "")
	audit_output(t, &r)
}

@(test)
TestRunShow_AllScopesUsesPasswordWhenSessionLocked :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "K", VALUE, shared = true)
	check(t, session.lock(&r.session_env, r.host.rt.opts.data_dir, &r.host.rt.stderr))
	check(t, secrets.show(&r.host, {}), 1, "locked")
	show_all_password(t, &r)
	testing.expect_value(t, out(&r), "# profile=default\n\n# shared\nK=********\n")
	audit_output(t, &r)
}

@(test)
TestRunShow_AllScopesRevealVerifiesPasswordBeforeRedirectGuard :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "K", VALUE)
	feed(&r, "wrong\n")
	check(t, secrets.show(&r.host, {true, true}), 10, "password verification failed")
	testing.expect_value(t, out(&r), "")
	testing.expect_value(t, err_out(&r), "Re-enter password: ")
	audit_output(t, &r)
}

@(test)
TestRunShow_AllScopes_MaskedAndSortedByPathAndKey :: proc(t: ^testing.T) {
	all_scope_paths(t, .Sorted)
}

@(test)
TestRunShow_AllScopes_RevealShowsPlaintext :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "K", VALUE, shared = true)
	seed(t, &r, "K", OTHER)
	r.host.rt.opts.force = true
	feed(&r, PASSWORD + "\n")
	check(t, secrets.show(&r.host, {true, true}))
	testing.expect(t, strings.contains(out(&r), "\nK=" + VALUE + "\n"))
	testing.expect(t, strings.has_suffix(out(&r), "\nK=" + OTHER + "\n"))
	audit_output(t, &r, reveal = true)
}

@(test)
TestRunShow_AllScopes_RevealBlockedWithoutForceOnRedirectedOutput :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "K", VALUE)
	feed(&r, PASSWORD + "\n")
	check(t, secrets.show(&r.host, {true, true}), 1, "sensitive output blocked for non-tty/redirection")
	testing.expect_value(t, out(&r), "")
	testing.expect_value(t, err_out(&r), "Re-enter password: ")
	audit_output(t, &r)
}

@(test)
TestRunShow_AllScopes_EmptyProfileStillPrintsProfileAndSharedHeaders :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	r.host.rt.opts.profile = "absent"
	show_all_password(t, &r)
	testing.expect_value(t, out(&r), "# profile=absent\n\n# shared\n")
	audit_output(t, &r)
}

@(test)
TestRunShow_AllScopes_OmitsEmptyPathSections :: proc(t: ^testing.T) {
	all_scope_paths(t, .Empty_Path)
}

@(test)
TestRunShow_AllScopes_NormalizesPathHeadersAndSortOrder :: proc(t: ^testing.T) {
	all_scope_paths(t, .Normalized)
}

@(test)
TestRunShow_AllScopes_IgnoresPathOption :: proc(t: ^testing.T) {
	all_scope_paths(t, .Ignores_Path)
}

@(test)
TestRunShow_AllScopes_RejectsRelativeStoredPaths :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "K", VALUE, path = "relative/path")
	feed(&r, PASSWORD + "\n")
	check(t, secrets.show(&r.host, {false, true}), 1, "stored path \"relative/path\" is relative")
	testing.expect_value(t, out(&r), "")
	audit_output(t, &r)
}

@(test)
TestRunShow_AllScopes_RejectsCollidingNormalizedStoredPaths :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	path := path_at(&r, "scope")
	defer delete(path)
	raw, err := strings.concatenate({path, storage.PATH_SEPARATOR, "."}, context.allocator)
	assert(err == nil)
	defer delete(raw)
	seed(t, &r, "A", VALUE, path = path)
	seed(t, &r, "B", OTHER, path = raw)
	feed(&r, PASSWORD + "\n")
	check(t, secrets.show(&r.host, {false, true}), 1, "normalize to the same path")
	testing.expect_value(t, out(&r), "")
	audit_output(t, &r)
}

@(test)
TestRunShow_AllScopes_AllowsCaseVariantPathsAsDistinctScopes :: proc(t: ^testing.T) {
	all_scope_paths(t, .Case_Variants)
}

@(test)
TestRunShow_AllScopes_AllowsCaseVariantNonExistentPathsAsDistinctScopes :: proc(t: ^testing.T) {
	all_scope_paths(t, .Case_Variants_Missing)
}

@(test)
TestRunShow_AllScopes_UsesSelectedProfileOnly :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "SELECTED", VALUE)
	seed(t, &r, "OTHER_PROFILE", OTHER, profile = "other")
	show_all_password(t, &r)
	testing.expect(t, strings.has_prefix(out(&r), "# profile=default"))
	testing.expect(t, strings.contains(out(&r), "SELECTED=********"))
	testing.expect(t, !strings.contains(out(&r), "OTHER_PROFILE"))
	audit_output(t, &r)
}

Scope_Test :: enum { Sorted, Normalized, Ignores_Path, Empty_Path, Case_Variants, Case_Variants_Missing }

all_scope_paths :: proc(t: ^testing.T, mode: Scope_Test) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	case_variant := mode == .Case_Variants || mode == .Case_Variants_Missing
	first := path_at(&r, "work" if mode == .Case_Variants else "a")
	defer delete(first)
	second := path_at(&r, "WORK" if mode == .Case_Variants else "A" if case_variant else "b")
	defer delete(second)
	raw, re := strings.concatenate({r.bench.root, storage.PATH_SEPARATOR, "z", storage.PATH_SEPARATOR, "..", storage.PATH_SEPARATOR, "a"}, context.allocator)
	assert(re == nil)
	defer delete(raw)
	if mode == .Empty_Path {
		seed_empty(t, &r, first)
	} else {
		seed(t, &r, "A", VALUE, path = raw if mode == .Normalized else first)
		seed(t, &r, "Z", OTHER, path = raw if mode == .Normalized else first)
	}
	seed(t, &r, "B", VALUE, path = second)
	if mode == .Ignores_Path do r.host.rt.opts.path = "ignored"
	show_all_password(t, &r)
	got := out(&r)
	if mode == .Empty_Path {
		testing.expect(t, !strings.contains(got, first))
	} else {
		testing.expect(t, strings.contains(got, first))
		testing.expect(t, strings.contains(got, "A=********\nZ=********\n"))
		if mode == .Normalized do testing.expect(t, !strings.contains(got, raw))
		if !case_variant do testing.expect(t, strings.index(got, first) < strings.index(got, second))
	}
	testing.expect(t, strings.contains(got, second))
	audit_output(t, &r)
}

show_all_password :: proc(t: ^testing.T, r: ^Rig) {
	feed(r, PASSWORD + "\n")
	check(t, secrets.show(&r.host, {false, true}))
	testing.expect_value(t, err_out(r), "Re-enter password: ")
}
