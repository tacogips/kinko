#+test
package parity_folder

import "base:runtime"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"

import "../../../src/fault"
import "../../../src/folder"
import "../../../src/process"
import "../../../src/secret"
import "../../../src/storage"
import "../../fixture"
import "../../fixture/folders"

_ :: process // The child helper runs only on POSIX.
_ :: secret

@(test)
TestRunFolderRemove_DeletesConfigAndStorageByDefault :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !add(t, &w) do return
	out := strings.builder_make(A())
	defer strings.builder_destroy(&out)
	w.rt.stdout.stream = strings.to_stream(&out)
	if !ok(t, folder.remove(&w.host, {name = NAME, yes = true})) do return
	testing.expect_value(t, strings.to_string(out), "folder removed: private\n")
	exists(t, w.storage_dir, false)
	check_records(t, &w, 0)
	read(t, w.ignore, "private/\n")
}

@(test)
TestRunFolderRemove_PreservesStorageWithKeepStorage :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !add(t, &w) do return
	ok(t, folder.remove(&w.host, {name = NAME, keep_storage = true}))
	exists(t, w.storage_dir, true)
	check_records(t, &w, 0)
	ok(t, folder.add(&w.host, NAME))
	check_records(t, &w, 1)
}

@(test)
TestRunFolderRemove_ConfirmsStorageDeletion :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !add(t, &w) do return
	out := strings.builder_make(A())
	defer strings.builder_destroy(&out)
	err := strings.builder_make(A())
	defer strings.builder_destroy(&err)
	w.rt.stdout.stream = strings.to_stream(&out)
	w.rt.stderr.stream = strings.to_stream(&err)
	reply := fixture.Script{bytes = "no\n"}
	fixture.script_input(&reply, &w.rt.stdin)
	ok(t, folder.remove(&w.host, {name = NAME}))
	testing.expect_value(t, strings.to_string(out), "aborted\n")
	testing.expect_value(t, strings.to_string(err), "Remove folder \"private\" and delete encrypted storage? [y/N]: ")
	exists(t, w.storage_dir, true)
	check_records(t, &w, 1)
	reply = {bytes = " YES \n"}
	fixture.script_input(&reply, &w.rt.stdin)
	ok(t, folder.remove(&w.host, {name = NAME}))
	exists(t, w.storage_dir, false)
	check_records(t, &w, 0)
}

@(test)
TestRunFolderRemove_RefusesMountedFolder :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !add(t, &w) || !ok(t, folders.set_mounted(&w.backend, w.point, true)) do return
	expect_error(t, folder.remove(&w.host, {name = NAME, yes = true}), "folder is mounted: private", 11)
	exists(t, w.storage_dir, true)
	check_records(t, &w, 1)
}

@(test)
TestRunFolderRemove_ReportsLeftoverStorageWhenStorageDeletionFails :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !add(t, &w) || !ok(t, storage.remove_tree(nil, w.storage_dir, A())) ||
	   !symlink(t, w.rt.opts.path, w.storage_dir) { return }
	err := folder.remove(&w.host, {name = NAME, yes = true})
	defer fault.destroy(&err)
	testing.expect_value(t, err.code, 13)
	for part in ([?]string{"folder registration removed but storage deletion failed", "folder storage path must not be a symlink", w.storage_dir}) {
		testing.expect(t, strings.contains(err.text, part))
	}
	exists(t, w.storage_dir, true)
	check_records(t, &w, 0)
}

Gate :: struct {
	w: ^folders.Workspace,
	entered, release: sync.Sema,
	op: string,
	err: fault.Error,
}

gate :: proc(ctx: rawptr, op: string) {
	g := (^Gate)(ctx)
	if op == g.op {
		sync.sema_post(&g.entered)
		sync.sema_wait(&g.release)
	}
}

@(test)
TestRunFolderRemove_BlocksConcurrentFolderAdd :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !add(t, &w) do return
	w.host.backing = runtime.heap_allocator()
	g := Gate{w = &w, op = "status"}
	w.backend.hook, w.backend.hook_ctx = gate, &g
	// lifetime: g and w remain live until the main thread posts release and joins.
	th := thread.create_and_start_with_poly_data(&g, proc(job: ^Gate) {
		job.err = folder.remove(&job.w.host, {name = NAME, yes = true})
	})
	if th == nil {
		testing.expect(t, false, "could not start remover")
		return
	}
	sync.sema_wait(&g.entered)
	expect_error(t, folder.add(&w.host, "second"), "vault mutation in progress", 12)
	sync.sema_post(&g.release)
	thread.destroy(th)
	ok(t, g.err)
	w.backend.hook = nil
	check_records(t, &w, 0)
	ok(t, folder.add(&w.host, "second"))
	check_records(t, &w, 1)
}

@(test)
TestRunFolderUnlock_SerializesMountTransition :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !add(t, &w) do return
	w.host.backing = runtime.heap_allocator()
	w.backend.allocator = runtime.heap_allocator()
	g := Gate{w = &w, op = "mount"}
	w.backend.hook, w.backend.hook_ctx = gate, &g
	// lifetime: g and w remain live until the main thread posts release and joins.
	th := thread.create_and_start_with_poly_data(&g, proc(job: ^Gate) {
		h: folder.Hold
		defer folder.destroy_hold(&job.w.host, &h)
		job.err = folder.open_folder(&job.w.host, NAME, &h)
		if job.err.kind == .None {
			_, job.err = folder.close_folder(&job.w.host, &h)
		}
	})
	if th == nil {
		testing.expect(t, false, "could not start mounter")
		return
	}
	sync.sema_wait(&g.entered)
	h: folder.Hold
	defer folder.destroy_hold(&w.host, &h)
	expect_error(t, folder.open_folder(&w.host, NAME, &h), "vault mutation in progress", 12)
	sync.sema_post(&g.release)
	thread.destroy(th)
	ok(t, g.err)
	testing.expect_value(t, w.backend.mounts, 1)
	testing.expect_value(t, w.backend.unmounts, 1)
}

owner_case :: proc(t: ^testing.T, args: []string) {
	when ODIN_OS == .Darwin || ODIN_OS == .Linux {
		executable := os.get_env("KINKO_TEST_FOLDER_OWNER", A())
		defer delete(executable, A())
		if !testing.expect(t, executable != "", "folder_owner program is required") do return
		w: folders.Workspace
		defer folders.teardown(&w)
		if !setup(t, &w) do return
		argv, ae := make([]string, 2+len(args), A())
		if !testing.expect(t, ae == nil) do return
		defer delete(argv, A())
		argv[0], argv[1] = executable, w.root
		copy(argv[2:], args)
		arena: secret.Arena
		secret.arena_init(&arena, A())
		defer secret.arena_destroy(&arena)
		a := secret.arena_allocator(&arena)
		r := process.run_captured(nil, {path = executable, argv = argv, timeout_ns = 10_000_000_000, stdout_limit = 1 << 20}, a, a)
		testing.expectf(t, r.failure == .None && r.code == 0, "%v %v %s", r.failure, r.code, string(r.stderr))
	} else {
		skip_case("requires POSIX signals")
	}
}

@(test)
TestRegisterFolderOwnerExitSignalsIncludesSighup :: proc(t: ^testing.T) {
	owner_case(t, {"before", "hup", "ignore"})
}

@(test)
TestRunFolderUnlockRegistersSignalHandlerBeforeMount :: proc(t: ^testing.T) {
	owner_case(t, {"during", "hup"})
}

detach_wait :: proc(ctx: rawptr) {
	w := (^folders.Workspace)(ctx)
	err := folders.set_mounted(&w.backend, w.point, false)
	fault.destroy(&err)
}

@(test)
TestRunFolderUnlockSkipsUnmountWhenAlreadyUnmountedOnHoldExit :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !add(t, &w) do return
	w.host.deps.exit = {&w, proc(_: rawptr) -> fault.Error { return {} }, detach_wait, proc(_: rawptr) {}}
	out := strings.builder_make(A())
	defer strings.builder_destroy(&out)
	w.rt.stdout.stream = strings.to_stream(&out)
	ok(t, folder.unlock(&w.host, NAME))
	testing.expect_value(t, w.backend.unmounts, 0)
	testing.expect(t, strings.contains(strings.to_string(out), "folder already locked: private"))
	exists(t, w.point, false)
}

create_race :: proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
	w := (^folders.Workspace)(data)
	if step == .Create && path == w.ignore {
		w.fake_sys.fault = nil
		err := storage.write_private(nil, path, bytes("other\n"), A())
		defer fault.destroy(&err)
		if err.kind != .None do return 5
	}
	return 0
}

@(test)
TestEnsureFolderGitignoreEntryHandlesConcurrentCreateRace :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !setup(t, &w) do return
	w.fake_sys.fault, w.fake_sys.fault_data = create_race, &w
	g: folder.Gitignore
	defer folder.close_ignore(&w.sys, &g, A())
	ok(t, folder.ignore_folder(&w.sys, w.rt.opts.path, NAME, &g, A()))
	read(t, w.ignore, "other\nprivate/\n")
}

@(test)
TestEnsureFolderGitignoreEntryUsesDefaultModeWhenCreatedConcurrently :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !setup(t, &w) do return
	w.fake_sys.fault, w.fake_sys.fault_data = create_race, &w
	g: folder.Gitignore
	defer folder.close_ignore(&w.sys, &g, A())
	ok(t, folder.ignore_folder(&w.sys, w.rt.opts.path, NAME, &g, A()))
	mode(t, w.ignore, transmute(os.Permissions)u32(0o600))
}

@(test)
foreground_exit_signals_and_closed_stdout :: proc(t: ^testing.T) {
	when ODIN_OS == .Darwin || ODIN_OS == .Linux {
		for stage in ([?]string{"before", "during", "after"}) {
			for signal in ([?]string{"hup", "int", "term"}) {
				owner_case(t, {stage, signal, "broken-pipe"})
			}
		}
	}
}

@(test)
folder_signal_during_captured_child_is_preserved_for_owner :: proc(t: ^testing.T) {
	owner_case(t, {"capture", "hup"})
}
