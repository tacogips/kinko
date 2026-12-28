#+test
package parity_admin

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"

import "../../../src/admin"
import "../../../src/app"
import "../../../src/fault"
import "../../../src/storage"
import "../../../src/vault"
import "../../fixture"

ARTIFACTS :: [4]string{"vault/meta.v1.json", "vault/vault.v1.bin", "vault/config.v1.bin", "vault/.kinko-vault-marker"}

snapshot_artifacts :: proc(t: ^testing.T, f: ^Fixture) -> [len(ARTIFACTS)]string {
	snapshot: [len(ARTIFACTS)]string
	for name, i in ARTIFACTS do snapshot[i] = read(t, f, path(f, name))
	return snapshot
}

expect_artifacts :: proc(t: ^testing.T, f: ^Fixture, saved: [len(ARTIFACTS)]string) {
	for name, i in ARTIFACTS {
		testing.expectf(t, read(t, f, path(f, name)) == saved[i], "%s changed", name)
	}
}

Init_Race :: struct {
	t: ^testing.T,
	f: ^Fixture,
	saved: [len(ARTIFACTS)]string,
	completed: bool,
}

@(test)
TestInitRefusesCompetingInitializer :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f, false) do return
	race := Init_Race{t = t, f = &f}
	send(&f, "outer-password\nouter-password\n")
	f.script.hook_ctx = &race
	f.script.hook = proc(data: rawptr) {
		r := (^Init_Race)(data)
		f := r.f
		mutation: storage.Lock
		if !ok(r.t, storage.acquire_mutation_lock(&f.sys, dir(f), &mutation, context.allocator)) do return
		defer storage.release_lock(&mutation)
		if !ok(r.t, vault.init_vault(&f.sys, dir(f), "competing-password", context.allocator, vault.CHEAP_KDF)) do return
		// Make the marker distinguishable from one written by the outer initializer.
		if !put(r.t, f, path(f, ARTIFACTS[3]), "competing marker\n") do return
		r.saved = snapshot_artifacts(r.t, f)
		r.completed = true
	}
	fails(t, admin.init(&f.host), 1, "partial or complete vault data")
	if !testing.expect(t, race.completed) do return
	expect_artifacts(t, &f, race.saved)
	testing.expect_value(t, stdout(&f), "")
	testing.expect(t, !storage.file_exists(f.bench.rt.opts.config_path))
	testing.expect(t, !storage.file_exists(f.mutation))
}

@(test)
TestInitRefusesArtifactInspectionFailure :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f, false) do return
	f.clock.fault_data = &f
	f.clock.fault = proc(data: rawptr, step: storage.Step, file: string) -> storage.Os_Code {
		f := (^Fixture)(data)
		if step == .Lstat && file == path(f, ARTIFACTS[3]) && storage.file_exists(f.mutation) do return 5
		return 0
	}
	send(&f, "pw\npw\n")
	fails(t, admin.init(&f.host), 1, "inspect vault artifacts before initialization")
	testing.expect(t, f.script.fired && !storage.any_artifact(dir(&f)) && !storage.file_exists(f.mutation))
	testing.expect(t, !storage.file_exists(f.bench.rt.opts.config_path))
}

Bootstrap_Lock_Observation :: struct {
	f: ^Fixture,
	vault_locked, bootstrap_locked: bool,
}

@(test)
TestInitHoldsMutationLockThroughBootstrapPublication :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f, false) do return
	observation := Bootstrap_Lock_Observation{f = &f}
	f.clock.fault_data = &observation
	f.clock.fault = proc(data: rawptr, step: storage.Step, file: string) -> storage.Os_Code {
		o := (^Bootstrap_Lock_Observation)(data)
		if step == .Rename && file == o.f.meta do o.vault_locked = storage.file_exists(o.f.mutation)
		if step == .Write && file == o.f.bench.rt.opts.config_path {
			o.bootstrap_locked = storage.file_exists(o.f.mutation)
		}
		return 0
	}
	send(&f, "pw\npw\n")
	if !ok(t, admin.init(&f.host)) do return
	testing.expect(t, observation.vault_locked && observation.bootstrap_locked)
	testing.expect(t, !storage.file_exists(f.mutation))
}

Purge_Change :: enum { Replacement, Password, Mount, Metadata_Read, Config_Read }
Purge_Race :: struct {
	t: ^testing.T,
	f: ^Fixture,
	change: Purge_Change,
	calls, saved_wraps: int,
	completed: bool,
	saved: [len(ARTIFACTS)]string,
	saved_token: string,
}

change_during_confirmation :: proc(data: rawptr) {
	r := (^Purge_Race)(data)
	f, t := r.f, r.t
	testing.expect(t, strings.contains(stderr(f), "Are you absolutely sure? [y/N]: "))
	testing.expect(t, !storage.file_exists(f.mutation))
	out := strings.builder_make(context.temp_allocator)
	defer strings.builder_destroy(&out)
	rt := app.Runtime{opts = f.bench.rt.opts, stdout = {stream = strings.to_stream(&out)}, stderr = {stream = strings.to_stream(&out)}}
	script := fixture.Script{bytes = "pw\nchanged-password\n"}
	defer app.destroy_input(&rt.stdin)
	fixture.script_input(&script, &rt.stdin)
	competing := admin.Host{rt = &rt, env = &f.env, backing = context.allocator}
	switch r.change {
	case .Replacement:
		{
			mutation: storage.Lock
			if !ok(t, storage.acquire_mutation_lock(&f.sys, dir(f), &mutation, context.allocator)) do return
			defer storage.release_lock(&mutation)
			if !ok(t, vault.init_vault(&f.sys, dir(f), "replacement-password", context.allocator, vault.CHEAP_KDF)) do return
		}
		script = {bytes = "replacement-password\n"}
		if !ok(t, admin.unlock(&competing, {permanent = true})) do return
	case .Password:
		if !ok(t, admin.password_change(&competing, CHANGE)) do return
		// A new session after rotation must survive the refused purge too.
		script = {bytes = "changed-password\n"}
		if !ok(t, admin.unlock(&competing, {permanent = true})) do return
	case .Mount:
		if !ok(t, admin.config_set(&competing, "configured_folder", "mounted-during-confirmation")) do return
	case .Metadata_Read, .Config_Read:
	}
	r.saved = snapshot_artifacts(t, f)
	r.saved_token = read(t, f, f.token)
	r.saved_wraps = wraps(f)
	r.completed = true
}

purge_race_guard :: proc(data: rawptr, _: ^storage.System, _: string, config: ^vault.Config, _: mem.Allocator) -> fault.Error {
	r := (^Purge_Race)(data)
	r.calls += 1
	if r.calls == 1 {
		// The password filled one input chunk. Hook the next read, at confirmation.
		r.f.script.fired = false
		r.f.script.hook_ctx = r
		r.f.script.hook = change_during_confirmation
	} else {
		testing.expect(r.t, storage.file_exists(r.f.mutation))
		if config.values["configured_folder"] == "mounted-during-confirmation" {
			return fault.fixed(1, "refusing explosion: folder mounted during confirmation")
		}
	}
	return {}
}

purge_race :: proc(t: ^testing.T, reinit: bool, change: Purge_Change) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) || !seed_session(t, &f) do return
	r := Purge_Race{t = t, f = &f, change = change}
	f.host.mounts = {&r, purge_race_guard}
	if change == .Mount {
		if !ok(t, storage.make_dirs(&f.sys, path(&f, "folders/work"), context.allocator)) ||
		   !put(t, &f, path(&f, "folders/work/payload"), "folder contents") { return }
	}
	f.clock.fault_data = &r
	f.clock.fault = proc(data: rawptr, step: storage.Step, file: string) -> storage.Os_Code {
		r := (^Purge_Race)(data)
		if step == .Read && storage.file_exists(r.f.mutation) {
			if r.change == .Metadata_Read && file == r.f.meta do return 5
			if r.change == .Config_Read && file == path(r.f, ARTIFACTS[2]) do return 5
		}
		return 0
	}
	send(&f, fmt.tprintf("pw\ny\n%s\nouter-password\nouter-password\n", confirmation(&f)), chunk = len("pw\n"))
	message := "vault metadata changed during confirmation"
	switch change {
	case .Mount: message = "folder mounted during confirmation"
	case .Metadata_Read: message = "reload vault metadata under mutation lock"
	case .Config_Read: message = "load encrypted config"
	case .Replacement, .Password:
	}
	run := admin.init if reinit else admin.explosion
	fails(t, run(&f.host), 1, message)
	if !testing.expect(t, r.completed) do return
	expect_artifacts(t, &f, r.saved)
	testing.expect_value(t, wraps(&f), r.saved_wraps)
	testing.expect(t, read(t, &f, f.token) == r.saved_token)
	testing.expect_value(t, stdout(&f), "")
	testing.expect(t, !strings.contains(stderr(&f), "New password: "))
	testing.expect(t, !storage.file_exists(f.mutation))
	testing.expect_value(t, r.calls, 2 if change == .Mount else 1)
	if change == .Mount do testing.expect_value(t, read(t, &f, path(&f, "folders/work/payload")), "folder contents")
}

@(test)
TestExplosionRechecksAuthorizationAndMounts :: proc(t: ^testing.T) {
	for change in Purge_Change do purge_race(t, false, change)
}

@(test)
TestReinitRechecksAuthorizationAndMounts :: proc(t: ^testing.T) {
	for change in Purge_Change do purge_race(t, true, change)
}
