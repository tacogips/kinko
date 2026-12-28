#+test
package parity_admin

import "core:fmt"
import "core:strings"
import "core:testing"

import "../../../src/admin"
import "../../../src/storage"

reinit_case :: proc(t: ^testing.T, variant: string) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) do return
	before := read(t, &f, f.meta)
	script := fmt.tprintf("pw\ny\n%s\nnew-fixture\nnew-fixture\n", confirmation(&f))
	switch variant {
	case "wrong-password": script = "wrong\ny\n"
	case "no": script = "pw\nn\n"
	case "wrong-token": script = "pw\ny\nWRONG\n"
	case "partial":
		if !ok(t, storage.remove_file(&f.sys, path(&f, "vault/vault.v1.bin"), context.allocator)) do return
	}
	send(&f, script)
	err := admin.init(&f.host)
	switch variant {
	case "wrong-password": fails(t, err, 1, "password is invalid")
	case "partial": fails(t, err, 1, "partial or complete vault data")
	case: ok(t, err)
	}
	testing.expect_value(t, strings.contains(stderr(&f), "already initialized"), variant != "partial")
	testing.expect_value(t, strings.contains(stderr(&f), "DANGER:"), variant != "partial")
	if variant == "success" {
		testing.expect_value(t, stdout(&f), "explosion completed: kinko data files removed\ninitialized\n")
		testing.expect(t, strings.contains(stderr(&f), "Confirm password: "))
		password_works(t, &f, "new-fixture")
		password_works(t, &f, PASS, false)
		return
	}
	if variant == "wrong-token" || variant == "no" do testing.expect_value(t, stdout(&f), "aborted\n")
	testing.expect(t, !strings.contains(stderr(&f), "New password: "))
	testing.expect_value(t, read(t, &f, f.meta), before)
	if variant != "partial" do all_artifacts(t, &f)
}

@(test)
TestRunInit_OverInitializedVault_PipedSuccessRotatesPassword :: proc(t: ^testing.T) { reinit_case(t, "success") }
@(test)
TestRunInit_OverInitializedVault_WrongOldPasswordFailsAndVaultIntact :: proc(t: ^testing.T) { reinit_case(t, "wrong-password") }
@(test)
TestRunInit_OverInitializedVault_DeclineConfirmationAbortsWithVaultIntact :: proc(t: ^testing.T) { reinit_case(t, "no") }
@(test)
TestRunInit_OverInitializedVault_WrongConfirmationTokenAbortsWithVaultIntact :: proc(t: ^testing.T) { reinit_case(t, "wrong-token") }
@(test)
TestRunInit_PartialVaultArtifact_StillRefusedWithoutExplosionFlow :: proc(t: ^testing.T) { reinit_case(t, "partial") }
