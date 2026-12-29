#+test
package parity_sync_run

import "core:encoding/json"
import "core:mem"
import "core:mem/virtual"
import "core:slice"
import "core:strings"
import "core:testing"
import "../../../src/fault"
import "../../../src/provider"
import "../../../src/secret"
import "../../../src/storage"
import "../../../src/sync"
import "../../../src/sync/model"
import "../../../src/sync/kernel"
import "../../../src/sync/run"
import "../../../src/sync/run/durable"
import "../../../src/vault"
import engine "../../fixture/sync_engine"
import fake "../../fixture/fake_bws"
import peer "../../fixture/sync_plan"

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

@(test)
TestInterruptedPushRefusesPullAndResumesPush :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 2, 0}) do return
	use_engine_descriptor(&s)
	context.allocator = s.a
	sends := 0
	s.host.hook = {&sends, proc(data: rawptr, step: durable.Do) -> bool {
		if step != .Send do return true
		count := cast(^int)data
		count^ += 1
		return count^ < 2
	}}
	o := run.Direction_Options{common = {provider = s.desc.name, selector = s.selector, json = true}, operation = .Push}
	authenticate(&s)
	interrupted := run.sync_direction(&s.host, o)
	defer fault.destroy(&interrupted)
	testing.expect_value(t, interrupted.code, 16)
	if !testing.expect_value(t, s.remote.applied.create, 1) do return
	s.host.hook = {}
	before := [2][]byte{evidence_bytes(t, &s, storage.VAULT_FILE), evidence_bytes(t, &s, storage.CONFIG_FILE)}
	authenticate(&s)
	o.operation = .Pull
	refused := run.sync_direction(&s.host, o)
	defer fault.destroy(&refused)
	testing.expect_value(t, refused.code, 16)
	testing.expect_value(t, refused.cause, "validate sync resume checkpoint: sync checkpoint does not match the current pinned plan")
	testing.expect(t, slice.equal(before[0], evidence_bytes(t, &s, storage.VAULT_FILE)))
	testing.expect(t, slice.equal(before[1], evidence_bytes(t, &s, storage.CONFIG_FILE)))
	testing.expect_value(t, s.remote.applied, engine.Calls{create = 1})
	authenticate(&s)
	o.operation = .Push
	if !no_error(t, run.sync_direction(&s.host, o)) do return
	testing.expect_value(t, s.remote.there, [3]int{1, 2, 0})
	testing.expect_value(t, s.remote.calls.create, 2)
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	state, err := read_state(&s, &disk)
	if !no_error(t, err) do return
	checkpoint, present := state.checkpoint.?
	testing.expect(t, present && checkpoint.phase == .Complete)
	testing.expect_value(t, len(state.baselines), 2)
}

evidence_bytes :: proc(t: ^testing.T, s: ^Test_Run, file: string) -> []byte {
	path, ae := storage.vault_path(s.bench.rt.opts.data_dir, file, s.a)
	if !testing.expect(t, ae == nil) do return nil
	sys := storage.system()
	bytes, err := storage.read_file(&sys, path, s.a)
	if !no_error(t, err) do return nil
	return bytes
}

@(test)
TestPlannerSkipRuleLeavesConflictForNextPush :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 0, 0}) do return
	engine.set_remote(&s.remote, 0, 2)
	use_engine_descriptor(&s)
	context.allocator = s.a
	entry := model.entry_id(engine.identity(&s.remote, 0))
	rules := [1]sync.Rule{{model.digest_text(&entry), .Skip}}
	o := run.Direction_Options{common = {provider = s.desc.name, selector = s.selector, json = true}, operation = .Push, rules = rules[:]}
	authenticate(&s)
	if !no_error(t, run.sync_direction(&s.host, o)) do return
	testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), "conflict resolved by skip"))
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	state, err := read_state(&s, &disk)
	if !no_error(t, err) do return
	testing.expect_value(t, len(state.baselines), 0)
	run.close_snapshot(&disk)

	authenticate(&s)
	o.rules = nil
	err = run.sync_direction(&s.host, o)
	defer fault.destroy(&err)
	testing.expect_value(t, err.code, 15)
	testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), model.digest_text(&entry)))
	testing.expect_value(t, s.remote.there, [3]int{2, 0, 0})
	testing.expect_value(t, s.remote.calls.update, 0)
}

@(test)
TestPlannerPullLocalWinsUpdatesOnlyRemoteRecord :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 0, 0}) do return
	engine.set_remote(&s.remote, 0, 2)
	use_engine_descriptor(&s)
	context.allocator = s.a
	before := evidence_bytes(t, &s, storage.VAULT_FILE)
	authenticate(&s)
	if !no_error(t, run.sync_direction(&s.host, {common = {provider = s.desc.name, selector = s.selector},
		operation = .Pull, policy = .Local})) {
		return
	}
	testing.expect_value(t, s.remote.applied, engine.Calls{update = 1})
	testing.expect_value(t, s.remote.there, [3]int{1, 0, 0})
	testing.expect(t, slice.equal(before, evidence_bytes(t, &s, storage.VAULT_FILE)))
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	state, err := read_state(&s, &disk)
	if !no_error(t, err) || !testing.expect_value(t, len(state.baselines), 1) do return
	testing.expect_value(t, state.baselines[0].revision, engine.REVISIONS[1])
	testing.expect(t, state.baselines[0].value_sha256 == model.sha256_hex(engine.VALUES[1]))
}

Evidence_Reads :: struct {
	upstream: provider.Provider,
	list_calls, get_calls: int,
	list_faults, get_faults: int,
	order: [12]enum { None, List, Reread },
	ids: [6]string,
}

evidence_list :: proc(data: rawptr, a: mem.Allocator) -> (provider.Batch, provider.Fault) {
	r := cast(^Evidence_Reads)data
	if i := r.list_calls + r.get_calls; i < len(r.order) do r.order[i] = .List
	r.list_calls += 1
	if r.list_calls <= r.list_faults do return {}, {err = fault.fixed(1, "fixture list unavailable"), class = .Transient}
	return r.upstream.list(r.upstream.data, a)
}

evidence_reread :: proc(data: rawptr, id: string, a: mem.Allocator) -> (provider.Batch, provider.Fault) {
	r := cast(^Evidence_Reads)data
	if i := r.list_calls + r.get_calls; i < len(r.order) do r.order[i] = .Reread
	if r.get_calls < len(r.ids) {
		text, ae := strings.clone(id, a)
		if ae != nil do return {}, {err = fault.out_of_memory(), class = .Rejected}
		r.ids[r.get_calls] = text
	}
	r.get_calls += 1
	if r.get_calls <= r.get_faults do return {}, {err = fault.fixed(1, "fixture reread unavailable"), class = .Transient}
	return r.upstream.reread(r.upstream.data, id, a)
}

observe_reads :: proc(s: ^Test_Run, r: ^Evidence_Reads) {
	r.upstream = s.adapter
	s.adapter.data, s.adapter.list, s.adapter.reread = r, evidence_list, evidence_reread
	s.adapter.close, s.adapter.create, s.adapter.update, s.adapter.remove = nil, nil, nil, nil
}

@(test)
TestBootstrapEachReadHasOneRetryLayer :: proc(t: ^testing.T) {
	for attempt in ([3][2]int{{5, 5}, {6, 0}, {5, 6}}) {
		s: Test_Run
		defer teardown(&s)
		if !setup(t, &s, caps = {.Read, .Reread}) do return
		use_engine_descriptor(&s)
		s.remote.ctx.machine = SOURCE_MACHINE
		engine.set_remote(&s.remote, 1, 2)
		r := Evidence_Reads{list_faults = attempt[0], get_faults = attempt[1]}
		observe_reads(&s, &r)
		s.sys.pause = proc(_: rawptr, _: i64) {}
		context.allocator = s.a
		authenticate(&s)
		err := run.sync_bootstrap(&s.host, {common = {provider = s.desc.name, selector = s.selector},
			from_machine = SOURCE_MACHINE, yes = true})
		defer fault.destroy(&err)
		testing.expect_value(t, r.list_calls, 6)
		testing.expect_value(t, r.get_calls, 0 if r.list_faults == 6 else 6)
		for id in r.ids[:min(r.get_calls, len(r.ids))] do testing.expect_value(t, id, engine.IDS[1])
		disk: run.Snapshot
		defer run.close_snapshot(&disk)
		if !no_error(t, load_disk(&s, &disk)) do return
		if attempt == ([2]int{5, 5}) {
			testing.expect_value(t, err.kind, fault.Kind.None)
			testing.expect_value(t, disk.data.shared[engine.KEYS[1]], engine.VALUES[2])
		} else {
			testing.expect(t, err.kind != .None)
			testing.expect(t, engine.KEYS[1] not_in disk.data.shared)
		}
	}
}

@(test)
TestPullReadsOnlyNewRecordInMixedPlan :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s, caps = {.Read, .Reread}) || !put_local(t, &s, {1, 2, 0}) || !seed_state(t, &s, {1, 0, 0}) do return
	for value, i in ([3]int{1, 2, 3}) do engine.set_remote(&s.remote, i, value)
	use_engine_descriptor(&s)
	r: Evidence_Reads
	observe_reads(&s, &r)
	context.allocator = s.a
	authenticate(&s)
	if !no_error(t, run.sync_direction(&s.host, {common = {provider = s.desc.name, selector = s.selector, json = true}, operation = .Pull})) do return
	testing.expect_value(t, r.list_calls, 1)
	testing.expect_value(t, r.get_calls, 1)
	testing.expect(t, r.order[0] == .List && r.order[1] == .Reread && r.order[2] == .None)
	testing.expect_value(t, r.ids, [6]string{engine.IDS[2], "", "", "", "", ""})
	out := strings.to_string(s.bench.stdout)
	for count in ([3]string{`"created":1`, `"adopted":1`, `"unchanged":1`}) do testing.expect(t, strings.contains(out, count))
}

@(test)
TestPullCompleteFollowsLastDurableFileWrite :: proc(t: ^testing.T) {
	for fail in ([3]string{storage.VAULT_FILE, storage.CONFIG_FILE, ""}) {
		s: Test_Run
		defer teardown(&s)
		if !setup(t, &s) do return
		engine.set_remote(&s.remote, 0, 1)
		use_engine_descriptor(&s)
		context.allocator = s.a
		authenticate(&s)
		w := Evidence_Writes{stderr = &s.bench.stderr, fail = fail}
		s.sys.data, s.sys.fault = &w, evidence_write
		err := run.sync_direction(&s.host, {common = {provider = s.desc.name, selector = s.selector}, operation = .Pull, progress = .Jsonl})
		defer fault.destroy(&err)
		testing.expect_value(t, w.complete_early, false)
		testing.expect_value(t, strings.count(strings.to_string(s.bench.stderr), `"phase":"complete"`), int(fail == ""))
		if fail != "" {
			testing.expect(t, w.injected)
			testing.expect_value(t, err.code, 13)
		} else {
			testing.expect_value(t, err.kind, fault.Kind.None)
			testing.expect(t, strings.contains(strings.to_string(s.bench.stderr), `"phase":"complete","status":"confirmed"`))
			testing.expect_value(t, w.vault_writes, 1)
			testing.expect_value(t, w.config_writes, 1)
			testing.expect_value(t, w.directory_syncs, 2)
		}
	}
}

Evidence_Writes :: struct {
	stderr: ^strings.Builder,
	fail: string,
	config_writes, vault_writes, directory_syncs: int,
	injected, complete_early: bool,
}

evidence_write :: proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
	w := cast(^Evidence_Writes)data
	if step == .Rename && (strings.has_suffix(path, storage.VAULT_FILE) || strings.has_suffix(path, storage.CONFIG_FILE)) {
		if strings.has_suffix(path, storage.VAULT_FILE) do w.vault_writes += 1
		if strings.has_suffix(path, storage.CONFIG_FILE) do w.config_writes += 1
		if w.fail != "" && strings.has_suffix(path, w.fail) {
			w.injected = true
			return 5
		}
	}
	if step == .Sync_Dir && w.vault_writes + w.config_writes > w.directory_syncs {
		w.directory_syncs += 1
		if w.stderr != nil do w.complete_early ||= strings.contains(strings.to_string(w.stderr^), `"phase":"complete"`)
	}
	return 0
}

@(test)
TestUnclearCreateRefusesExactAndDifferentSameName :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 0, 0}) do return
	use_engine_descriptor(&s)
	// The lost create took effect. A second record appears under the same name
	// in the first reconciliation listing.
	r := Evidence_Reads{upstream = s.adapter}
	s.adapter.data = &r
	s.adapter.create = proc(data: rawptr, m: provider.Mutation, a: mem.Allocator) -> (provider.Batch, provider.Fault) {
		r := cast(^Evidence_Reads)data
		remote := cast(^engine.Remote)r.upstream.data
		batch, problem := r.upstream.create(remote, m, a)
		remote.copies[0] = 2
		return batch, problem
	}
	s.adapter.list = proc(data: rawptr, a: mem.Allocator) -> (provider.Batch, provider.Fault) {
		r := cast(^Evidence_Reads)data
		batch, problem := r.upstream.list(r.upstream.data, a)
		if len(batch.records) == 2 {
			batch.records[1].id = "different-record"
			batch.records[1].value = engine.VALUES[2]
		}
		return batch, problem
	}
	s.remote.reply = .Lost
	context.allocator = s.a
	authenticate(&s)
	err := run.sync_direction(&s.host, {common = {provider = s.desc.name, selector = s.selector, json = true}, operation = .Push})
	defer fault.destroy(&err)
	testing.expect_value(t, err.code, 16)
	testing.expect(t, strings.contains(err.cause, "ambiguous create reconciliation found changed remote content"))
	testing.expect_value(t, s.remote.calls, engine.Calls{list = 4, create = 1})
	testing.expect_value(t, s.remote.applied.create, 1)
	testing.expect_value(t, s.remote.copies[0], 2)
	testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), `"partial":true`))
}

@(test)
TestPrunePersistsOnlyFirstRemovalWhenSecondFails :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 2, 3}) do return
	use_engine_descriptor(&s)
	context.allocator = s.a
	authenticate(&s)
	common := run.Common{provider = s.desc.name, selector = s.selector}
	if !no_error(t, run.sync_direction(&s.host, {common = common, operation = .Push})) do return
	if !put_local(t, &s, {}) do return
	s.remote.calls = {}
	s.remote.applied = {}
	wrapper := Evidence_Reads{upstream = s.adapter}
	s.adapter.data = &wrapper
	s.adapter.list = evidence_list
	s.adapter.reread = evidence_reread
	s.adapter.remove = proc(data: rawptr, id: string, a: mem.Allocator) -> provider.Fault {
		r := cast(^Evidence_Reads)data
		remote := cast(^engine.Remote)r.upstream.data
		if remote.calls.remove == 1 do remote.reply = .Refused
		return r.upstream.remove(remote, id, a)
	}
	authenticate(&s)
	err := run.sync_prune(&s.host, {common = common, yes = true})
	defer fault.destroy(&err)
	testing.expect_value(t, err.text, `delete prune secret "record-two": fixture mutation rejected`)
	testing.expect_value(t, s.remote.calls.remove, 2)
	testing.expect_value(t, s.remote.there, [3]int{1, 0, 3})
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	state, read_err := read_state(&s, &disk)
	if !no_error(t, read_err) do return
	testing.expect_value(t, len(state.baselines), 2)
	testing.expect_value(t, len(state.owners), 2)
	for id in ([3]string{engine.IDS[1], engine.IDS[2], engine.IDS[0]}) {
		baselines, owners := 0, 0
		for base in state.baselines do baselines += int(base.record_id == id)
		for entry in state.owners do owners += int(entry.record_id == id)
		expected := int(id != engine.IDS[1])
		testing.expect_value(t, baselines, expected)
		testing.expect_value(t, owners, expected)
	}
	checkpoint, present := state.checkpoint.?
	testing.expect(t, present && checkpoint.phase == .Complete && len(checkpoint.confirmed) == 3)
}

@(test)
TestResetAndPruneUseCanonicalIDOrder :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !seed_state(t, &s, {1, 2, 3}) do return
	for value, i in ([3]int{1, 2, 3}) do engine.set_remote(&s.remote, i, value)
	scopes := [3]model.Identity{
		{profile = "p", path = "local:/fixture/a"}, {profile = "p", path = "local:/fixture/k"}, {profile = "p", path = "local:/fixture/z"},
	}
	for &id in scopes {
		id.provider, id.realm, id.machine = s.remote.ctx.boundary.identity, s.remote.ctx.boundary.realm, engine.MACHINE
		id.key, id.scope = "EMPTY", model.SCOPE_PATH
	}
	slice.sort_by(scopes[:], proc(l, r: model.Identity) -> bool { return model.digest_less(model.entry_id(l), model.entry_id(r)) })
	for i := len(scopes) - 1; i >= 0; i -= 1 {
		id := scopes[i]
		if !seed_prunable_scope(t, &s, {id.profile, id.path[len("local:"):], false}) do return
	}
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	state, state_err := read_state(&s, &disk)
	if !no_error(t, state_err) do return
	reset, _, reset_err := run.plan_reset(&disk.stored, s.desc.format, {common = {selector = s.selector}}, s.a)
	if !no_error(t, reset_err) || !testing.expect_value(t, len(reset.actions), 6) do return
	for action, i in reset.actions {
		if i > 0 do testing.expect(t, model.digest_less(reset.actions[i-1].entry_id, action.entry_id))
		testing.expect_value(t, action.intended_name, model.digest_text(&reset.actions[i].entry_id))
	}
	batch, problem := s.adapter.list(s.adapter.data, s.a)
	defer provider.destroy_batch(&batch)
	if !no_error(t, problem.err) || !testing.expect_value(t, len(batch.records), 3) do return
	slice.sort_by(batch.records, proc(l, r: model.Record) -> bool { return l.id > r.id })
	o := run.Prune_Options{common = {selector = s.selector}, empty_scopes = true}
	prune, maintenance, err := run.plan_prune(batch.records, &state, &disk.data, &s.remote.ctx, s.desc.format, o, s.a)
	if !no_error(t, err) || !testing.expect_value(t, len(maintenance.prune_candidates), 3) ||
	   !testing.expect_value(t, len(maintenance.empty_scopes), 3) || !testing.expect_value(t, len(prune.actions), 3) {
		return
	}
	for id, i in ([3]string{engine.IDS[1], engine.IDS[2], engine.IDS[0]}) {
		testing.expect_value(t, maintenance.prune_candidates[i].secret_id, id)
		testing.expect_value(t, maintenance.empty_scopes[i], scopes[i])
		if i > 0 do testing.expect(t, model.digest_less(prune.actions[i-1].entry_id, prune.actions[i].entry_id))
	}
	for ids in ([2][2]string{{"missing-z", "missing-a"}, {"missing-a", "missing-z"}}) {
		ids := ids
		o.secret_ids = ids[:]
		_, _, err = run.plan_prune(batch.records, &state, &disk.data, &s.remote.ctx, s.desc.format, o, s.a)
		testing.expect_value(t, err.text, `prune secret id "missing-a" is outside the selected machine, project, or selector boundary`)
	}
}

@(test)
TestPruneWritesVaultOnlyWhenRemovingEmptyScope :: proc(t: ^testing.T) {
	for empty in ([2]bool{false, true}) {
		s: Test_Run
		defer teardown(&s)
		if !setup(t, &s) || !seed_state(t, &s, {1, 0, 0}) do return
		use_engine_descriptor(&s)
		engine.set_remote(&s.remote, 0, 1)
		scope := vault.Scope_Ref{"p", "/fixture/empty", false}
		if empty && !seed_prunable_scope(t, &s, scope) do return
		before := evidence_bytes(t, &s, storage.VAULT_FILE)
		w: Evidence_Writes
		s.sys.data, s.sys.fault = &w, evidence_write
		context.allocator = s.a
		authenticate(&s)
		if !no_error(t, run.sync_prune(&s.host, {common = {provider = s.desc.name, selector = s.selector}, empty_scopes = true, yes = true})) do return
		testing.expect_value(t, w.vault_writes, int(empty))
		testing.expect_value(t, slice.equal(before, evidence_bytes(t, &s, storage.VAULT_FILE)), !empty)
		testing.expect_value(t, s.remote.applied.remove, 1)
		disk: run.Snapshot
		defer run.close_snapshot(&disk)
		if !no_error(t, load_disk(&s, &disk)) do return
		testing.expect(t, vault.find_scope(&disk.data, scope) == nil)
	}
}

@(test)
TestStatelessStorePullUsesConfiguredPathMapWithoutSavingConfig :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	f := peer.PEER_FORMAT
	f.open_state, f.read_state, f.write_state = nil, nil, nil
	if !setup(t, &s, &f, "", {.Read}, {}) do return
	use_engine_descriptor(&s)
	engine.set_remote(&s.remote, 0, 1)
	wrapped := Evidence_Reads{upstream = s.adapter}
	s.adapter.data = &wrapped
	s.adapter.list = proc(data: rawptr, a: mem.Allocator) -> (provider.Batch, provider.Fault) {
		r := cast(^Evidence_Reads)data
		batch, problem := r.upstream.list(r.upstream.data, a)
		if problem.err.kind != .None || len(batch.records) != 1 do return batch, problem
		id := engine.identity(cast(^engine.Remote)r.upstream.data, 0)
		id.profile, id.scope, id.path = "p", model.SCOPE_PATH, "logical:work/tools"
		batch.records[0] = peer.peer_record(id, batch.records[0].value, secret.arena_allocator(&batch.arena))
		return batch, {}
	}
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	context.allocator = s.a
	if !no_error(t, load_disk(&s, &disk)) do return
	if !no_error(t, run.save_entry(&s.host, &disk, sync.PATH_MAP_KEY, `[{"anchor":"work","root":"/fixture/work"}]`, s.a)) do return
	run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	if !no_error(t, run.save_entry(&s.host, &disk, "sync.provider", s.desc.name, s.a)) do return
	run.close_snapshot(&disk)
	before := evidence_bytes(t, &s, storage.CONFIG_FILE)
	w: Evidence_Writes
	s.sys.data, s.sys.fault = &w, evidence_write
	authenticate(&s)
	if !no_error(t, run.sync_direction(&s.host, {common = {selector = s.selector}, operation = .Pull})) do return
	testing.expect_value(t, w.config_writes, 0)
	testing.expect(t, slice.equal(before, evidence_bytes(t, &s, storage.CONFIG_FILE)))
	if !no_error(t, load_disk(&s, &disk)) do return
	values := vault.find_scope(&disk.data, {"p", "/fixture/work/tools", false})
	if testing.expect(t, values != nil) do testing.expect_value(t, values^[engine.KEYS[0]], engine.VALUES[1])
	testing.expect_value(t, len(disk.config.values), 2)
}

@(test)
TestLegacyValidationPrefixInStatusAndReset :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	context.allocator = s.a
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	broken :: `{"format":1,"machine_id":"0123456789abcdef","project_id":"fixture-realm","entries":{"broken":{"name":"broken"}}}`
	if !no_error(t, run.save_entry(&s.host, &disk, disk.state_key, broken, s.a)) do return
	run.close_snapshot(&disk)
	before := evidence_bytes(t, &s, storage.CONFIG_FILE)
	common := run.Common{provider = s.desc.name, selector = s.selector}
	for reset in ([2]bool{false, true}) {
		authenticate(&s)
		err := run.sync_reset(&s.host, {common = common, yes = true}) if reset else run.sync_status(&s.host, {common = common})
		defer fault.destroy(&err)
		testing.expect_value(t, err.code, 1)
		testing.expect_value(t, err.text, `validate legacy BWS sync state: entry "broken": secret_id is required`)
		testing.expect_value(t, strings.to_string(s.bench.stdout), "")
		testing.expect(t, slice.equal(before, evidence_bytes(t, &s, storage.CONFIG_FILE)))
	}
}

@(test)
TestReconcileFillsMissingBaselineLocalPathFromConfiguredMap :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	paths, path_err := fake.fake_bws_paths(s.bench.root, s.a)
	defer fake.destroy_paths(&paths, s.a)
	if !no_error(t, path_err) || !bind_fake(t, &s, paths.stateful) do return
	context.allocator = s.a
	settings := provider.Settings{env = s.bench.rt.env, options = LEGACY_ARGS[:], runner = s.host.runner,
		stderr = s.bench.rt.stderr, backing = s.host.backing}
	p, problem := s.desc.open(&settings, .Maintain, s.a)
	if !no_error(t, problem.err) do return
	defer p.close(p.data)
	dir := s.bench.rt.env.cwd
	maps := [1]model.Path_Map{{"work", dir}}
	maps_json, encode_err := json.marshal(maps[:], allocator = s.a)
	if !testing.expect(t, encode_err == nil) do return
	digest, digest_err := sync.path_map_digest(maps[:], s.a)
	if !no_error(t, digest_err) do return
	c := model.Context{machine = engine.MACHINE, boundary = p.boundary, path_maps = maps[:], path_map_digest = digest}
	id := model.Identity{provider = c.boundary.identity, realm = c.boundary.realm, machine = c.machine,
		profile = "dev", scope = model.SCOPE_PATH, path = "logical:work", key = "MAPPED"}
	name, note, intended := s.desc.format.intended(id, s.a)
	if !no_error(t, intended) do return
	batch, created := p.create(p.data, {identity = id, name = name, metadata = note, value = engine.VALUES[1]}, s.a)
	defer provider.destroy_batch(&batch)
	if !no_error(t, created.err) || !testing.expect_value(t, len(batch.records), 1) do return
	rows, observe_err := s.desc.format.observe(&c, batch.records, s.a)
	if !no_error(t, observe_err) || !testing.expect_value(t, len(rows), 1) do return

	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	if !testing.expect(t, vault.put_secret(&disk.data, {"dev", dir, false}, id.key, engine.VALUES[1]) == nil) do return
	_, vault_err := vault.save_vault(&s.sys, s.bench.rt.opts.data_dir, &disk.dek, &disk.data, s.host.backing)
	if !no_error(t, vault_err) || !no_error(t, run.save_entry(&s.host, &disk, sync.PATH_MAP_KEY, string(maps_json), s.a)) do return
	run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	pin := rows[0].pin
	change := model.Change{id = rows[0].id, what = .Record, baseline = {
		id = rows[0].id, identity = id, boundary = pin.boundary, record_id = pin.id,
		name = pin.name, revision = pin.revision, value_sha256 = pin.value_sha256,
	}}
	blob, write_err := s.desc.format.write_state(&disk.stored, &model.Edit{ctx = &c, changes = {change}}, s.a)
	if !no_error(t, write_err) || !no_error(t, run.save_entry(&s.host, &disk, disk.state_key, blob, s.a)) do return
	run.close_snapshot(&disk)
	common := run.Common{provider = s.desc.name, selector = s.selector, args = READ_ARGS[:]}
	authenticate(&s)
	if !no_error(t, run.sync_status(&s.host, {common = common, online = true})) do return
	testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), " drift=0 "))
	authenticate(&s)
	if !no_error(t, run.sync_reconcile(&s.host, {common = common, yes = true})) do return
	if !no_error(t, load_disk(&s, &disk)) do return
	stored, read_err := s.desc.format.read_state(&disk.stored, &c, s.a)
	if !no_error(t, read_err) || !testing.expect_value(t, len(stored.baselines), 1) do return
	testing.expect_value(t, stored.baselines[0].local_path, dir)

	if !no_error(t, run.save_entry(&s.host, &disk, sync.PATH_MAP_KEY, "[]", s.a)) do return
	run.close_snapshot(&disk)

	for status in ([2]bool{true, false}) {
		authenticate(&s)
		unmapped := run.sync_status(&s.host, {common = common, online = true}) if status else run.sync_reconcile(&s.host, {common = common, yes = true})
		defer fault.destroy(&unmapped)
		testing.expect_value(t, unmapped.code, 1)
		testing.expect_value(t, unmapped.text, "logical sync path has no materialization mapping")
		testing.expect_value(t, strings.to_string(s.bench.stdout), "")
	}
	authenticate(&s)
	if !no_error(t, run.sync_reset(&s.host, {common = common, baseline = true, yes = true})) do return
	if !no_error(t, load_disk(&s, &disk)) do return
	cleared, clear_err := s.desc.format.read_state(&disk.stored, nil, s.a)
	if !no_error(t, clear_err) do return
	testing.expect_value(t, len(cleared.baselines), 0)
}
