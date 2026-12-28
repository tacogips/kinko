#+test
package parity_sync_run

import "core:mem"
import "core:strings"
import "core:testing"
import "../../../src/bws"
import "../../../src/fault"
import "../../../src/provider"
import "../../../src/sync/model"
import "../../../src/sync/run"
import engine "../../fixture/sync_engine"

@(thread_local)
reconcile_state_reads: int

count_reconcile_state_reads :: proc(s: ^model.Stored, c: ^model.Context, a: mem.Allocator) -> (model.State, fault.Error) {
	reconcile_state_reads += 1
	return bws.DESCRIPTOR.format.read_state(s, c, a)
}

@(test)
TestReconcileReusesDecodedStateForPreviewAndApply :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	f := bws.DESCRIPTOR.format^
	f.read_state = count_reconcile_state_reads
	if !setup(t, &s, &f) || !put_local(t, &s, {1, 0, 0}) do return
	engine.set_remote(&s.remote, 0, 1)
	if !seed_state(t, &s, {1, 0, 0}) do return
	use_engine_descriptor(&s)
	context.allocator = s.a
	before: run.Snapshot
	defer run.close_snapshot(&before)
	if !no_error(t, load_disk(&s, &before)) do return
	o := run.Reconcile_Options{common = {provider = s.desc.name, selector = s.selector, json = true}}
	authenticate(&s)
	reconcile_state_reads = 0
	if !no_error(t, run.sync_reconcile(&s.host, o)) do return
	testing.expect_value(t, reconcile_state_reads, 1)
	testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), `"applied":false`))
	after: run.Snapshot
	defer run.close_snapshot(&after)
	if !no_error(t, load_disk(&s, &after)) do return
	testing.expect_value(t, after.stored.text, before.stored.text)
	run.close_snapshot(&after)

	o.yes = true
	authenticate(&s)
	reconcile_state_reads = 0
	if !no_error(t, run.sync_reconcile(&s.host, o)) do return
	testing.expect_value(t, reconcile_state_reads, 1)
	testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), `"applied":true`))
	if !no_error(t, load_disk(&s, &after)) do return
	state, err := read_state(&s, &after)
	if !no_error(t, err) || !testing.expect_value(t, len(state.baselines), 1) do return
	testing.expect_value(t, state.baselines[0].record_id, engine.IDS[0])
	testing.expect_value(t, len(state.owners), 0)
	testing.expect_value(t, s.remote.applied, engine.Calls{})
}

@(test)
TestInferMaintenanceContextCoalescesEmptyAndNonEmptyOrganization :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	c := s.remote.ctx
	observed := c.boundary
	observed.attributes = {{"endpoint", "https://example.invalid"}, {"project_id", engine.REALM}, {"organization_id", "fixture-org"}}
	bases := [2]model.Baseline{
		{boundary = c.boundary, identity = engine.identity(&s.remote, 0)},
		{boundary = observed, identity = engine.identity(&s.remote, 1)},
	}
	resolved, err := s.desc.format.state_context(&model.State{known = true, ctx = c, baselines = bases[:]}, s.a)
	if !no_error(t, err) do return
	testing.expect_value(t, model.attribute(resolved.boundary.attributes, "organization_id"), "fixture-org")
	testing.expect_value(t, resolved.boundary.identity, c.boundary.identity)
	testing.expect_value(t, resolved.machine, c.machine)
}

@(test)
TestInferMaintenanceContextTwoDifferentNonEmptyOrganizationsStillErrors :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	left, right := s.remote.ctx.boundary, s.remote.ctx.boundary
	left.attributes = {{"endpoint", "https://example.invalid"}, {"project_id", engine.REALM}, {"organization_id", "fixture-one"}}
	right.attributes = {{"endpoint", "https://example.invalid"}, {"project_id", engine.REALM}, {"organization_id", "fixture-two"}}
	bases := [2]model.Baseline{
		{boundary = left, identity = engine.identity(&s.remote, 0)},
		{boundary = right, identity = engine.identity(&s.remote, 1)},
	}
	_, err := s.desc.format.state_context(&model.State{baselines = bases[:]}, s.a)
	defer fault.destroy(&err)
	testing.expect_value(t, err.text, "maintenance state spans more than one provider context")
}

@(test)
TestBuildSyncReconcilePlanTracksMixedOrganizationStateFromCreateThenUpdate :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 2, 0}) do return
	engine.set_remote(&s.remote, 0, 1)
	engine.set_remote(&s.remote, 1, 2)
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	batch, list_err := s.adapter.list(s.adapter.data, s.host.backing)
	defer provider.destroy_batch(&batch)
	if !no_error(t, list_err.err) do return
	f := s.desc.format
	c := s.remote.ctx
	rows, observe_err := f.observe(&c, batch.records, s.a)
	if !no_error(t, observe_err) || !testing.expect_value(t, len(rows), 2) do return
	changes: [2]model.Change
	for row, i in rows {
		changes[i] = {
			id = row.id, what = .Record,
			baseline = {
				id = row.id, identity = row.identity, boundary = c.boundary if i == 0 else row.pin.boundary,
				name = row.pin.name, record_id = row.pin.id, revision = row.pin.revision, value_sha256 = row.pin.value_sha256,
			},
		}
	}
	text, encode_err := f.write_state(&disk.stored, &model.Edit{ctx = &c, changes = changes[:]}, s.a)
	if !no_error(t, encode_err) do return
	stored, open_err := f.open_state(text, s.a)
	if !no_error(t, open_err) do return
	ctx, infer_err := f.infer_context(&c, batch.records, &stored, s.a)
	if !no_error(t, infer_err) do return
	locals, local_err := run.collect_local(&disk.data, f, s.a)
	if !no_error(t, local_err) do return
	plan, plan_err := run.plan_reconcile({.Reconcile, locals, batch.records, &stored, &s.selector, &ctx, f}, s.a)
	if !no_error(t, plan_err) do return
	testing.expect_value(t, len(plan.actions), 2)
	for &action in plan.actions do testing.expect(t, action.kind == .Adopt && action.pinned)
}
