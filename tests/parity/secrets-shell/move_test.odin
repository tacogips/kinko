#+test
package parity_secrets_shell

import "core:strings"
import "core:testing"

import "../../../src/secrets"
import "../../../src/storage"
import "../../../src/vault"

@(test)
TestMoveLocalToSharedSuccess :: proc(t: ^testing.T) {
	move_success(t, false)
}

@(test)
TestMoveSharedToLocalSuccess :: proc(t: ^testing.T) {
	move_success(t, true)
}

move_success :: proc(t: ^testing.T, from_shared: bool) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "A", VALUE, shared = from_shared)
	feed(&r, "yes\n")
	direction := secrets.Direction.Shared_To_Local if from_shared else secrets.Direction.Local_To_Shared
	check(t, secrets.move(&r.host, {direction, "A", false, false}))
	expect_secret(t, &r, "A", "", exists = false, shared = from_shared)
	expect_secret(t, &r, "A", VALUE, shared = !from_shared)
	expect_local_scope(t, &r, true)
	testing.expect(t, strings.has_prefix(out(&r), "A moved from "))
	testing.expect(t, strings.has_prefix(err_out(&r), "Move key \"A\""))
	audit_output(t, &r)
}

@(test)
TestMoveRequiresOverwriteForDestinationConflict :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "A", VALUE)
	seed(t, &r, "A", OTHER, shared = true)
	check(t, secrets.move(&r.host, {.Local_To_Shared, "A", false, false}), 1, "destination secret already exists")
	expect_secret(t, &r, "A", VALUE)
	expect_secret(t, &r, "A", OTHER, shared = true)
	testing.expect_value(t, err_out(&r), "")
}

@(test)
TestMoveOverwriteReplacesDestinationAndDeletesSource :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "A", VALUE)
	seed(t, &r, "A", OTHER, shared = true)
	check(t, secrets.move(&r.host, {.Local_To_Shared, "A", true, true}))
	expect_secret(t, &r, "A", VALUE, shared = true)
	expect_secret(t, &r, "A", "", exists = false)
	expect_local_scope(t, &r, true)
	audit_output(t, &r)
}

@(test)
TestMoveMissingSourceDoesNotCreateDestinationScope :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	check(t, secrets.move(&r.host, {.Shared_To_Local, "A", false, true}), 1, "secret not found in source scope")
	expect_local_scope(t, &r, false, profile_present = false)
}

@(test)
TestMoveConfirmationDeclineLeavesVaultUnchanged :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "A", VALUE)
	feed(&r, "no\n")
	check(t, secrets.move(&r.host, {.Local_To_Shared, "A", false, false}))
	expect_secret(t, &r, "A", VALUE)
	expect_secret(t, &r, "A", "", exists = false, shared = true)
	testing.expect_value(t, out(&r), "aborted\n")
	audit_output(t, &r)
}

@(test)
TestMoveYesBypassesPromptOnly :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "A", VALUE, shared = true)
	seed(t, &r, "B", OTHER, shared = true)
	seed(t, &r, "B", VALUE)
	feed(&r, "unexpected-read\n")
	check(t, secrets.move(&r.host, {.Shared_To_Local, "A", false, true}))
	check(t, secrets.move(&r.host, {.Shared_To_Local, "B", false, true}), 1, "destination secret already exists")
	testing.expect(t, !r.script.fired)
	testing.expect_value(t, err_out(&r), "")
	expect_secret(t, &r, "A", VALUE)
	expect_secret(t, &r, "B", VALUE)
	expect_secret(t, &r, "B", OTHER, shared = true)
	audit_output(t, &r)
}

@(test)
TestMoveDoesNotPrintSecretValues :: proc(t: ^testing.T) {
	move_success(t, false)
}

@(test)
TestMovePreservesUnrelatedScopes :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	other_path := path_at(&r, "other")
	defer delete(other_path)
	seed(t, &r, "A", VALUE)
	seed(t, &r, "A", OTHER, path = other_path)
	seed(t, &r, "A", OTHER, profile = "dev")
	seed(t, &r, "KEEP", OTHER, shared = true)
	check(t, secrets.move(&r.host, {.Local_To_Shared, "A", false, true}))
	expect_secret(t, &r, "A", OTHER, path = other_path)
	expect_secret(t, &r, "A", OTHER, profile = "dev")
	expect_secret(t, &r, "KEEP", OTHER, shared = true)
	expect_secret(t, &r, "A", VALUE, shared = true)
	audit_output(t, &r)
}

@(test)
TestMovePersistenceFailureLeavesVaultUnchanged :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "A", VALUE)
	seed(t, &r, "A", OTHER, shared = true)
	r.fake.fault = proc(_: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
		if step == .Rename && strings.has_suffix(path, storage.VAULT_FILE) do return 5
		return 0
	}
	check(t, secrets.move(&r.host, {.Local_To_Shared, "A", true, true}), 1, "rename")
	testing.expect_value(t, out(&r), "")
	expect_secret(t, &r, "A", VALUE)
	expect_secret(t, &r, "A", OTHER, shared = true)
}

Interleave_Action :: enum { Remove_Key, Add_Destination, Empty_Scope, Add_Local, Lock_Only }
Interleave :: struct { t: ^testing.T, r: ^Rig, action: Interleave_Action, ran, acquired: bool }

interleave_on_read :: proc(data: rawptr) {
	job := (^Interleave)(data)
	job.ran = true
	lock: storage.Lock
	err := secrets.acquire_lock(&job.r.host, &lock)
	job.acquired = err.kind == .None
	check(job.t, err)
	if !job.acquired do return
	defer storage.release_lock(&lock)
	if job.action == .Lock_Only do return
	opened: secrets.Opened_Vault
	defer secrets.close_vault(&opened)
	check(job.t, secrets.open_vault(&job.r.host, &opened))
	ref := secrets.current_scope(&job.r.host)
	switch job.action {
	case .Remove_Key: testing.expect(job.t, vault.remove_secret(&opened.data, ref, "A"))
	case .Add_Destination: testing.expect(job.t, vault.put_secret(&opened.data, secrets.current_scope(&job.r.host, true), "A", OTHER) == nil)
	case .Empty_Scope: testing.expect(job.t, vault.remove_scope(&opened.data, ref))
	case .Add_Local: testing.expect(job.t, vault.put_secret(&opened.data, ref, "ADDED", OTHER) == nil)
	case .Lock_Only:
	}
	check(job.t, secrets.save_vault(&job.r.host, &opened))
}

script_interleave :: proc(r: ^Rig, job: ^Interleave, stdin: string) {
	feed(r, stdin)
	r.script.hook, r.script.hook_ctx = interleave_on_read, job
}

@(test)
TestRunMove_LockNotHeldDuringPrompt :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "A", VALUE)
	job := Interleave{t = t, r = &r, action = .Lock_Only}
	script_interleave(&r, &job, "yes\n")
	check(t, secrets.move(&r.host, {.Local_To_Shared, "A", false, false}))
	testing.expect(t, job.ran && job.acquired)
	expect_secret(t, &r, "A", VALUE, shared = true)
	audit_output(t, &r)
}

@(test)
TestRunMove_RevalidatesUnderLockAfterConcurrentDeletion :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "A", VALUE)
	job := Interleave{t = t, r = &r, action = .Remove_Key}
	script_interleave(&r, &job, "yes\n")
	check(t, secrets.move(&r.host, {.Local_To_Shared, "A", false, false}), 1, "please retry: secret not found in source scope")
	testing.expect(t, job.ran && job.acquired)
	testing.expect_value(t, out(&r), "")
	expect_secret(t, &r, "A", "", exists = false, shared = true)
	audit_output(t, &r)
}

@(test)
move_rechecks_new_destination :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "A", VALUE)
	job := Interleave{t = t, r = &r, action = .Add_Destination}
	script_interleave(&r, &job, "yes\n")
	check(t, secrets.move(&r.host, {.Local_To_Shared, "A", false, false}), 1, "please retry: destination secret already exists")
	testing.expect(t, job.ran && job.acquired)
	expect_secret(t, &r, "A", VALUE)
	expect_secret(t, &r, "A", OTHER, shared = true)
	testing.expect_value(t, out(&r), "")
	audit_output(t, &r)
}
