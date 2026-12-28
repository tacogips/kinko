package bws

import "core:mem"
import "core:sync"
import "../app"
import "../fault"
import "../gostd"
import "../provider"
import "../secret"
import transport "kernel"

MAX_VALUE_BYTES :: 256 << 10
ARGV_WARNING :: "WARNING: legacy BWS CLI mutation exposes secret values in the child process argument list.\n"

Adapter :: struct {
	client: Client,
	version: string,
	exact, warned: bool,
	project: string,
	stderr: app.Output,
	transport: u8,
	backing: mem.Allocator,
	config: Runtime_Config,
	attributes: []provider.Attribute,
	warning_lock: sync.Mutex,
}

adapter_provider :: proc(a: ^Adapter, boundary: provider.Boundary) -> provider.Provider {
	return {
		data = a, capabilities = {.Read, .Reread, .Delete}, boundary = boundary, state_key = STATE_KEY,
		transfer_policy = {.Local, .Remote},
		list = adapter_list, reread = adapter_reread, create = adapter_create, update = adapter_update,
		remove = adapter_remove, close = adapter_close,
	}
}

adapter_close :: proc(data: rawptr) {
	if data == nil do return
	a := (^Adapter)(data)
	backing := a.backing
	delete(a.attributes, backing)
	delete(a.client.path, backing)
	delete(a.version, backing)
	destroy_config(&a.config, backing)
	free(a, backing)
}

adapter_list :: proc(data: rawptr, allocator: mem.Allocator) -> (provider.Batch, provider.Fault) {
	a := (^Adapter)(data)
	return record_call(a, {"secret", "list", a.project}, .List, {}, allocator)
}

adapter_reread :: proc(data: rawptr, id: string, allocator: mem.Allocator) -> (provider.Batch, provider.Fault) {
	return record_call((^Adapter)(data), {"secret", "get", id}, .Get, {}, allocator)
}

adapter_create :: proc(data: rawptr, m: provider.Mutation, allocator: mem.Allocator) -> (provider.Batch, provider.Fault) {
	return mutate((^Adapter)(data), m, false, allocator)
}

adapter_update :: proc(data: rawptr, m: provider.Mutation, allocator: mem.Allocator) -> (provider.Batch, provider.Fault) {
	return mutate((^Adapter)(data), m, true, allocator)
}

validate_mutation :: proc(project: string, m: provider.Mutation, update: bool) -> fault.Error {
	if project == "" do return fault.fixed(1, "BWS mutation project id is required")
	if update && m.id == "" do return fault.fixed(1, "BWS update secret id is required")
	if m.name == "" do return fault.fixed(1, "BWS mutation name is required")
	if len(m.value) > MAX_VALUE_BYTES do return fault.fixed(1, "BWS secret value exceeds provider limit")
	return {}
}

warn_argv :: proc(a: ^Adapter) -> fault.Error {
	sync.mutex_lock(&a.warning_lock)
	defer sync.mutex_unlock(&a.warning_lock)
	if a.warned do return {}
	e := app.write(&a.stderr, transmute([]byte)string(ARGV_WARNING))
	if e.kind != .None {
		fault.destroy(&e)
		return fault.fixed(13, "Could not write legacy BWS CLI mutation warning.")
	}
	a.warned = true
	return {}
}

mutate :: proc(a: ^Adapter, m: provider.Mutation, update: bool, allocator: mem.Allocator) -> (provider.Batch, provider.Fault) {
	if a.transport != transport.ARGV do return refuse_mutation(a, m, allocator)
	e := validate_mutation(a.project, m, update)
	if e.kind != .None do return {}, {err = e, class = .Refused}
	if !a.exact {
		version, ae := gostd.quote(a.version, allocator)
		if ae != nil do return {}, {err = fault.out_of_memory(), class = .Refused}
		defer delete(version, allocator)
		return {}, {err = provider.message(1, {"BWS CLI version is not approved for mutation: inspected ", version, "; exact 2.0.0 is required"}, allocator), class = .Refused}
	}
	e = warn_argv(a)
	if e.kind != .None do return {}, {err = e, class = .Refused}
	if !transport.may_expose(a.transport, a.exact) do return refuse_mutation(a, m, allocator)
	if update {
		return record_call(a, {"secret", "edit", m.id, "--value", m.value, "--note", m.metadata}, .Edit, m, allocator)
	}
	return record_call(a, {"secret", "create", m.name, m.value, a.project, "--note", m.metadata}, .Create, m, allocator)
}

record_call :: proc(a: ^Adapter, args: []string, response: Response, m: provider.Mutation, allocator: mem.Allocator) -> (provider.Batch, provider.Fault) {
	batch: provider.Batch
	secret.arena_init(&batch.arena, a.backing)
	published := false
	defer if !published do provider.destroy_batch(&batch)
	scratch := secret.arena_allocator(&batch.arena)
	bytes, e := call(&a.client, args, m.value, response == .Create || response == .Edit, false, scratch, allocator)
	if e.err.kind != .None do return {}, e
	batch.records, e = decode_records(bytes, response, a.project, a.client.token, m, scratch, allocator)
	if e.err.kind != .None do return {}, e
	published = true
	return batch, {}
}

adapter_remove :: proc(data: rawptr, id: string, allocator: mem.Allocator) -> provider.Fault {
	if id == "" do return {err = fault.fixed(1, "BWS delete secret id is required"), class = .Refused}
	a := (^Adapter)(data)
	return delete_secrets(&a.client, {id}, a.backing, allocator)
}

delete_secrets :: proc(c: ^Client, ids: []string, backing, allocator: mem.Allocator) -> provider.Fault {
	if len(ids) == 0 do return {}
	scratch: secret.Arena
	secret.arena_init(&scratch, backing)
	defer secret.arena_destroy(&scratch)
	s := secret.arena_allocator(&scratch)
	args, ae := make([]string, len(ids) + 2, s)
	if ae != nil do return {err = fault.out_of_memory(), class = .Rejected}
	args[0], args[1] = "secret", "delete"
	copy(args[2:], ids)
	_, e := call(c, args, "", true, false, s, allocator)
	return e
}

list_projects :: proc(c: ^Client, scratch, allocator: mem.Allocator) -> ([]Project, provider.Fault) {
	bytes, e := call(c, {"project", "list"}, "", false, false, scratch, allocator)
	if e.err.kind != .None do return nil, e
	return decode_projects(bytes, c.token, scratch, allocator)
}
