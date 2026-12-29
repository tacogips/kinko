package run

import "core:mem"
import "core:strings"
import sync ".."
import "../model"
import "../../fault"
import "../../provider"
import "../../secret"
import "../../storage"
import "../../vault"

@(private)
Access :: struct {
	dek: vault.Dek,
	machine, wrapped: string,
	allocator: mem.Allocator,
}

@(private)
keep_access :: proc(s: ^Snapshot, out: ^Access, a: mem.Allocator) -> fault.Error {
	machine, ae := strings.clone(s.meta.machine_id, a)
	if ae != nil do return fault.out_of_memory()
	wrapped, we := strings.clone(s.meta.wrapped_dek_pass_b64, a)
	if we != nil {
		delete(machine, a)
		return fault.out_of_memory()
	}
	out.machine, out.wrapped, out.allocator = machine, wrapped, a
	out.dek = s.dek
	return {}
}

@(private)
drop_access :: proc(k: ^Access) {
	mem.zero_explicit(&k.dek, size_of(k.dek))
	delete(k.machine, k.allocator)
	delete(k.wrapped, k.allocator)
	k^ = {}
}

@(private)
Reopened :: enum u8 { Open, Busy, Other_Access, Failed }

@(private)
SEND_TRIES :: 50
@(private)
RECEIVE_TRIES :: 300

// The caller supplies an empty snapshot. Only Open transfers its ownership.
@(private)
reopen_snapshot :: proc(h: ^Host, k: ^Access, tries: int, s: ^Snapshot, a: mem.Allocator) -> (Reopened, fault.Error) {
	dir, sys := h.rt.opts.data_dir, h.env.sys
	acquired := false
	defer if !acquired do close_snapshot(s)
	for attempt := 0; ; attempt += 1 {
		err := storage.acquire_mutation_lock(sys, dir, &s.lock, a)
		if err.kind == .None do break
		if err.kind == .Out_Of_Memory do return .Failed, err
		if err.kind != .Lock_Conflict {
			defer fault.destroy(&err)
			return .Failed, fault.fail(12, "Vault mutation is already in progress.", err.text, err.kind, a)
		}
		fault.destroy(&err)
		if attempt >= tries do return .Busy, {}
		sys.pause(sys.data, 100_000_000)
	}
	err: fault.Error
	s.meta, err = vault.load_meta(sys, dir, h.backing)
	if err.kind != .None do return .Failed, load_error(err, "Vault metadata could not be loaded for sync.", a)
	if s.meta.machine_id != k.machine || s.meta.wrapped_dek_pass_b64 != k.wrapped {
		return .Other_Access, {}
	}
	s.dek = k.dek
	if err = load_snapshot(h, MAINTENANCE_TEXTS, s, a); err.kind != .None do return .Failed, err
	acquired = true
	return .Open, {}
}

@(private)
private_view :: proc(s: ^Snapshot) -> provider.Private {
	return {s, read_private}
}

@(private)
read_private :: proc(data: rawptr, key: string, out: ^secret.Secret) -> fault.Error {
	s := cast(^Snapshot)data
	sealed := s.config.values[key]
	if sealed == "" do return {}
	return vault.open_value(&s.dek, key, sealed, out)
}

@(private)
refused_options :: proc(d: ^provider.Descriptor, o: ^Direction_Options, a: mem.Allocator) -> fault.Error {
	if !d.exchange do return {}
	refused: bit_set[Given; u8] = {.Delete, .Yes, .Resume, .Max_Retries, .Retry_Max_Delay}
	if o.operation == .Push do refused += {.Force, .On_Conflict, .Resolve}
	names := [Given]string{
		.Force = "force", .On_Conflict = "on-conflict", .Resolve = "resolve", .Delete = "delete",
		.Yes = "yes", .Resume = "resume", .Max_Retries = "max-retries", .Retry_Max_Delay = "retry-max-delay",
	}
	for option in Given {
		if option in refused && option in o.given {
			return provider.message(11, {"--", names[option], " does not apply to --provider=", d.name, "."}, a)
		}
	}
	if o.operation == .Pull {
		if o.policy == .Local do return refused_rule("local", d.name, a)
		for r in o.rules {
			#partial switch r.by {
			case .Local, .Delete_Local, .Delete_Remote:
				return refused_rule(model.resolution_name(r.by), d.name, a)
			}
		}
	}
	return {}
}

@(private)
refused_rule :: proc(rule, name: string, a: mem.Allocator) -> fault.Error {
	return provider.message(11, {rule, " does not apply to --provider=", name, ". Use skip to keep the local value."}, a)
}

@(private)
batch_plan :: proc(s: ^Snapshot, p: ^provider.Provider, f: ^model.Format, o: ^Direction_Options, records: []model.Record, a: mem.Allocator) -> (model.Context, model.Plan, fault.Error) {
	c, err := context_for(s, p, o.path_maps, a)
	if err.kind != .None do return {}, {}, err
	local, collect_err := collect_local(&s.data, f, a)
	if collect_err.kind != .None do return {}, {}, collect_err
	plan, plan_err := build_batch_plan(o, &c, f, local, records, a)
	if plan_err.kind != .None do return {}, {}, plan_err
	return c, plan, {}
}

@(private)
build_batch_plan :: proc(o: ^Direction_Options, c: ^model.Context, f: ^model.Format, local: []sync.Local, records: []model.Record, a: mem.Allocator) -> (model.Plan, fault.Error) {
	state: model.State
	return sync.build_plan_from_state({o.operation, local, records, nil, &o.selector, c, f}, &state, a)
}

@(private)
transfer_event :: proc(p: ^Progress, operation, status: string) -> fault.Error {
	err := emit(p, operation, "transfer", {}, {}, status)
	if err.kind != .None && err.kind != .Out_Of_Memory do err.code = 16
	return err
}
