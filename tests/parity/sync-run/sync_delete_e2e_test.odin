#+test
package parity_sync_run

import "core:strings"
import "core:testing"
import "../../../src/fault"
import "../../../src/sync/run"
import "../../../src/vault"
import fake "../../fixture/fake_bws"

@(test)
TestLegacySyncEnginePushPartialDeletePersistsExactAppliedPrefix :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 1, 1}) do return
	paths, err := fake.fake_bws_paths(s.bench.root, s.a)
	defer fake.destroy_paths(&paths, s.a)
	if !no_error(t, err) || !bind_fake(t, &s, paths.stateful) do return
	context.allocator = s.a
	o := run.Direction_Options{
		common = {provider = "bws", args = LEGACY_ARGS[:], selector = s.selector, json = true},
		operation = .Push, progress = .None,
	}
	authenticate(&s)
	if !no_error(t, run.sync_direction(&s.host, o)) do return
	data: run.Snapshot
	defer run.close_snapshot(&data)
	if !no_error(t, load_disk(&s, &data)) do return
	state, state_err := s.desc.format.read_state(&data.stored, nil, s.a)
	if !no_error(t, state_err) || !testing.expect_value(t, len(state.baselines), 3) do return
	keep := state.baselines[0].identity.key
	first, second := state.baselines[1].identity.key, state.baselines[2].identity.key
	if !testing.expect(t, vault.remove_secret(&data.data, {shared = true}, first)) do return
	if !testing.expect(t, vault.remove_secret(&data.data, {shared = true}, second)) do return
	_, save_err := vault.save_vault(&s.sys, s.bench.rt.opts.data_dir, &data.dek, &data.data, s.host.backing)
	if !no_error(t, save_err) do return
	for &item in s.bench.rt.env.vars {
		if strings.has_prefix(item, "KINKO_BWS_BIN=") {
			new_item, var_err := strings.concatenate({"KINKO_BWS_BIN=", paths.partial_delete}, s.a)
			if !testing.expect(t, var_err == nil) do return
			item = new_item
		}
	}
	authenticate(&s)
	partial := run.sync_direction(&s.host, o)
	defer fault.destroy(&partial)
	testing.expect_value(t, partial.code, 16)
	testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), `"deleted":1,"unchanged":1`))
	testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), `"partial":true`))
	after: run.Snapshot
	defer run.close_snapshot(&after)
	if !no_error(t, load_disk(&s, &after)) do return
	got, read_err := s.desc.format.read_state(&after.stored, nil, s.a)
	if !no_error(t, read_err) || !testing.expect_value(t, len(got.baselines), 2) do return
	testing.expect_value(t, got.baselines[0].identity.key, keep)
	testing.expect_value(t, got.baselines[1].identity.key, second)
	checkpoint, exists := got.checkpoint.?
	testing.expect(t, exists && checkpoint.phase == .Executing && len(checkpoint.confirmed) == 2)
	for &item in s.bench.rt.env.vars {
		if strings.has_prefix(item, "KINKO_BWS_BIN=") {
			new_item, alloc_err := strings.concatenate({"KINKO_BWS_BIN=", paths.stateful}, s.a)
			if !testing.expect(t, alloc_err == nil) do return
			item = new_item
		}
	}
	authenticate(&s)
	if !no_error(t, run.sync_direction(&s.host, o)) do return
	testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), `"deleted":1,"unchanged":1`))
	final: run.Snapshot
	defer run.close_snapshot(&final)
	if !no_error(t, load_disk(&s, &final)) do return
	end, end_err := s.desc.format.read_state(&final.stored, nil, s.a)
	if !no_error(t, end_err) || !testing.expect_value(t, len(end.baselines), 1) do return
	testing.expect_value(t, end.baselines[0].identity.key, keep)
}
