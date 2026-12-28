#+test
package parity_admin

import "core:os"
import "core:strings"
import "core:testing"

import "../../../src/admin"
import "../../../src/session"
import "../../../src/vault"

DOCTOR_OK :: "OK session-key-source: vault metadata uses random session key material.\nOK session-token: no corrupt active session diagnostics.\n"

doctor_case :: proc(t: ^testing.T, variant: string) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) do return
	want: string
	switch variant {
	case "legacy":
		if !set_metadata(t, &f, proc(t: ^testing.T, m: ^vault.Meta) {
			testing.expect(t, vault.set_meta_text(m, &m.session_key_source, "") == nil)
		}) { return }
		want = "WARNING legacy-session-key: session_key_source is missing"
	case "corrupt":
		if !put(t, &f, f.token, "not-json") do return
		want = "WARNING session-token: session token is not valid JSON"
	case "wrap":
		if !seed_session(t, &f) || !ok(t, session.delete_wrap_key(&f.env, dir(&f))) do return
		want = "WARNING session-token: active session token exists but session wrap key cannot be loaded"
	case "unreadable", "diagnose-unreadable":
		if !testing.expect(t, os.make_directory(f.token) == nil) do return
		want = "WARNING session-token: session token could not be read"
	case "diagnose-missing":
	case:
		want = DOCTOR_OK
	}
	if strings.has_prefix(variant, "diagnose-") {
		meta, err := vault.load_meta(&f.sys, dir(&f), context.allocator)
		if !ok(t, err) do return
		defer vault.destroy_meta(&meta)
		warning := session.diagnose(&f.env, dir(&f), &meta)
		if want == "" do testing.expect_value(t, warning, "")
		if want != "" do testing.expect(t, strings.has_prefix(warning, want))
		return
	}
	if !ok(t, admin.doctor(&f.host)) do return
	testing.expectf(t, strings.has_prefix(stdout(&f), want), "doctor output %q", stdout(&f))
	if variant != "random" && variant != "golden" do testing.expect(t, !strings.contains(stdout(&f), "OK session-token"))
	if variant == "golden" do testing.expect_value(t, stdout(&f), DOCTOR_OK)
	testing.expect_value(t, stderr(&f), "")
}

@(test)
TestRunDoctorWarnsForLegacySessionKeyMetadata :: proc(t: ^testing.T) { doctor_case(t, "legacy") }
@(test)
TestRunDoctorReportsRandomSessionKeyMetadata :: proc(t: ^testing.T) { doctor_case(t, "random") }
@(test)
TestRunDoctorLegacyOutputGolden :: proc(t: ^testing.T) { doctor_case(t, "golden") }
@(test)
TestRunDoctorWarnsForCorruptSessionToken :: proc(t: ^testing.T) { doctor_case(t, "corrupt") }
@(test)
TestRunDoctorWarnsForMissingSessionWrapKey :: proc(t: ^testing.T) { doctor_case(t, "wrap") }
@(test)
TestDiagnoseSessionToken_MissingTokenIsSilentNoWarning :: proc(t: ^testing.T) { doctor_case(t, "diagnose-missing") }
@(test)
TestDiagnoseSessionToken_NonNotExistReadErrorProducesWarning :: proc(t: ^testing.T) { doctor_case(t, "diagnose-unreadable") }
@(test)
TestRunDoctorWarnsForUnreadableSessionToken :: proc(t: ^testing.T) { doctor_case(t, "unreadable") }
