#+test
package parity_sync_run

import "core:mem"
import "core:slice"
import "core:strings"
import "core:testing"
import "../../../src/fault"
import "../../../src/provider"
import "../../../src/storage"
import sync "../../../src/sync"
import "../../../src/sync/model"
import "../../../src/sync/run"
import "../../../src/vault"
import "../../fixture"
import engine "../../fixture/sync_engine"

BATCH_HINT :: "The send is used up. Ask for a new ticket to pull again."

expect_hint :: proc(t: ^testing.T, b: ^Batch_Run, want: bool) {
	testing.expect_value(t, strings.contains(batch_err(b), BATCH_HINT), want)
}

@(test)
TestBatchReceivePlansAndAppliesOneReplacement :: proc(t: ^testing.T) {
	for scenario in 0..<7 {
		b: Batch_Run
		defer teardown(&b.s)
		if !batch_begin(t, &b, {1, 0, 1}) do return
		records := [3]provider.Mutation{engine.exchange_record(0, 2), engine.exchange_record(1, 3), engine.exchange_record(2, 1)}
		b.x.records = records[:]
		o := batch_options(&b, .Pull)
		o.json = true
		id := model.entry_id(records[0].identity)
		rules := [1]sync.Rule{{model.digest_text(&id), .Remote}}
		code, writes := 0, 1
		expected := [3]int{2, 3, 1}
		switch scenario {
		case 0: code, writes, expected = 15, 0, {1, 0, 1}
		case 1: o.policy = .Remote
		case 2: o.policy, expected = .Skip, {1, 3, 1}
		case 3: o.rules = rules[:]
		case 4: o.force = true
		case 5: b.x.records = records[2:]; writes, expected = 0, {1, 0, 1}
		case 6: o.policy, o.dry_run, writes, expected = .Remote, true, 0, {1, 0, 1}
		}
		before := batch_bytes(&b, storage.VAULT_FILE)
		batch_status(t, batch_call(&b, o), code)
		expect_hint(t, &b, code == 15 || o.dry_run)
		testing.expect_value(t, b.writes, writes)
		testing.expect_value(t, b.x.receive_calls, 1)
		testing.expect(t, strings.contains(batch_out(&b), "\"adopted\":1"))
		if scenario == 5 do testing.expect(t, !strings.contains(batch_out(&b), "\"key\":\"SEVEN\""))
		if writes == 0 do testing.expect(t, slice.equal(before, batch_bytes(&b, storage.VAULT_FILE)))
		expect_batch_values(t, &b, expected)
	}
}

expect_batch_values :: proc(t: ^testing.T, b: ^Batch_Run, values: [3]int) {
	s: run.Snapshot
	defer run.close_snapshot(&s)
	if !no_error(t, engine.load_disk(&b.other, batch_dir(b), &s, b.s.host.backing)) do return
	for key, i in engine.KEYS do testing.expect_value(t, s.data.shared[key], engine.VALUES[values[i]])
}

@(test)
TestBatchReceiveObservesWaitingEdits :: proc(t: ^testing.T) {
	for policy in ([2]sync.Conflict_Policy{.Fail, .Skip}) {
		b: Batch_Run
		defer teardown(&b.s)
		if !batch_begin(t, &b, {}) do return
		b.edit = .Changed
		records := [1]provider.Mutation{engine.exchange_record(0, 1)}
		b.x.records = records[:]
		o := batch_options(&b, .Pull)
		o.policy = policy
		batch_status(t, batch_call(&b, o), 15 if policy == .Fail else 0)
		expect_hint(t, &b, policy == .Fail)
		testing.expect_value(t, b.writes, 0)
		expect_batch_values(t, &b, {2, 0, 0})
	}
}

@(test)
TestBatchReceiveFaultAndHints :: proc(t: ^testing.T) {
	for scenario in 0..<8 {
		b: Batch_Run
		defer teardown(&b.s)
		if !batch_begin(t, &b, {1, 0, 0}) do return
		records := [1]provider.Mutation{engine.exchange_record(1, 2)}
		b.x.records = records[:]
		o := batch_options(&b, .Pull)
		code, hint, replaced := 13, true, false
		before := batch_bytes(&b, storage.VAULT_FILE)
		switch scenario {
		case 0: b.edit, code = .Password, 10
		case 1: b.edit, code = .Live_Lock, 12
		case 2:
			b.x.receive_fault, code, hint = {fault.fixed(16, "fixture retryable receive failure"), .Transient, 0}, 16, false
		case 3: b.fail_save, b.play = true, .Rename
		case 4: b.fail_save, b.play, hint, replaced = true, .Sync_Dir, false, true
		case 5: b.event_failure.needle, o.progress, code = "transfer action= entry= status=confirmed", .Plain, 16
		case 6: o.dry_run, b.output_failure.needle = true, "created="
		case 7: b.output_failure.needle, hint, replaced, code = "created=", false, true, 1
		}
		batch_status(t, batch_call(&b, o), code)
		expect_hint(t, &b, hint)
		testing.expect_value(t, b.x.receive_calls, 1)
		testing.expect_value(t, b.pauses, 300 if b.edit == .Live_Lock else 0)
		testing.expect_value(t, slice.equal(before, batch_bytes(&b, storage.VAULT_FILE)), !replaced)
		if b.fail_save do testing.expect(t, b.injected)
	}
}

@(test)
TestBatchReopenLockFailureKeepsCommandDiagnostics :: proc(t: ^testing.T) {
	for op in ([2]model.Operation{.Push, .Pull}) {
		b: Batch_Run
		defer teardown(&b.s)
		if !batch_begin(t, &b, {1, 0, 0}) do return
		b.reopen_lock_error = 2 // ENOENT, as when the vault directory disappears while waiting.
		records := [1]provider.Mutation{engine.exchange_record(1, 2)}
		b.x.records = records[:]
		before := batch_bytes(&b, storage.VAULT_FILE)
		err := batch_call(&b, batch_options(&b, op))
		testing.expect_value(t, err.kind, fault.Kind.Not_Exist)
		testing.expect(t, err.cause != "")
		if op == .Pull {
			batch_status(t, err, 12, "Vault mutation is already in progress.")
			expect_hint(t, &b, true)
			testing.expect_value(t, b.x.receive_calls, 1)
		} else {
			batch_status(t, err, 13, "The vault could not be read again. Nothing was sent.")
			testing.expect_value(t, b.x.approve_calls, 0)
		}
		testing.expect_value(t, b.lock_attempts, 2)
		testing.expect_value(t, b.pauses, 0)
		testing.expect(t, slice.equal(before, batch_bytes(&b, storage.VAULT_FILE)))
	}
}

@(test)
TestBatchReceiveSelectionAndPathMaps :: proc(t: ^testing.T) {
	for scenario in 0..<5 {
		b: Batch_Run
		defer teardown(&b.s)
		if !batch_begin(t, &b, {1, 0, 0}) do return
		records := [2]provider.Mutation{engine.exchange_record(1, 2), engine.exchange_record(1, 3)}
		b.x.records = records[:1]
		o := batch_options(&b, .Pull)
		code, text := 11, ""
		if scenario == 0 {
			o.selector = batch_selected(&b, engine.KEYS[:1])
			text = "None of the received secrets is selected. Nothing was changed."
		} else {
			for &item in records {
				item.identity.scope, item.identity.profile, item.identity.path = model.SCOPE_PATH, "p", "logical:root/path"
			}
			switch scenario {
			case 1: o.dry_run = true; text = "The sender uses path anchors. Add --map-path ANCHOR=ROOT."
			case 2: o.path_maps = {{"root", "/receiver"}}; code = 0
			case 3: o.path_maps = {{"other", "/receiver"}}; text = "The sender uses path anchors. Add --map-path ANCHOR=ROOT."
			case 4:
				records[1].identity.path = "local:/receiver/path"
				b.x.records = records[:]
				o.path_maps = {{"root", "/receiver"}}
			}
		}
		before := batch_bytes(&b, storage.VAULT_FILE)
		batch_status(t, batch_call(&b, o), code, text)
		expect_hint(t, &b, code != 0)
		if code != 0 {
			testing.expect(t, slice.equal(before, batch_bytes(&b, storage.VAULT_FILE)))
			testing.expect_value(t, batch_out(&b), "")
		} else {
			s: run.Snapshot
			defer run.close_snapshot(&s)
			if !no_error(t, engine.load_disk(&b.other, batch_dir(&b), &s, b.s.host.backing)) do return
			testing.expect_value(t, s.data.profiles["p"]["/receiver/path"][engine.KEYS[1]], engine.VALUES[2])
		}
	}
}

@(test)
TestBatchReceiveRefusesLocalWinsAndDeletes :: proc(t: ^testing.T) {
	for selection in ([3]Batch_Edit{.None, .Configured, .Stored}) {
		b: Batch_Run
		defer teardown(&b.s)
		if !batch_begin(t, &b, {1, 0, 0}) do return
		b.edit = selection
		if selection != .None && !no_error(t, batch_edit_now(&b)) do return
		b.edit = .None
		o := batch_options(&b, .Pull)
		if selection != .None do o.provider = ""
		o.policy = .Local
		batch_status(t, batch_call(&b, o), 11, "local does not apply to --provider=fixture-transfer. Use skip to keep the local value.")
		o.policy = .Fail
		for rule in ([3]sync.Rule{{"", .Local}, {"", .Delete_Local}, {"", .Delete_Remote}}) {
			rule := rule
			o.rules = (cast([^]sync.Rule)&rule)[:1]
			want := strings.concatenate({model.resolution_name(rule.by),
				" does not apply to --provider=fixture-transfer. Use skip to keep the local value."}, b.s.a) or_else ""
			batch_status(t, batch_call(&b, o), 11, want)
			testing.expect_value(t, batch_err(&b), "" if selection == .None else "Re-enter password: ")
		}
		testing.expect_value(t, b.x.receive_calls, 0)
	}
}

@(test)
TestBatchWipesSnapshotAndReceivedValues :: proc(t: ^testing.T) {
	for op in ([2]model.Operation{.Push, .Pull}) {
		for fail in ([2]bool{false, true}) {
			b: Batch_Run
			defer teardown(&b.s)
			if !batch_begin(t, &b, {1, 0, 0}) do return
			s: run.Snapshot
			if !no_error(t, engine.load_disk(&b.other, batch_dir(&b), &s, b.s.host.backing)) {
				run.close_snapshot(&s)
				return
			}
			dek := s.dek
			defer mem.zero_explicit(&dek, size_of(dek))
			run.close_snapshot(&s)
			testing.expect_value(t, s.dek, vault.Dek{})
			needles := [?][]byte{transmute([]byte)engine.VALUES[1], transmute([]byte)engine.VALUES[2], dek[:]}
			wiping: fixture.Wiping
			b.s.host.backing = fixture.wiping_allocator(&wiping, needles[:])
			o := batch_options(&b, op)
			if op == .Pull {
				items := [1]provider.Mutation{engine.exchange_record(1, 2)}
				b.x.records = items[:]
				if fail do o.dry_run = true
				batch_status(t, batch_call(&b, o), 0)
			} else {
				if fail do b.x.send_fault = {fault.fixed(16, "fixture confirmation lost"), .Timeout, 0}
				batch_status(t, batch_call(&b, o), 16 if fail else 0)
			}
			testing.expect(t, !wiping.failed && wiping.freed > 0 && wiping.blocks == nil)
		}
	}
}

@(test)
TestBatchAllocationFailureLeavesOnlyWholeVaults :: proc(t: ^testing.T) {
	for op in ([2]model.Operation{.Push, .Pull}) {
		for vault_allocations in ([2]bool{false, true}) {
			swept := false
			for at in 1..=512 {
				if !fail_batch_allocation(t, op, at, vault_allocations) {
					swept = true
					break
				}
			}
			testing.expect(t, swept)
		}
	}
}

fail_batch_allocation :: proc(t: ^testing.T, op: model.Operation, at: int, vault_allocations: bool) -> bool {
	b: Batch_Run
	defer teardown(&b.s)
	if !batch_begin(t, &b, {1, 0, 0}) do return false
	items := [2]provider.Mutation{engine.exchange_record(1, 2), engine.exchange_record(2, 3)}
	b.x.records = items[:]
	o := batch_options(&b, op)
	o.json, o.progress = true, .Jsonl
	authenticate(&b.s)
	config := batch_bytes(&b, storage.CONFIG_FILE)
	failure := Allocation_Failure{inner = b.s.host.backing if vault_allocations else b.s.a, at = at}
	a := mem.Allocator{fail_allocation, &failure}
	backing := b.s.host.backing
	if vault_allocations do b.s.host.backing = a
	context.allocator = b.s.a if vault_allocations else a
	err := run.sync_direction(&b.s.host, o)
	fault.destroy(&err)
	context.allocator = b.s.a
	b.s.host.backing = backing
	lock: storage.Lock
	defer storage.release_lock(&lock)
	if !no_error(t, storage.acquire_mutation_lock(&b.other, batch_dir(&b), &lock, b.s.a)) do return false
	testing.expect(t, slice.equal(config, batch_bytes(&b, storage.CONFIG_FILE)))
	testing.expect_value(t, b.config_writes, 0)
	s: run.Snapshot
	defer run.close_snapshot(&s)
	if !no_error(t, engine.load_disk(&b.other, batch_dir(&b), &s, backing)) do return false
	present := int(engine.KEYS[1] in s.data.shared) + int(engine.KEYS[2] in s.data.shared)
	testing.expect(t, present == 0 || (present == 2 && op == .Pull))
	if present == 2 {
		testing.expect_value(t, s.data.shared[engine.KEYS[1]], engine.VALUES[2])
		testing.expect_value(t, s.data.shared[engine.KEYS[2]], engine.VALUES[3])
	}
	return failure.failed
}
