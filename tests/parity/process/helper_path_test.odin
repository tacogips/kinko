#+test
#+build darwin, linux
package parity_process

import "core:fmt"
import "core:os"
import "core:testing"

import "../../../src/process"
import "../../fixture"

@(test)
helper_path_uses_only_the_executable_installation :: proc(t: ^testing.T) {
	a := context.temp_allocator
	probe := os.get_env("KINKO_TEST_PROCESS_PROBE", a)
	if !testing.expect(t, probe != "", "package_checks must build process_probe") do return
	b: fixture.Bench
	fixture.make_runtime(t, &b)
	root, root_err := os.get_absolute_path(b.root, a)
	if !testing.expect(t, root_err == nil) do return
	defer delete(root, a)
	bin := fmt.tprintf("%s/bin", root)
	libexec := fmt.tprintf("%s/libexec", root)
	elsewhere := fmt.tprintf("%s/elsewhere", root)
	exec_perm := os.Permissions{.Read_User, .Write_User, .Execute_User}
	for dir in ([3]string{bin, libexec, elsewhere}) {
		if !testing.expect(t, os.mkdir(dir, exec_perm) == nil) do return
	}
	program := fmt.tprintf("%s/probe", bin)
	link := fmt.tprintf("%s/probe-link", elsewhere)
	if !testing.expect(t, os.copy_file(program, probe) == nil && os.chmod(program, exec_perm) == nil) do return
	if !testing.expect(t, os.symlink(program, link) == nil) do return
	path_var := fmt.tprintf("PATH=%s", elsewhere)
	here := fmt.tprintf("%s/helper", bin)
	there := fmt.tprintf("%s/helper", libexec)
	outside := fmt.tprintf("%s/helper", elsewhere)
	for c in ([?]struct { name: string, here, there, outside: bool, want: string }{
		{"absent", false, false, false, ""},
		{"beside the executable", true, false, false, here},
		{"only libexec", false, true, false, there},
		{"both installation locations", true, true, false, here},
		{"only PATH", false, false, true, ""},
		{"only working directory", false, false, true, ""},
	}) {
		if c.here && !testing.expect(t, os.write_entire_file(here, "", exec_perm) == nil) do return
		if c.there && !testing.expect(t, os.write_entire_file(there, "", exec_perm) == nil) do return
		if c.outside && !testing.expect(t, os.write_entire_file(outside, "", exec_perm) == nil) do return
		env := []string{path_var} if c.name == "only PATH" else nil
		cwd := elsewhere if c.name == "only working directory" else b.root
		check_helper_lookup(t, link, cwd, env, c.want, c.name)
		if c.here do testing.expect(t, os.remove(here) == nil)
		if c.there do testing.expect(t, os.remove(there) == nil)
		if c.outside do testing.expect(t, os.remove(outside) == nil)
	}
	if !testing.expect(t, os.mkdir(here, exec_perm) == nil) do return
	check_helper_lookup(t, program, b.root, nil, "", "directory")
	if !testing.expect(t, os.remove(here) == nil) do return
	if !testing.expect(t, os.write_entire_file(here, "", {.Read_User}) == nil) do return
	check_helper_lookup(t, program, b.root, nil, "", "non-executable file")
	if !testing.expect(t, os.write_entire_file(there, "", exec_perm) == nil) do return
	check_helper_lookup(t, program, b.root, nil, there, "non-executable sibling with libexec fallback")
}

check_helper_lookup :: proc(t: ^testing.T, probe, cwd: string, env: []string, want, label: string) {
	a := context.temp_allocator
	result := process.run_captured(nil, {
		path = probe, argv = {probe, "helper-path", "helper", cwd}, env = env,
		timeout_ns = 5_000_000_000, stdout_limit = 4096,
	}, a, a)
	testing.expectf(t, result.failure == .None && result.code == (1 if want == "" else 0) &&
		string(result.stdout) == want, "%s: code %d, stdout %q, error %s", label, result.code, result.stdout, result.text)
}
