#+test
package parity_admin

import "core:crypto"
import "core:fmt"
import "core:mem"
import "core:testing"

import "../../../src/admin"
import "../../../src/session"
import "../../../src/storage"
import "../../../src/vault"
import "../../fixture"

WIPE_PASSWORD :: "wiping-check-password"
WIPE_NEXT :: "wiping-check-next-password"
WIPE_VALUE :: "wiping-check-config-value"
WIPE_FAILURE :: "wiping-check-replacement-value"

Wipe_Probe :: struct {
	wiping: fixture.Wiping,
	backing: mem.Allocator,
	loaded_values, saved_plaintext: int,
}

probe_allocator :: proc(p: ^Wipe_Probe, needles: [][]byte) -> mem.Allocator {
	p.backing = fixture.wiping_allocator(&p.wiping, needles)
	return {probe_allocation, p}
}

probe_allocation :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int,
	old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	p := (^Wipe_Probe)(data)
	block, err := p.backing.procedure(p.backing.data, mode, size, alignment, old, old_size, loc)
	if err == nil && (mode == .Alloc || mode == .Alloc_Non_Zeroed) {
		// The owned config value and encoded plaintext must both use Host.backing.
		if size == len(WIPE_VALUE) && (loc.procedure == "own_data_text" || loc.procedure == "put_value") {
			p.loaded_values += 1
		}
		if loc.procedure == "save_config" do p.saved_plaintext += 1
	}
	return block, err
}

expect_wiped :: proc(t: ^testing.T, p: ^Wipe_Probe, step: string) {
	testing.expectf(t, p.wiping.freed > 0, "%s did not release any allocations from Host.backing", step)
	testing.expectf(t, p.wiping.blocks == nil, "%s left live allocations on Host.backing", step)
	testing.expectf(t, !p.wiping.failed, "%s released storage containing sensitive data", step)
}

setup_wiping :: proc(t: ^testing.T, f: ^Fixture) -> bool {
	// Keep the synthetic vault setup outside all allocation measurements.
	return setup(t, f, false) &&
		ok(t, storage.ensure_layout(&f.sys, dir(f), context.allocator)) &&
		ok(t, vault.init_vault(&f.sys, dir(f), WIPE_PASSWORD, context.allocator, vault.CHEAP_KDF))
}

@(test)
TestAdminWipesUnlockPasswordOnHostBacking :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup_wiping(t, &f) do return
	needles := [][]byte{transmute([]byte)string(WIPE_PASSWORD), transmute([]byte)string(WIPE_NEXT)}
	for failure in ([2]bool{true, false}) {
		probe: Wipe_Probe
		f.host.backing = probe_allocator(&probe, needles)
		if failure {
			send(&f, (WIPE_NEXT + "\n") + (WIPE_NEXT + "\n") + (WIPE_NEXT + "\n"))
			fails(t, admin.unlock(&f.host, {permanent = true}), 10, "credential mismatch")
		} else {
			send(&f, WIPE_PASSWORD + "\n")
			ok(t, admin.unlock(&f.host, {permanent = true}))
		}
		expect_wiped(t, &probe, "unlock")
	}
}

@(test)
TestAdminWipesConfigSetOnHostBacking :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup_wiping(t, &f) do return
	send(&f, WIPE_PASSWORD + "\n")
	if !ok(t, admin.unlock(&f.host, {permanent = true})) ||
	   !ok(t, admin.config_set(&f.host, "key", WIPE_VALUE)) { return }
	config_path := path(&f, ARTIFACTS[2])
	before := read(t, &f, config_path)
	needles := [][]byte{transmute([]byte)string(WIPE_VALUE), transmute([]byte)string(WIPE_FAILURE)}
	send(&f, "")
	for failure in ([2]bool{true, false}) {
		probe: Wipe_Probe
		f.host.backing = probe_allocator(&probe, needles)
		if failure {
			f.clock.fault_data = &config_path
			f.clock.fault = proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
				return 5 if step == .Rename && path == (^string)(data)^ else 0
			}
			fails(t, admin.config_set(&f.host, "key", WIPE_FAILURE), 1, "rename")
			f.clock.fault = nil
			testing.expect(t, read(t, &f, config_path) == before)
		} else {
			ok(t, admin.config_set(&f.host, "key", WIPE_FAILURE))
		}
		expect_wiped(t, &probe, "config set")
		testing.expectf(t, probe.loaded_values > 0, "config set did not load sensitive values on Host.backing")
		testing.expectf(t, probe.saved_plaintext > 0, "config set did not allocate save plaintext on Host.backing")
	}
}

@(test)
TestAdminWipesConfigShowOnHostBacking :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup_wiping(t, &f) do return
	send(&f, WIPE_PASSWORD + "\n")
	if !ok(t, admin.unlock(&f.host, {permanent = true})) ||
	   !ok(t, admin.config_set(&f.host, "key", WIPE_VALUE)) { return }
	needles := [][]byte{transmute([]byte)string(WIPE_VALUE)}
	for failure in ([2]bool{false, true}) {
		probe: Wipe_Probe
		send(&f, "")
		if failure {
			// Decode one sensitive entry before rejecting the next entry's type.
			dek: vault.Dek
			defer crypto.zero_explicit(&dek, size_of(dek))
			_, err := session.load_dek(&f.env, dir(&f), &dek)
			if !ok(t, err) do return
			plain :: `{"key":"` + WIPE_VALUE + `","invalid":true}`
			blob, seal_err := vault.seal_blob(&f.sys, dek[:], transmute([]byte)string(plain), vault.AAD_CONFIG, context.allocator)
			if !ok(t, seal_err) do return
			defer delete(blob, context.allocator)
			if !put(t, &f, path(&f, ARTIFACTS[2]), blob) do return
		}
		f.host.backing = probe_allocator(&probe, needles)
		if failure {
			fails(t, admin.config_show(&f.host), 1, "cannot unmarshal")
			testing.expect_value(t, stdout(&f), "")
		} else {
			ok(t, admin.config_show(&f.host))
			testing.expect_value(t, stdout(&f), "key=" + WIPE_VALUE + "\n")
		}
		expect_wiped(t, &probe, "config show")
		testing.expectf(t, probe.loaded_values > 0, "config show did not load sensitive values on Host.backing")
	}
}

@(test)
TestAdminWipesPasswordChangeOnHostBacking :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup_wiping(t, &f) do return
	needles := [][]byte{transmute([]byte)string(WIPE_PASSWORD), transmute([]byte)string(WIPE_NEXT)}
	for failure in ([2]bool{true, false}) {
		probe: Wipe_Probe
		f.host.backing = probe_allocator(&probe, needles)
		next := WIPE_PASSWORD if failure else WIPE_NEXT
		send(&f, fmt.tprintf("%s\n%s\n", WIPE_PASSWORD, next))
		if failure {
			fails(t, admin.password_change(&f.host, CHANGE), 11, "New password must differ")
		} else {
			ok(t, admin.password_change(&f.host, CHANGE))
		}
		expect_wiped(t, &probe, "password change")
	}
}
