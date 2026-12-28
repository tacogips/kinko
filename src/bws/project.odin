package bws

import "core:mem"
import "core:strings"
import "../app"
import "../fault"
import "../gostd"
import "../provider"
import "../secret"

PROJECT_FLAG :: "project-id"
PROJECT_ENV :: "KINKO_BWS_PROJECT_ID"
PROJECT_KEY :: "sync.bws.project_id"
MISSING_PROJECT :: "BWS project id is required unless exactly one project is accessible."
BOOTSTRAP_PROJECT :: "BWS project id is required from --project-id, KINKO_BWS_PROJECT_ID, config key sync.bws.project_id, or an access token with exactly one project."

// Returns an owned ID. Lookup failures use the same provider text as the command.
resolve_project :: proc(client: ^Client, env: app.Environment, config: map[string]string, flag: string, stderr: app.Output, allocator: mem.Allocator) -> (string, fault.Error) {
	return resolve_project_backed(client, env, config, flag, stderr, allocator, allocator)
}

@(private)
resolve_project_backed :: proc(client: ^Client, env: app.Environment, config: map[string]string, flag: string, stderr: app.Output, backing, allocator: mem.Allocator) -> (string, fault.Error) {
	id := first_nonempty(flag, env_get(env, PROJECT_ENV), config[PROJECT_KEY])
	if id != "" {
		owned, ae := strings.clone(id, allocator)
		if ae != nil do return "", fault.out_of_memory()
		return owned, {}
	}
	return discover_project(client, true, stderr, backing, allocator)
}

discover_project :: proc(c: ^Client, bootstrap: bool, stderr: app.Output, backing, a: mem.Allocator) -> (string, fault.Error) {
	scratch: secret.Arena
	secret.arena_init(&scratch, backing)
	defer secret.arena_destroy(&scratch)
	s := secret.arena_allocator(&scratch)
	projects, f := list_projects(c, s, a)
	if f.err.kind != .None do return "", provider_error("Could not list BWS projects.", f.err, a)
	if len(projects) != 1 {
		if bootstrap do return "", fault.fixed(11, BOOTSTRAP_PROJECT)
		return "", fault.fixed(11, MISSING_PROJECT)
	}
	if bootstrap {
		out := stderr
		notice, ne := strings.concatenate({"NOTICE: using the only accessible BWS project ", projects[0].id, ".\n"}, s)
		if ne != nil do return "", fault.out_of_memory()
		app.write_quiet(&out, transmute([]byte)notice)
	}
	id, ae := strings.clone(projects[0].id, a)
	if ae != nil do return "", fault.out_of_memory()
	return id, {}
}

// Consumes e. The returned diagnostic is independent of e's allocator.
provider_error :: proc(heading: string, e: fault.Error, a: mem.Allocator) -> fault.Error {
	old := e
	defer fault.destroy(&old)
	if e.kind == .Out_Of_Memory do return fault.out_of_memory(16)
	detail := gostd.trim_space(e.text)
	sep := " " if detail != "" else ""
	return provider.message(16, {heading, sep, detail}, a)
}
