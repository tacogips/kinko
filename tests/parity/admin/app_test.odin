#+test
package parity_admin

import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"

import "../../../src/admin"
import "../../../src/storage"
import "../../../src/vault"

@(test)
TestIsInitializedDataDir :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f, false) do return
	testing.expect(t, !storage.is_initialized(dir(&f)))
	if !ok(t, storage.ensure_layout(&f.sys, dir(&f), context.allocator)) do return
	for name in ([3]string{"vault/meta.v1.json", "vault/config.v1.bin", "vault/vault.v1.bin"}) {
		if !put(t, &f, path(&f, name), "x") do return
	}
	testing.expect(t, storage.is_initialized(dir(&f)))
}

@(test)
TestAnyVaultArtifact :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f, false) do return
	testing.expect(t, !storage.any_artifact(dir(&f)))
	if !ok(t, storage.ensure_layout(&f.sys, dir(&f), context.allocator)) do return
	if !put(t, &f, path(&f, "vault/config.v1.bin"), "x") do return
	testing.expect(t, storage.any_artifact(dir(&f)) && !storage.is_initialized(dir(&f)))
}

@(test)
TestRunInit_RefusesWhenPartialVaultArtifactPresent :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f, false) || !ok(t, storage.ensure_layout(&f.sys, dir(&f), context.allocator)) do return
	f.bench.rt.opts.confirm = true
	survivor := path(&f, "vault/config.v1.bin")
	if !put(t, &f, survivor, "leftover") do return
	send(&f, "pw\npw\n")
	fails(t, admin.init(&f.host), 1, "partial or complete vault data")
	testing.expect_value(t, read(t, &f, survivor), "leftover")
}

init_case :: proc(t: ^testing.T, force: bool, script := "pw\npw\n", bootstrap := "",
	explicit := false, mode := "", store_available := true) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f, false) do return
	f.bench.rt.opts.force = force
	f.bench.rt.opts.confirm = !force
	f.bench.rt.opts.data_dir_explicit = explicit
	f.bench.rt.opts.keychain_preflight = mode
	if !store_available do f.store.fail = {.Get, .Set, .Delete}
	probed := false
	f.store.hook_ctx = &probed
	f.store.hook = proc(data: rawptr, op: string) { (^bool)(data)^ = op == "set" }
	cfg := f.bench.rt.opts.config_path
	old_dir := ""
	if bootstrap == "same" do old_dir = dir(&f)
	if bootstrap == "other" do old_dir = path(&f, "../existing")
	if old_dir != "" && !ok(t, storage.write_bootstrap(&f.sys, cfg, old_dir, context.allocator)) do return
	send(&f, script)
	if mode == "required" && !store_available {
		fails(t, admin.init(&f.host), 1, "keychain preflight failed")
		testing.expect(t, probed)
		_, err := storage.stat(&f.sys, dir(&f), context.allocator)
		fails(t, err, 1, "stat ")
		testing.expect_value(t, f.script.used, 0)
		return
	}
	if !ok(t, admin.init(&f.host)) do return
	testing.expect_value(t, probed, mode != "off")
	testing.expect_value(t, stdout(&f), "initialized\n")
	testing.expect(t, storage.is_initialized(dir(&f)))
	switch mode {
	case "best-effort":
		testing.expect(t, strings.contains(stderr(&f), "WARNING: keychain preflight failed"))
		testing.expect(t, strings.contains(stderr(&f), "unlock/session may fail later"))
	case "off":
		testing.expect(t, strings.contains(stderr(&f), "WARNING: keychain preflight is disabled"))
	case:
		testing.expect(t, !strings.contains(stderr(&f), "WARNING: keychain preflight"))
	}
	if script != "pw\npw\n" do password_works(t, &f, PASS)
	value, present, err := storage.load_bootstrap_data_dir(&f.sys, cfg, context.temp_allocator)
	if !ok(t, err) do return
	testing.expect(t, present)
	testing.expect_value(t, value, old_dir if bootstrap == "other" else dir(&f))
	if bootstrap == "other" {
		testing.expect(t, strings.contains(stderr(&f), "still points to "))
	} else {
		testing.expect(t, !strings.contains(stderr(&f), "NOTICE:"))
	}
}

@(test)
TestRunInit_NonTTYWithoutForceSucceeds :: proc(t: ^testing.T) { init_case(t, false) }
@(test)
TestRunInit_WithForceSucceeds :: proc(t: ^testing.T) { init_case(t, true) }
@(test)
TestRunInit_TrimsWhitespaceFromPassword :: proc(t: ^testing.T) { init_case(t, false, "  pw \t\n pw \n") }
@(test)
TestRunInit_ExplicitKinkoDirDoesNotOverwriteExistingConfigPointingElsewhere :: proc(t: ^testing.T) {
	init_case(t, true, bootstrap = "other", explicit = true)
}
@(test)
TestRunInit_WritesConfigWhenNoneExists :: proc(t: ^testing.T) { init_case(t, true, explicit = true) }
@(test)
TestRunInit_ExistingConfigPointingAtSameDirSucceeds :: proc(t: ^testing.T) {
	init_case(t, true, bootstrap = "same", explicit = true)
}
@(test)
TestRunInit_KeychainPreflightFailure :: proc(t: ^testing.T) {
	init_case(t, true, mode = "required", store_available = false)
}
@(test)
TestRunInit_KeychainPreflightBestEffortContinues :: proc(t: ^testing.T) {
	init_case(t, true, mode = "best-effort", store_available = false)
}
@(test)
TestRunInit_KeychainPreflightOffSkipsCheck :: proc(t: ^testing.T) {
	init_case(t, true, mode = "off", store_available = false)
}

unlock_preflight :: proc(t: ^testing.T, mode: string) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) do return
	f.bench.rt.opts.keychain_preflight = mode
	f.store.fail = {.Get, .Set, .Delete}
	send(&f, "pw\npw\npw\n")
	if mode == "required" {
		fails(t, admin.unlock(&f.host, {}), 13, "keychain unavailable for unlock")
		testing.expect_value(t, f.script.used, 0)
	} else {
		fails(t, admin.unlock(&f.host, {}), 13, "unlock failed: prepare session wrap key")
		testing.expect_value(t, strings.count(stderr(&f), "Password: "), 1)
		testing.expect_value(t, strings.contains(stderr(&f), "WARNING: keychain preflight failed for unlock"), mode == "best-effort")
	}
}

@(test)
TestRunUnlock_FailsFastWhenKeychainUnavailable :: proc(t: ^testing.T) { unlock_preflight(t, "required") }
@(test)
TestRunUnlock_KeychainPreflightOffSkipsEarlyFailure :: proc(t: ^testing.T) { unlock_preflight(t, "off") }
@(test)
TestRunUnlock_KeychainPreflightBestEffortWarns :: proc(t: ^testing.T) { unlock_preflight(t, "best-effort") }
@(test)
TestUnlockWithRetries_SurfacesNonCredentialFailure :: proc(t: ^testing.T) { unlock_preflight(t, "off") }

@(test)
TestUnlockWithRetries_CorruptMetaFailsFast :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) || !set_metadata(t, &f, proc(t: ^testing.T, m: ^vault.Meta) {
		testing.expect(t, vault.set_meta_text(m, &m.wrapped_dek_pass_b64, "%%%not-base64%%%") == nil)
	}) { return }
	send(&f, "pw\npw\npw\n")
	fails(t, admin.unlock(&f.host, {}), 13, "unlock failed: unwrap data key")
	testing.expect_value(t, stderr(&f), "Password: ")
}

@(test)
TestRunUnlock_AlreadyUnlockedDoesNotPromptForCredential :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) || !seed_session(t, &f) do return
	send(&f, "")
	ok(t, admin.unlock(&f.host, {}))
	testing.expect(t, strings.has_prefix(stdout(&f), "unlocked"))
	testing.expect_value(t, stderr(&f), "")
	testing.expect(t, !f.script.fired)
}

status_case :: proc(t: ^testing.T, operation: string) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) do return
	if operation != "new" && !seed_session(t, &f) do return
	send(&f, "pw\n")
	switch operation {
	case "status": ok(t, admin.status(&f.host))
	case "active": ok(t, admin.unlock(&f.host, {}))
	case "new": ok(t, admin.unlock(&f.host, {BASE, true, false}))
	}
	zone := admin.local_zone(&f.bench.rt.env, EPOCH + 300)
	expected := admin.format_local(EPOCH + 300, zone)
	testing.expect_value(t, stdout(&f), fmt.tprintf("unlocked (auto-lock at %s)\n", expected))
}

@(test)
TestRunStatus_UnlockedShowsAutoLockTimeInLocalTimezone :: proc(t: ^testing.T) { status_case(t, "status") }
@(test)
TestRunUnlock_ShowsAutoLockTimeWhenAlreadyUnlocked :: proc(t: ^testing.T) { status_case(t, "active") }
@(test)
TestRunUnlock_ShowsAutoLockTimeAfterSuccessfulUnlock :: proc(t: ^testing.T) { status_case(t, "new") }

refresh :: proc(t: ^testing.T, correct: bool) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) || !seed_session(t, &f) do return
	previous := read(t, &f, f.token)
	send(&f, "pw\n" if correct else "bad\nbad\nbad\n")
	err := admin.unlock(&f.host, {time.Hour, true, false})
	if correct {
		ok(t, err)
		testing.expect(t, previous != read(t, &f, f.token))
		expect_session(t, &f, true, EPOCH + 3600)
		testing.expect_value(t, stderr(&f), "Password: ")
	} else {
		fails(t, err, 10, "credential mismatch")
		expect_session(t, &f, false)
		testing.expect(t, !storage.file_exists(f.token))
	}
}

@(test)
TestRunUnlock_WithTimeoutWhenAlreadyUnlockedRefreshesAfterPassword :: proc(t: ^testing.T) { refresh(t, true) }
@(test)
TestRunUnlock_WithTimeoutWhenAlreadyUnlockedRelocksBeforeCredentialFailure :: proc(t: ^testing.T) { refresh(t, false) }
