#+test
package parity_sync_run

import "core:strings"
import "core:testing"
import "../../../src/fault"
import "../../../src/provider"
import "../../../src/sync/run"
import "../../../src/storage"
import fake "../../fixture/fake_bws"
import engine "../../fixture/sync_engine"

@(test)
TestDefaultSyncPushRejectsArgvMutation :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 0, 0}) do return
	paths, err := fake.fake_bws_paths(s.bench.root, s.a)
	defer fake.destroy_paths(&paths, s.a)
	if !no_error(t, err) || !bind_fake(t, &s, paths.stateful) do return
	context.allocator = s.a
	authenticate(&s)
	got := run.sync_direction(&s.host, {
		common = {provider = "bws", args = READ_ARGS[:], selector = s.selector},
		operation = .Push, progress = .None,
	})
	defer fault.destroy(&got)
	testing.expect_value(t, got.code, 16)
	testing.expect(t, strings.contains(got.text, "value-safe-mutation"))
	_, absent := storage.stat(&s.sys, paths.journal, s.a)
	defer fault.destroy(&absent)
	testing.expect_value(t, absent.kind, fault.Kind.Not_Exist)
}

@(test)
TestDefaultSyncValidatesConfiguredEndpointBeforeProvider :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	paths, err := fake.fake_bws_paths(s.bench.root, s.a)
	defer fake.destroy_paths(&paths, s.a)
	if !no_error(t, err) || !bind_fake(t, &s, paths.stateful) do return
	context.allocator = s.a
	authenticate(&s)
	args := [2]provider.Option{{"project-id", "fixture-project", true}, {"bws-server-url", "http://insecure.example.invalid", true}}
	got := run.sync_direction(&s.host, {
		common = {provider = "bws", args = args[:], selector = s.selector},
		operation = .Push, progress = .None,
	})
	defer fault.destroy(&got)
	testing.expect(t, got.kind != .None)
	testing.expect(t, strings.contains(got.text, "HTTPS") || strings.contains(got.cause, "HTTPS"))
	_, absent := storage.stat(&s.sys, paths.call_log, s.a)
	defer fault.destroy(&absent)
	testing.expect_value(t, absent.kind, fault.Kind.Not_Exist)
}

@(test)
TestSyncCLIExplicitLegacyAcknowledgementPushesThroughV2 :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 0, 0}) do return
	paths, err := fake.fake_bws_paths(s.bench.root, s.a)
	defer fake.destroy_paths(&paths, s.a)
	if !no_error(t, err) || !bind_fake(t, &s, paths.stateful) do return
	context.allocator = s.a
	authenticate(&s)
	o := run.Direction_Options{
		common = {provider = "bws", args = LEGACY_ARGS[:2], selector = s.selector},
		operation = .Push, progress = .None,
	}
	refusal := run.sync_direction(&s.host, o)
	defer fault.destroy(&refusal)
	testing.expect_value(t, refusal.kind, fault.Kind.Secure_Mutation_Unavailable)
	_, absent := storage.stat(&s.sys, paths.call_log, s.a)
	defer fault.destroy(&absent)
	testing.expect_value(t, absent.kind, fault.Kind.Not_Exist)
	authenticate(&s)
	o.args = LEGACY_ARGS[:]
	if !no_error(t, run.sync_direction(&s.host, o)) do return
	stderr := strings.to_string(s.bench.stderr)
	testing.expect_value(t, strings.count(stderr, "legacy BWS CLI mutation exposes secret values"), 1)
	testing.expect(t, !strings.contains(stderr, engine.VALUES[1]))
	journal, read_err := storage.read_file(&s.sys, paths.journal, s.a)
	if !no_error(t, read_err) do return
	testing.expect_value(t, string(journal), "create 0123456789abcdef_402883a7_SEVEN\n")
}
