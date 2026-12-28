#+build darwin, linux
package main

import "base:runtime"
import "core:mem/virtual"
import "core:os"

import "app"
import "cli"
import "fault"
import "folder"
import "process"
import "session"
import "storage"
import sync_run "sync/run"

main :: proc() {
	cli.install_sigpipe()
	code := run_main(os.args[1:])
	if code != 0 do os.exit(code)
}

// The OS store and all invocation state are destroyed before os.exit.
@(private)
run_main :: proc(args: []string) -> int {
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
