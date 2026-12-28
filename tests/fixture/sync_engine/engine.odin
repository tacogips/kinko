package sync_engine

import "core:mem"
import "core:strings"
import "../../../src/fault"
import "../../../src/provider"
import "../../../src/secret"
import "../../../src/sync/model"
import peer "../sync_plan"

MACHINE :: "0123456789abcdef"
PROVIDER_ID :: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
REALM :: "fixture-realm"
KEYS := [3]string{"SEVEN", "ONE", "THREE"}
VALUES := [4]string{"", "fixture-value-one", "fixture-value-two", "fixture-value-three"}
IDS := [3]string{"record-zero", "record-one", "record-two"}
REVISIONS := [4]string{"", "revision-one", "revision-two", "revision-three"}

RECORD_ATTRIBUTES := [2]model.Attribute{{"project_id", REALM}, {"organization_id", "fixture-org"}}
BOUNDARY_ATTRIBUTES := [2]model.Attribute{{"endpoint", "https://example.invalid"}, {"project_id", REALM}}

Reply :: enum { Ok, Refused, Lost, Dropped, Unusable, Wrong_Value, Wrong_ID }
Calls :: struct { list, get, create, update, remove: int }
Remote :: struct {
	format: ^model.Format,
	backing: mem.Allocator,
	ctx: model.Context,
	there, copies: [3]int,
	reply: Reply,
	calls, applied: Calls,
	read_fault: provider.Fault,
	fail_reads: int,
	changed_revision, changed_project, identified: bool,
}
STATE_KEY :: "sync.fixture.v1"

bind :: proc(p: ^Remote, f: ^model.Format, state_key: string, capabilities: provider.Capabilities, backing: mem.Allocator, policy := provider.Transfer_Policy{.Local, .Remote}) -> provider.Provider {
	p.format = f
	p.backing = backing
	p.ctx = {boundary = {identity = PROVIDER_ID}, machine = MACHINE}
	if f.has_metadata {
		p.ctx.boundary.realm = REALM
		p.ctx.boundary.attributes = BOUNDARY_ATTRIBUTES[:]
	}
	return {
		data = p, capabilities = capabilities, boundary = p.ctx.boundary, state_key = state_key,
		transfer_policy = policy,
		list = read_list, reread = read_one, create = create, update = update, remove = remove,
	}
}

identity :: proc(p: ^Remote, entry: int) -> model.Identity {
	return {provider = PROVIDER_ID, realm = p.ctx.boundary.realm, machine = p.ctx.machine, scope = model.SCOPE_SHARED, key = KEYS[entry]}
}

value_number :: proc(value: string) -> int {
	for text, i in VALUES { if text == value do return i }
	return -1
}

digest_number :: proc(value: model.Digest) -> int {
	if value == {} do return 0
	for text, i in VALUES { if i > 0 && model.sha256_hex(text) == value do return i }
	return -1
}

set_remote :: proc(p: ^Remote, entry, value: int) {
	p.there[entry] = value
	p.copies[entry] = int(value != 0)
}

@(private)
make_record :: proc(p: ^Remote, i: int, a: mem.Allocator) -> (model.Record, fault.Error) {
	id := identity(p, i)
	value := VALUES[p.there[i]]
	record: model.Record
	if p.format.has_metadata {
		name, note, err := p.format.intended(id, a)
		if err.kind != .None do return {}, err
		record = {name = name, metadata = note, value = value, attributes = RECORD_ATTRIBUTES[:]}
		if p.changed_project {
			attrs, ae := make([]model.Attribute, len(RECORD_ATTRIBUTES), a)
			if ae != nil do return {}, fault.out_of_memory()
			copy(attrs, RECORD_ATTRIBUTES[:])
			attrs[0].value = "another-fixture-project"
			record.attributes = attrs
		}
	} else {
		record = peer.peer_record(id, value, a)
	}
	value_copy, ae := strings.clone(value, a)
	if ae != nil do return {}, fault.out_of_memory()
	record.value = value_copy
	if p.format.has_metadata || p.identified {
		record.id, record.revision = IDS[i], REVISIONS[p.there[i]]
		if p.changed_revision do record.revision = "revision-changed"
	}
	return record, {}
}

@(private)
one_record :: proc(p: ^Remote, i: int, errors: mem.Allocator) -> (provider.Batch, provider.Fault) {
	result: provider.Batch
	secret.arena_init(&result.arena, p.backing)
	ready := false
	defer if !ready do provider.destroy_batch(&result)
	a := secret.arena_allocator(&result.arena)
	records, ae := make([]model.Record, 1, a)
	if ae != nil do return {}, {err = fault.out_of_memory(), class = .Rejected}
	r, err := make_record(p, i, a)
	if err.kind != .None do return {}, {err = fault.clone(err, errors), class = .Rejected}
	records[0] = r
	result.records = records
	ready = true
	return result, {}
}

@(private)
read_failure :: proc(p: ^Remote, a: mem.Allocator) -> provider.Fault {
	p.fail_reads -= 1
	problem := p.read_fault
	problem.err = fault.clone(problem.err, a)
	return problem
}

@(private)
read_list :: proc(data: rawptr, errors: mem.Allocator) -> (provider.Batch, provider.Fault) {
	p := cast(^Remote)data
	p.calls.list += 1
	if p.fail_reads > 0 do return {}, read_failure(p, errors)
	count := p.copies[0] + p.copies[1] + p.copies[2]
	result: provider.Batch
	secret.arena_init(&result.arena, p.backing)
	ready := false
	defer if !ready do provider.destroy_batch(&result)
	a := secret.arena_allocator(&result.arena)
	records, ae := make([]model.Record, count, a)
	if ae != nil do return {}, {err = fault.out_of_memory(), class = .Rejected}
	i := 0
	for copies, entry in p.copies {
		for _ in 0..<copies {
			record, err := make_record(p, entry, a)
			if err.kind != .None do return {}, {err = fault.clone(err, errors), class = .Rejected}
			records[i] = record
			i += 1
		}
	}
	result.records = records
	ready = true
	return result, {}
}

@(private)
entry_for_id :: proc(id: string) -> int {
	for candidate, i in IDS { if candidate == id do return i }
	return -1
}

@(private)
read_one :: proc(data: rawptr, id: string, errors: mem.Allocator) -> (provider.Batch, provider.Fault) {
	p := cast(^Remote)data
	p.calls.get += 1
	if p.fail_reads > 0 do return {}, read_failure(p, errors)
	i := entry_for_id(id)
	if i < 0 || p.there[i] == 0 {
		return {}, {err = fault.fixed(1, "secret is absent"), class = .Not_Found}
	}
	return one_record(p, i, errors)
}

@(private)
reply_fault :: proc(reply: Reply) -> provider.Fault {
	switch reply {
	case .Ok, .Unusable, .Wrong_Value, .Wrong_ID: return {}
	case .Refused: return {err = fault.fixed(1, "fixture mutation rejected"), class = .Rejected}
	case .Lost, .Dropped: return {err = fault.fixed(1, "fixture mutation timed out"), class = .Timeout}
	}
	return {err = fault.fixed(1, "invalid fixture reply"), class = .Rejected}
}

@(private)
mutation :: proc(p: ^Remote, m: provider.Mutation, creating: bool, errors: mem.Allocator) -> (provider.Batch, provider.Fault) {
	i := -1
	for key, index in KEYS { if key == m.identity.key { i = index; break } }
	v := value_number(m.value)
	if i < 0 || v < 1 || m.identity != identity(p, i) || (!creating && p.format.has_metadata && m.id != IDS[i]) {
		return {}, {err = fault.fixed(1, "invalid fixture mutation"), class = .Rejected}
	}
	if !p.format.has_metadata && (m.name != "" || m.metadata != "") {
		return {}, {err = fault.fixed(1, "fixture peer mutation has store metadata"), class = .Rejected}
	}
	reply := p.reply
	p.reply = .Ok
	if reply != .Refused && reply != .Dropped {
		p.there[i] = v
		if creating {
			p.copies[i] += 1
			p.applied.create += 1
		} else {
			p.applied.update += 1
		}
	}
	problem := reply_fault(reply)
	if problem.class != .None || reply == .Unusable do return {}, problem
	batch, err := one_record(p, i, errors)
	if err.err.kind == .None && len(batch.records) == 1 {
		if reply == .Wrong_Value do batch.records[0].value = "fixture-unexpected-value"
		if reply == .Wrong_ID do batch.records[0].id = "fixture-unexpected-record"
	}
	return batch, err
}

@(private)
create :: proc(data: rawptr, m: provider.Mutation, errors: mem.Allocator) -> (provider.Batch, provider.Fault) {
	p := cast(^Remote)data
	p.calls.create += 1
	return mutation(p, m, true, errors)
}

@(private)
update :: proc(data: rawptr, m: provider.Mutation, errors: mem.Allocator) -> (provider.Batch, provider.Fault) {
	p := cast(^Remote)data
	p.calls.update += 1
	return mutation(p, m, false, errors)
}

@(private)
remove :: proc(data: rawptr, id: string, _: mem.Allocator) -> provider.Fault {
	p := cast(^Remote)data
	p.calls.remove += 1
	i := entry_for_id(id)
	if i < 0 do return {err = fault.fixed(1, "invalid fixture deletion"), class = .Rejected}
	reply := p.reply
	p.reply = .Ok
	if reply != .Refused && reply != .Dropped {
		set_remote(p, i, 0)
		p.applied.remove += 1
	}
	return reply_fault(reply)
}
