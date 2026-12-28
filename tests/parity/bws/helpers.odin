package parity_bws

import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "../../../src/app"
import "../../../src/bws"
import "../../../src/fault"
import "../../../src/process"
import "../../../src/provider"
import "../../../src/storage"
import fake "../../fixture/fake_bws"

ROW :: `{"id":"id-ITEM","organizationId":"org","projectId":"fixture-project","key":"ITEM","value":"fixture-remote","note":"{}","revisionDate":"r1"}`

Script :: struct {
	t: ^testing.T,
	stdout, stderr, status, expect_config: string,
	expect: []string,
	failure: process.Failure,
	code, calls: int,
	truncated, inspect_home: bool,
	homes: [dynamic]string,
}

script_run :: proc(data: rawptr, r: process.Request, scratch, _: mem.Allocator) -> process.Result {
	s := (^Script)(data)
	s.calls += 1
	if s.expect != nil {
		testing.expect_value(s.t, len(r.argv), len(s.expect))
		for item, i in r.argv[:min(len(r.argv), len(s.expect))] do testing.expect_value(s.t, item, s.expect[i])
	}
	testing.expect(s.t, r.stdin == nil)
	if s.inspect_home {
		env := app.Environment{vars = r.env}
		home, _ := app.env_lookup(&env, "HOME")
		config, _ := app.env_lookup(&env, "BWS_CONFIG_FILE")
		profile, _ := app.env_lookup(&env, "BWS_PROFILE")
		token, _ := app.env_lookup(&env, "BWS_ACCESS_TOKEN")
		parent, found := app.env_lookup(&env, "PARENT_ONLY_MARKER")
		testing.expect(s.t, !found && parent == "")
		testing.expect_value(s.t, token, fake.TOKEN)
		testing.expect_value(s.t, profile, "default")
		testing.expect(s.t, home != "" && strings.has_prefix(config, home))
		if s.expect_config != "" {
			bytes, e := storage.read_file(nil, config, scratch)
			testing.expect_value(s.t, e.kind, fault.Kind.None)
			testing.expect_value(s.t, string(bytes), s.expect_config)
		}
		h, ae := strings.clone(home, context.allocator)
		testing.expect(s.t, ae == nil)
		if _, err := append(&s.homes, h); err != nil do testing.expect(s.t, false)
	}
	out, oe := slice.clone(transmute([]byte)s.stdout, scratch)
	err, ee := slice.clone(transmute([]byte)s.stderr, scratch)
	if oe != nil || ee != nil do return {failure = .Io, text = "out of memory"}
	return {stdout = out, stderr = err, text = s.status, failure = s.failure, code = s.code, stderr_truncated = s.truncated}
}

script_client :: proc(s: ^Script, dir: string) -> bws.Client {
	env, ae := make([]string, 2, context.temp_allocator)
	assert(ae == nil)
	env[0] = fmt.tprintf("TMPDIR=%s", dir)
	env[1] = "PARENT_ONLY_MARKER=sentinel"
	return {path = "fixture-bin", token = fake.TOKEN, timeout = bws.CALL_TIMEOUT_NS, stdout_limit = bws.STDOUT_LIMIT,
		runner = {s, script_run}, env = {vars = env}, endpoints = {"https://vault.example", "https://api.example", "https://identity.example"}}
}

check_homes :: proc(s: ^Script) {
	for home, i in s.homes {
		_, e := storage.lstat(nil, home, context.allocator)
		testing.expect_value(s.t, e.kind, fault.Kind.Not_Exist)
		fault.destroy(&e)
		for previous in s.homes[:i] do testing.expect(s.t, previous != home)
	}
	for home in s.homes do delete(home, context.allocator)
	delete(s.homes)
	s.homes = {}
}

test_root :: proc(t: ^testing.T) -> string {
	dir, e := os.make_directory_temp("", "kinko-bws-test-*", context.allocator)
	testing.expect(t, e == nil)
	return dir
}

drop_root :: proc(dir: string) {
	_ = os.remove_all(dir)
	delete(dir, context.allocator)
}

expect_fault :: proc(t: ^testing.T, result: provider.Fault, cls: provider.Class, message: string) {
	e := result.err
	defer fault.destroy(&e)
	testing.expect_value(t, result.class, cls)
	testing.expect_value(t, e.text, message)
}

fixture_settings :: proc(dir, binary: string, warning: ^strings.Builder) -> provider.Settings {
	env, ae := make([]string, 6, context.temp_allocator)
	assert(ae == nil)
	env[0] = fmt.tprintf("TMPDIR=%s", dir)
	env[1] = fmt.tprintf("HOME=%s", dir)
	env[2] = fmt.tprintf("KINKO_BWS_BIN=%s", binary)
	env[3] = "KINKO_BWS_ACCESS_TOKEN=" + fake.TOKEN
	env[4] = "PARENT_ONLY_MARKER=fixture-parent-only"
	env[5] = "KINKO_BWS_PROJECT_ID=fixture-project"
	return {env = {vars = env}, stderr = {stream = strings.to_stream(warning)}, runner = process.RUNNER, backing = context.allocator}
}
