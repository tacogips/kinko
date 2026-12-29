package sync_engine

import "core:encoding/json"
import "core:mem"
import "core:strings"
import "../../../src/fault"
import "../../../src/gostd"
import "../../../src/provider"
import "../../../src/secret"
import "../../../src/storage"
import "../../../src/sync/model"
import "../../../src/sync/run"
import "../../../src/vault"
import peer "../sync_plan"

EXCHANGE_NAME :: "fixture-transfer"
PERMISSION_KEY :: "sync.fixture-transfer.permission"
CONFIGURED_KEY :: "sync.fixture-transfer.enabled"
@(private)
EXCHANGE_FLAGS := [1]string{"to"}
TICKET :: "fixture-ticket"
REVOKED :: "The fixture receiver is no longer allowed."

Exchange_Fixture :: struct {
	format: model.Format,
	backing: mem.Allocator,
	data: rawptr,
	during: proc(data: rawptr) -> fault.Error,
	send_started: proc(data: rawptr),
	checking: proc(data: rawptr, items: []provider.Mutation) -> fault.Error,
	inviting: proc(data: rawptr, o: ^provider.Offer) -> fault.Error,
	sending: proc(data: rawptr, o: ^provider.Offer, a: mem.Allocator) -> provider.Fault,
	receiving: proc(data: rawptr) -> provider.Fault,
	received: proc(data: rawptr),
	released: proc(data: rawptr, items: []provider.Mutation) -> fault.Error,
	approve_fault, check_fault: fault.Error,
	send_fault, receive_fault: provider.Fault,
	records: []provider.Mutation,
	open_calls, check_calls, send_calls, receive_calls, commit_calls, approve_calls: int,
	last_check: provider.Vault_Check,
	no_done: bool,
}

// The fixture belongs to the caller. All callbacks and records last for one command.
exchange_descriptor :: proc(x: ^Exchange_Fixture) -> provider.Descriptor {
	x.format = peer.PEER_FORMAT
	x.format.open_state, x.format.read_state, x.format.write_state, x.format.forget = nil, nil, nil, nil
	return {
		name = EXCHANGE_NAME, label = EXCHANGE_NAME, config_prefix = "sync.fixture-transfer.",
		leaves = {.Push, .Pull}, flags = EXCHANGE_FLAGS[:], configured = exchange_configured,
		open = exchange_open, format = &x.format, exchange = true, check_leaf = exchange_leaf,
	}
}

@(private)
exchange_configured :: proc(s: ^provider.Settings) -> bool {
	return s.config[CONFIGURED_KEY] != ""
}

@(private)
exchange_leaf :: proc(leaf: provider.Leaf, args: []provider.Option, _: mem.Allocator) -> fault.Error {
	if leaf != .Push do return {}
	for arg in args {
		if arg.changed && arg.name == "to" && arg.value != "" do return {}
	}
	return fault.fixed(11, "The fixture send needs --to.")
}

@(private)
exchange_open :: proc(s: ^provider.Settings, purpose: provider.Purpose, _: mem.Allocator) -> (provider.Provider, provider.Fault) {
	x := cast(^Exchange_Fixture)s.runner.data
	if x == nil || purpose != .Transfer || s.leaf not_in (provider.Leaves{.Push, .Pull}) {
		return {}, {err = fault.fixed(1, "invalid fixture exchange settings"), class = .Rejected}
	}
	x.backing = s.backing
	x.open_calls += 1
	return {
		data = x, capabilities = {.Read}, boundary = {identity = PROVIDER_ID},
		exchange = {exchange_check, exchange_send, exchange_receive},
	}, {}
}

@(private)
exchange_check :: proc(data: rawptr, items: []provider.Mutation) -> fault.Error {
	x := cast(^Exchange_Fixture)data
	x.check_calls += 1
	if x.checking != nil do return x.checking(x.data, items)
	return x.check_fault
}

approve_exchange :: proc(data: rawptr, view: provider.Private) -> (bool, fault.Error) {
	x := cast(^Exchange_Fixture)data
	x.approve_calls += 1
	if x.approve_fault.kind != .None do return false, x.approve_fault
	value: secret.Secret
	secret.init(&value, x.backing)
	defer secret.destroy(&value)
	err := view.read(view.data, PERMISSION_KEY, &value)
	if err.kind != .None {
		if err.kind == .Out_Of_Memory do return false, err
		return false, fault.recode(err, 14)
	}
	return secret.view(&value) != "deny", {}
}

@(private)
exchange_send :: proc(data: rawptr, o: ^provider.Offer, a: mem.Allocator) -> provider.Fault {
	x := cast(^Exchange_Fixture)data
	x.send_calls += 1
	if x.send_started != nil do x.send_started(x.data)
	invitation := x.inviting(x.data, o) if x.inviting != nil else o.invite(o.data, TICKET)
	if invitation.kind != .None do return {invitation, .Rejected, 0}
	if x.during != nil {
		if err := x.during(x.data); err.kind != .None do return {err, .Rejected, 0}
	}
	if x.sending != nil do return x.sending(x.data, o, a)
	items: []provider.Mutation
	x.commit_calls += 1
	status, err := o.commit(o.data, {x, approve_exchange}, &items)
	x.last_check = status
	if err.kind != .None do return {err, .Rejected, 0}
	if status == .Revoked do return {fault.fixed(11, REVOKED), .Rejected, 0}
	if status != .Same do return {fault.fixed(16, "fixture send refused"), .Rejected, 0}
	if x.released != nil {
		if err = x.released(x.data, items); err.kind != .None do return {err, .Bad_Response, 0}
	}
	if !x.no_done do o.done(o.data)
	return x.send_fault
}

@(private)
exchange_receive :: proc(data: rawptr, _: mem.Allocator) -> (provider.Batch, provider.Fault) {
	x := cast(^Exchange_Fixture)data
	x.receive_calls += 1
	if x.during != nil {
		if err := x.during(x.data); err.kind != .None do return {}, {err, .Rejected, 0}
	}
	if x.receiving != nil {
		if problem := x.receiving(x.data); problem.err.kind != .None do return {}, problem
	}
	if x.receive_fault.err.kind != .None do return {}, x.receive_fault
	b: provider.Batch
	secret.arena_init(&b.arena, x.backing)
	ready := false
	defer if !ready do provider.destroy_batch(&b)
	a := secret.arena_allocator(&b.arena)
	records, ae := make([]model.Record, len(x.records), a)
	if ae != nil do return {}, {fault.out_of_memory(), .Rejected, 0}
	for &r, i in records {
		item := x.records[i]
		wire, je := json.marshal(item.identity, allocator = a)
		if je != nil do return {}, {fault.out_of_memory(), .Rejected, 0}
		value, ve := strings.clone(item.value, a)
		if ve != nil do return {}, {fault.out_of_memory(), .Rejected, 0}
		r = {metadata = string(wire), value = value}
	}
	b.records = records
	ready = true
	if x.received != nil do x.received(x.data)
	return b, {}
}

exchange_record :: proc(entry, value: int) -> provider.Mutation {
	return {
		identity = {provider = PROVIDER_ID, machine = MACHINE, scope = model.SCOPE_SHARED, key = KEYS[entry]},
		value = VALUES[value],
	}
}

// The callback runs with the mutation lock and a loaded snapshot, using a
// separate System. The callback decides which file to replace.
edit_exchange_disk :: proc(sys: ^storage.System, dir, password: string, backing: mem.Allocator, data: rawptr,
	edit: proc(data: rawptr, sys: ^storage.System, dir: string, s: ^run.Snapshot, a: mem.Allocator) -> fault.Error) -> fault.Error {
	s: run.Snapshot
	defer run.close_snapshot(&s)
	if err := storage.acquire_mutation_lock(sys, dir, &s.lock, context.allocator); err.kind != .None do return err
	err: fault.Error
	s.meta, err = vault.load_meta(sys, dir, backing)
	if err.kind != .None do return err
	if err = vault.unwrap_dek(&s.meta, password, &s.dek, backing); err.kind != .None do return err
	s.data, err = vault.load_vault(sys, dir, &s.dek, backing)
	if err.kind != .None do return err
	s.config, err = vault.load_config(sys, dir, &s.dek, backing)
	if err.kind != .None do return err
	return edit(data, sys, dir, &s, backing)
}

exchange_permission :: proc(sys: ^storage.System, dir: string, s: ^run.Snapshot, allowed: bool, a: mem.Allocator) -> fault.Error {
	if allowed {
		vault.remove_config(&s.config, PERMISSION_KEY)
		_, err := vault.save_config(sys, dir, &s.dek, &s.config, a)
		return err
	}
	sealed, err := vault.seal_value(sys, &s.dek, PERMISSION_KEY, transmute([]byte)string("deny"), a)
	if err.kind != .None do return err
	defer delete(sealed, a)
	return exchange_set_config(sys, dir, s, PERMISSION_KEY, sealed, a)
}

exchange_set_config :: proc(sys: ^storage.System, dir: string, s: ^run.Snapshot, key, value: string, a: mem.Allocator) -> fault.Error {
	config := vault.Config{allocator = a}
	defer vault.destroy_config(&config)
	for k, v in s.config.values {
		if k == key do continue
		if err := vault.put_config(&config, k, v); err != nil do return fault.out_of_memory()
	}
	if err := vault.put_config(&config, key, value); err != nil do return fault.out_of_memory()
	_, err := vault.save_config(sys, dir, &s.dek, &config, a)
	return err
}

// Rewraps the same DEK so a waiting command must compare the wrapped key.
exchange_password :: proc(sys: ^storage.System, dir: string, s: ^run.Snapshot, next: string, a: mem.Allocator) -> fault.Error {
	salt: [16]byte
	if !sys.random(sys.data, salt[:]) do return fault.fixed(1, "fixture randomness failed")
	wrapped, err := vault.wrap_dek(sys, next, salt[:], s.meta.kdf, &s.dek, a)
	if err.kind != .None do return err
	defer delete(wrapped, a)
	encoded, ae := gostd.base64_encode(salt[:], a)
	if ae != nil do return fault.out_of_memory()
	defer delete(encoded, a)
	if vault.set_meta_text(&s.meta, &s.meta.salt_password_b64, encoded) != nil ||
	   vault.set_meta_text(&s.meta, &s.meta.wrapped_dek_pass_b64, wrapped) != nil {
		return fault.out_of_memory()
	}
	_, err = vault.save_meta(sys, dir, &s.meta, a)
	return err
}

// Use the production lock writer and close only the descriptor, as process exit would.
leave_exchange_lock :: proc(sys: ^storage.System, path: string, a: mem.Allocator) -> fault.Error {
	writer := sys^
	writer.process_id = proc(_: rawptr) -> i64 { return TRACE_DEAD_PID }
	attempt: storage.Lock_Attempt
	if err := storage.begin_lock_attempt(&writer, path, &attempt, 0, a); err.kind != .None do return err
	defer storage.destroy_lock_attempt(&attempt)
	for attempt.phase != .Hold && attempt.phase != .Failed do storage.lock_step(&writer, &attempt)
	if attempt.phase == .Hold do return {}
	err := attempt.err
	attempt.err = {}
	return err
}
