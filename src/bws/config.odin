package bws

import "core:crypto/sha2"
import "core:mem"
import "core:strings"
import "../app"
import "../fault"
import "../gostd"
import "../secret"
import "../storage"

Config_Options :: struct { config_file, profile, server_url, organization_id, project_id: string, allow_test_loopback: bool }
Endpoints :: struct { base, api, identity: string }
Runtime_Config :: struct { config_file, profile, organization_id, project_id: string, endpoints: Endpoints, identity: [64]byte }

env_get :: proc(env: app.Environment, key: string) -> string {
	snapshot := env
	value, _ := app.env_lookup(&snapshot, key)
	return value
}

first_nonempty :: proc(values: ..string) -> string {
	for value in values {
		trimmed := gostd.trim_space(value)
		if trimmed != "" do return trimmed
	}
	return ""
}

derive_identity :: proc(endpoints: Endpoints, organization_id, project_id: string) -> [64]byte {
	h: sha2.Context_256
	sha2.init_256(&h)
	parts := [?]string{"kinko.bws.provider.v1", endpoints.base, endpoints.api, endpoints.identity, organization_id, project_id}
	for part, i in parts {
		if i > 0 do sha2.update(&h, {0})
		sha2.update(&h, transmute([]byte)part)
	}
	digest: [32]byte
	sha2.final(&h, digest[:])
	result: [64]byte
	digits := "0123456789abcdef"
	for b, i in digest {
		result[2*i], result[2*i+1] = digits[b >> 4], digits[b & 15]
	}
	return result
}

// All seven strings belong to allocator. Use destroy_config when they are no longer needed.
resolve_config :: proc(o: Config_Options, encrypted: map[string]string, env: app.Environment, allocator: mem.Allocator) -> (Runtime_Config, fault.Error) {
	scratch: secret.Arena
	secret.arena_init(&scratch, allocator)
	defer secret.arena_destroy(&scratch)
	a := secret.arena_allocator(&scratch)
	result, err := resolve_config_in(o, encrypted, env, a)
	if err.kind == .Out_Of_Memory do return {}, fault.out_of_memory()
	if err.kind != .None do return {}, fault.fail(err.code, err.text, err.cause, err.kind, allocator)
	fields := [?]^string{&result.config_file, &result.profile, &result.organization_id, &result.project_id,
		&result.endpoints.base, &result.endpoints.api, &result.endpoints.identity}
	for field, i in fields {
		owned, ae := strings.clone(field^, allocator)
		if ae != nil {
			for previous in fields[:i] do delete(previous^, allocator)
			return {}, fault.out_of_memory()
		}
		field^ = owned
	}
	return result, {}
}

destroy_config :: proc(cfg: ^Runtime_Config, a: mem.Allocator) {
	fields := [?]string{cfg.config_file, cfg.profile, cfg.organization_id, cfg.project_id,
		cfg.endpoints.base, cfg.endpoints.api, cfg.endpoints.identity}
	for field in fields do delete(field, a)
	cfg^ = {}
}

resolve_config_in :: proc(o: Config_Options, encrypted: map[string]string, env: app.Environment, a: mem.Allocator) -> (Runtime_Config, fault.Error) {
	c := Runtime_Config{
		config_file = first_nonempty(o.config_file, env_get(env, "KINKO_BWS_CONFIG_FILE"), encrypted["sync.bws.config_file"]),
		profile = first_nonempty(o.profile, env_get(env, "KINKO_BWS_PROFILE"), encrypted["sync.bws.profile"], "default"),
		organization_id = first_nonempty(o.organization_id, env_get(env, "KINKO_BWS_ORGANIZATION_ID"), encrypted["sync.bws.organization_id"]),
		project_id = first_nonempty(o.project_id, env_get(env, "KINKO_BWS_PROJECT_ID"), encrypted["sync.bws.project_id"]),
	}
	if c.config_file == "" {
		if home := env_get(env, "HOME"); home != "" {
			dir, de := storage.join_path(home, ".bws", a)
			if de != nil do return {}, fault.out_of_memory()
			candidate, ae := storage.join_path(dir, "config", a)
			if ae != nil do return {}, fault.out_of_memory()
			_, e := storage.lstat(nil, candidate, a)
			if e.kind == .Out_Of_Memory do return {}, e
			if e.kind == .None do c.config_file = candidate
		}
	}
	values: map[string]string
	if c.config_file != "" {
		parsed, e := read_config_file(c.config_file, c.profile, a)
		if e.kind != .None do return {}, e
		values = parsed
	}
	if c.organization_id == "" do c.organization_id = values["organization_id"]
	if c.project_id == "" do c.project_id = values["project_id"]
	server := first_nonempty(o.server_url, env_get(env, "KINKO_BWS_SERVER_URL"), encrypted["sync.bws.server_url"])
	endpoints, e := configured_endpoints(server, values, o.allow_test_loopback, a)
	if e.kind != .None do return {}, e
	c.endpoints = endpoints
	c.identity = derive_identity(endpoints, c.organization_id, c.project_id)
	return c, {}
}

configured_endpoints :: proc(server: string, values: map[string]string, loopback: bool, a: mem.Allocator) -> (Endpoints, fault.Error) {
	urls: [3]URL
	if server != "" {
		url, e := parse_url(server, a)
		if e.kind != .None do return {}, fault.wrap(e, "parse BWS server URL", a)
		urls[0] = url
		for suffix, i in ([?]string{"/api", "/identity"}) {
			urls[i + 1] = url
			path, ae := strings.concatenate({strings.trim_right(url.path, "/"), suffix}, a)
			if ae != nil do return {}, fault.out_of_memory()
			urls[i + 1].path = path
			urls[i + 1].raw_path, urls[i + 1].query, urls[i + 1].fragment = "", "", ""
		}
	} else {
		inputs := [?]string{
			first_nonempty(values["server_base"], "https://vault.bitwarden.com"),
			first_nonempty(values["server_api"], "https://api.bitwarden.com"),
			first_nonempty(values["server_identity"], "https://identity.bitwarden.com"),
		}
		parts: [6]string
		count := 0
		for input, i in inputs {
			url, e := parse_url(input, a)
			if e.kind == .Out_Of_Memory do return {}, e
			if e.kind != .None {
				parts[count], parts[count + 1] = "\n" if count > 0 else "", e.text
				count += 2
			}
			urls[i] = url
		}
		if count > 0 {
			text, ae := strings.concatenate(parts[:count], a)
			if ae != nil do return {}, fault.out_of_memory()
			return {}, fault.wrap(fault.fail(1, text, allocator = a), "parse BWS endpoints", a)
		}
	}
	result: Endpoints
	outputs := [?]^string{&result.base, &result.api, &result.identity}
	for name, i in ([?]string{"base", "api", "identity"}) {
		endpoint, e := canonical_endpoint(name, urls[i], loopback, a)
		if e.kind != .None do return {}, e
		outputs[i]^ = endpoint
	}
	return result, {}
}
