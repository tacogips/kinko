package bws

import "core:mem"
import "core:strings"
import "../fault"
import "../provider"
import "format"
import transport "kernel"

STATE_KEY :: "sync.bws.v1"
CONFIG_PREFIX :: "sync.bws."
FLAGS := [?]string{"bws-config-file", "bws-profile", "bws-server-url", PROJECT_FLAG, "bws-transport", "allow-secret-argv"}

DESCRIPTOR := provider.Descriptor{
	name = "bws", label = "BWS", config_prefix = CONFIG_PREFIX, state_key = STATE_KEY,
	leaves = {.Push, .Pull, .Bootstrap, .Status, .Reset, .Reconcile, .Prune},
	flags = FLAGS[:], check_args = check_args, configured = configured, open = open, doctor = doctor,
	format = &format.FORMAT,
}

option :: proc(args: []provider.Option, name: string) -> string {
	for arg in args {
		if arg.name == name do return arg.value
	}
	return ""
}

check_args :: proc(args: []provider.Option, allocator: mem.Allocator) -> fault.Error {
	return validate_transport_selection(option(args, "bws-transport"), option(args, "allow-secret-argv") == "true", allocator)
}

configured :: proc(s: ^provider.Settings) -> bool {
	if s == nil do return false
	if env_get(s.env, ACCESS_TOKEN) != "" || s.shared[ACCESS_TOKEN] != "" do return true
	for key, value in s.config {
		if strings.has_prefix(key, CONFIG_PREFIX) && first_nonempty(value) != "" do return true
	}
	return false
}

open :: proc(s: ^provider.Settings, purpose: provider.Purpose, allocator: mem.Allocator) -> (provider.Provider, provider.Fault) {
	if s == nil || s.backing.procedure == nil {
		return {}, {err = fault.fixed(1, "BWS client is not initialized"), class = .Refused}
	}
	token: string
	e: fault.Error
	opts := Config_Options{project_id = option(s.options, PROJECT_FLAG)}
	if purpose == .Bootstrap {
		token, e = resolve_token(s.env, s.shared, s.stderr)
		if e.kind != .None do return {}, {err = e, class = .Refused}
	} else {
		opts.config_file = option(s.options, "bws-config-file")
		opts.profile = option(s.options, "bws-profile")
		opts.server_url = option(s.options, "bws-server-url")
	}
	adapter, ae := new(Adapter, s.backing)
	if ae != nil do return {}, {err = fault.out_of_memory(), class = .Rejected}
	adapter.backing, adapter.stderr, adapter.transport = s.backing, s.stderr, transport.READ_ONLY
	published := false
	defer if !published do adapter_close(adapter)
	adapter.config, e = resolve_config(opts, s.config, s.env, s.backing)
	if e.kind != .None do return {}, move_config_error(e, allocator)
	if purpose == .Maintain && adapter.config.project_id == "" {
		return {}, {err = fault.fixed(1, "BWS project id is required for online sync maintenance"), class = .Refused}
	}
	if purpose != .Bootstrap {
		token, e = resolve_token(s.env, s.shared, s.stderr)
		if e.kind != .None do return {}, {err = e, class = .Refused}
	}
	adapter.client, e = new_client(token, s.env, adapter.config.endpoints, s.stderr, s.runner, false, s.backing)
	if e.kind != .None {
		return {}, {err = provider_error("BWS provider is unavailable.", e, allocator), class = .Rejected}
	}
	if purpose != .Bootstrap {
		var_f: provider.Fault
		adapter.version, adapter.exact, var_f = inspect_version(&adapter.client, s.backing, s.backing)
		if var_f.err.kind != .None {
			var_f.err = provider_error("BWS provider is unavailable.", var_f.err, allocator)
			return {}, var_f
		}
	}
	if purpose == .Bootstrap || adapter.config.project_id == "" {
		project: string
		if purpose == .Bootstrap {
			project, e = resolve_project_backed(&adapter.client, s.env, s.config, opts.project_id, s.stderr, s.backing, allocator)
		} else {
			project, e = discover_project(&adapter.client, false, s.stderr, s.backing, allocator)
		}
		if e.kind != .None do return {}, {err = e, class = .Rejected}
		defer delete(project, allocator)
		opts.project_id = project
		cfg, re := resolve_config(opts, s.config, s.env, s.backing)
		if re.kind != .None do return {}, move_config_error(re, allocator)
		destroy_config(&adapter.config, s.backing)
		adapter.config = cfg
		adapter.client.endpoints = cfg.endpoints
	}
	adapter.project = adapter.config.project_id
	attrs, alloc_err := make([]provider.Attribute, 3, s.backing)
	if alloc_err != nil do return {}, {err = fault.out_of_memory(), class = .Rejected}
	adapter.attributes = attrs
	attrs[0], attrs[1], attrs[2] = {"endpoint", adapter.config.endpoints.api},
		{"organization_id", adapter.config.organization_id}, {"project_id", adapter.project}
	boundary := provider.Boundary{identity = string(adapter.config.identity[:]), realm = adapter.project, attributes = attrs}
	cli := adapter_provider(adapter, boundary)
	if purpose == .Bootstrap {
		published = true
		return cli, {}
	}
	selected, mode, te := select_transport(option(s.options, "bws-transport"), option(s.options, "allow-secret-argv") == "true", nil, &cli, allocator)
	if te.kind != .None do return {}, {err = te, class = .Refused}
	adapter.transport = mode
	published = true
	return selected, {}
}

move_config_error :: proc(e: fault.Error, allocator: mem.Allocator) -> provider.Fault {
	old := e
	defer fault.destroy(&old)
	return {err = fault.clone(e, allocator), class = .Rejected}
}
