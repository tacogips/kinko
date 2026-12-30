#+build darwin, linux
package main

import "base:runtime"
import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:strings"

import "../../../src/app"
import "../../../src/cli"
import "../../../src/fault"
import "../../../src/folder"
import "../../../src/process"
import "../../../src/session"
import "../../../src/storage"
import sync_run "../../../src/sync/run"

main :: proc() {
	cli.install_sigpipe()
	refuse := os.get_env("KINKO_TEST_FAIL_RENAME", context.allocator)
	seen := Seen{refuse = refuse == "1"}
	delete(refuse)
	code := run_main(os.args[1:], &seen)
	fmt.eprintf("\nconfig publications %d\n", seen.config)
	if code != 0 do os.exit(code)
}

Seen :: struct { pending, refuse: bool, config: int }

observe :: proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
	s := cast(^Seen)data
	// The directory is opened only after the preceding rename succeeds.
	if s.pending && step == .Open_Dir do s.config += 1
	s.pending = step == .Rename && strings.has_suffix(path, "/" + storage.CONFIG_FILE)
	return 5 if s.pending && s.refuse else 0 // EIO
}

// The OS store and all invocation state are destroyed before os.exit.
@(private)
run_main :: proc(args: []string, seen: ^Seen) -> int {
	stderr := app.Output{file = os.stderr, name = "/dev/stderr"}
	snapshot: virtual.Arena
	if virtual.arena_init_growing(&snapshot) != nil {
		return report_failure(&stderr, fault.out_of_memory())
	}
	defer virtual.arena_destroy(&snapshot)
	env, err := cli.capture_environment(virtual.arena_allocator(&snapshot))
	if err.kind != .None do return report_failure(&stderr, err)

	rt := app.Runtime{
		stdin = {file = os.stdin, name = "/dev/stdin"},
		stdout = {file = os.stdout, name = "/dev/stdout"},
		stderr = stderr,
		env = env,
	}
	defer app.destroy_input(&rt.stdin)
	heap := runtime.heap_allocator()
	os_store: session.OS_Store
	store := session.os_store_init(&os_store, &rt.env, heap)
	defer session.os_store_destroy(&os_store)
	sys := storage.system()
	sys.data, sys.fault = seen, observe
	session_env := session.Env{store = store, sys = &sys}
	services := cli.Services{
		env = &session_env, folders = folder.os_deps(), providers = cli.PROVIDERS[:],
		runner = process.RUNNER, backing = heap, sync_direction = sync_run.sync_direction,
	}
	return report_failure(&rt.stderr, cli.run(args, &services, &rt))
}

@(private)
report_failure :: proc(stderr: ^app.Output, failure: fault.Error) -> int {
	err := failure
	defer fault.destroy(&err)
	if err.kind == .None do return 0
	text := err.text
	if text == "" do text = "command failed" if err.cause == "" else err.cause
	write_err := app.write(stderr, transmute([]byte)text)
	if write_err.kind == .None do write_err = app.write(stderr, transmute([]byte)string("\n"))
	fault.destroy(&write_err)
	return fault.exit_status(err)
}
