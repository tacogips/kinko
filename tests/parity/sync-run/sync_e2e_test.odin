#+test
package parity_sync_run

import "core:encoding/json"
import "core:mem"
import "core:strings"
import "core:testing"
import "../../../src/fault"
import "../../../src/sync/run"
import engine "../../fixture/sync_engine"
import "../../../src/storage"
import "../../../src/process"
import "../../../src/sync"
import "../../../src/vault"
import fake "../../fixture/fake_bws"

@(test)
TestLegacySyncEngineWrongPasswordStopsBeforeProviderAndLeavesFilesUnchanged :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	paths, err := fake.fake_bws_paths(s.bench.root, s.a)
	defer fake.destroy_paths(&paths, s.a)
	if !no_error(t, err) || !bind_fake(t, &s, paths.stateful) do return
	context.allocator = s.a
	authenticate(&s, "wrong-fixture-password")
	got := run.sync_direction(&s.host, {
		common = {provider = "bws", args = LEGACY_ARGS[:], selector = s.selector},
		operation = .Push, progress = .None,
	})
	defer fault.destroy(&got)
	testing.expect_value(t, got.code, 10)
	testing.expect_value(t, got.text, "password verification failed")
	_, absent := storage.stat(&s.sys, paths.call_log, s.a)
	defer fault.destroy(&absent)
	testing.expect_value(t, absent.kind, fault.Kind.Not_Exist)
}

@(test)
TestLegacySyncEngineProjectMismatchWarningAndPartialPushPersistence :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 0, 0}) do return
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	id := engine.identity(&s.remote, 0)
	id.realm = "retired-fixture-project"
	encoded, encode_err := engine.legacy_state(s.desc.format, id, engine.IDS[0], engine.REVISIONS[1], engine.VALUES[1], s.a)
	if !no_error(t, encode_err) || !no_error(t, run.save_entry(&s.host, &disk, s.desc.state_key, encoded, s.a)) do return
	paths, err := fake.fake_bws_paths(s.bench.root, s.a)
	defer fake.destroy_paths(&paths, s.a)
	if !no_error(t, err) || !bind_fake(t, &s, paths.stateful) do return
	context.allocator = s.a
	authenticate(&s)
	o := run.Direction_Options{
		common = {provider = "bws", args = READ_ARGS[:], selector = s.selector, json = true},
		operation = .Pull, progress = .None,
	}
	if !no_error(t, run.sync_direction(&s.host, o)) do return
	testing.expect(t, strings.contains(strings.to_string(s.bench.stderr), "project changed from retired-fixture-project to fixture-project"))
	next: run.Snapshot
	defer run.close_snapshot(&next)
	if !no_error(t, load_disk(&s, &next)) do return
	testing.expect_value(t, next.data.shared[engine.KEYS[0]], engine.VALUES[1])
	testing.expect_value(t, next.stored.format, 2)
	state, read_err := s.desc.format.read_state(&next.stored, nil, s.a)
	if !no_error(t, read_err) do return
	testing.expect_value(t, state.ctx.boundary.realm, "fixture-project")
	testing.expect_value(t, len(state.baselines), 0)
}

@(test)
TestLegacySyncEnginePushPersistStateFailureReportsSummary :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 1, 1}) do return
	paths, err := fake.fake_bws_paths(s.bench.root, s.a)
	defer fake.destroy_paths(&paths, s.a)
	if !no_error(t, err) || !bind_fake(t, &s, paths.stateful) do return
	failure := Rename_Failure{storage.CONFIG_FILE, 5, 0}
	s.sys.data, s.sys.fault = &failure, fail_rename
	context.allocator = s.a
	authenticate(&s)
	o := run.Direction_Options{
		common = {provider = "bws", args = LEGACY_ARGS[:], selector = s.selector, json = true},
		operation = .Push, progress = .None,
	}
	got := run.sync_direction(&s.host, o)
	defer fault.destroy(&got)
	testing.expect_value(t, got.code, 13)
	testing.expect_value(t, got.text, "Could not save encrypted completion sync state.")
	testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), `"created":3,`))
	testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), `"partial":true`))
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	state, state_err := s.desc.format.read_state(&disk.stored, nil, s.a)
	if !no_error(t, state_err) do return
	c, present := state.checkpoint.?
	testing.expect(t, present && c.phase == .Executing && len(c.confirmed) == 3)
	s.sys.fault = nil
	authenticate(&s)
	if !no_error(t, run.sync_direction(&s.host, o)) do return
	testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), `"unchanged":3,`))
}

@(test)
TestLegacySyncEngineMachineMismatchStateWarnsAndUsesNeverSyncedBaseline :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 0, 0}) do return
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	text :: `{"format":1,"machine_id":"fedcba9876543210","project_id":"fixture-realm","entries":{}}`
	if !no_error(t, run.save_entry(&s.host, &disk, s.desc.state_key, text, s.a)) do return
	run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	state, err := read_state(&s, &disk)
	if !no_error(t, err) do return
	testing.expect(t, strings.contains(state.notice, "belongs to another machine id"))
	testing.expect_value(t, len(state.baselines), 0)
}

Fake_Row :: struct { id, organizationId, projectId, key, value, note, revisionDate: string }

@(test)
TestLegacySyncEngineProviderFailures :: proc(t: ^testing.T) {
	for variant in ([?]string{"garbage", "missing", "nonzero", "slow", "other-project", "dup-name", "dup-id", "other-machine-id", "reserved-id", "malformed"}) {
		s: Test_Run
		defer teardown(&s)
		if !setup(t, &s) do return
		id := engine.identity(&s.remote, 0)
		name, note, intend_err := s.desc.format.intended(id, s.a)
		if !no_error(t, intend_err) do return
		rows := [2]Fake_Row{
			{id = "remote-one", projectId = "fixture-project", key = name, value = engine.VALUES[1], note = note, revisionDate = "r1"},
			{id = "remote-two", projectId = "fixture-project", key = name, value = engine.VALUES[2], note = note, revisionDate = "r2"},
		}
		n, expected := 1, 16
		switch variant {
		case "other-project": rows[0].projectId = "other-project"
		case "dup-name": n, expected = 2, 11
		case "dup-id", "other-machine-id", "reserved-id":
			n, expected = 2, 11
			rows[1].id = rows[0].id
			second := id
			second.key = engine.KEYS[1]
			if variant == "other-machine-id" do second.machine = SOURCE_MACHINE
			if variant == "reserved-id" do second.key = sync.RESERVED_KEY
			encode_err: fault.Error
			rows[1].key, rows[1].note, encode_err = s.desc.format.intended(second, s.a)
			if !no_error(t, encode_err) do return
		case "malformed":
			rows[0].note, expected = "{", 11
		case "garbage", "missing", "nonzero", "slow":
		}
		payload, ae := json.marshal(rows[:n], allocator = s.a)
		if !testing.expect(t, ae == nil) do return
		paths, err := fake.fake_bws_paths(s.bench.root, s.a, string(payload))
		defer fake.destroy_paths(&paths, s.a)
		if !no_error(t, err) do return
		executable := paths.remote
		switch variant {
		case "garbage": executable = paths.garbage
		case "missing":
			path, ae := storage.join_path(s.bench.root, "not-a-binary", s.a)
			if !testing.expect(t, ae == nil) do return
			executable = path
		case "nonzero": executable = paths.nonzero
		case "slow":
			executable = paths.slow
			s.host.runner = {run = proc(_: rawptr, r: process.Request, secret, a: mem.Allocator) -> process.Result {
				req := r
				req.timeout_ns = 20_000_000
				return process.run_captured(nil, req, secret, a)
			}}
		case:
		}
		if !bind_fake(t, &s, executable) do return
		context.allocator = s.a
		names := [2]string{"vault/vault.v1.bin", "vault/config.v1.bin"}
		before: [2][]byte
		files: [2]string
		for filename, i in names {
			file, alloc_err := storage.join_path(s.bench.rt.opts.data_dir, filename, s.a)
			if !testing.expect(t, alloc_err == nil) do return
			files[i] = file
			read_err: fault.Error
			before[i], read_err = storage.read_file(&s.sys, file, s.a)
			if !no_error(t, read_err) do return
		}
		authenticate(&s)
		got := run.sync_direction(&s.host, {
			common = {provider = "bws", args = READ_ARGS[:], selector = s.selector, json = true},
			operation = .Pull, force = true, progress = .None,
		})
		defer fault.destroy(&got)
		testing.expectf(t, got.code == expected, "%s: expected exit %d, got %d %s (%s)", variant, expected, got.code, got.text, got.cause)
		if variant == "nonzero" {
			testing.expect(t, strings.contains(got.text, "rate limit") && strings.contains(got.text, "[REDACTED]"))
		}
		if variant == "slow" do testing.expect(t, strings.contains(got.text, "timed out"))
		for marker in ([?]string{fake.TOKEN, engine.VALUES[1], engine.VALUES[2]}) {
			testing.expect(t, !strings.contains(got.text, marker) && !strings.contains(got.cause, marker))
		}
		for file, i in files {
			after, read_err := storage.read_file(&s.sys, file, s.a)
			if !no_error(t, read_err) do return
			testing.expect(t, string(after) == string(before[i]))
		}
	}
}

@(test)
TestLegacySyncEnginePullStubBWSCreatesAndDeletesWithSharedToken :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	paths, err := fake.fake_bws_paths(s.bench.root, s.a, REMOTE_ROW)
	defer fake.destroy_paths(&paths, s.a)
	if !no_error(t, err) || !bind_fake(t, &s, paths.remote) do return
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	if !testing.expect(t, vault.put_secret(&disk.data, {shared = true}, sync.RESERVED_KEY, fake.TOKEN) == nil) do return
	_, save_err := vault.save_vault(&s.sys, s.bench.rt.opts.data_dir, &disk.dek, &disk.data, s.host.backing)
	if !no_error(t, save_err) do return
	for &env in s.bench.rt.env.vars {
		if strings.has_prefix(env, "KINKO_BWS_ACCESS_TOKEN=") do env = "KINKO_BWS_ACCESS_TOKEN="
	}
	context.allocator = s.a
	opts := run.Direction_Options{
		common = {provider = "bws", args = READ_ARGS[:], selector = s.selector, json = true},
		operation = .Pull, progress = .None,
	}
	authenticate(&s)
	if !no_error(t, run.sync_direction(&s.host, opts)) do return
	testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), `"created":1,`))
	_, set_err := storage.replace_file(&s.sys, paths.remote_data, transmute([]byte)string("[]"), s.a)
	if !no_error(t, set_err) do return
	authenticate(&s)
	if !no_error(t, run.sync_direction(&s.host, opts)) do return
	testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), `"deleted":1,`))
	testing.expect(t, !strings.contains(strings.to_string(s.bench.stderr), fake.TOKEN))
	after: run.Snapshot
	defer run.close_snapshot(&after)
	if !no_error(t, load_disk(&s, &after)) do return
	testing.expect(t, "SEVEN" not_in after.data.shared)
	testing.expect(t, after.data.shared[sync.RESERVED_KEY] == fake.TOKEN)
}

@(test)
TestLegacySyncEnginePushStubBWSEndToEnd :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	if !testing.expect(t, vault.put_secret(&disk.data, {"dev", s.bench.rt.env.cwd, false}, "PATH_ITEM", engine.VALUES[1]) == nil) do return
	if !testing.expect(t, vault.put_secret(&disk.data, {shared = true}, "SHARED_ITEM", engine.VALUES[2]) == nil) do return
	if !testing.expect(t, vault.put_secret(&disk.data, {shared = true}, sync.RESERVED_KEY, fake.TOKEN) == nil) do return
	_, save_err := vault.save_vault(&s.sys, s.bench.rt.opts.data_dir, &disk.dek, &disk.data, s.host.backing)
	if !no_error(t, save_err) do return
	paths, err := fake.fake_bws_paths(s.bench.root, s.a)
	defer fake.destroy_paths(&paths, s.a)
	if !no_error(t, err) || !bind_fake(t, &s, paths.stateful) do return
	context.allocator = s.a
	authenticate(&s)
	if !no_error(t, run.sync_direction(&s.host, {
		common = {provider = "bws", args = LEGACY_ARGS[:], selector = s.selector},
		operation = .Push, progress = .None,
	})) {
		return
	}
	testing.expect(t, strings.contains(strings.to_string(s.bench.stdout), "created=2"))
	remote, read_err := storage.read_file(&s.sys, paths.state_data, s.a)
	if !no_error(t, read_err) do return
	testing.expect(t, strings.contains(string(remote), "SHARED_ITEM"))
	testing.expect(t, strings.contains(string(remote), "PATH_ITEM"))
	testing.expect(t, !strings.contains(string(remote), sync.RESERVED_KEY))
	journal, journal_err := storage.read_file(&s.sys, paths.journal, s.a)
	if !no_error(t, journal_err) do return
	testing.expect_value(t, strings.count(string(journal), "create "), 2)
}
