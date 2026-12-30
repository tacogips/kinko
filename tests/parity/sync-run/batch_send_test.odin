#+test
package parity_sync_run

import "core:fmt"
import "core:io"
import "core:mem"
import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "../../../src/bws"
import "../../../src/fault"
import "../../../src/provider"
import "../../../src/secret"
import "../../../src/storage"
import sync "../../../src/sync"
import "../../../src/sync/model"
import "../../../src/sync/run"
import "../../../src/vault"
import fake "../../fixture/fake_bws"
import engine "../../fixture/sync_engine"

Batch_Edit :: enum {
	None, Unselected, Changed, Removed, Added, Map, Revoked, Revoked_And_Changed, Password,
	Missing_Vault, Broken_Vault, Live_Lock, Dead_Lock, Broken_Permission, Configured, Stored, Raw_Private,
}

Batch_Run :: struct {
	s: Test_Run,
	x: engine.Exchange_Fixture,
	rows: [2]provider.Descriptor,
	t: ^testing.T,
	edit: Batch_Edit,
	other: storage.System,
	held: storage.Lock,
	password: string,
	command_before, command_after: []byte,
	writes, config_writes, pauses, lock_attempts: int,
	reopen_lock_error: storage.Os_Code,
	play: storage.Step,
	fail_save, replaced: bool,
	rotate_before_lock: bool,
	output_failure, event_failure: Output_Failure,
	private_text: string,
	send_values: [3]string,
	injected: bool,
}

Output_Failure :: struct { stream: io.Stream, needle: string }

batch_begin :: proc(t: ^testing.T, b: ^Batch_Run, values: [3]int) -> bool {
	b.t, b.other, b.password = t, storage.system(), engine.PASSWORD
	if !setup(t, &b.s) || !put_local(t, &b.s, values) do return false
	b.x.data = b
	b.x.during = batch_during
	b.rows = {bws.DESCRIPTOR, engine.exchange_descriptor(&b.x)}
	b.s.host.providers, b.s.host.runner.data = b.rows[:], &b.x
	b.s.sys.data, b.s.sys.pause, b.s.sys.fault = b, batch_pause, batch_observe
	b.s.sys.process_state = batch_process_state
	b.other.process_state = batch_process_state
	return true
}

batch_dir :: proc(b: ^Batch_Run) -> string { return b.s.bench.rt.opts.data_dir }
batch_out :: proc(b: ^Batch_Run) -> string { return strings.to_string(b.s.bench.stdout) }
batch_err :: proc(b: ^Batch_Run) -> string { return strings.to_string(b.s.bench.stderr) }

batch_options :: proc(b: ^Batch_Run, op: model.Operation) -> run.Direction_Options {
	return {
		common = {provider = engine.EXCHANGE_NAME, args = engine.TRACE_ARGS[:], selector = b.s.selector},
		operation = op, progress = .None,
	}
}

batch_call :: proc(b: ^Batch_Run, o: run.Direction_Options, password := engine.PASSWORD) -> fault.Error {
	authenticate(&b.s, password)
	context.allocator = b.s.a
	// Restore the default captured streams unless a specific write is scripted to fail.
	stdout, stderr := b.s.bench.rt.stdout, b.s.bench.rt.stderr
	defer b.s.bench.rt.stdout, b.s.bench.rt.stderr = stdout, stderr
	if b.output_failure.needle != "" {
		b.output_failure.stream = stdout.stream
		b.s.bench.rt.stdout.stream = {batch_write, &b.output_failure}
	}
	if b.event_failure.needle != "" {
		b.event_failure.stream = stderr.stream
		b.s.bench.rt.stderr.stream = {batch_write, &b.event_failure}
	}
	b.command_before = batch_bytes(b, storage.CONFIG_FILE)
	err := run.sync_direction(&b.s.host, o)
	storage.release_lock(&b.held)
	b.command_after = batch_bytes(b, storage.CONFIG_FILE)
	testing.expect_value(b.t, b.config_writes, 0)
	for secret_text in ([?]string{engine.PASSWORD, engine.VALUES[1], engine.VALUES[2], engine.VALUES[3]}) {
		testing.expect(b.t, !strings.contains(batch_out(b), secret_text) && !strings.contains(batch_err(b), secret_text))
		testing.expect(b.t, !strings.contains(err.text, secret_text) && !strings.contains(err.cause, secret_text))
	}
	if b.edit not_in (bit_set[Batch_Edit; u32]{.Map, .Revoked, .Revoked_And_Changed, .Broken_Permission, .Configured, .Stored, .Raw_Private}) {
		testing.expect(b.t, slice.equal(b.command_before, b.command_after))
	}
	lock: storage.Lock
	defer storage.release_lock(&lock)
	no_error(b.t, storage.acquire_mutation_lock(&b.other, batch_dir(b), &lock, b.s.a))
	return err
}

batch_bytes :: proc(b: ^Batch_Run, file: string) -> []byte {
	path, ae := storage.vault_path(batch_dir(b), file, b.s.a)
	if !testing.expect(b.t, ae == nil) do return nil
	bytes, err := storage.read_file(&b.other, path, b.s.a)
	if !no_error(b.t, err) do return nil
	return bytes
}

batch_process_state :: proc(_: rawptr, pid: i64) -> storage.Process_State {
	return .Gone if pid == engine.TRACE_DEAD_PID else .Running
}

batch_pause :: proc(data: rawptr, ns: i64) {
	b := cast(^Batch_Run)data
	if ns == 100_000_000 do b.pauses += 1
}

batch_observe :: proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
	b := cast(^Batch_Run)data
	if step == .Create && strings.has_suffix(path, storage.MUTATION_LOCK) {
		b.lock_attempts += 1
		if b.lock_attempts > 1 && b.reopen_lock_error != 0 do return b.reopen_lock_error
		if b.rotate_before_lock {
			b.rotate_before_lock = false
			b.edit = .Password
			if !no_error(b.t, batch_edit_now(b)) do return 5
			b.edit = .None
		}
	}
	if step == .Rename && strings.has_suffix(path, storage.CONFIG_FILE) do b.config_writes += 1
	if step == .Rename && strings.has_suffix(path, storage.VAULT_FILE) {
		b.writes += 1
		if b.fail_save && b.play == .Rename { b.injected = true; return 5 }
		b.replaced = true
	}
	if b.replaced && b.fail_save && b.play == step && !b.injected {
		b.injected = true
		return 5
	}
	return 0
}

batch_write :: proc(data: rawptr, mode: io.Stream_Mode, bytes: []byte, _: i64, _: io.Seek_From) -> (i64, io.Error) {
	w := cast(^Output_Failure)data
	if mode == .Query do return i64(io.Stream_Mode_Set{.Query, .Write}), nil
	if mode != .Write do return 0, .Unsupported
	if strings.contains(string(bytes), w.needle) do return 0, .Unexpected_EOF
	n, err := io.write(w.stream, bytes)
	return i64(n), err
}

batch_during :: proc(data: rawptr) -> fault.Error {
	b := cast(^Batch_Run)data
	#partial switch b.edit {
	case .None: return {}
	case .Live_Lock:
		return storage.acquire_mutation_lock(&b.other, batch_dir(b), &b.held, b.s.a)
	case .Dead_Lock:
		path, ae := storage.vault_path(batch_dir(b), storage.MUTATION_LOCK, b.s.a)
		if ae != nil do return fault.out_of_memory()
		return engine.leave_exchange_lock(&b.other, path, b.s.a)
	case:
		return batch_edit_now(b)
	}
}

batch_edit_now :: proc(b: ^Batch_Run) -> fault.Error {
	return engine.edit_exchange_disk(&b.other, batch_dir(b), b.password, b.s.host.backing, b, batch_edit_disk)
}

batch_edit_disk :: proc(data: rawptr, sys: ^storage.System, dir: string, s: ^run.Snapshot, a: mem.Allocator) -> fault.Error {
	b := cast(^Batch_Run)data
	switch b.edit {
	case .Unselected, .Changed, .Removed, .Added, .Revoked_And_Changed:
		entry, value := 0, 2
		#partial switch b.edit {
		case .Unselected: entry = 2
		case .Removed: value = 0
		case .Added: entry, value = 1, 3
		}
		if err := engine.set_local(&s.data, entry, value); err.kind != .None do return err
		_, err := vault.save_vault(sys, dir, &s.dek, &s.data, a)
		if err.kind != .None || b.edit != .Revoked_And_Changed do return err
		return engine.exchange_permission(sys, dir, s, false, a)
	case .Map:
		return engine.exchange_set_config(sys, dir, s, sync.PATH_MAP_KEY, `[{"anchor":"new","root":"/new"}]`, a)
	case .Revoked:
		return engine.exchange_permission(sys, dir, s, false, a)
	case .Password:
		err := engine.exchange_password(sys, dir, s, engine.TRACE_PASSWORDS[1], a)
		if err.kind == .None do b.password = engine.TRACE_PASSWORDS[1]
		return err
	case .Missing_Vault, .Broken_Vault:
		path, ae := storage.vault_path(dir, storage.VAULT_FILE, b.s.a)
		if ae != nil do return fault.out_of_memory()
		if b.edit == .Missing_Vault do return storage.remove_file(sys, path, a)
		if err := os.write_entire_file(path, transmute([]byte)string("garbage")); err != nil {
			return fault.fixed(1, "fixture could not corrupt the vault")
		}
		return {}
	case .Broken_Permission:
		return engine.exchange_set_config(sys, dir, s, engine.PERMISSION_KEY, "garbage", a)
	case .Configured:
		return engine.exchange_set_config(sys, dir, s, engine.CONFIGURED_KEY, "yes", a)
	case .Stored:
		return engine.exchange_set_config(sys, dir, s, "sync.provider", engine.EXCHANGE_NAME, a)
	case .Raw_Private:
		return engine.exchange_set_config(sys, dir, s, engine.PERMISSION_KEY, b.private_text, a)
	case .None, .Live_Lock, .Dead_Lock:
		return fault.fixed(1, "unexpected fixture edit")
	}
	return fault.fixed(1, "unexpected fixture edit")
}

batch_status :: proc(t: ^testing.T, err: fault.Error, code: int, text := "") {
	f := err
	defer fault.destroy(&f)
	testing.expectf(t, fault.exit_status(err) == code, "wanted exit %d, got %d: %s (%s)", code, err.code, err.text, err.cause)
	if text != "" do testing.expect_value(t, err.text, text)
}

batch_selected :: proc(b: ^Batch_Run, keys: []string) -> sync.Selector {
	s, err := sync.make_selector({include_keys = keys}, b.s.a)
	no_error(b.t, err)
	return s
}

@(test)
TestBatchSendPreviewAndRelease :: proc(t: ^testing.T) {
	for mapped in ([2]bool{false, true}) {
		b: Batch_Run
		defer teardown(&b.s)
		if !batch_begin(t, &b, {1, 0, 0}) do return
		s: run.Snapshot
		defer run.close_snapshot(&s)
		if !no_error(t, engine.load_disk(&b.other, batch_dir(&b), &s, b.s.host.backing)) do return
		if !testing.expect(t, vault.put_secret(&s.data, {profile = "p", path = "/fixture/path"}, "PATH_KEY", engine.VALUES[2]) == nil) ||
		   !testing.expect(t, vault.put_secret(&s.data, {shared = true}, sync.RESERVED_KEY, engine.VALUES[3]) == nil) {
			return
		}
		_, save_err := vault.save_vault(&b.other, batch_dir(&b), &s.dek, &s.data, b.s.host.backing)
		if !no_error(t, save_err) do return
		run.close_snapshot(&s)
		b.x.checking = verify_path_preflight
		b.x.released = verify_path_items
		o := batch_options(&b, .Push)
		o.json = mapped
		if mapped do o.path_maps = {{"root", "/fixture"}}
		batch_status(t, batch_call(&b, o), 0)
		testing.expect_value(t, b.x.check_calls, 1)
		testing.expect_value(t, b.x.commit_calls, 1)
		testing.expect(t, !strings.contains(batch_out(&b), sync.RESERVED_KEY))
		testing.expect(t, strings.contains(batch_out(&b), "PATH_KEY") && strings.contains(batch_out(&b), engine.KEYS[0]))
		testing.expect(t, strings.has_suffix(batch_out(&b), "{\"delivered\":true}\n" if mapped else "delivered=true\n"))
		testing.expect_value(t, b.writes, 0)
	}
}

verify_path_preflight :: proc(data: rawptr, items: []provider.Mutation) -> fault.Error {
	b := cast(^Batch_Run)data
	testing.expect_value(b.t, batch_out(b), "")
	testing.expect_value(b.t, b.x.send_calls, 0)
	testing.expect_value(b.t, len(items), 2)
	for item in items do testing.expect(b.t, item.identity.key != sync.RESERVED_KEY)
	return {}
}

verify_path_items :: proc(data: rawptr, items: []provider.Mutation) -> fault.Error {
	b := cast(^Batch_Run)data
	if !testing.expect_value(b.t, len(items), 2) do return fault.fixed(1, "unexpected fixture send count")
	for item in items {
		if item.identity.key == "PATH_KEY" {
			testing.expect_value(b.t, item.identity.profile, "p")
			path := "logical:root/path" if strings.contains(batch_out(b), "{\"entries\"") else "local:/fixture/path"
			testing.expect_value(b.t, item.identity.path, path)
			testing.expect_value(b.t, item.value, engine.VALUES[2])
		} else {
			testing.expect_value(b.t, item, engine.exchange_record(0, 1))
		}
		testing.expect(b.t, item.name == "" && item.metadata == "" && item.id == "")
	}
	return {}
}

@(test)
TestBatchSendBorrowsExactValuesFromFreshPlan :: proc(t: ^testing.T) {
	for changed in ([?]bool{false, true}) {
		b: Batch_Run
		defer teardown(&b.s)
		if !batch_begin(t, &b, {}) do return
		large, ae := strings.repeat("Mix01234", 128 * 1024, b.s.a)
		if !testing.expect(t, ae == nil) do return
		b.send_values = {"", "x", large}
		s: run.Snapshot
		defer run.close_snapshot(&s)
		if !no_error(t, engine.load_disk(&b.other, batch_dir(&b), &s, b.s.host.backing)) do return
		for key, i in engine.KEYS {
			if !testing.expect(t, vault.put_secret(&s.data, {shared = true}, key, b.send_values[i]) == nil) do return
		}
		_, err := vault.save_vault(&b.other, batch_dir(&b), &s.dek, &s.data, b.s.host.backing)
		if !no_error(t, err) do return
		run.close_snapshot(&s)
		b.x.checking, b.x.released = verify_exact_values, verify_exact_values
		if changed do b.edit = .Changed
		err = batch_call(&b, batch_options(&b, .Push))
		if changed {
			batch_status(t, err, 11, "The selected secrets changed while waiting. Nothing was sent.")
			testing.expect_value(t, b.x.last_check, provider.Vault_Check.Changed)
		} else {
			batch_status(t, err, 0)
			testing.expect_value(t, b.x.last_check, provider.Vault_Check.Same)
		}
		testing.expect_value(t, b.x.check_calls, 1)
		testing.expect_value(t, b.x.commit_calls, 1)
		testing.expect_value(t, b.writes, 0)
	}
}

verify_exact_values :: proc(data: rawptr, items: []provider.Mutation) -> fault.Error {
	b := cast(^Batch_Run)data
	if !testing.expect_value(b.t, len(items), len(engine.KEYS)) do return fault.fixed(1, "unexpected send count")
	for key, index in engine.KEYS {
		found := 0
		for item in items {
			if item.identity.key != key do continue
			found += 1
			expected := engine.exchange_record(index, 0)
			expected.value = b.send_values[index]
			// Avoid printing value bytes on a failed expectation.
			testing.expectf(b.t, item == expected, "incorrect mutation for %s", key)
		}
		testing.expect_value(b.t, found, 1)
	}
	return {}
}

@(test)
TestBatchSendChecksAndPreviewErrors :: proc(t: ^testing.T) {
	for scenario in 0..<6 {
		b: Batch_Run
		defer teardown(&b.s)
		if !batch_begin(t, &b, {1, 0, 0}) do return
		o := batch_options(&b, .Push)
		code := 0
		text := ""
		switch scenario {
		case 0: o.dry_run = true
		case 1: o.selector = batch_selected(&b, {"NO_MATCH"}); code = 11
		case 2: b.x.check_fault = fault.fixed(11, "fixture selection too large"); code, text = 11, "fixture selection too large"
		case 3: b.output_failure.needle = "ticket="; code, text = 13, "Could not write the ticket. Nothing was sent."
		case 4: b.output_failure.needle = "entries="; code, text = 13, "Could not write completion sync preview."
		case 5:
			o.path_maps = {{"INVALID", "/fixture"}}
			code, text = 1, `path map anchor "INVALID" is invalid: anchor must start with a lowercase ASCII letter`
		}
		batch_status(t, batch_call(&b, o), code, text)
		testing.expect_value(t, b.x.send_calls, int(scenario == 3))
		testing.expect_value(t, b.x.commit_calls, 0)
		testing.expect(t, !strings.contains(batch_out(&b), "ticket="))
		if scenario == 0 do testing.expect(t, strings.contains(batch_out(&b), "entries=1\n"))
	}
}

@(test)
TestBatchSendOfferOutlivesProviderScratch :: proc(t: ^testing.T) {
	for scenario in 0..<3 {
		b: Batch_Run
		defer teardown(&b.s)
		if !batch_begin(t, &b, {1, 0, 0}) do return
		b.x.inviting, b.x.sending = invite_with_scratch, commit_with_scratch
		code, text := 0, ""
		switch scenario {
		case 1:
			b.output_failure.needle = "ticket="
			code, text = 13, "Could not write the ticket. Nothing was sent."
		case 2:
			b.edit = .Missing_Vault
			code, text = 13, "The vault could not be read again. Nothing was sent."
		}
		err := batch_call(&b, batch_options(&b, .Push))
		if code != 0 {
			testing.expect(t, err.allocator == b.s.a)
			testing.expect(t, err.cause != "")
		}
		batch_status(t, err, code, text)
		testing.expect_value(t, b.x.approve_calls, int(scenario == 0))
		testing.expect_value(t, strings.contains(batch_out(&b), "delivered=true"), code == 0)
	}
}

invite_with_scratch :: proc(data: rawptr, offer: ^provider.Offer) -> fault.Error {
	b := cast(^Batch_Run)data
	scratch: virtual.Arena
	if virtual.arena_init_growing(&scratch) != nil do return fault.out_of_memory()
	defer virtual.arena_destroy(&scratch)
	context.allocator = virtual.arena_allocator(&scratch)
	err := offer.invite(offer.data, engine.TICKET)
	if err.kind != .None do testing.expect(b.t, err.allocator == b.s.a)
	return err
}

commit_with_scratch :: proc(data: rawptr, offer: ^provider.Offer, _: mem.Allocator) -> provider.Fault {
	b := cast(^Batch_Run)data
	items: []provider.Mutation
	status: provider.Vault_Check
	err: fault.Error
	{
		scratch: virtual.Arena
		if virtual.arena_init_growing(&scratch) != nil do return {fault.out_of_memory(), .Rejected, 0}
		defer virtual.arena_destroy(&scratch)
		context.allocator = virtual.arena_allocator(&scratch)
		status, err = offer.commit(offer.data, {b, approve_with_scratch}, &items)
		if err.kind != .None do testing.expect(b.t, err.allocator == b.s.a)
	}
	if err.kind != .None {
		testing.expect_value(b.t, status, provider.Vault_Check.Failed)
		testing.expect_value(b.t, len(items), 0)
		return {err, .Rejected, 0}
	}
	testing.expect_value(b.t, status, provider.Vault_Check.Same)
	if testing.expect_value(b.t, len(items), 1) do testing.expect_value(b.t, items[0], engine.exchange_record(0, 1))
	offer.done(offer.data)
	return {}
}

approve_with_scratch :: proc(data: rawptr, view: provider.Private) -> (bool, fault.Error) {
	b := cast(^Batch_Run)data
	testing.expect(b.t, context.allocator != b.s.a)
	return engine.approve_exchange(&b.x, view)
}

@(test)
TestBatchSendRechecksTheVaultAndApproval :: proc(t: ^testing.T) {
	cases := [?]struct { edit: Batch_Edit, code: int, text: string }{
		{.Unselected, 0, ""}, {.Changed, 11, "The selected secrets changed while waiting. Nothing was sent."},
		{.Removed, 11, "The selected secrets changed while waiting. Nothing was sent."},
		{.Added, 11, "The selected secrets changed while waiting. Nothing was sent."},
		{.Map, 11, "The selected secrets changed while waiting. Nothing was sent."},
		{.Revoked, 11, engine.REVOKED}, {.Revoked_And_Changed, 11, engine.REVOKED},
		{.Password, 10, "The vault password or identity changed while waiting. Nothing was sent."},
		{.Missing_Vault, 13, "The vault could not be read again. Nothing was sent."},
		{.Broken_Vault, 14, "The vault could not be read again. Nothing was sent."},
		{.Live_Lock, 12, "The vault is busy. Nothing was sent."}, {.Dead_Lock, 0, ""},
		{.Broken_Permission, 14, ""},
	}
	for row in cases {
		b: Batch_Run
		defer teardown(&b.s)
		if !batch_begin(t, &b, {1, 0, 1}) do return
		b.edit = row.edit
		o := batch_options(&b, .Push)
		o.selector = batch_selected(&b, engine.KEYS[:2])
		batch_status(t, batch_call(&b, o), row.code, row.text)
		testing.expect_value(t, b.x.commit_calls, 1)
		testing.expect_value(t, b.x.last_check == .Same, row.code == 0)
		testing.expect_value(t, strings.contains(batch_out(&b), "delivered=true"), row.code == 0)
		testing.expect_value(t, b.pauses, 50 if row.edit == .Live_Lock else 0)
		if row.edit == .Password {
			b.edit = .None
			batch_status(t, batch_call(&b, o, b.password), 0)
		}
	}
}

@(test)
TestBatchSendApprovalOutOfMemoryAndPrivateReads :: proc(t: ^testing.T) {
	b: Batch_Run
	defer teardown(&b.s)
	if !batch_begin(t, &b, {1, 0, 0}) do return
	o := batch_options(&b, .Push)
	b.x.approve_fault = fault.out_of_memory()
	batch_status(t, batch_call(&b, o), 1, "out of memory")
	testing.expect_value(t, b.x.last_check, provider.Vault_Check.Failed)
	b.x.approve_fault = {}
	b.x.sending = check_private_send
	for value, i in ([?]string{"", "", " ", "garbage"}) {
		b.edit = .None if i == 0 else .Raw_Private
		b.private_text = value
		batch_status(t, batch_call(&b, o), 0)
	}
}

check_private_send :: proc(data: rawptr, offer: ^provider.Offer, _: mem.Allocator) -> provider.Fault {
	b := cast(^Batch_Run)data
	items: []provider.Mutation
	status, err := offer.commit(offer.data, {b, check_private}, &items)
	if err.kind != .None do return {err, .Rejected, 0}
	testing.expect_value(b.t, status, provider.Vault_Check.Same)
	offer.done(offer.data)
	return {}
}

check_private :: proc(data: rawptr, view: provider.Private) -> (bool, fault.Error) {
	b := cast(^Batch_Run)data
	value: secret.Secret
	secret.init(&value, b.s.host.backing)
	defer secret.destroy(&value)
	err := view.read(view.data, engine.PERMISSION_KEY, &value)
	defer fault.destroy(&err)
	testing.expect_value(b.t, secret.view(&value), "")
	if b.private_text == "" {
		testing.expect_value(b.t, err.kind, fault.Kind.None)
	} else {
		dek: vault.Dek
		expected := vault.open_value(&dek, engine.PERMISSION_KEY, b.private_text, &value)
		defer fault.destroy(&expected)
		testing.expect_value(b.t, err.kind, expected.kind)
		testing.expect_value(b.t, err.text, expected.text)
	}
	return true, {}
}

@(test)
TestBatchSendKeepsLockAndRejectsSecondCommit :: proc(t: ^testing.T) {
	b: Batch_Run
	defer teardown(&b.s)
	if !batch_begin(t, &b, {1, 0, 0}) do return
	b.x.sending = check_repeated_commit
	batch_status(t, batch_call(&b, batch_options(&b, .Push)), 0)
	testing.expect_value(t, b.pauses, 0)
}

check_repeated_commit :: proc(data: rawptr, offer: ^provider.Offer, _: mem.Allocator) -> provider.Fault {
	b := cast(^Batch_Run)data
	items: []provider.Mutation
	status, err := offer.commit(offer.data, {&b.x, engine.approve_exchange}, &items)
	if err.kind != .None do return {err, .Rejected, 0}
	testing.expect_value(b.t, status, provider.Vault_Check.Same)
	lock: storage.Lock
	busy := storage.acquire_mutation_lock(&b.other, batch_dir(b), &lock, b.s.a)
	testing.expect_value(b.t, busy.kind, fault.Kind.Lock_Conflict)
	fault.destroy(&busy)
	storage.release_lock(&lock)
	for after in ([2]bool{false, true}) {
		if after {
			offer.done(offer.data)
			offer.done(offer.data)
			items = nil
			no_error(b.t, storage.acquire_mutation_lock(&b.other, batch_dir(b), &lock, b.s.a))
			storage.release_lock(&lock)
		}
		n := b.lock_attempts
		again, second_err := offer.commit(offer.data, {&b.x, engine.approve_exchange}, &items)
		testing.expect_value(b.t, again, provider.Vault_Check.Failed)
		batch_status(b.t, second_err, 16, "This send was already used.")
		testing.expect_value(b.t, b.lock_attempts, n)
		if !after && testing.expect_value(b.t, len(items), 1) do testing.expect_value(b.t, items[0], engine.exchange_record(0, 1))
	}
	return {}
}

@(test)
TestBatchSendSettlesProviderReports :: proc(t: ^testing.T) {
	for spent in ([2]bool{false, true}) {
		for class in provider.Class {
			b: Batch_Run
			defer teardown(&b.s)
			if !batch_begin(t, &b, {1, 0, 0}) do return
			b.x.no_done = true
			b.x.send_fault.class = class
			if class != .None do b.x.send_fault.err = fault.fixed(71, "fixture provider report")
			if !spent do b.x.sending = report_without_commit
			expected_code := 71
			expected_text := "fixture provider report"
			unknown := provider.outcome_unknown(b.x.send_fault)
			if spent && class == .None {
				expected_code, expected_text = 0, ""
			} else if spent && !unknown {
				expected_code, expected_text = 16, "The result of the transfer is unknown. The other device may have the secrets."
			} else if !spent && (unknown || class == .None) {
				expected_code, expected_text = 16, "The transfer failed. Nothing was sent."
			}
			batch_status(t, batch_call(&b, batch_options(&b, .Push)), expected_code, expected_text)
			testing.expect_value(t, strings.contains(batch_out(&b), "delivered=true"), expected_code == 0)
			testing.expect_value(t, b.x.commit_calls, int(spent))
		}
	}
}

report_without_commit :: proc(data: rawptr, _: ^provider.Offer, _: mem.Allocator) -> provider.Fault {
	return (cast(^Batch_Run)data).x.send_fault
}

@(test)
TestBatchTransferOutputFailures :: proc(t: ^testing.T) {
	for op in ([2]model.Operation{.Push, .Pull}) {
		b: Batch_Run
		defer teardown(&b.s)
		if !batch_begin(t, &b, {1, 0, 0}) do return
		b.event_failure.needle = "transfer action= entry= status=started"
		o := batch_options(&b, op)
		o.progress = .Plain
		batch_status(t, batch_call(&b, o), 16)
		testing.expect_value(t, b.x.send_calls + b.x.receive_calls, 0)
		testing.expect(t, !strings.contains(batch_err(&b), BATCH_HINT))
	}
	for final_line in ([2]bool{false, true}) {
		b: Batch_Run
		defer teardown(&b.s)
		if !batch_begin(t, &b, {1, 0, 0}) do return
		o := batch_options(&b, .Push)
		o.progress = .Plain
		if final_line {
			b.output_failure.needle = "delivered=true"
			batch_status(t, batch_call(&b, o), 13, "The secrets were delivered, but the result could not be written.")
		} else {
			b.event_failure.needle = "transfer action= entry= status=confirmed"
			batch_status(t, batch_call(&b, o), 0)
			testing.expect(t, strings.contains(batch_out(&b), "delivered=true"))
		}
	}
}

@(test)
TestBatchProviderChoiceAndRefusedOptions :: proc(t: ^testing.T) {
	names := [run.Given]string{
		.Force = "force", .On_Conflict = "on-conflict", .Resolve = "resolve", .Delete = "delete",
		.Yes = "yes", .Resume = "resume", .Max_Retries = "max-retries", .Retry_Max_Delay = "retry-max-delay",
	}
	for op in ([2]model.Operation{.Push, .Pull}) {
		for flag in run.Given {
			if op == .Pull && flag in (bit_set[run.Given; u8]{.Force, .On_Conflict, .Resolve}) do continue
			b: Batch_Run
			defer teardown(&b.s)
			if !batch_begin(t, &b, {1, 0, 0}) do return
			o := batch_options(&b, op)
			o.given += {flag}
			want := fmt.aprintf("--%s does not apply to --provider=%s.", names[flag], engine.EXCHANGE_NAME, allocator = b.s.a)
			batch_status(t, batch_call(&b, o), 11, want)
			testing.expect_value(t, b.s.input.used, 0)
			testing.expect_value(t, b.x.open_calls, 0)
			testing.expect_value(t, batch_err(&b), "")
		}
	}
	for selection in ([2]Batch_Edit{.Configured, .Stored}) {
		b: Batch_Run
		defer teardown(&b.s)
		if !batch_begin(t, &b, {1, 0, 0}) do return
		b.edit = selection
		if !no_error(t, batch_edit_now(&b)) do return
		b.edit = .None
		o := batch_options(&b, .Push)
		o.provider = ""
		o.given = {.Force}
		batch_status(t, batch_call(&b, o), 11)
		testing.expect_value(t, batch_err(&b), "Re-enter password: ")
		o.args = nil // Leaf validation precedes the refused direction option.
		batch_status(t, batch_call(&b, o), 11, "The fixture send needs --to.")
		testing.expect_value(t, batch_err(&b), "Re-enter password: ")
		o = batch_options(&b, .Push)
		o.provider, o.dry_run = "", true
		batch_status(t, batch_call(&b, o), 0)
		testing.expect_value(t, strings.contains(batch_err(&b), "the only one configured."), selection == .Configured)
		testing.expect_value(t, b.x.open_calls, 1)
	}
}

@(test)
TestBatchDescriptorRejectsMaintenanceAndKeepsStoreChoice :: proc(t: ^testing.T) {
	b: Batch_Run
	defer teardown(&b.s)
	if !batch_begin(t, &b, {1, 0, 0}) do return
	d := &b.rows[1]
	testing.expect_value(t, d.leaves, provider.Leaves{.Push, .Pull})
	testing.expect(t, d.exchange && d.state_key == "" && d.format.open_state == nil && d.format.forget == nil && !d.format.has_metadata)
	checks := [?]struct { proc_: proc(h: ^run.Host, name: string) -> fault.Error, text: string }{
		{proc(h: ^run.Host, name: string) -> fault.Error { return run.sync_bootstrap(h, {common = {provider = name}}) }, "Bootstrap requires --provider=bws."},
		{proc(h: ^run.Host, name: string) -> fault.Error { return run.sync_status(h, {common = {provider = name}}) }, "Online status requires --provider=bws."},
		{proc(h: ^run.Host, name: string) -> fault.Error { return run.sync_reset(h, {common = {provider = name}}) }, "Reset supports only --provider=bws."},
		{proc(h: ^run.Host, name: string) -> fault.Error { return run.sync_reconcile(h, {common = {provider = name}}) }, "Reconcile requires --provider=bws."},
		{proc(h: ^run.Host, name: string) -> fault.Error { return run.sync_prune(h, {common = {provider = name}}) }, "Prune requires --provider=bws."},
	}
	context.allocator = b.s.a
	for check in checks do batch_status(t, check.proc_(&b.s.host, d.name), 11, check.text)
	o := batch_options(&b, .Push)
	o.args, o.provider = nil, ""
	batch_status(t, batch_call(&b, o), 11, "No sync provider selected. Use --provider or set sync.provider; choices: bws, fixture-transfer.")
	b.edit = .Configured
	if !no_error(t, batch_edit_now(&b)) do return
	b.edit = .None
	paths, paths_err := fake.fake_bws_paths(b.s.bench.root, b.s.a)
	defer fake.destroy_paths(&paths, b.s.a)
	if !no_error(t, paths_err) || !bind_fake(t, &b.s, paths.remote) do return
	o.args, o.dry_run = LEGACY_ARGS[:], true
	batch_status(t, batch_call(&b, o), 11, "No sync provider selected. Use --provider or set sync.provider; choices: bws, fixture-transfer.")
	testing.expect_value(t, b.x.open_calls, 0)
	b.rows[1].configured = proc(_: ^provider.Settings) -> bool { panic("unexpected provider configuration check") }
	o.provider = "bws"
	original := batch_call(&b, o)
	defer fault.destroy(&original)
	testing.expect_value(t, original.kind, fault.Kind.None)
	out, oe := strings.clone(batch_out(&b), b.s.a)
	stderr, se := strings.clone(batch_err(&b), b.s.a)
	if !testing.expect(t, oe == nil && se == nil) do return
	calls, call_err := storage.read_file(&b.other, paths.call_log, b.s.a)
	if !no_error(t, call_err) do return
	if !no_error(t, storage.remove_file(&b.other, paths.call_log, b.s.a)) do return
	vault_bytes := batch_bytes(&b, storage.VAULT_FILE)
	b.s.host.providers = b.rows[:1]
	single := batch_call(&b, o)
	defer fault.destroy(&single)
	testing.expect_value(t, single.text, original.text)
	testing.expect_value(t, single.code, original.code)
	testing.expect_value(t, batch_out(&b), out)
	testing.expect_value(t, batch_err(&b), stderr)
	testing.expect_value(t, b.x.open_calls, 0)
	testing.expect(t, slice.equal(vault_bytes, batch_bytes(&b, storage.VAULT_FILE)))
	one_calls, one_err := storage.read_file(&b.other, paths.call_log, b.s.a)
	if !no_error(t, one_err) do return
	testing.expect_value(t, string(calls), string(one_calls))

}

@(test)
TestBatchRejectsPasswordRotationBetweenLoginAndLock :: proc(t: ^testing.T) {
	for op in ([2]model.Operation{.Push, .Pull}) {
		b: Batch_Run
		defer teardown(&b.s)
		if !batch_begin(t, &b, {1, 0, 0}) do return
		b.rotate_before_lock = true
		opts := batch_options(&b, op)
		batch_status(t, batch_call(&b, opts), 10, "The vault password or identity changed while opening. Try again.")
		testing.expect_value(t, b.x.open_calls, 0)
		testing.expect_value(t, b.x.send_calls + b.x.receive_calls, 0)
		testing.expect_value(t, b.password, engine.TRACE_PASSWORDS[1])
	}
}

@(test)
TestBatchExchangeUsesReadOnlyContract :: proc(t: ^testing.T) {
	x: engine.Exchange_Fixture
	desc := engine.exchange_descriptor(&x)
	settings := provider.Settings{backing = context.allocator, runner = {data = &x}, leaf = .Pull}
	p, problem := desc.open(&settings, .Transfer, context.allocator)
	if !no_error(t, problem.err) do return
	testing.expect_value(t, p.capabilities, provider.Capabilities{.Read})
	testing.expect_value(t, p.transfer_policy, provider.Transfer_Policy{})
	testing.expect_value(t, p.state_key, "")
	testing.expect(t, p.list == nil && p.reread == nil && p.create == nil && p.update == nil && p.remove == nil)
	testing.expect(t, p.exchange.check != nil && p.exchange.send != nil && p.exchange.receive != nil)
	testing.expect(t, !desc.format.has_metadata && desc.format.open_state == nil && desc.format.read_state == nil &&
		desc.format.write_state == nil && desc.format.forget == nil)
}
