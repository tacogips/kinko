package bws

import "core:crypto"
import "core:fmt"
import "core:mem"
import "core:strings"
import "../fault"
import "../provider"
import "../secret"

Doctor_Checks :: struct {
	checks: [14]provider.Check,
	count: int,
}

add_check :: proc(list: ^Doctor_Checks, name, status, detail: string) {
	list.checks[list.count] = {name, status, detail, ""}
	list.count += 1
}

doctor :: proc(h: ^provider.Doctor_Host, options: provider.Doctor_Options, allocator: mem.Allocator) -> fault.Error {
	if options.provider != "bws" do return fault.fixed(11, "Doctor provider mode requires --provider=bws.")
	if options.check_write && (!options.online || !options.yes) {
		return fault.fixed(11, "--check-write requires both --online and --yes.")
	}
	if h == nil || h.open == nil || h.close == nil || h.path_map_count == nil || h.backing.procedure == nil {
		return fault.fixed(1, "BWS doctor host is not initialized")
	}
	scratch: secret.Arena
	secret.arena_init(&scratch, h.backing)
	defer secret.arena_destroy(&scratch)
	checks: Doctor_Checks
	e := doctor_checks(h, options, &checks, secret.arena_allocator(&scratch), allocator)
	oe := print_doctor(&h.stdout, checks.checks[:checks.count], options.json, allocator)
	if oe.kind != .None {
		fault.destroy(&e)
		return oe
	}
	if e.kind == .None do return {}
	defer fault.destroy(&e)
	return fault.fail(e.code, e.text, e.cause, e.kind, allocator)
}

doctor_checks :: proc(h: ^provider.Doctor_Host, options: provider.Doctor_Options, checks: ^Doctor_Checks, scratch, a: mem.Allocator) -> fault.Error {
	snapshot, e := h.open(h.data)
	if e.kind != .None do return e
	if snapshot == nil do return fault.fixed(1, "BWS doctor snapshot is not initialized")
	defer h.close(h.data, snapshot)
	config, ce := resolve_config({}, snapshot.config, h.env, scratch)
	if ce.kind != .None do return fault.clone(ce, a)
	profile, pe := strings.concatenate({"profile=", config.profile}, scratch)
	if pe != nil do return fault.out_of_memory()
	add_check(checks, "config", "ok", profile)
	add_check(checks, "endpoint", "ok", config.endpoints.api)
	if config.project_id == "" do add_check(checks, "project", "warning", "project id is not configured")
	state := "absent"
	if snapshot.state_format != 0 {
		buf: [48]byte
		owned, ae := strings.clone(fmt.bprintf(buf[:], "format=%d", snapshot.state_format), scratch)
		if ae != nil do return fault.out_of_memory()
		state = owned
	}
	add_check(checks, "state", "ok", state)
	maps, me := h.path_map_count(snapshot)
	if me.kind != .None do return me
	buf: [48]byte
	map_count, ma := strings.clone(fmt.bprintf(buf[:], "count=%d", maps), scratch)
	if ma != nil do return fault.out_of_memory()
	add_check(checks, "path-maps", "ok", map_count)
	// The first version call is intentionally local and carries an empty token.
	local, le := new_client("", h.env, config.endpoints, h.stderr, h.runner, true, scratch)
	if le.kind != .None do return provider_error("BWS binary/version check failed.", le, a)
	version, exact, vf := inspect_version(&local, h.backing, scratch)
	if vf.err.kind != .None do return provider_error("BWS binary/version check failed.", vf.err, a)
	add_check(checks, "binary-version", "ok" if exact else "warning", version)
	add_check(checks, "transport", "warning", "value-safe mutation transport is not compiled; read and revision-checked delete are available")
	token, te := resolve_token(h.env, snapshot.shared, h.stderr)
	if te.kind != .None {
		add_check(checks, "credentials", "failed", "missing-credentials")
		if options.online do return te
		add_check(checks, "credentials", "warning", "not configured")
		return {}
	}
	client, ne := new_client(token, h.env, config.endpoints, h.stderr, h.runner, false, scratch)
	if ne.kind != .None do return provider_error("BWS binary/version check failed.", ne, a)
	checked_version, checked_exact, cf := inspect_version(&client, h.backing, scratch)
	if cf.err.kind != .None do return provider_error("BWS binary/version check failed.", cf.err, a)
	if !options.online do return {}
	projects_scratch: secret.Arena
	secret.arena_init(&projects_scratch, h.backing)
	defer secret.arena_destroy(&projects_scratch)
	projects, pf := list_projects(&client, secret.arena_allocator(&projects_scratch), a)
	if pf.err.kind != .None {
		category := classify_doctor_error(pf.err)
		add_check(checks, "online-auth", "failed", category)
		return diagnostic_error(category, pf.err, a)
	}
	add_check(checks, "online-auth", "ok", "accepted")
	project := config.project_id
	if project == "" && len(projects) == 1 do project = projects[0].id
	assigned := false
	for item in projects {
		if project != "" && project == item.id do assigned = true
	}
	if !assigned {
		category :: "project-not-found-or-unassigned"
		add_check(checks, "project-access", "failed", category)
		return diagnostic_error(category, {}, a)
	}
	adapter := Adapter{
		client = client, version = checked_version, exact = checked_exact, project = project,
		stderr = h.stderr, backing = h.backing,
	}
	p := adapter_provider(&adapter, {})
	batch, lf := p.list(p.data, a)
	provider.destroy_batch(&batch)
	if lf.err.kind != .None {
		category := classify_doctor_error(lf.err)
		if category == "provider-failure" do category = "read-forbidden"
		add_check(checks, "online-read", "failed", category)
		return diagnostic_error(category, lf.err, a)
	}
	add_check(checks, "project-access", "ok", "assigned")
	add_check(checks, "online-read", "ok", "allowed")
	if !options.check_write {
		add_check(checks, "online-write", "warning", "unknown-not-tested")
		return {}
	}
	check, we := run_write_canary(&p, project, h.random, h.random_data, scratch)
	checks.checks[checks.count] = check
	checks.count += 1
	if we.kind != .None do return diagnostic_error("write-check-failed", we, a)
	return {}
}

classify_doctor_error :: proc(e: fault.Error) -> string {
	if e.kind == .None do return "ok"
	groups := [?][]string{
		{"no access token", "access token is required", "missing credential", "not configured"},
		{"unauthorized", "authentication", "invalid token", "expired token", "status 401"},
		{"x509", "certificate", "tls", "clock skew", "not yet valid"},
		{"project not found", "not assigned", "status 404"},
		{"forbidden", "permission", "status 403"},
	}
	categories := [?]string{"missing-credentials", "rejected-or-expired-token", "tls-or-clock-failure", "project-not-found-or-unassigned", "read-forbidden"}
	for group, i in groups {
		for marker in group {
			if provider.marker_index(e.text, marker) >= 0 do return categories[i]
		}
	}
	return "provider-failure"
}

diagnostic_error :: proc(category: string, cause: fault.Error, a: mem.Allocator) -> fault.Error {
	old := cause
	defer fault.destroy(&old)
	e := provider.message(16, {"BWS online diagnostic failed: ", category, "."}, a)
	if e.kind == .Out_Of_Memory do return e
	e.cause, _ = strings.clone(cause.text, a)
	if cause.text != "" && e.cause == "" {
		fault.destroy(&e)
		return fault.out_of_memory(16)
	}
	return e
}

run_write_canary :: proc(p: ^provider.Provider, project: string, random: proc(data: rawptr, out: []byte) -> bool, random_data: rawptr, allocator: mem.Allocator) -> (provider.Check, fault.Error) {
	check := provider.Check{name = "write-canary", status = "failed"}
	f := provider.require(p, {.Read, .Reread, .Write, .Delete}, allocator)
	if f.err.kind != .None {
		check.detail = "value-safe mutation capability unavailable"
		return check, f.err
	}
	if project == "" {
		check.detail = "project id is required"
		return check, fault.fixed(1, "project id is required")
	}
	bytes: [16]byte
	defer crypto.zero_explicit(&bytes[0], len(bytes))
	if random == nil || !random(random_data, bytes[:]) {
		return check, fault.fixed(1, "generate doctor canary identity: random source failed")
	}
	name: [29]byte
	copy(name[:], "kinko_doctor_")
	value: [16]byte
	defer crypto.zero_explicit(&value[0], len(value))
	hex := "0123456789abcdef"
	for b, i in bytes[:8] do name[13 + 2*i], name[14 + 2*i] = hex[b >> 4], hex[b & 15]
	for b, i in bytes[8:] do value[2*i], value[2*i + 1] = hex[b >> 4], hex[b & 15]
	m := provider.Mutation{name = string(name[:]), value = string(value[:]), metadata = "kinko doctor value-safe write canary"}
	created, cf := p.create(p.data, m, allocator)
	if cf.err.kind != .None || len(created.records) != 1 || created.records[0].id == "" {
		provider.destroy_batch(&created)
		check.detail = "canary create failed"
		if cf.err.kind != .None do return check, cf.err
		return check, fault.fixed(1, "canary create returned no cleanup id")
	}
	id := created.records[0].id
	owned, ae := strings.clone(id, allocator)
	if ae != nil {
		remove := p.remove(p.data, id, allocator)
		fault.destroy(&remove.err)
		provider.destroy_batch(&created)
		return check, fault.out_of_memory()
	}
	provider.destroy_batch(&created)
	check.cleanup_id = owned
	readback, rf := p.reread(p.data, owned, allocator)
	provider.destroy_batch(&readback)
	if rf.err.kind != .None {
		check.detail = "canary read-back failed; cleanup required"
		return check, rf.err
	}
	df := p.remove(p.data, owned, allocator)
	if df.err.kind != .None {
		check.detail = "canary delete failed; cleanup required"
		return check, df.err
	}
	delete(owned, allocator)
	return {"write-canary", "ok", "create/read/delete succeeded", ""}, {}
}
