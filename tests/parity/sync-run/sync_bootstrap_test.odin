#+test
package parity_sync_run

import "core:strings"
import "core:testing"
import "../../../src/fault"
import "../../../src/sync"
import "../../../src/provider"
import "../../../src/sync/model"
import "../../../src/sync/run"
import engine "../../fixture/sync_engine"

@(test)
TestBuildBootstrapPlanPinsSelectionMapsAndIdentitiesWithoutValues :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	batch: provider.Batch
	defer provider.destroy_batch(&batch)
	c: model.Context
	if !bootstrap_fixture(t, &s, &disk, &batch, &c, {}) do return
	options := run.Bootstrap_Options{common = {selector = s.selector}, from_machine = SOURCE_MACHINE}
	p, err := run.plan_bootstrap(&disk.data, batch.records, &c, s.desc.format, options, s.a)
	if !no_error(t, err) || !testing.expect_value(t, len(p.actions), 2) do return
	testing.expect_value(t, p.source, SOURCE_MACHINE)
	testing.expect_value(t, p.target, engine.MACHINE)
	testing.expect_value(t, len(p.read_set), 2)
	testing.expect_value(t, len(p.target_read_set), 2)
	testing.expect(t, model.digest_less(p.actions[0].entry_id, p.actions[1].entry_id))
	for &action in p.actions {
		testing.expect_value(t, action.identity.machine, engine.MACHINE)
		testing.expect_value(t, action.pin.machine, SOURCE_MACHINE)
		testing.expect(t, action.pin.value_sha256 != {})
		testing.expect(t, action.kind == .Create)
	}
	if !no_error(t, run.check_bootstrap(&p, s.desc.format, s.a)) do return
	reverse := [2]model.Record{batch.records[1], batch.records[0]}
	p2, second := run.plan_bootstrap(&disk.data, reverse[:], &c, s.desc.format, options, s.a)
	if !no_error(t, second) do return
	testing.expect_value(t, p.digest, p2.digest)
	p2.read_set[0].revision = "unexpected-revision"
	bad := run.check_bootstrap(&p2, s.desc.format, s.a)
	defer fault.destroy(&bad)
	testing.expect_value(t, bad.text, "bootstrap plan digest does not match its contents")
}

@(test)
TestBuildBootstrapPlanRejectsInvalidPathMapForSharedEntries :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	batch: provider.Batch
	defer provider.destroy_batch(&batch)
	c: model.Context
	if !bootstrap_fixture(t, &s, &disk, &batch, &c, {}) do return
	maps := [1]model.Path_Map{{"work", "relative/path"}}
	c.path_maps = maps[:]
	options := run.Bootstrap_Options{common = {selector = s.selector}, from_machine = SOURCE_MACHINE}
	plan, err := run.plan_bootstrap(&disk.data, batch.records, &c, s.desc.format, options, s.a)
	defer fault.destroy(&err)
	testing.expect_value(t, err.text, `path map root for "work" is invalid: path must be absolute`)
	testing.expect_value(t, len(plan.actions), 0)
}

@(test)
TestBuildBootstrapPlanEnforcesEmptyTargetMergeAndExactConflicts :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	batch: provider.Batch
	defer provider.destroy_batch(&batch)
	c: model.Context
	if !bootstrap_fixture(t, &s, &disk, &batch, &c, {1, 1, 0}) do return
	options := run.Bootstrap_Options{common = {selector = s.selector}, from_machine = SOURCE_MACHINE}
	_, err := run.plan_bootstrap(&disk.data, batch.records, &c, s.desc.format, options, s.a)
	defer fault.destroy(&err)
	testing.expect_value(t, err.text, "bootstrap target contains user secret entries; --merge is required")
	options.merge = true
	unresolved, conflict_err := run.plan_bootstrap(&disk.data, batch.records, &c, s.desc.format, options, s.a)
	if !no_error(t, conflict_err) do return
	testing.expect_value(t, len(unresolved.conflicts), 2)
	options.policy = .Remote
	plan, resolved_err := run.plan_bootstrap(&disk.data, batch.records, &c, s.desc.format, options, s.a)
	if !no_error(t, resolved_err) do return
	testing.expect_value(t, len(plan.conflicts), 0)
	testing.expect_value(t, len(plan.actions), 2)
	for action in plan.actions do testing.expect(t, action.kind == .Update && action.resolution == .Remote)
	reader := run.Reader{provider = &s.adapter, sys = &s.sys, policy = run.DEFAULT_RETRY}
	if !no_error(t, run.apply_bootstrap(&s.host, &disk, &plan, &reader, s.desc.format, s.a)) do return
	testing.expect_value(t, s.remote.calls.get, 2)
	testing.expect_value(t, s.remote.calls.create + s.remote.calls.update + s.remote.calls.remove, 0)
	testing.expect_value(t, disk.data.shared[engine.KEYS[0]], engine.VALUES[2])
	testing.expect_value(t, disk.data.shared[engine.KEYS[1]], engine.VALUES[3])
}

@(test)
TestBootstrapSourceDriftTargetDriftAndUnresolvedConflictFailClosed :: proc(t: ^testing.T) {
	for local_change in ([?]bool{false, true}) {
		s: Test_Run
		defer teardown(&s)
		disk: run.Snapshot
		defer run.close_snapshot(&disk)
		batch: provider.Batch
		defer provider.destroy_batch(&batch)
		c: model.Context
		if !bootstrap_fixture(t, &s, &disk, &batch, &c, {}) do return
		options := run.Bootstrap_Options{common = {selector = s.selector}, from_machine = SOURCE_MACHINE}
		p, err := run.plan_bootstrap(&disk.data, batch.records, &c, s.desc.format, options, s.a)
		if !no_error(t, err) do return
		if local_change {
			if !no_error(t, engine.set_local(&disk.data, 1, 1)) do return
		} else {
			engine.set_remote(&s.remote, 1, 1)
		}
		reader := run.Reader{provider = &s.adapter, sys = &s.sys, policy = run.DEFAULT_RETRY}
		error := run.apply_bootstrap(&s.host, &disk, &p, &reader, s.desc.format, s.a)
		defer fault.destroy(&error)
		testing.expect(t, error.kind != .None)
		testing.expect(t, engine.KEYS[0] not_in disk.data.shared)
		if local_change {
			testing.expect_value(t, error.text, "bootstrap target changed after preview")
			testing.expect_value(t, s.remote.calls.get, 0)
			testing.expect_value(t, disk.data.shared[engine.KEYS[1]], engine.VALUES[1])
		} else {
			testing.expect(t, strings.contains(error.text, "pinned precondition changed"))
			testing.expect(t, engine.KEYS[1] not_in disk.data.shared)
		}
	}
}

@(test)
TestBootstrapLaterPushCreatesTargetMachineRecords :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	batch: provider.Batch
	defer provider.destroy_batch(&batch)
	c: model.Context
	if !bootstrap_fixture(t, &s, &disk, &batch, &c, {}) do return
	o := run.Bootstrap_Options{common = {selector = s.selector}, from_machine = SOURCE_MACHINE}
	p, err := run.plan_bootstrap(&disk.data, batch.records, &c, s.desc.format, o, s.a)
	if !no_error(t, err) do return
	reader := run.Reader{provider = &s.adapter, sys = &s.sys, policy = run.DEFAULT_RETRY}
	if !no_error(t, run.apply_bootstrap(&s.host, &disk, &p, &reader, s.desc.format, s.a)) do return
	local, local_err := run.collect_local(&disk.data, s.desc.format, s.a)
	if !no_error(t, local_err) do return
	plan, plan_err := sync.build_plan({.Push, local, batch.records, &disk.stored, &s.selector, &c, s.desc.format}, s.a)
	if !no_error(t, plan_err) || !testing.expect_value(t, len(plan.actions), 2) do return
	for &action in plan.actions {
		testing.expect(t, action.kind == .Create && action.identity.machine == engine.MACHINE)
		testing.expect(t, strings.has_prefix(action.intended_name, engine.MACHINE + "_"))
		testing.expect(t, !strings.has_prefix(action.intended_name, SOURCE_MACHINE))
	}
}

@(test)
TestApplyBootstrapPlanRegetsAllSourcesAndPublishesAtomically :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	batch: provider.Batch
	defer provider.destroy_batch(&batch)
	c: model.Context
	if !bootstrap_fixture(t, &s, &disk, &batch, &c, {2, 0, 0}) do return
	o := run.Bootstrap_Options{common = {selector = s.selector}, from_machine = SOURCE_MACHINE, merge = true}
	plan, err := run.plan_bootstrap(&disk.data, batch.records, &c, s.desc.format, o, s.a)
	if !no_error(t, err) do return
	reader := run.Reader{provider = &s.adapter, sys = &s.sys, policy = run.DEFAULT_RETRY}
	if !no_error(t, run.apply_bootstrap(&s.host, &disk, &plan, &reader, s.desc.format, s.a)) do return
	testing.expect_value(t, s.remote.calls.get, 2)
	testing.expect_value(t, disk.data.shared[engine.KEYS[0]], engine.VALUES[2])
	testing.expect_value(t, disk.data.shared[engine.KEYS[1]], engine.VALUES[3])
	testing.expect_value(t, s.remote.there, [3]int{2, 3, 0})
}
