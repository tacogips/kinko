#+feature dynamic-literals
package parity_vault

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import "../../../src/fault"
import "../../../src/gostd"
import "../../../src/storage"
import "../../fixture/vaults"

@(test)
TestRemoveEmptyDirRequiresMatchingEmptyDirectory :: proc(t: ^testing.T) {
	root := temp_root(t)
	defer drop_root(root)
	path := join(t, root, "mount")
	defer delete(path, A())
	child := join(t, path, "child")
	defer delete(child, A())
	old := join(t, root, "old-mount")
	defer delete(old, A())
	if !expect_ok(t, storage.make_dir(nil, path, A())) do return
	identity, err := storage.lstat(nil, path, A())
	if !expect_ok(t, err) do return

	plan := Fault_Plan{.Remove, 1, 0}
	fake := vaults.Fake_System{fault = inject_once, fault_data = &plan}
	sys := vaults.fake_system(&fake)
	expect_kind(t, storage.remove_empty_dir(&sys, path, identity, A()), .Path_Failed)
	_, err = storage.lstat(nil, path, A())
	if !expect_ok(t, err) do return
	write(t, nil, child, "keep")
	expect_kind(t, storage.remove_empty_dir(nil, path, identity, A()), .Path_Failed)
	if !expect_ok(t, storage.remove_file(nil, child, A())) do return

	if !testing.expect(t, os.rename(path, old) == nil) do return
	if !expect_ok(t, storage.make_dir(nil, path, A())) do return
	expect_kind(t, storage.remove_empty_dir(nil, path, identity, A()), .Path_Failed)
	foreign_dir, foreign_err := storage.lstat(nil, path, A())
	if !expect_ok(t, foreign_err) do return
	if !expect_ok(t, storage.remove_empty_dir(nil, path, foreign_dir, A())) do return
	when ODIN_OS != .Windows {
		if !testing.expect(t, os.symlink(old, path) == nil) do return
		expect_kind(t, storage.remove_empty_dir(nil, path, identity, A()), .Path_Failed)
		link, le := storage.lstat(nil, path, A())
		if !expect_ok(t, le) do return
		testing.expect_value(t, link.kind, storage.File_Kind.Symlink)
		if !expect_ok(t, storage.remove_file(nil, path, A())) do return
	}
	if !expect_ok(t, storage.remove_empty_dir(nil, old, identity, A())) do return
	_, err = storage.lstat(nil, old, A())
	expect_kind(t, err, .Not_Exist)
}

@(test)
TestRemoveEmptyDirPreservesFileAtRemovalBoundary :: proc(t: ^testing.T) {
	root := temp_root(t)
	defer drop_root(root)
	path := join(t, root, "mount")
	defer delete(path, A())
	old := join(t, root, "old-mount")
	defer delete(old, A())
	if !expect_ok(t, storage.make_dir(nil, path, A())) do return
	identity, err := storage.lstat(nil, path, A())
	if !expect_ok(t, err) do return
	Swap :: struct { moved_to: string, replaced: bool }
	swap := Swap{moved_to = old}
	sys := storage.system()
	sys.data = &swap
	sys.fault = proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
		if step != .Remove do return 0
		swap := (^Swap)(data)
		if os.rename(path, swap.moved_to) != nil do return 5
		err := storage.write_private(nil, path, bytes("unrelated file"), A())
		defer fault.destroy(&err)
		swap.replaced = err.kind == .None
		return 0 if swap.replaced else 5
	}
	expect_kind(t, storage.remove_empty_dir(&sys, path, identity, A()), .Path_Failed)
	testing.expect(t, swap.replaced)
	actual, read_err := storage.read_file(nil, path, A())
	if !expect_ok(t, read_err) do return
	defer delete(actual, A())
	testing.expect_value(t, string(actual), "unrelated file")
}

when ODIN_OS != .Windows {
	@(test)
	TestRemoveTreePreservesUnlinkPermissionError :: proc(t: ^testing.T) {
		// Privileged callers can unlink entries from a read-only directory.
		if os.get_euid() == 0 do return
		root := temp_root(t)
		defer drop_root(root)
		dir := join(t, root, "read-only")
		defer delete(dir, A())
		path := join(t, dir, "file")
		defer delete(path, A())
		link := join(t, dir, "link")
		defer delete(link, A())
		if !expect_ok(t, storage.make_dir(nil, dir, A())) do return
		write(t, nil, path, "fixture")
		if !testing.expect(t, os.symlink(path, link) == nil) do return
		if !testing.expect(t, os.chmod(dir, {.Read_User, .Execute_User}) == nil) do return
		defer { testing.expect(t, os.chmod(dir, {.Read_User, .Write_User, .Execute_User}) == nil) }

		for entry in ([2]string{path, link}) {
			want := fmt.aprintf("unlinkat %s: permission denied", entry, allocator = A())
			defer delete(want, A())
			expect_error(t, storage.remove_tree(nil, entry, A()), .Path_Failed, want)
		}
		err := storage.remove_tree(nil, dir, A())
		defer fault.destroy(&err)
		testing.expect_value(t, err.kind, fault.Kind.Path_Failed)
		testing.expect(t, strings.has_prefix(err.text, "unlinkat ") && strings.has_suffix(err.text, ": permission denied"))
	}

}

@(test)
TestRemoveTreeSpansDirectoryBatches :: proc(t: ^testing.T) {
	root := temp_root(t)
	defer drop_root(root)
	dir := join(t, root, "many")
	defer delete(dir, A())
	if !testing.expect(t, os.make_directory(dir, {.Read_User, .Write_User, .Execute_User}) == nil) do return
	for i in 0..<321 {
		name := fmt.aprintf("file-%d", i, allocator = A())
		defer delete(name, A())
		path := join(t, dir, name)
		defer delete(path, A())
		write(t, nil, path, "fixture")
	}
	if !expect_ok(t, storage.remove_tree(nil, dir, A())) do return
	_, err := storage.lstat(nil, dir, A())
	expect_kind(t, err, .Not_Exist)
}

@(test)
TestReplaceFailureSteps :: proc(t: ^testing.T) {
	root := temp_root(t)
	defer drop_root(root)
	path := join(t, root, "target")
	defer delete(path, A())
	steps := [?]storage.Step{.Create, .Chmod, .Write, .Sync_File, .Close, .Rename, .Open_Dir, .Sync_Dir}
	safe_sys := storage.system()
	for step in steps {
		if ODIN_OS == .Windows && (step == .Open_Dir || step == .Sync_Dir) do continue
		write(t, &safe_sys, path, "old")
		plan := Fault_Plan{step, 1, 0}
		fake := vaults.Fake_System{fault = inject_once, fault_data = &plan}
		sys := vaults.fake_system(&fake)
		out, err := storage.replace_file(&sys, path, bytes("new"), A())
		expect_kind(t, err, .Path_Failed)
		after_rename := step == .Open_Dir || step == .Sync_Dir
		want := storage.Replace_Outcome.Replaced_Unsynced if after_rename else storage.Replace_Outcome.Not_Replaced
		testing.expect_value(t, out, want)
		current, ce := storage.read_file(nil, path, A())
		if expect_ok(t, ce) {
			defer delete(current, A())
			testing.expect_value(t, string(current), "new" if after_rename else "old")
		}
		names, ne := storage.list_dir(nil, root, A())
		if expect_ok(t, ne) {
			defer storage.destroy_names(names, A())
			testing.expect(t, len(names) == 1 && names[0] == "target")
		}
	}
}

@(test)
TestLockFailureSteps :: proc(t: ^testing.T) {
	root := temp_root(t)
	defer drop_root(root)
	path := join(t, root, "lock")
	defer delete(path, A())
	intent := join(t, root, "lock.takeover")
	defer delete(intent, A())
	gone := map[i64]bool{1003 = true}
	defer delete(gone)
	constraints := [?]struct{ phase: storage.Lock_Phase, fault_step: storage.Step, stale: bool, op, prefix: string }{
		{.Try, .Create, false, "open", ""},
		{.Write, .Write, false, "write", "write lock metadata: "},
		{.Write, .Sync_File, false, "sync", "sync lock metadata: "},
		{.Read, .Open, true, "open", "read lock metadata %s: "},
		{.Read, .Read, true, "read", "read lock metadata %s: "},
		{.Intent, .Create, true, "open", "create takeover intent %s: "},
		{.Recheck, .Open, true, "open", "read lock metadata %s: "},
		{.Recheck, .Read, true, "read", "read lock metadata %s: "},
		{.Remove, .Remove, true, "remove", "remove stale lock %s: "},
		{.Recreate, .Create, true, "open", ""},
		{.Write_Taken, .Write, true, "write", "write lock metadata: "},
		{.Write_Taken, .Sync_File, true, "sync", "sync lock metadata: "},
	}
	for test in constraints {
		base := storage.system()
		if test.stale do write(t, &base, path, STALE)
		plan := Fault_Plan{test.fault_step, 1, 0}
		fake := vaults.Fake_System{pid = 1000, gone = gone, fault_data = &plan}
		sys := vaults.fake_system(&fake)
		op: storage.Lock_Attempt
		if !expect_ok(t, storage.begin_lock_attempt(&sys, path, &op, 2, A())) do return
		defer storage.destroy_lock_attempt(&op)
		for _ in 0..<10 {
			if op.phase == test.phase do break
			storage.lock_step(&sys, &op)
		}
		if !testing.expect_value(t, op.phase, test.phase) do return
		fake.fault = inject_once
		storage.lock_step(&sys, &op)
		if op.phase == .Drop do storage.lock_step(&sys, &op)
		testing.expect(t, op.phase == .Failed && op.err.kind == .Path_Failed)
		error_path := intent if test.phase == .Intent else path
		prefix := test.prefix
		if strings.contains(prefix, "%s") do prefix = fmt.aprintf(prefix, error_path, allocator = A())
		defer { if prefix != test.prefix { delete(prefix, A()) } }
		errno_buffer: [1024]byte
		message := fmt.aprintf("%s%s %s: %s", prefix, test.op, error_path, gostd.errno_text(5, errno_buffer[:]), allocator = A())
		defer delete(message, A())
		testing.expect_value(t, op.err.text, message)
		testing.expect_value(t, op.handle, storage.NO_HANDLE)
		testing.expect(t, !storage.file_exists(intent))
		present := test.stale && test.phase != .Recreate && test.phase != .Write_Taken
		testing.expect_value(t, storage.file_exists(path), present)
		if present do expect_kind(t, storage.remove_file(nil, path, A()), .None)
	}

	sys := storage.system()
	sys.hostname = proc(_: rawptr, _: mem.Allocator) -> (string, fault.Error) {
		return "", fault.fixed(1, "fixture hostname failure", .Path_Failed)
	}
	op: storage.Lock_Attempt
	defer storage.destroy_lock_attempt(&op)
	expect_error(t, storage.begin_lock_attempt(&sys, path, &op, 2, A()), .Path_Failed,
		"resolve hostname for lock metadata: fixture hostname failure")
}

@(test)
TestConflictsAndBrokenRecheck :: proc(t: ^testing.T) {
	root := temp_root(t)
	defer drop_root(root)
	path := join(t, root, "lock")
	defer delete(path, A())
	intent := join(t, root, "lock.takeover")
	defer delete(intent, A())
	gone := map[i64]bool{1003 = true}
	defer delete(gone)
	fake := vaults.Fake_System{pid = 1000, gone = gone}
	sys := vaults.fake_system(&fake)
	message := fmt.aprintf("lock exists at %s; if no kinko process is active, inspect the lock file and remove it manually", path, allocator = A())
	defer delete(message, A())
	for content in ([3]string{"", "{bad", `{"pid":1003,"hostname":"elsewhere","created_at":"a"}`}) {
		write(t, &sys, path, content)
		lock: storage.Lock
		defer storage.release_lock(&lock)
		expect_error(t, storage.acquire_lock(&sys, path, &lock, A()), .Lock_Conflict, message)
		testing.expect_value(t, fake.pauses, 0)
	}
	write(t, &sys, path, STALE)
	op: storage.Lock_Attempt
	if !expect_ok(t, storage.begin_lock_attempt(&sys, path, &op, 2, A())) do return
	defer storage.destroy_lock_attempt(&op)
	for _ in 0..<3 do storage.lock_step(&sys, &op)
	if !testing.expect_value(t, op.phase, storage.Lock_Phase.Recheck) do return
	write(t, &sys, path, "{")
	storage.lock_step(&sys, &op)
	testing.expect(t, op.phase == .Drop && op.after_drop == .Failed)
	storage.lock_step(&sys, &op)
	testing.expect(t, op.err.kind == .Lock_Conflict && op.retries == 0 && !storage.file_exists(intent))
}

Lock_Job :: struct { path: string, number: int, output: ^storage.Lock, failed: ^bool }

lock_worker :: proc(job: Lock_Job) {
	gone := map[i64]bool{1003 = true}
	defer delete(gone)
	fake := vaults.Fake_System{pid = 2000+i64(job.number), gone = gone}
	sys := vaults.fake_system(&fake)
	err := storage.acquire_lock(&sys, job.path, job.output, A())
	job.failed^ = err.kind != .None && err.kind != .Lock_Conflict
	fault.destroy(&err)
}

@(test)
TestConcurrentStaleTakeoverHasOneWinner :: proc(t: ^testing.T) {
	root := temp_root(t)
	defer drop_root(root)
	path := join(t, root, "lock")
	defer delete(path, A())
	sys := storage.system()
	write(t, &sys, path, STALE)
	handles: [16]^thread.Thread
	locks: [16]storage.Lock
	errors: [16]bool
	for &handle, i in handles {
		// lifetime: all jobs borrow the path and disjoint output cells through the joins.
		handle = thread.create_and_start_with_poly_data(Lock_Job{path, i, &locks[i], &errors[i]}, lock_worker)
		if !testing.expect(t, handle != nil) do break
	}
	winners := 0
	for handle, i in handles {
		if handle == nil do continue
		thread.destroy(handle)
		testing.expect(t, !errors[i])
		if locks[i].held do winners += 1
	}
	for &lock in locks do storage.release_lock(&lock)
	testing.expect_value(t, winners, 1)
	testing.expect(t, !storage.file_exists(path))
}

@(test)
TestLayoutTreeAndPurge :: proc(t: ^testing.T) {
	root := temp_root(t)
	defer drop_root(root)
	sys := storage.system()
	expect_kind(t, storage.validate_purge_layout(&sys, root, A()), .Invalid)
	if !expect_ok(t, storage.ensure_layout(&sys, root, A())) do return
	expect_kind(t, storage.ensure_layout(&sys, root, A()), .None)
	expect_kind(t, storage.validate_purge_layout(&sys, root, A()), .None)
	testing.expect(t, !storage.any_artifact(root))
	meta, ae := storage.vault_path(root, storage.META_FILE, A())
	if !testing.expect(t, ae == nil) do return
	defer delete(meta, A())
	write(t, &sys, meta, "{}")
	testing.expect(t, storage.any_artifact(root) && !storage.is_initialized(root))
	extra := join(t, root, "unexpected")
	defer delete(extra, A())
	write(t, &sys, extra, "")
	err := storage.validate_purge_layout(&sys, root, A())
	testing.expect(t, strings.contains(err.text, "unexpected entry in data dir: "))
	fault.destroy(&err)
	expect_kind(t, storage.remove_file(&sys, extra, A()), .None)
	expect_kind(t, storage.purge_data_files(&sys, root, A()), .None)
	testing.expect(t, !storage.any_artifact(root))
	nul := join(t, root, "bad\x00name")
	defer delete(nul, A())
	expect_kind(t, storage.remove_file(&sys, nul, A()), .Path_Failed)
}

@(test)
TestTreeAppendTruncateAndContainment :: proc(t: ^testing.T) {
	root := temp_root(t)
	defer drop_root(root)
	dir := join(t, root, "child")
	defer delete(dir, A())
	other := temp_root(t)
	defer drop_root(other)
	sys := storage.system()
	if !expect_ok(t, storage.make_dir(&sys, dir, A())) do return
	path := join(t, dir, "file")
	defer delete(path, A())
	nested := join(t, path, "missing")
	defer delete(nested, A())
	f: storage.File
	if !expect_ok(t, storage.create_new(&sys, path, &f, A())) do return
	defer { expect_kind(t, storage.file_close(&sys, &f, A()), .None) }
	expect_kind(t, storage.file_write(&sys, &f, bytes("hello"), A()), .None)
	expect_kind(t, storage.file_truncate(&sys, &f, 3, A()), .None)
	expect_kind(t, storage.file_write(&sys, &f, bytes("!"), A()), .None)
	current, err := storage.file_read(&sys, &f, A())
	if expect_ok(t, err) {
		defer delete(current, A())
		testing.expect_value(t, string(current), "hel!")
	}
	yes, ye := storage.contains(&sys, root, nested, A())
	if expect_ok(t, ye) do testing.expect(t, yes)
	no, ne := storage.contains(&sys, other, path, A())
	if expect_ok(t, ne) do testing.expect(t, !no)
	when ODIN_OS != .Windows {
		link := join(t, dir, "other")
		defer delete(link, A())
		if !testing.expect(t, os.symlink(other, link) == nil) do return
		info, se := storage.lstat(&sys, link, A())
		if expect_ok(t, se) do testing.expect_value(t, info.kind, storage.File_Kind.Symlink)
		expect_kind(t, storage.remove_tree(&sys, dir, A()), .None)
		outside, oe := storage.stat(&sys, other, A())
		if expect_ok(t, oe) do testing.expect_value(t, outside.kind, storage.File_Kind.Directory)
	}
}
