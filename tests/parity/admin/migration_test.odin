#+test
package parity_admin

import "core:strings"
import "core:testing"

import "../../../src/admin"
import "../../../src/storage"
import "../../../src/vault"
import "../../fixture"

remove_machine_id :: proc(t: ^testing.T, m: ^vault.Meta) {
	testing.expect(t, vault.set_meta_text(m, &m.machine_id, "") == nil)
}

@(test)
TestMigrationPreviewApplyIdempotenceAndDoctorLifecycle :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) || !set_metadata(t, &f, remove_machine_id) do return
	before := read(t, &f, f.meta)
	send(&f, "")
	ok(t, admin.migration(&f.host, {}))
	testing.expect_value(t, stdout(&f), "migration preview\npending assign-machine-id\n")
	testing.expect_value(t, stderr(&f), "")
	testing.expect_value(t, read(t, &f, f.meta), before)
	send(&f, "")
	ok(t, admin.doctor(&f.host))
	testing.expect(t, strings.contains(stdout(&f), "WARNING machine-id: machine_id is missing"))
	send(&f, "pw\n")
	f.clock.now += 1_000_000_000
	ok(t, admin.migration(&f.host, {yes = true, json = true}))
	testing.expect_value(t, stdout(&f), "{\"mode\":\"apply\",\"steps\":[{\"name\":\"assign-machine-id\",\"pending\":true,\"applied\":true}]}\n")
	testing.expect_value(t, stderr(&f), "Re-enter password: ")
	after := read(t, &f, f.meta)
	testing.expect(t, before != after)
	meta, err := vault.load_meta(&f.sys, dir(&f), context.allocator)
	if !ok(t, err) do return
	defer vault.destroy_meta(&meta)
	testing.expect(t, vault.is_valid_machine_id(meta.machine_id))
	testing.expect_value(t, meta.updated_at, "2026-01-01T00:00:01Z")
	send(&f, "")
	ok(t, admin.migration(&f.host, {yes = true}))
	testing.expect_value(t, stdout(&f), "no pending migrations\n")
	testing.expect(t, !f.script.fired)
	testing.expect_value(t, read(t, &f, f.meta), after)
	send(&f, "")
	ok(t, admin.doctor(&f.host))
	testing.expect_value(t, stdout(&f), DOCTOR_OK)
}

Migration_Race :: struct { t: ^testing.T, f: ^Fixture, changed: bool }

@(test)
TestMigrationAuthenticatesAgainstLockedMetadataSnapshot :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) || !set_metadata(t, &f, remove_machine_id) do return
	race := Migration_Race{t, &f, false}
	send(&f, "pw\n")
	f.script.hook_ctx = &race
	f.script.hook = proc(data: rawptr) {
		s := (^Migration_Race)(data)
		rt := s.f.bench.rt
		script := fixture.Script{bytes = "pw\nchanged-password\n"}
		fixture.script_input(&script, &rt.stdin)
		host := s.f.host
		host.rt = &rt
		s.changed = ok(s.t, admin.password_change(&host, CHANGE))
	}
	fails(t, admin.migration(&f.host, {yes = true}), 10, "Vault password verification failed.")
	testing.expect(t, race.changed)
	meta, err := vault.load_meta(&f.sys, dir(&f), context.allocator)
	if !ok(t, err) do return
	defer vault.destroy_meta(&meta)
	testing.expect_value(t, meta.machine_id, "")
	password_works(t, &f, "changed-password")
	testing.expect(t, !storage.file_exists(f.mutation))
}
