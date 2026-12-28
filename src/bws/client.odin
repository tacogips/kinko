package bws

import "core:fmt"
import "core:mem"
import "core:strings"
import "../app"
import "../fault"
import "../gostd"
import "../process"
import "../provider"
import "../secret"

ACCESS_TOKEN :: "KINKO_BWS_ACCESS_TOKEN"
CALL_TIMEOUT_NS :: 30_000_000_000
STDOUT_LIMIT :: 256 << 20
EXACT_VERSION :: "2.0.0"

Client :: struct {
	path, token: string,
	timeout: i64,
	stdout_limit: int,
	runner: process.Runner,
	env: app.Environment,
	endpoints: Endpoints,
}

resolve_token :: proc(env: app.Environment, shared: map[string]string, stderr: app.Output) -> (string, fault.Error) {
	out := stderr
	token := env_get(env, ACCESS_TOKEN)
	shared_token := shared[ACCESS_TOKEN]
	if token != "" {
		if shared_token != "" do app.write_quiet(&out, transmute([]byte)string("NOTICE: KINKO_BWS_ACCESS_TOKEN is set; the shared secret of the same name is ignored.\n"))
		return token, {}
	}
	if shared_token != "" do return shared_token, {}
	return "", fault.fixed(11, "BWS access token is required from KINKO_BWS_ACCESS_TOKEN or the shared secret of the same name.")
}

// Only the binary path is owned by a. Other fields borrow their inputs.
new_client :: proc(token: string, env: app.Environment, endpoints: Endpoints, stderr: app.Output, runner: process.Runner, local: bool, a: mem.Allocator) -> (Client, fault.Error) {
	out := stderr
	if !local {
		if token == "" do return {}, fault.fixed(1, "BWS access token must not be empty")
		if env_get(env, "BWS_ACCESS_TOKEN") != "" {
			app.write_quiet(&out, transmute([]byte)string("NOTICE: parent BWS_ACCESS_TOKEN is ignored for kinko sync.\n"))
		}
	}
	binary := env_get(env, "KINKO_BWS_BIN")
	if binary == "" do binary = "bws"
	path, err := process.find_program(binary, env.vars, a)
	if err.kind != .None {
		prefix := "bws binary missing" if local else "bws binary missing: install the Bitwarden Secrets Manager CLI or set KINKO_BWS_BIN"
		return {}, fault.wrap(err, prefix, a)
	}
	return {path, token, CALL_TIMEOUT_NS, STDOUT_LIMIT, runner, env, endpoints}, {}
}

@(private)
call :: proc(c: ^Client, args: []string, sensitive: string, mutation, version: bool, scratch, a: mem.Allocator) -> ([]byte, provider.Fault) {
	if c == nil || c.runner.run == nil || c.path == "" || c.timeout <= 0 {
		return nil, {err = fault.fixed(1, "BWS client is not initialized"), class = .Refused}
	}
	home: string
	defer if home != "" do remove_home(home)
	env, ee := isolated_environment(c, &home, scratch)
	if ee.kind != .None {
		detail, re := redact(ee.text, c.token, sensitive, scratch)
		if ee.kind == .Out_Of_Memory || re != nil do return nil, {err = fault.out_of_memory(), class = .Rejected}
		return nil, {err = provider.message(1, {"prepare isolated BWS environment: ", detail}, a), class = .Rejected}
	}
	suffix := [?]string{"--output", "json", "--color", "no"}
	count := 1 + len(args) + (0 if version else len(suffix))
	argv, ae := make([]string, count, scratch)
	if ae != nil do return nil, {err = fault.out_of_memory(), class = .Rejected}
	argv[0] = c.path
	copy(argv[1:], args)
	if !version do copy(argv[1 + len(args):], suffix[:])
	// Own and wipe all wire operands, including a legacy mutation value.
	for arg, i in argv {
		cloned, ce := strings.clone(arg, scratch)
		if ce != nil do return nil, {err = fault.out_of_memory(), class = .Rejected}
		argv[i] = cloned
	}
	result := c.runner.run(c.runner.data, {path = c.path, argv = argv, env = env, timeout_ns = c.timeout, stdout_limit = c.stdout_limit}, scratch, scratch)
	if result.failure == .None && result.code == 0 do return result.stdout, {}
	return nil, call_error(c, result, sensitive, mutation, version, scratch, a)
}

call_error :: proc(c: ^Client, r: process.Result, sensitive: string, mutation, version: bool, scratch, a: mem.Allocator) -> provider.Fault {
	if r.failure == .Timeout {
		duration: [64]byte
		return {err = provider.message(1, {"bws command timed out after ", gostd.format_duration(c.timeout, duration[:])}, a), class = .Timeout}
	}
	class := provider.Class.Rejected
	status := r.text
	if r.failure == .Too_Large || r.failure == .Io {
		if mutation do class = .Bad_Response
		if status == "out of memory" do return {err = fault.out_of_memory(), class = class}
	}
	buf: [80]byte
	if r.failure == .Too_Large do status = fmt.bprintf(buf[:], "output exceeds %d bytes", c.stdout_limit)
	raw_stderr := string(r.stderr)
	display := ""
	if !r.stderr_truncated && r.failure != .Too_Large && r.failure != .Io {
		redacted, re := redact(raw_stderr, c.token, sensitive, scratch)
		if re != nil do return {err = fault.out_of_memory(), class = class}
		display = gostd.trim_space(redacted)
	}
	redacted_status, se := redact(status, c.token, sensitive, scratch)
	if se != nil do return {err = fault.out_of_memory(), class = class}
	if r.stderr_truncated && r.failure != .Too_Large && r.failure != .Io do display = "error output exceeds 1048576 bytes"
	prefix := "bws command failed: "
	detail := [?]string{display, ": ", redacted_status}
	parts := detail[2:] if display == "" else detail[:]
	if version {
		prefix = "bws command failed while inspecting version: "
		if display != "" && !r.stderr_truncated do parts = detail[:1]
	}
	text, te := strings.concatenate(parts, scratch)
	if te != nil do return {err = fault.out_of_memory(), class = class}
	seconds: i64
	if r.failure != .Too_Large && r.failure != .Io {
		inspect := text
		if r.stderr_truncated {
			joined, je := strings.concatenate({raw_stderr, ": ", redacted_status}, scratch)
			if je != nil do return {err = fault.out_of_memory(), class = class}
			inspect = joined
		}
		transient: bool
		transient, seconds = provider.classify_text(inspect)
		if transient do class = .Transient
	}
	return {err = provider.message(1, {prefix, text}, a), class = class, retry_after_s = seconds}
}

inspect_version :: proc(c: ^Client, backing, a: mem.Allocator) -> (string, bool, provider.Fault) {
	scratch: secret.Arena
	secret.arena_init(&scratch, backing)
	defer secret.arena_destroy(&scratch)
	s := secret.arena_allocator(&scratch)
	stdout, e := call(c, {"--version"}, "", false, true, s, a)
	if e.err.kind != .None do return "", false, e
	raw := gostd.trim_space(string(stdout))
	version := raw
	if strings.has_prefix(version, "bws") do version = gostd.trim_space(version[3:])
	if version == "" || strings.index_any(version, " \t\r\n") >= 0 {
		safe, re := redact(raw, c.token, "", s)
		if re != nil do return "", false, {err = fault.out_of_memory(), class = .Rejected}
		q, qe := gostd.quote(safe, s)
		if qe != nil do return "", false, {err = fault.out_of_memory(), class = .Rejected}
		return "", false, {err = provider.message(1, {"unrecognized BWS CLI version output ", q}, a), class = .Rejected}
	}
	// Compare the raw version, but keep only the redacted text for later diagnostics.
	safe, re := redact(version, c.token, "", s)
	if re != nil do return "", false, {err = fault.out_of_memory(), class = .Rejected}
	owned, oe := strings.clone(safe, a)
	if oe != nil do return "", false, {err = fault.out_of_memory(), class = .Rejected}
	return owned, version == EXACT_VERSION, {}
}
