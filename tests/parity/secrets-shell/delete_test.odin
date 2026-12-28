#+test
package parity_secrets_shell

import "core:strings"
import "core:testing"

import "../../../src/secrets"
import "../../../src/storage"

@(test)
TestRunDelete_SharedKey :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "A", VALUE)
	seed(t, &r, "A", OTHER, shared = true)
	check(t, secrets.delete_secret(&r.host, {{"A"}, true, false, true}))
	expect_secret(t, &r, "A", VALUE)
	expect_secret(t, &r, "A", "", exists = false, shared = true)
	testing.expect_value(t, out(&r), "deleted\n")
	audit_output(t, &r)
}

@(test)
TestRunDelete_SharedAll :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "A", VALUE)
	seed(t, &r, "A", OTHER, shared = true)
	seed(t, &r, "B", OTHER, shared = true)
	feed(&r, PASSWORD + "\n")
	check(t, secrets.delete_secret(&r.host, {nil, true, true, true}))
	expect_secret(t, &r, "A", VALUE)
	expect_secret(t, &r, "A", "", exists = false, shared = true)
	expect_secret(t, &r, "B", "", exists = false, shared = true)
	testing.expect_value(t, out(&r), "deleted all\n")
	testing.expect_value(t, err_out(&r), "Re-enter password: ")
	audit_output(t, &r)
}

@(test)
TestRunDelete_AllWrongPasswordLeavesDataUnchanged :: proc(t: ^testing.T) {
	bulk_auth_failure(t, false, true)
}

@(test)
TestRunDelete_AllWrongPasswordAfterConfirmationLeavesDataUnchanged :: proc(t: ^testing.T) {
	bulk_auth_failure(t, false, false)
}

@(test)
TestRunDelete_SharedAllWrongPasswordLeavesDataUnchanged :: proc(t: ^testing.T) {
	bulk_auth_failure(t, true, true)
}

@(test)
TestRunDelete_SharedAllWrongPasswordAfterConfirmationLeavesDataUnchanged :: proc(t: ^testing.T) {
	bulk_auth_failure(t, true, false)
}

bulk_auth_failure :: proc(t: ^testing.T, shared, yes: bool) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "A", VALUE, shared = shared)
	feed(&r, "wrong\n" if yes else "yes\nwrong\n")
	check(t, secrets.delete_secret(&r.host, {nil, shared, true, yes}), 10, "password verification failed")
	expect_secret(t, &r, "A", VALUE, shared = shared)
	testing.expect_value(t, out(&r), "")
	testing.expect(t, strings.has_suffix(err_out(&r), "Re-enter password: "))
	testing.expect_value(t, strings.contains(err_out(&r), "Delete target keys:"), !yes)
	audit_output(t, &r)
}

@(test)
TestRunDelete_MutationLockConflictExitCode :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "A", VALUE)
	lock: storage.Lock
	lock_mutation(t, &r, &lock)
	defer storage.release_lock(&lock)
	check(t, secrets.delete_secret(&r.host, {{"A"}, false, false, true}), 12, "Vault mutation in progress.")
	expect_secret(t, &r, "A", VALUE)
	testing.expect_value(t, out(&r), "")
	audit_output(t, &r)
}

@(test)
TestRunDelete_AllDeclineSkipsPasswordPromptAndLeavesDataUnchanged :: proc(t: ^testing.T) {
	bulk_decline(t, false)
}

@(test)
TestRunDelete_SharedAllDeclineSkipsPasswordPromptAndLeavesDataUnchanged :: proc(t: ^testing.T) {
	bulk_decline(t, true)
}

bulk_decline :: proc(t: ^testing.T, shared: bool) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "A", VALUE, shared = shared)
	feed(&r, "no\n")
	check(t, secrets.delete_secret(&r.host, {nil, shared, true, false}))
	expect_secret(t, &r, "A", VALUE, shared = shared)
	testing.expect_value(t, out(&r), "aborted\n")
	testing.expect(t, !strings.contains(err_out(&r), "Re-enter password: "))
	audit_output(t, &r)
}

@(test)
TestRunDelete_AllShowsTargetKeysBeforeConfirm :: proc(t: ^testing.T) {
	bulk_target_keys(t, false)
}

@(test)
TestRunDelete_SharedAllShowsTargetKeysBeforeConfirm :: proc(t: ^testing.T) {
	bulk_target_keys(t, true)
}

bulk_target_keys :: proc(t: ^testing.T, shared: bool) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "Z", VALUE, shared = shared)
	seed(t, &r, "A", OTHER, shared = shared)
	seed(t, &r, "OTHER_SCOPE", OTHER, shared = !shared)
	feed(&r, "no\n")
	check(t, secrets.delete_secret(&r.host, {nil, shared, true, false}))
	testing.expect(t, strings.has_prefix(err_out(&r), "Delete target keys:\n- A\n- Z\nDelete all 2 keys in "))
	testing.expect(t, strings.contains(err_out(&r), "shared scope? [y/N]: " if shared else "profile=\"default\" path="))
	testing.expect(t, !strings.contains(err_out(&r), "OTHER_SCOPE"))
	audit_output(t, &r)
}

@(test)
TestRunDelete_SharedKeyWithoutSharedFlagReturnsHint :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "A", VALUE, shared = true)
	check(t, secrets.delete_secret(&r.host, {{"A"}, false, false, false}), 1,
		"secret not found in current profile/path scope; key \"A\" exists in shared scope (use --shared)")
	expect_secret(t, &r, "A", VALUE, shared = true)
	testing.expect(t, !r.script.fired)
	audit_output(t, &r)
}

@(test)
TestRunDelete_LockNotHeldDuringPrompt :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "A", VALUE)
	job := Interleave{t = t, r = &r, action = .Lock_Only}
	script_interleave(&r, &job, "yes\n")
	check(t, secrets.delete_secret(&r.host, {{"A"}, false, false, false}))
	testing.expect(t, job.ran && job.acquired)
	expect_secret(t, &r, "A", "", exists = false)
	expect_local_scope(t, &r, true)
	audit_output(t, &r)
}

@(test)
TestRunDelete_AllLockNotHeldDuringPrompt :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "A", VALUE)
	job := Interleave{t = t, r = &r, action = .Add_Local}
	script_interleave(&r, &job, "yes\n" + PASSWORD + "\n")
	check(t, secrets.delete_secret(&r.host, {nil, false, true, false}))
	testing.expect(t, job.ran && job.acquired)
	testing.expect(t, !strings.contains(err_out(&r), "ADDED"))
	expect_local_scope(t, &r, false)
	audit_output(t, &r)
}

@(test)
TestRunDelete_RevalidatesUnderLockAfterConcurrentDeletion :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "A", VALUE)
	job := Interleave{t = t, r = &r, action = .Remove_Key}
	script_interleave(&r, &job, "yes\n")
	check(t, secrets.delete_secret(&r.host, {{"A"}, false, false, false}), 1, "key no longer exists (deleted concurrently), delete aborted")
	testing.expect(t, job.ran && job.acquired)
	testing.expect_value(t, out(&r), "")
	expect_secret(t, &r, "A", "", exists = false)
	audit_output(t, &r)
}

@(test)
delete_all_rechecks_emptied_scope :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "A", VALUE)
	job := Interleave{t = t, r = &r, action = .Empty_Scope}
	script_interleave(&r, &job, "yes\n" + PASSWORD + "\n")
	check(t, secrets.delete_secret(&r.host, {nil, false, true, false}), 1, "scope was emptied concurrently")
	testing.expect(t, job.ran && job.acquired)
	testing.expect_value(t, out(&r), "")
	expect_local_scope(t, &r, false)
	audit_output(t, &r)
}
