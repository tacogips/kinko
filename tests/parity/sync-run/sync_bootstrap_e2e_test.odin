#+test
package parity_sync_run

import "core:strings"
import "core:testing"
import "../../../src/fault"
import "../../../src/sync/run"
import engine "../../fixture/sync_engine"
import "../../../src/storage"
import fake "../../fixture/fake_bws"

@(test)
TestRunSyncBootstrapPreviewsThenAppliesThroughReadOnlyStub :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	source :: "fedcba9876543210"
	payload, replaced := strings.replace_all(REMOTE_ROW, engine.MACHINE, source, s.a)
	if !testing.expect(t, replaced) do return
	paths, err := fake.fake_bws_paths(s.bench.root, s.a, payload)
	defer fake.destroy_paths(&paths, s.a)
	if !no_error(t, err) || !bind_fake(t, &s, paths.remote) do return
	context.allocator = s.a
	o := run.Bootstrap_Options{
		common = {provider = "bws", args = READ_ARGS[:], selector = s.selector, json = true},
		from_machine = source,
	}
	authenticate(&s)
	if !no_error(t, run.sync_bootstrap(&s.host, o)) do return
	testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), `"applied":false`))
	before: run.Snapshot
	defer run.close_snapshot(&before)
	if !no_error(t, load_disk(&s, &before)) do return
	testing.expect_value(t, len(before.data.shared), 0)
	testing.expect(t, "sync.bootstrap.provenance.v1" not_in before.config.values)
	authenticate(&s)
	o.yes = true
	if !no_error(t, run.sync_bootstrap(&s.host, o)) do return
	testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), `"applied":true`))
	testing.expect(t, !strings.contains(strings.to_string(s.bench.stdout), engine.VALUES[2]))
	after: run.Snapshot
	defer run.close_snapshot(&after)
	if !no_error(t, load_disk(&s, &after)) do return
	testing.expect_value(t, after.data.shared["SEVEN"], engine.VALUES[2])
	provenance := after.config.values["sync.bootstrap.provenance.v1"]
	testing.expect(t, strings.contains(provenance, source) && strings.contains(provenance, engine.MACHINE))
	testing.expect(t, !strings.contains(provenance, engine.VALUES[2]))
	testing.expect_value(t, after.stored.format, 0)
	_, absent := storage.stat(&s.sys, paths.journal, s.a)
	defer fault.destroy(&absent)
	testing.expect_value(t, absent.kind, fault.Kind.Not_Exist)
}

@(test)
TestBootstrapStubBWSEndToEndIsAtomicReadOnlyAndIdentityIsolated :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	payload, replaced := strings.replace_all(REMOTE_ROW, engine.MACHINE, SOURCE_MACHINE, s.a)
	if !testing.expect(t, replaced) do return
	paths, err := fake.fake_bws_paths(s.bench.root, s.a, payload)
	defer fake.destroy_paths(&paths, s.a)
	if !no_error(t, err) || !bind_fake(t, &s, paths.remote) do return
	context.allocator = s.a
	before: run.Snapshot
	defer run.close_snapshot(&before)
	if !no_error(t, load_disk(&s, &before)) do return
	if !no_error(t, run.save_entry(&s.host, &before, "user.setting", "untouched", s.a)) do return
	authenticate(&s)
	o := run.Bootstrap_Options{
		common = {provider = "bws", args = READ_ARGS[:], selector = s.selector}, from_machine = SOURCE_MACHINE, yes = true,
	}
	if !no_error(t, run.sync_bootstrap(&s.host, o)) do return
	after: run.Snapshot
	defer run.close_snapshot(&after)
	if !no_error(t, load_disk(&s, &after)) do return
	testing.expect_value(t, after.meta.machine_id, engine.MACHINE)
	testing.expect_value(t, after.data.shared["SEVEN"], engine.VALUES[2])
	testing.expect_value(t, after.config.values["user.setting"], "untouched")
	wire, read_err := storage.read_file(&s.sys, paths.remote_data, s.a)
	if !no_error(t, read_err) do return
	testing.expect(t, string(wire) == payload)
	_, absent := storage.stat(&s.sys, paths.journal, s.a)
	defer fault.destroy(&absent)
	testing.expect_value(t, absent.kind, fault.Kind.Not_Exist)
}

@(test)
TestBootstrapOutputAndProvenanceAreValueFree :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	payload, replaced := strings.replace_all(REMOTE_ROW, engine.MACHINE, SOURCE_MACHINE, s.a)
	if !testing.expect(t, replaced) do return
	paths, err := fake.fake_bws_paths(s.bench.root, s.a, payload)
	defer fake.destroy_paths(&paths, s.a)
	if !no_error(t, err) || !bind_fake(t, &s, paths.remote) do return
	context.allocator = s.a
	authenticate(&s)
	if !no_error(t, run.sync_bootstrap(&s.host, {
		common = {provider = "bws", args = READ_ARGS[:], selector = s.selector},
		from_machine = SOURCE_MACHINE, yes = true,
	})) {
		return
	}
	text := strings.to_string(s.bench.stdout)
	begin := strings.index(text, " plan=") + len(" plan=")
	if !testing.expect(t, begin >= len(" plan=") && begin + 64 < len(text)) do return
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	provenance := disk.config.values["sync.bootstrap.provenance.v1"]
	testing.expect(t, strings.contains(provenance, text[begin:begin + 64]))
	testing.expect(t, strings.contains(text, "retired-machine acknowledgement"))
	for stream in ([?]string{text, strings.to_string(s.bench.stderr), provenance}) {
		testing.expect(t, !strings.contains(stream, engine.VALUES[2]) && !strings.contains(stream, fake.TOKEN))
	}
}
