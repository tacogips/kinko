#+test
package parity_admin

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"

import "../../../src/admin"
import "../../../src/fault"
import "../../../src/session"
import "../../../src/storage"
import "../../../src/vault"

all_artifacts :: proc(t: ^testing.T, f: ^Fixture) {
	for name in ([4]string{"vault/meta.v1.json", "vault/config.v1.bin", "vault/vault.v1.bin", "vault/.kinko-vault-marker"}) {
		testing.expectf(t, storage.file_exists(path(f, name)), "artifact %s should survive", name)
	}
}

mount_refusal :: proc(data: rawptr, _: ^storage.System, _: string, config: ^vault.Config, _: mem.Allocator) -> fault.Error {
	(^bool)(data)^ = config.values["configured_folder"] == "work"
	return fault.fixed(1, "refusing explosion: folder is mounted: work")
}

explosion_case :: proc(t: ^testing.T, variant: string) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) do return
	token := confirmation(&f)
	script := fmt.tprintf("pw\ny\n%s\n", token)
	arg, message: string
	code := 0
	keep := false
	mount_called := false
	folder := path(&f, "folders")
	mutation: storage.Lock
	defer storage.release_lock(&mutation)
	switch variant {
	case "folders":
		if !ok(t, storage.make_dirs(&f.sys, path(&f, "folders/fixture"), context.allocator)) do return
		if !put(t, &f, path(&f, "folders/fixture/payload"), "synthetic") do return
	case "mounted":
		if !seed_session(t, &f) || !ok(t, admin.config_set(&f.host, "configured_folder", "work")) do return
		f.host.mounts = {&mount_called, mount_refusal}
		code, message, keep = 1, "folder is mounted: work", true
	case "abort":
		script, keep = "pw\nn\n", true
	case "wrong":
		script = fmt.tprintf("wrong\ny\n%s\n", token)
		code, message, keep = 1, "password is invalid", true
	case "token":
		script, keep = "pw\ny\nwrong\n", true
	case "empty-token":
		script = "pw\ny\n\n"
		code, message, keep = 1, "empty secret not allowed", true
	case "marker":
		if !ok(t, storage.remove_file(&f.sys, path(&f, "vault/.kinko-vault-marker"), context.allocator)) do return
		code, message, keep = 1, "missing vault marker", true
	case "root", "vault":
		arg = "stray" if variant == "root" else "vault/stray"
		if !put(t, &f, path(&f, arg), "preserve") do return
		message = "unexpected entry in data dir" if variant == "root" else "unexpected file in vault dir"
		code, keep = 1, true
	case "remove-wrap", "warn-wrap":
		if !seed_session(t, &f) do return
		testing.expect_value(t, wraps(&f), 1)
		if variant == "warn-wrap" do f.store.fail = {.Delete}
	case "lock-conflict", "release-before":
		if !ok(t, storage.acquire_mutation_lock(&f.sys, dir(&f), &mutation, context.allocator)) do return
		if variant == "release-before" {
			storage.release_lock(&mutation)
		} else {
			code, message, keep = 12, "Explosion could not acquire mutation lock.", true
		}
	}

	send(&f, script)
	err := admin.explosion(&f.host)
	if code != 0 {
		fails(t, err, code, message)
		testing.expect_value(t, stdout(&f), "")
	} else {
		ok(t, err)
		testing.expect_value(t, stdout(&f), "aborted\n" if keep else "explosion completed: kinko data files removed\n")
	}
	if keep {
		if variant == "marker" {
			testing.expect(t, storage.is_initialized(dir(&f)))
		} else {
			all_artifacts(t, &f)
		}
	} else {
		testing.expect(t, !storage.any_artifact(dir(&f)))
		testing.expect(t, !storage.file_exists(f.token))
		testing.expect(t, !storage.file_exists(f.mutation))
		for name in ([2]string{"vault", "lock"}) {
			_, stat_err := os.stat(path(&f, name), context.temp_allocator)
			testing.expect(t, stat_err == nil)
		}
		testing.expect(t, strings.contains(stderr(&f), fmt.tprintf("Type confirmation token \"%s\" to proceed: ", token)))
	}
	if arg != "" do testing.expect_value(t, read(t, &f, path(&f, arg)), "preserve")
	if variant == "mounted" {
		testing.expect(t, mount_called)
		testing.expect(t, !strings.contains(stderr(&f), "Are you absolutely sure?"))
	}
	if variant == "folders" {
		_, stat_err := os.stat(folder, context.temp_allocator)
		testing.expect(t, stat_err != nil)
	}
	if variant == "remove-wrap" do testing.expect_value(t, wraps(&f), 0)
	if variant == "warn-wrap" {
		testing.expect(t, strings.contains(stderr(&f), "warning: session wrap key cleanup failed"))
		testing.expect_value(t, wraps(&f), 1)
	}
}

@(test)
TestRunExplosion_DoubleConfirmAndWipe :: proc(t: ^testing.T) { explosion_case(t, "wipe") }
@(test)
TestRunExplosion_RemovesFolderStorage :: proc(t: ^testing.T) { explosion_case(t, "folders") }
@(test)
TestRunExplosion_RefusesMountedFolder :: proc(t: ^testing.T) { explosion_case(t, "mounted") }
@(test)
TestRunExplosion_Abort :: proc(t: ^testing.T) { explosion_case(t, "abort") }
@(test)
TestRunExplosion_WrongPassword :: proc(t: ^testing.T) { explosion_case(t, "wrong") }
@(test)
TestRunExplosion_BadTokenAborts :: proc(t: ^testing.T) { explosion_case(t, "token") }
@(test)
TestRunExplosion_MissingMarkerRejected :: proc(t: ^testing.T) { explosion_case(t, "marker") }
@(test)
TestRunExplosion_UnexpectedRootFileRejected :: proc(t: ^testing.T) { explosion_case(t, "root") }
@(test)
TestRunExplosion_UnexpectedVaultFileRejected :: proc(t: ^testing.T) { explosion_case(t, "vault") }
@(test)
TestRunExplosion_RemovesWrapKeyFromStore :: proc(t: ^testing.T) { explosion_case(t, "remove-wrap") }
@(test)
TestRunExplosion_ContinuesWhenWrapKeyCleanupFails :: proc(t: ^testing.T) { explosion_case(t, "warn-wrap") }
@(test)
TestVerifyExplosionPassword_NonTerminalPathMatchesPriorBehavior :: proc(t: ^testing.T) { explosion_case(t, "wipe") }
@(test)
TestRunExplosion_LockHeldDuringConfirmationBlocksDestructivePurge :: proc(t: ^testing.T) { explosion_case(t, "lock-conflict") }
@(test)
TestRunExplosion_RevalidatesLayoutUnderLockAfterConfirmation :: proc(t: ^testing.T) { explosion_case(t, "release-before") }
@(test)
TestRunExplosion_RejectsEmptyConfirmationToken :: proc(t: ^testing.T) { explosion_case(t, "empty-token") }

@(test)
TestValidateKinkoDataDirLayout_ToleratesPresentMutationLockFile :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) || !put(t, &f, f.mutation, "{}\n") do return
	ok(t, storage.validate_purge_layout(&f.sys, dir(&f), context.allocator))
	send(&f, "pw\nn\n")
	ok(t, admin.explosion(&f.host))
	testing.expect_value(t, stdout(&f), "aborted\n")
}

@(test)
TestExplosionPreservesVaultWhileSessionPublicationIsLocked :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) || !seed_session(t, &f) do return
	held: storage.Lock
	defer storage.release_lock(&held)
	if !ok(t, session.acquire_session_lock(f.host.env, dir(&f), &held, context.allocator)) do return
	before := read(t, &f, f.token)
	script := fmt.tprintf("pw\ny\n%s\n", confirmation(&f))
	send(&f, script)
	err := admin.explosion(&f.host)
	defer fault.destroy(&err)
	testing.expect_value(t, err.kind, fault.Kind.Lock_Conflict)
	testing.expect(t, strings.contains(err.text, "acquire session lock"))
	all_artifacts(t, &f)
	testing.expect_value(t, read(t, &f, f.token), before)
	testing.expect_value(t, wraps(&f), 1)
	storage.release_lock(&held)
	send(&f, script)
	if !ok(t, admin.explosion(&f.host)) do return
	testing.expect(t, !storage.any_artifact(dir(&f)))
	testing.expect(t, !storage.file_exists(f.token))
	testing.expect(t, !storage.file_exists(path(&f, "lock/" + storage.SESSION_LOCK)))
	testing.expect_value(t, wraps(&f), 0)
}

@(test)
TestRunConfig_SetMutationLockConflictExitCode :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) || !seed_session(t, &f) do return
	mutation: storage.Lock
	defer storage.release_lock(&mutation)
	if !ok(t, storage.acquire_mutation_lock(&f.sys, dir(&f), &mutation, context.allocator)) do return
	before := read(t, &f, path(&f, "vault/config.v1.bin"))
	fails(t, admin.config_set(&f.host, "key", "new"), 12, "Vault mutation in progress.")
	testing.expect_value(t, read(t, &f, path(&f, "vault/config.v1.bin")), before)
}

@(test)
TestAdminRefusesMissingMountGuard :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) do return
	f.host.mounts = {}
	send(&f, fmt.tprintf("pw\ny\n%s\npw\npw\n", confirmation(&f)))
	fails(t, admin.explosion(&f.host), 13, "Folder mount status is unavailable.")
	fails(t, admin.init(&f.host), 13, "Folder mount status is unavailable.")
	all_artifacts(t, &f)
	testing.expect(t, !f.script.fired)
}

@(test)
TestExplosionChecksLayoutAgainAfterLockAcquisition :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) do return
	f.clock.fault_data = &f
	f.clock.fault = proc(data: rawptr, step: storage.Step, file: string) -> storage.Os_Code {
		f := (^Fixture)(data)
		if step == .Create && file == f.mutation {
			err := storage.write_private(nil, path(f, "late-file"), transmute([]byte)string("preserve"), context.allocator)
			defer fault.destroy(&err)
			if err.kind != .None do return 5
		}
		return 0
	}
	send(&f, fmt.tprintf("pw\ny\n%s\n", confirmation(&f)))
	fails(t, admin.explosion(&f.host), 1, "unexpected entry in data dir")
	all_artifacts(t, &f)
	testing.expect_value(t, read(t, &f, path(&f, "late-file")), "preserve")
}

@(test)
TestConfigPreservesUnrelatedEntriesAndSortsKeys :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) || !seed_session(t, &f) do return
	if !ok(t, admin.config_set(&f.host, "zed", "1")) ||
	   !ok(t, admin.config_set(&f.host, "_internal_fixture", "2")) ||
	   !ok(t, admin.config_set(&f.host, "zed", "3")) { return }
	testing.expect_value(t, stdout(&f), "")
	ok(t, admin.config_show(&f.host))
	testing.expect_value(t, stdout(&f), "_internal_fixture=2\nzed=3\n")
}
