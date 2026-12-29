#+test
package parity_admin

import "core:crypto"
import "core:fmt"
import "core:strings"
import "core:testing"
import "core:thread"

import "../../../src/admin"
import "../../../src/fault"
import "../../../src/storage"
import "../../../src/vault"
import "../../fixture/vaults"

change_success :: proc(t: ^testing.T, variant: string) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) do return
	if variant == "legacy" && !set_metadata(t, &f, proc(t: ^testing.T, m: ^vault.Meta) {
		testing.expect(t, vault.set_meta_text(m, &m.session_key_source, "") == nil)
	}) { return }
	if variant != "legacy" && !seed_session(t, &f, variant == "permanent") do return
	before, err := vault.load_meta(&f.sys, dir(&f), context.allocator)
	if !ok(t, err) do return
	defer vault.destroy_meta(&before)
	old_vault := read(t, &f, path(&f, "vault/vault.v1.bin"))
	old_config := read(t, &f, path(&f, "vault/config.v1.bin"))
	next := "next-fixture"
	line := "pw\nnext-fixture\n"
	if variant == "trim" do line = " \tpw \n next-fixture \t\n"
	if variant == "short" do next, line = "x", "pw\nx\n"
	send(&f, line)
	if !ok(t, admin.password_change(&f.host, CHANGE)) do return
	testing.expect_value(t, stdout(&f), "Password changed successfully. Vault is now locked.\n")
	password_works(t, &f, next)
	password_works(t, &f, PASS, false)
	testing.expect(t, !storage.file_exists(f.token))
	testing.expect_value(t, wraps(&f), 0)
	testing.expect_value(t, read(t, &f, path(&f, "vault/vault.v1.bin")), old_vault)
	testing.expect_value(t, read(t, &f, path(&f, "vault/config.v1.bin")), old_config)
	meta, e := vault.load_meta(&f.sys, dir(&f), context.allocator)
	if !ok(t, e) do return
	defer vault.destroy_meta(&meta)
	testing.expect_value(t, meta.session_key_source, "random")
	testing.expect(t, meta.session_pub_key_b64 != before.session_pub_key_b64)
	testing.expect(t, meta.enc_session_priv_key_b64 != before.enc_session_priv_key_b64)
	testing.expect(t, meta.salt_password_b64 != before.salt_password_b64)
	expected, floor_err := vault.floor_kdf(before.kdf, context.allocator)
	if ok(t, floor_err) do testing.expect_value(t, meta.kdf, expected)
	expect_session(t, &f, false)
}

@(test)
TestRunPasswordChange_Success :: proc(t: ^testing.T) { change_success(t, "success") }
@(test)
TestRunPasswordChange_RemovesOldSessionWrapKeyAccount :: proc(t: ^testing.T) { change_success(t, "account") }
@(test)
TestRunPasswordChange_TrimsWhitespace :: proc(t: ^testing.T) { change_success(t, "trim") }
@(test)
TestRunPasswordChange_AllowsShortNewPassword :: proc(t: ^testing.T) { change_success(t, "short") }
@(test)
TestRunPasswordChange_LegacyVaultUpgradesSessionKeyMetadata :: proc(t: ^testing.T) { change_success(t, "legacy") }
@(test)
TestPasswordChangeInvalidatesPermanentSession :: proc(t: ^testing.T) { change_success(t, "permanent") }

change_refusal :: proc(t: ^testing.T, variant, script: string, code: int, text: string) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) do return
	if variant == "unsafe" && !set_metadata(t, &f, proc(_: ^testing.T, m: ^vault.Meta) { m.kdf.memory = max(u32) }) { return }
	if variant == "key-len" && !set_metadata(t, &f, proc(_: ^testing.T, m: ^vault.Meta) { m.kdf.key_len = 16 }) { return }
	lock: storage.Lock
	defer storage.release_lock(&lock)
	if variant == "lock" {
		if !ok(t, storage.acquire_mutation_lock(&f.sys, dir(&f), &lock, context.allocator)) do return
		err := storage.acquire_mutation_lock(&f.sys, dir(&f), &storage.Lock{}, context.allocator)
		fails(t, err, 1, "if no kinko process is active, inspect the lock file and remove it manually")
	}
	before := read(t, &f, f.meta)
	send(&f, script)
	fails(t, admin.password_change(&f.host, CHANGE), code, text)
	testing.expect_value(t, stdout(&f), "")
	testing.expect_value(t, read(t, &f, f.meta), before)
}

@(test)
TestRunPasswordChange_RejectsSamePasswordWithSpecificMessage :: proc(t: ^testing.T) {
	change_refusal(t, "", "pw\npw\n", 11, "New password must differ from current password.")
}
@(test)
TestRunPasswordChange_RejectsWhitespaceOnlyPasswordChange :: proc(t: ^testing.T) {
	change_refusal(t, "", "pw\n pw \n", 11, "New password must differ from current password.")
}
@(test)
TestRunPasswordChange_PrioritizesCurrentPasswordAuthOverSamePasswordPolicy :: proc(t: ^testing.T) {
	change_refusal(t, "", "wrong\nwrong\n", 10, "Current password is invalid.")
}
@(test)
TestRunPasswordChange_AuthFailureExitCode :: proc(t: ^testing.T) {
	change_refusal(t, "", "wrong\nnew\n", 10, "Current password is invalid.")
}
@(test)
TestRunPasswordChange_MetadataSafetyValidationExitCode :: proc(t: ^testing.T) {
	change_refusal(t, "unsafe", "pw\nnew\n", 14, "Metadata/KDF parameters rejected by safety validation.")
}
@(test)
TestRunPasswordChange_KeyLenValidationExitCode :: proc(t: ^testing.T) {
	change_refusal(t, "key-len", "pw\nnew\n", 14, "Metadata/KDF parameters rejected by safety validation.")
}
@(test)
TestRunPasswordChange_MutationLockConflict :: proc(t: ^testing.T) {
	change_refusal(t, "lock", "pw\nnew\n", 12, "Password change could not acquire mutation lock.")
}

@(test)
TestRunPasswordChange_RevocationFailureDoesNotCommitPasswordChange :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) || !seed_session(t, &f) do return
	before := read(t, &f, f.meta)
	token := read(t, &f, f.token)
	f.store.fail = {.Delete}
	send(&f, "pw\nnext-fixture\n")
	fails(t, admin.password_change(&f.host, CHANGE), 13, "Failed to revoke previous session wrap key. Password change was rolled back.")
	testing.expect_value(t, read(t, &f, f.meta), before)
	testing.expect_value(t, read(t, &f, f.token), token)
	password_works(t, &f, PASS)
	password_works(t, &f, "next-fixture", false)
	expect_session(t, &f, true)
}

@(test)
TestPasswordChangeRenameFailureLeavesVaultAndSessionIntact :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) || !seed_session(t, &f) do return
	before := read(t, &f, f.meta)
	f.clock.fault_data = &f
	f.clock.fault = proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
		return 5 if step == .Rename && path == (^Fixture)(data).meta else 0
	}
	send(&f, "pw\nnext-fixture\n")
	fails(t, admin.password_change(&f.host, CHANGE), 13, "Failed to persist password update atomically. No changes were applied.")
	testing.expect_value(t, read(t, &f, f.meta), before)
	expect_session(t, &f, true)
}

Meta_Sync_Fault :: struct { directory: string, attempted, failures: int }

@(test)
password_change_reports_unsynced_commit :: proc(t: ^testing.T) {
	for failures in ([2]int{1, 2}) {
		f: Fixture
		defer destroy(&f)
		if !setup(t, &f) do return
		syncs := Meta_Sync_Fault{path(&f, "vault"), 0, failures}
		f.clock.fault_data = &syncs
		f.clock.fault = proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
			s := (^Meta_Sync_Fault)(data)
			if step != .Sync_Dir || path != s.directory do return 0
			s.attempted += 1
			return 5 if s.attempted <= s.failures else 0
		}
		send(&f, "pw\nnext-fixture\n")
		err := admin.password_change(&f.host, CHANGE)
		defer fault.destroy(&err)
		testing.expect_value(t, fault.exit_status(err), 13)
		testing.expect_value(t, syncs.attempted, 2)
		testing.expect_value(t, stdout(&f), "")
		if failures == 1 {
			testing.expect_value(t, err.text, "Failed to persist password update atomically. No changes were applied.")
			password_works(t, &f, PASS)
			password_works(t, &f, "next-fixture", false)
		} else {
			testing.expect_value(t, err.text, "Failed to confirm password update, and rollback failed. The new password may already be in effect.")
			meta, load_err := vault.load_meta(&f.sys, dir(&f), context.allocator)
			if !ok(t, load_err) do return
			defer vault.destroy_meta(&meta)
			dek: vault.Dek
			defer crypto.zero_explicit(&dek, size_of(dek))
			old_err := vault.unwrap_dek(&meta, PASS, &dek, context.allocator)
			new_err := vault.unwrap_dek(&meta, "next-fixture", &dek, context.allocator)
			defer fault.destroy(&old_err)
			defer fault.destroy(&new_err)
			testing.expect(t, (old_err.kind == .None && new_err.kind == .Decrypt_Failed) ||
				(new_err.kind == .None && old_err.kind == .Decrypt_Failed))
		}
	}
}

STALE :: `{"pid":1003,"hostname":"test-host","created_at":"1970-01-01T00:00:00Z"}`

@(test)
TestAcquireMutationLock_WritesMetadataAndReleases :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) do return
	lock: storage.Lock
	defer storage.release_lock(&lock)
	if !ok(t, storage.acquire_mutation_lock(&f.sys, dir(&f), &lock, context.allocator)) do return
	testing.expect_value(t, read(t, &f, f.mutation),
		"{\n  \"pid\": 1000,\n  \"hostname\": \"test-host\",\n  \"created_at\": \"2026-01-01T00:00:00Z\"\n}\n")
	storage.release_lock(&lock)
	testing.expect(t, !storage.file_exists(f.mutation))
}

@(test)
TestAcquireMutationLock_TakesOverStaleSameHostLock :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) || !put(t, &f, f.mutation, STALE) do return
	gone, ae := make(map[i64]bool, 1, context.allocator)
	if !testing.expect(t, ae == nil) do return
	defer delete(gone)
	if _, e := map_insert(&gone, 1003, true); !testing.expect(t, e == nil) do return
	f.clock.gone = gone
	lock: storage.Lock
	defer storage.release_lock(&lock)
	if !ok(t, storage.acquire_mutation_lock(&f.sys, dir(&f), &lock, context.allocator)) do return
	testing.expect(t, strings.contains(read(t, &f, f.mutation), "\"pid\": 1000"))
	testing.expect(t, !storage.file_exists(fmt.tprintf("%s.takeover", f.mutation)))
}

@(test)
TestAcquireMutationLock_CorruptLockBlocks :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) || !put(t, &f, f.mutation, "corrupt") do return
	lock: storage.Lock
	defer storage.release_lock(&lock)
	fails(t, storage.acquire_mutation_lock(&f.sys, dir(&f), &lock, context.allocator), 1, "lock exists at")
	testing.expect_value(t, read(t, &f, f.mutation), "corrupt")
}

Lock_Job :: struct { dir: string, pid: i64, hold: ^storage.Lock, failed: ^bool }

lock_job :: proc(j: Lock_Job) {
	j.failed^ = true
	gone, ae := make(map[i64]bool, 1, context.allocator)
	if ae != nil do return
	defer delete(gone)
	if _, e := map_insert(&gone, 1003, true); e != nil do return
	fake := vaults.Fake_System{pid = j.pid, gone = gone}
	sys := vaults.fake_system(&fake)
	err := storage.acquire_mutation_lock(&sys, j.dir, j.hold, context.allocator)
	j.failed^ = err.kind != .None && err.kind != .Lock_Conflict
	fault.destroy(&err)
}

@(test)
TestAcquireMutationLock_ConcurrentStaleTakeoverOnlyOneWinner :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) || !put(t, &f, f.mutation, STALE) do return
	handles: [12]^thread.Thread
	locks: [12]storage.Lock
	errors: [12]bool
	for &handle, i in handles {
		// lifetime: the directory and disjoint output cells remain valid through all joins.
		handle = thread.create_and_start_with_poly_data(Lock_Job{dir(&f), 2000 + i64(i), &locks[i], &errors[i]}, lock_job)
		if !testing.expect(t, handle != nil) do break
	}
	count := 0
	for handle, i in handles {
		if handle == nil do continue
		thread.destroy(handle)
		testing.expect(t, !errors[i])
		if locks[i].held do count += 1
	}
	for &lock in locks do storage.release_lock(&lock)
	testing.expect_value(t, count, 1)
	testing.expect(t, !storage.file_exists(f.mutation))
	testing.expect(t, !storage.file_exists(fmt.tprintf("%s.takeover", f.mutation)))
}
