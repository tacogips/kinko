package run

import "core:mem"
import "../model"
import "../kernel"
import sync ".."
import "durable"
import "../../app"
import "../../fault"
import "core:strings"
import "../../process"
import provider_api "../../provider"
import "../../session"

Host :: struct {
	rt: ^app.Runtime,
	env: ^session.Env,
	providers: []provider_api.Descriptor,
	runner: process.Runner,
	backing: mem.Allocator,
	hook: Hook,
}
Hook :: struct { data: rawptr, before: proc(data: rawptr, step: durable.Do) -> bool }
Common :: struct { provider: string, args: []provider_api.Option, selector: sync.Selector, json: bool }
Given :: enum u8 { Force, On_Conflict, Resolve, Delete, Yes, Resume, Max_Retries, Retry_Max_Delay }
Direction_Options :: struct {
	using common: Common,
	operation: model.Operation,
	force, dry_run, yes: bool,
	path_maps: []model.Path_Map,
	policy: sync.Conflict_Policy,
	rules: []sync.Rule,
	delete_mode: kernel.Delete_Mode,
	retry: durable.Policy,
	resume: durable.Resume,
	progress: Progress_Mode,
	given: bit_set[Given; u8],
}
Bootstrap_Options :: struct {
	using common: Common,
	from_machine: string,
	merge, yes: bool,
	path_maps: []model.Path_Map,
	policy: sync.Conflict_Policy,
	rules: []sync.Rule,
}
Status_Options :: struct { using common: Common, online: bool }
Reset_Options :: struct { using common: Common, baseline, checkpoint, yes: bool }
Reconcile_Options :: struct { using common: Common, upgrade_metadata, yes: bool }
Prune_Options :: struct {
	using common: Common,
	machine, ack_retired_machine: string,
	secret_ids: []string,
	ack_malformed, empty_scopes, yes: bool,
}

@(private)
settings_of :: proc(h: ^Host, o: Common, s: ^Snapshot) -> provider_api.Settings {
	settings := provider_api.Settings{env = h.rt.env, options = o.args, stderr = h.rt.stderr, runner = h.runner, backing = h.backing}
	if s != nil {
		settings.config = s.config.values
		settings.shared = s.data.shared
	}
	return settings
}

@(private)
choose :: proc(h: ^Host, o: Common, leaf: provider_api.Leaf, s: ^Snapshot, offline := false, direction: ^Direction_Options = nil) -> (^provider_api.Descriptor, fault.Error) {
	a := context.allocator
	if offline && o.provider == "" {
		for &row in h.providers {
			if leaf in row.leaves do return &row, {}
		}
		return nil, provider_api.leaf_error(h.providers, leaf, a)
	}
	settings := settings_of(h, o, s)
	settings.leaf = leaf
	d, source, err := provider_api.choose(h.providers, leaf, o.provider, &settings, a)
	if err.kind != .None do return nil, err
	for &row, i in h.providers {
		if &row != d do continue
		if invalid := provider_api.check_foreign_args(h.providers, i, o.args, a); invalid.kind != .None do return nil, invalid
		break
	}
	if d.check_args != nil {
		if invalid := d.check_args(o.args, a); invalid.kind != .None do return nil, invalid
	}
	if d.check_leaf != nil {
		if invalid := d.check_leaf(leaf, o.args, a); invalid.kind != .None do return nil, invalid
	}
	if direction != nil {
		if invalid := refused_options(d, direction, a); invalid.kind != .None do return nil, invalid
	}
	if source == .Only_Configured {
		text, ae := strings.concatenate({"Using sync provider ", d.name, ", the only one configured.\n"}, a)
		if ae != nil do return nil, fault.out_of_memory()
		defer delete(text, a)
		app.write_quiet(&h.rt.stderr, transmute([]byte)text)
	}
	return d, {}
}

@(private)
open_provider :: proc(h: ^Host, o: Common, s: ^Snapshot, d: ^provider_api.Descriptor, purpose: provider_api.Purpose, leaf: provider_api.Leaf) -> (provider_api.Provider, fault.Error) {
	settings := settings_of(h, o, s)
	settings.leaf = leaf
	if d.exchange do settings.private = private_view(s)
	p, problem := d.open(&settings, purpose, context.allocator)
	return p, problem.err
}

@(private)
close_provider :: proc(p: ^provider_api.Provider) {
	if p.close != nil do p.close(p.data)
	p^ = {}
}

@(private)
context_for :: proc(s: ^Snapshot, p: ^provider_api.Provider, given: []model.Path_Map, a: mem.Allocator) -> (model.Context, fault.Error) {
	maps, err := sync.resolve_path_maps(s.config.values, given, a)
	if err.kind != .None do return {}, err
	digest, invalid := sync.path_map_digest(maps, a)
	if invalid.kind != .None do return {}, invalid
	c := model.Context{machine = s.meta.machine_id, path_maps = maps, path_map_digest = digest}
	if p != nil do c.boundary = p.boundary
	return c, {}
}
