#+test
package parity_sync_run

import "core:mem"
import "core:mem/virtual"
import "core:strings"
import "core:testing"
import "../../../src/fault"
import "../../../src/provider"
import "../../../src/storage"
import "../../../src/sync"
import "../../../src/sync/model"
import "../../../src/sync/kernel"
import "../../../src/sync/run"
import "../../../src/sync/run/durable"
import "../../../src/vault"
import engine "../../fixture/sync_engine"
import fake "../../fixture/fake_bws"

// These handlers use the same in-memory adapter as the executor tests.
use_engine_descriptor :: proc(s: ^Test_Run) {
	s.host.runner.data = &s.adapter
	s.desc.configured = proc(settings: ^provider.Settings) -> bool {
		return settings.config["fixture.configured"] == "yes"
	}
	s.desc.open = proc(settings: ^provider.Settings, _: provider.Purpose, _: mem.Allocator) -> (provider.Provider, provider.Fault) {
		return (cast(^provider.Provider)settings.runner.data)^, {}
	}
}

checkpoint_for :: proc(p: ^model.Plan, phase: model.Phase, confirmed: []model.Confirmed) -> model.Checkpoint {
	return {operation = p.operation, provider_identity = p.provider_identity, selector_digest = p.selector_digest,
		plan_digest = p.digest, actions = p.actions, phase = phase, confirmed = confirmed}
}

entry_number :: proc(key: string) -> int {
	for candidate, i in engine.KEYS {
		if candidate == key do return i
	}
	panic("unexpected fixture key")
}

@(test)
TestResumePreflightDoesNotReportPartOfConfirmedPrefix :: proc(t: ^testing.T) {
	for second_confirmed in ([2]bool{false, true}) {
		s: Test_Run
		defer teardown(&s)
		if !setup(t, &s) || !put_local(t, &s, {1, 2, 0}) do return
		disk: run.Snapshot
		defer run.close_snapshot(&disk)
		work: run.Work
		p: model.Plan
		state: model.State
		batch: provider.Batch
		defer provider.destroy_batch(&batch)
		if !prepare(t, &s, &disk, &work, &p, &state, &batch) || !testing.expect_value(t, len(p.actions), 2) do return

		confirmed: [2]model.Confirmed
		for action, i in p.actions {
			entry := entry_number(action.identity.key)
			value := entry + 1
			engine.set_remote(&s.remote, entry, 3 if i == 1 && !second_confirmed else value)
			confirmed[i] = {action.id, engine.IDS[entry], engine.REVISIONS[value]}
		}
		confirmed[1].revision = "stale-revision"
		count := 2 if second_confirmed else 1
		state.checkpoint = checkpoint_for(&p, .Executing, confirmed[:count])
		work.progress = {.Jsonl, &s.bench.rt.stderr}
		out := run.execute(&work, s.a)
		defer fault.destroy(&out.err)
		testing.expect_value(t, out.failed, run.Failed.Run)
		message := "confirmed secret revision changed during resume" if second_confirmed else "reconcile unconfirmed resume action: "
		testing.expect(t, strings.has_prefix(out.err.text, message))
		testing.expect_value(t, len(out.result.actions), 0)
		testing.expect_value(t, out.result.created, 0)
		testing.expect(t, !out.result.partial)
		progress := strings.to_string(s.bench.stderr)
		testing.expect(t, strings.contains(progress, `"phase":"preflight"`))
		testing.expect(t, !strings.contains(progress, `"phase":"resume"`))
		testing.expect_value(t, s.remote.calls.create, 0)
	}
}

@(test)
TestSamePlanConfirmsCreateUpdateAndDeleteWithoutListOrMutation :: proc(t: ^testing.T) {
	for phase in ([2]model.Phase{.Executing, .Complete}) {
		s: Test_Run
		defer teardown(&s)
		if !setup(t, &s) || !put_local(t, &s, {1, 2, 0}) || !seed_state(t, &s, {0, 1, 3}) do return
		engine.set_remote(&s.remote, 1, 1)
		engine.set_remote(&s.remote, 2, 3)
		disk: run.Snapshot
		defer run.close_snapshot(&disk)
		work: run.Work
		p: model.Plan
		state: model.State
		batch: provider.Batch
		defer provider.destroy_batch(&batch)
		if !prepare(t, &s, &disk, &work, &p, &state, &batch) || !testing.expect_value(t, len(p.actions), 3) do return

		confirmed: [3]model.Confirmed
		kinds := [3]kernel.Kind{.Create, .Update, .Delete}
		for action, i in p.actions {
			entry := entry_number(action.identity.key)
			testing.expect_value(t, action.kind, kinds[entry])
			value := (entry + 1) if entry < 2 else 0
			engine.set_remote(&s.remote, entry, value)
			confirmed[i] = {action.id, engine.IDS[entry], engine.REVISIONS[value]}
		}
		state.checkpoint = checkpoint_for(&p, phase, confirmed[:])
		work.progress = {.Jsonl, &s.bench.rt.stderr}
		s.remote.calls = {}
		out := run.execute(&work, s.a)
		if !no_error(t, out.err) do return
		testing.expect_value(t, s.remote.calls, engine.Calls{get = 3})
		testing.expect_value(t, len(out.result.actions), 3)
		testing.expect_value(t, out.result.created, 1)
		testing.expect_value(t, out.result.updated, 1)
		testing.expect_value(t, out.result.deleted, 1)
		testing.expect_value(t, strings.count(strings.to_string(s.bench.stderr), `"phase":"resume"`), 3)
		saved: run.Snapshot
		defer run.close_snapshot(&saved)
		if !no_error(t, load_disk(&s, &saved)) do return
		stored, read_err := read_state(&s, &saved)
		if !no_error(t, read_err) || !testing.expect_value(t, len(stored.baselines), 2) do return
		for b in stored.baselines {
			entry := entry_number(b.identity.key)
			testing.expect(t, entry < 2)
			testing.expect_value(t, b.record_id, engine.IDS[entry])
			testing.expect_value(t, b.revision, engine.REVISIONS[entry+1])
			testing.expect_value(t, model.attribute(b.boundary.attributes, "organization_id"), "fixture-org")
		}
	}
}

@(test)
TestSamePlanRetriesOnlyLaterUnconfirmedCreates :: proc(t: ^testing.T) {
	Send_Hook :: struct { remote: ^engine.Remote, count: int, at: int, entry: int, insert: bool }
	for mode in 0..<3 {
		s: Test_Run
		defer teardown(&s)
		if !setup(t, &s) || !put_local(t, &s, {1, 2, 0}) do return
		disk: run.Snapshot
		defer run.close_snapshot(&disk)
		work: run.Work
		p: model.Plan
		state: model.State
		batch: provider.Batch
		defer provider.destroy_batch(&batch)
		if !prepare(t, &s, &disk, &work, &p, &state, &batch) || !testing.expect_value(t, len(p.actions), 2) do return
		state.checkpoint = checkpoint_for(&p, .Executing, nil)
		hook := Send_Hook{remote = &s.remote, at = 1 if mode == 0 else 2, entry = entry_number(p.actions[1].identity.key), insert = mode == 2}
		s.host.hook = {&hook, proc(data: rawptr, step: durable.Do) -> bool {
			h := cast(^Send_Hook)data
			if step != .Send do return true
			h.count += 1
			if h.count == h.at {
				if h.insert {
					engine.set_remote(h.remote, h.entry, h.entry+1)
				} else {
					h.remote.reply = .Dropped
				}
			}
			return true
		}}
		out := run.execute(&work, s.a)
		defer fault.destroy(&out.err)
		testing.expect_value(t, s.remote.calls.create, 3 if mode == 1 else 1)
		testing.expect_value(t, s.remote.applied.create, 2 if mode == 1 else int(mode == 2))
		testing.expect_value(t, out.failed, run.Failed.None if mode == 1 else .Run)
		if mode == 2 do testing.expect(t, strings.contains(out.err.text, "create target is no longer absent"))
	}
}

@(test)
TestDropSettledRulesMatchesDocumentedRows :: proc(t: ^testing.T) {
	arena: virtual.Arena
	if !testing.expect(t, virtual.arena_init_growing(&arena) == nil) do return
	defer virtual.arena_destroy(&arena)
	a := virtual.arena_allocator(&arena)
	entry := model.sha256_hex("selected")
	rule := sync.Rule{entry_id = model.digest_text(&entry), by = .Remote}
	actions := [1]model.Action{{entry_id = entry, kind = .Adopt, local = true, remote = true}}
	p := model.Plan{operation = .Push, actions = actions[:]}
	old := [1]model.Action{{entry_id = entry, local = true, resolution = .Delete_Local}}
	checkpoint := model.Checkpoint{operation = .Push, phase = .Executing, actions = old[:]}
	cases := [?]struct {
		kind: kernel.Kind,
		local, remote, absent: bool,
		rule: sync.Rule,
		stored: Maybe(model.Checkpoint),
		dropped: bool,
	}{
		{.Adopt,     true, true,  false, rule, nil, true},
		{.Unchanged, true, true,  false, rule, nil, true},
		{.Delete,    false,false, false, rule, nil, true},
		{.Create,    true, false, true,  rule, checkpoint, true},
		{.Create,    true, false, false, rule, checkpoint, true},
		{.Create,    true, false, false, rule, nil, false},
		{.Update,    true, true,  false, rule, nil, false},
		{.Create,    true, false, true,  rule, nil, false},
		{.Conflict,  true, true,  false, rule, checkpoint, false},
		{.Unchanged, true, true,  false, {rule.entry_id, .Delete_Local}, nil, false},
		{.Delete,    false,false, false, {rule.entry_id, .Skip}, nil, false},
	}
	for c, i in cases {
		actions[0].kind, actions[0].local, actions[0].remote = c.kind, c.local, c.remote
		p.actions = nil if c.absent else actions[:]
		result, err := run.drop_settled({c.rule}, &p, c.stored, a)
		if !no_error(t, err) do return
		testing.expectf(t, (len(result) == 0) == c.dropped, "settled rule case %d", i)
		if len(result) != 0 do testing.expect_value(t, result[0], c.rule)
	}
}

@(test)
TestBootstrapAndPushChooseProviderWithoutExplicitFlag :: proc(t: ^testing.T) {
	for bootstrap in ([2]bool{true, false}) {
		s: Test_Run
		defer teardown(&s)
		if !setup(t, &s) || (!bootstrap && !put_local(t, &s, {1, 0, 0})) do return
		use_engine_descriptor(&s)
		context.allocator = s.a
		if bootstrap {
			s.remote.ctx.machine = SOURCE_MACHINE
			engine.set_remote(&s.remote, 1, 2)
		}
		invoke :: proc(s: ^Test_Run, bootstrap: bool, name: string) -> fault.Error {
			authenticate(s)
			common := run.Common{provider = name, selector = s.selector, json = true}
			if bootstrap do return run.sync_bootstrap(&s.host, {common = common, from_machine = SOURCE_MACHINE})
			return run.sync_direction(&s.host, {common = common, operation = .Push, dry_run = true})
		}
		unknown := invoke(&s, bootstrap, "unknown")
		defer fault.destroy(&unknown)
		testing.expect_value(t, unknown.code, 11)
		testing.expect(t, !s.input.fired)
		missing := invoke(&s, bootstrap, "")
		defer fault.destroy(&missing)
		testing.expect_value(t, missing.code, 11)
		testing.expect(t, s.input.fired && strings.contains(missing.text, "No sync provider selected"))

		disk: run.Snapshot
		defer run.close_snapshot(&disk)
		if !no_error(t, load_disk(&s, &disk)) do return
		if !no_error(t, run.save_entry(&s.host, &disk, "fixture.configured", "yes", s.a)) do return
		if !no_error(t, invoke(&s, bootstrap, "")) do return
		testing.expect(t, strings.contains(strings.to_string(s.bench.stderr), "the only one configured."))
		run.close_snapshot(&disk)
		if !no_error(t, load_disk(&s, &disk)) do return
		if !no_error(t, run.save_entry(&s.host, &disk, "sync.provider", s.desc.name, s.a)) do return
		if !no_error(t, invoke(&s, bootstrap, "")) do return
		testing.expect(t, !strings.contains(strings.to_string(s.bench.stderr), "the only one configured."))
	}
}

@(test)
TestDoctorHostReadsLockedSnapshotAndReleasesIt :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !seed_state(t, &s, {1, 0, 0}) do return
	paths, path_err := fake.fake_bws_paths(s.bench.root, s.a)
	defer fake.destroy_paths(&paths, s.a)
	if !no_error(t, path_err) || !bind_fake(t, &s, paths.remote) do return
	if !no_error(t, storage.write_private(&s.sys, paths.mode, transmute([]byte)string("empty_token=version\n"), s.a)) do return
	context.allocator = s.a
	for _ in 0..<2 {
		authenticate(&s)
		h := run.doctor_host(&s.host, &s.desc, s.a)
		if !no_error(t, s.desc.doctor(&h, {provider = s.desc.name, json = true}, s.a)) do return
		testing.expect(t, s.input.fired)
		testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), "format=2"))
	}
}

@(test)
TestPushDeleteLocalAfterVaultSaveRefusesStaleRule :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 0, 0}) do return
	use_engine_descriptor(&s)
	engine.set_remote(&s.remote, 0, 2)
	entry := model.entry_id(engine.identity(&s.remote, 0))
	rules := [1]sync.Rule{{model.digest_text(&entry), .Delete_Local}}
	o := run.Direction_Options{common = {provider = s.desc.name, selector = s.selector}, operation = .Push, rules = rules[:]}
	s.host.hook.before = proc(_: rawptr, step: durable.Do) -> bool { return step != .Finish }
	context.allocator = s.a
	authenticate(&s)
	first := run.sync_direction(&s.host, o)
	defer fault.destroy(&first)
	if !testing.expect(t, strings.contains(first.text, "interrupted")) do return
	s.host.hook = {}
	authenticate(&s)
	second := run.sync_direction(&s.host, o)
	defer fault.destroy(&second)
	testing.expect_value(t, second.code, 11)
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	testing.expect(t, vault.find_scope(&disk.data, {shared = true}) == nil || engine.KEYS[0] not_in disk.data.shared)
	testing.expect_value(t, s.remote.there[0], 2)
	testing.expect_value(t, s.remote.applied, engine.Calls{})
}

@(test)
TestConfirmedRemoteFailuresAreReportedBeforeResumeProgress :: proc(t: ^testing.T) {
	Case :: struct { kind: kernel.Kind, value: int, outage, wrong_id: bool, message: string }
	cases := [?]Case{
		{.Create, 0, false, false, "reload confirmed mutated secret: secret is absent"},
		{.Create, 3, false, false, "remote mutation result does not match the pinned intended content"},
		{.Update, 2, false, true, "remote update result changed immutable identity"},
		{.Delete, 1, false, false, "confirmed deleted secret is present during resume"},
		{.Delete, 0, true, false, "reload confirmed deleted secret: fixture read was refused"},
	}
	for c in cases {
		s: Test_Run
		defer teardown(&s)
		value := 0 if c.kind == .Delete else 2
		if !setup(t, &s) || !put_local(t, &s, {value, 0, 0}) do return
		if c.kind != .Create {
			if !seed_state(t, &s, {1, 0, 0}) do return
			engine.set_remote(&s.remote, 0, 1)
		}
		disk: run.Snapshot
		defer run.close_snapshot(&disk)
		work: run.Work
		p: model.Plan
		state: model.State
		batch: provider.Batch
		defer provider.destroy_batch(&batch)
		if !prepare(t, &s, &disk, &work, &p, &state, &batch) || !testing.expect_value(t, len(p.actions), 1) do return
		if !testing.expect_value(t, p.actions[0].kind, c.kind) do return
		engine.set_remote(&s.remote, 0, c.value)
		s.remote.fail_reads = int(c.outage)
		s.remote.read_fault = {err = fault.fixed(1, "fixture read was refused"), class = .Rejected}
		adapter := s.adapter
		if c.wrong_id {
			adapter.data = &s.adapter
			adapter.reread = proc(data: rawptr, id: string, a: mem.Allocator) -> (provider.Batch, provider.Fault) {
				p := cast(^provider.Provider)data
				result, problem := p.reread(p.data, id, a)
				if len(result.records) == 1 do result.records[0].id = "different-record"
				return result, problem
			}
		}
		work.provider = &adapter
		work.progress = {.Jsonl, &s.bench.rt.stderr}
		confirmed := [1]model.Confirmed{{p.actions[0].id, engine.IDS[0], engine.REVISIONS[value]}}
		state.checkpoint = checkpoint_for(&p, .Executing, confirmed[:])
		out := run.execute(&work, s.a)
		defer fault.destroy(&out.err)
		testing.expect_value(t, out.err.text, c.message)
		testing.expect_value(t, len(out.result.actions), 0)
		testing.expect(t, !out.result.partial)
		testing.expect(t, !strings.contains(strings.to_string(s.bench.stderr), `"phase":"resume"`))
	}
}
