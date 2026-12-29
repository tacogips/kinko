package cli

import "core:fmt"
import "core:mem"
import "core:reflect"
import "core:strings"

import "../app"
import "../fault"
import "../provider"
import sync "../sync"
import "../sync/model"
import sync_run "../sync/run"
import "../vault"

@(private)
Sync_Request :: union {
	sync_run.Direction_Options,
	sync_run.Bootstrap_Options,
	sync_run.Prune_Options,
	sync_run.Reconcile_Options,
	sync_run.Reset_Options,
	sync_run.Status_Options,
}

@(private)
prepare_sync :: proc(table: []provider.Descriptor, p: ^Parsed) -> (Sync_Request, fault.Error) {
	leaf: provider.Leaf
	common: sync_run.Common
	#partial switch cmd in p.command {
	case Sync_Push: leaf, common.provider, common.json = .Push, cmd.provider, cmd.json
	case Sync_Pull: leaf, common.provider, common.json = .Pull, cmd.provider, cmd.json
	case Sync_Bootstrap: leaf, common.provider, common.json = .Bootstrap, cmd.provider, cmd.json
	case Sync_Prune: leaf, common.provider, common.json = .Prune, cmd.provider, cmd.json
	case Sync_Reconcile: leaf, common.provider, common.json = .Reconcile, cmd.provider, cmd.json
	case Sync_Reset: leaf, common.provider, common.json = .Reset, cmd.provider, cmd.json
	case Sync_Status: leaf, common.provider, common.json = .Status, cmd.provider, cmd.json
	case: unreachable()
	}
	options, err := common_options(table, p, common)
	if err.kind != .None {
		defer fault.destroy(&err)
		messages := [provider.Leaf]string{
			.Push = "Invalid sync options.", .Pull = "Invalid sync options.",
			.Bootstrap = "Invalid bootstrap options.", .Prune = "Invalid prune options.",
			.Reconcile = "Invalid reconcile options.", .Reset = "Invalid reset options.", .Status = "Invalid status options.",
		}
		return nil, fault.fail(11, messages[leaf], err.text, err.kind)
	}
	if leaf == .Push || leaf == .Pull {
		if p.globals.force && (p.sync.on_conflict != "" || len(p.sync.resolve) != 0) {
			return nil, fault.fixed(11, "--force cannot be combined with --on-conflict or --resolve.")
		}
		options.force = p.globals.force
		given_flags := [sync_run.Given]string{
			.Force = "force", .On_Conflict = "on-conflict", .Resolve = "resolve",
			.Delete = "delete", .Yes = "yes", .Resume = "resume",
			.Max_Retries = "max-retries", .Retry_Max_Delay = "retry-max-delay",
		}
		for option in sync_run.Given {
			if flag_changed(p, given_flags[option]) do options.given += {option}
		}
		if cmd, ok := p.command.(Sync_Push); ok {
			options.operation, options.dry_run, options.yes = .Push, cmd.dry_run, cmd.yes
		} else {
			cmd := p.command.(Sync_Pull)
			options.operation, options.dry_run, options.yes = .Pull, cmd.dry_run, cmd.yes
		}
		return options, {}
	}
	a := context.allocator
	supported := common.provider == ""
	for row in table {
		if row.name == common.provider && leaf in row.leaves do supported = true
	}
	if cmd, ok := p.command.(Sync_Bootstrap); ok {
		if !supported || !vault.is_valid_machine_id(cmd.from_machine_id) {
			names, ae := provider.choices(table, .Bootstrap, true, a)
			if ae != nil do return nil, fault.out_of_memory(11)
			return nil, provider.message(11, {"Bootstrap requires ", names, " and a valid --from-machine-id."}, a)
		}
		return sync_run.Bootstrap_Options{
			common = options.common, from_machine = cmd.from_machine_id, merge = cmd.merge, yes = cmd.yes,
			path_maps = options.path_maps, policy = options.policy, rules = options.rules,
		}, {}
	}
	if !supported do return nil, provider.leaf_error(table, leaf, a)
	#partial switch cmd in p.command {
	case Sync_Prune:
		return sync_run.Prune_Options{
			common = options.common, machine = cmd.machine_id, ack_retired_machine = cmd.ack_retired_machine,
			secret_ids = cmd.secret_id[:], ack_malformed = cmd.ack_malformed, empty_scopes = cmd.prune_empty_scopes, yes = cmd.yes,
		}, {}
	case Sync_Reconcile: return sync_run.Reconcile_Options{options.common, cmd.upgrade_metadata, cmd.yes}, {}
	case Sync_Reset: return sync_run.Reset_Options{options.common, cmd.baseline, cmd.checkpoint, cmd.yes}, {}
	case Sync_Status: return sync_run.Status_Options{options.common, cmd.online}, {}
	}
	unreachable()
}

@(private)
common_options :: proc(table: []provider.Descriptor, p: ^Parsed, common: sync_run.Common) -> (sync_run.Direction_Options, fault.Error) {
	c := &p.sync
	a := context.allocator
	o := sync_run.Direction_Options{common = common}
	err: fault.Error
	o.selector, err = sync.make_selector({
		c.select_profile[:], c.select_path[:], c.select_key[:],
		c.exclude_profile[:], c.exclude_path[:], c.exclude_key[:], c.shared,
	}, a)
	if err.kind != .None do return {}, err
	maps, ae := make([]model.Path_Map, len(c.map_path), a)
	if ae != nil do return {}, fault.out_of_memory()
	for value, i in c.map_path {
		maps[i], err = sync.parse_path_map(value, a)
		if err.kind != .None do return {}, err
	}
	if check := sync.check_path_maps(maps, a); check.kind != .None do return {}, check
	o.path_maps = maps
	o.policy, err = sync.parse_conflict_policy(c.on_conflict, a)
	if err.kind != .None do return {}, err
	o.rules, err = parse_sync_resolutions(c.resolve[:], a)
	if err.kind != .None do return {}, err
	if c.delete == "" do return {}, model.quoted_error("unsupported sync deletion mode %s", c.delete, a)
	o.delete_mode, err = sync.parse_delete_mode(c.delete, a)
	if err.kind != .None do return {}, err
	o.retry, err = sync_run.parse_retry(i64(c.max_retries), i64(c.retry_max_delay))
	if err.kind != .None do return {}, err
	o.resume, err = sync_run.parse_resume(c.resume, a)
	if err.kind != .None do return {}, err
	o.progress, err = sync_run.parse_progress(c.progress, a)
	if err.kind != .None do return {}, err
	args, arg_err := provider_options(table, p, a)
	if arg_err.kind != .None do return {}, arg_err
	o.args = args[:]
	for row in table {
		if row.check_args != nil {
			if check := row.check_args(o.args, a); check.kind != .None do return {}, check
		}
	}
	return o, {}
}

@(private)
parse_sync_resolutions :: proc(values: []string, a: mem.Allocator) -> ([]sync.Rule, fault.Error) {
	rules, ae := make([]sync.Rule, len(values), a)
	if ae != nil do return nil, fault.out_of_memory()
	seen, se := make(map[string]bool, len(values), a)
	if se != nil do return nil, fault.out_of_memory()
	defer delete(seen)
	for value, i in values {
		id, separator, mode := strings.partition(value, "=")
		if separator == "" do return nil, model.quoted_error("invalid resolution %s", value, a)
		if seen[id] do return nil, model.quoted_error("duplicate resolution for %s", id, a)
		resolution, err := sync.parse_resolution(mode, a)
		if err.kind != .None do return nil, err
		if _, insert_err := map_insert(&seen, id, true); insert_err != nil do return nil, fault.out_of_memory()
		rules[i] = {id, resolution}
	}
	return rules, {}
}

@(private)
provider_owns_flag :: proc(table: []provider.Descriptor, name: string) -> bool {
	for row in table {
		for flag in row.flags {
			if flag == name do return true
		}
	}
	return false
}

// The options and any formatted scalar values borrow the run arena.
@(private)
provider_options :: proc(table: []provider.Descriptor, p: ^Parsed, a: mem.Allocator) -> ([dynamic]provider.Option, fault.Error) {
	flags, ae := flags_for(p.node, false, false)
	if ae != nil do return nil, fault.out_of_memory()
	out: [dynamic]provider.Option
	out.allocator = a
	leaf := reflect.get_union_variant(p.command)
	for flag in flags {
		if !provider_owns_flag(table, flag.name) do continue
		source := any(p.sync) if flag.scope == .Common else leaf
		field := reflect.struct_field_value_by_name(source, flag.field)
		changed := flag_changed(p, flag.name)
		value: string
		switch item in field {
		case string: value = item
		case bool: value = "true" if item else "false"
		case [dynamic]string:
			for word in item {
				if _, err := append(&out, provider.Option{flag.name, word, changed}); err != nil do return nil, fault.out_of_memory()
			}
			if len(item) != 0 do continue
		case:
			buffer: [64]byte
			value, ae = strings.clone(fmt.bprint(buffer[:], field), a)
			if ae != nil do return nil, fault.out_of_memory()
		}
		if _, err := append(&out, provider.Option{flag.name, value, changed}); err != nil do return nil, fault.out_of_memory()
	}
	return out, {}
}

@(private)
dispatch_sync :: proc(s: ^Services, rt: ^app.Runtime, request: Sync_Request) -> fault.Error {
	h := sync_host(s, rt)
	switch o in request {
	case sync_run.Direction_Options: return s.sync_direction(&h, o)
	case sync_run.Bootstrap_Options: return sync_run.sync_bootstrap(&h, o)
	case sync_run.Prune_Options: return sync_run.sync_prune(&h, o)
	case sync_run.Reconcile_Options: return sync_run.sync_reconcile(&h, o)
	case sync_run.Reset_Options: return sync_run.sync_reset(&h, o)
	case sync_run.Status_Options: return sync_run.sync_status(&h, o)
	}
	unreachable()
}
