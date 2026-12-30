#+test
package parity_archive

import "core:os"
import "core:strings"
import "core:testing"

import archive "../../../src/archive"
import "../../../src/fault"
import "../../../src/storage"
import "../../fixture/vaults"

@(test)
TestRestoreStagingDoesNotFollowPreexistingSymlink :: proc(t: ^testing.T) {
	root := temp(t)
	defer drop(root)
	sys := storage.system()
	_ = expect_code(t, storage.ensure_layout(&sys, root, A()), 0)
	target := join(t, root, "unrelated")
	defer delete(target, A())
	staged := vpath(t, root, "meta.v1.json.restore-tmp")
	defer delete(staged, A())
	write(t, target, "original")
	if os.symlink(target, staged) != nil {
		testing.expect(t, false, "could not plant staging symlink")
		return
	}
	r := fake_restored()
	if !expect_code(t, archive.commit_restored(&sys, root, &r, A()), 0) do return
	assert_files(t, root, &r)
	raw := read(t, target)
	defer delete(raw, A())
	testing.expect_value(t, string(raw), "original")
	info, err := storage.lstat(nil, staged, A())
	if expect_code(t, err, 0) do testing.expect_value(t, info.kind, storage.File_Kind.Symlink)
}

@(test)
TestRestoreStagingDoesNotReusePermissiveFile :: proc(t: ^testing.T) {
	root := temp(t)
	defer drop(root)
	random: [8]byte = {0, 0, 0, 0, 1, 0, 0, 0}
	fake := vaults.Fake_System{random = random[:]}
	sys := vaults.fake_system(&fake)
	_ = expect_code(t, storage.ensure_layout(&sys, root, A()), 0)
	staged := vpath(t, root, "meta.v1.json.0.restore-tmp")
	defer delete(staged, A())
	write(t, staged, "pre-existing")
	mode := os.Permissions{.Read_User, .Write_User, .Read_Group, .Read_Other}
	testing.expect(t, os.chmod(staged, mode) == nil)
	before, err := storage.lstat(nil, staged, A())
	_ = expect_code(t, err, 0)
	r := fake_restored()
	if !expect_code(t, archive.commit_restored(&sys, root, &r, A()), 0) do return
	assert_files(t, root, &r)
	after, ae := storage.lstat(nil, staged, A())
	_ = expect_code(t, ae, 0)
	testing.expect_value(t, after.inode, before.inode)
	raw := read(t, staged)
	defer delete(raw, A())
	testing.expect_value(t, string(raw), "pre-existing")
	expect_private(t, staged, mode)
}

@(test)
TestRestoreStagingFailurePreservesPreexistingStagingPath :: proc(t: ^testing.T) {
	root := temp(t)
	defer drop(root)
	sys := storage.system()
	_ = expect_code(t, storage.ensure_layout(&sys, root, A()), 0)
	staged := vpath(t, root, "meta.v1.json.restore-tmp")
	defer delete(staged, A())
	blocker := vpath(t, root, storage.CONFIG_FILE)
	defer delete(blocker, A())
	write(t, staged, "keep")
	_ = expect_code(t, storage.make_dir(&sys, blocker, A()), 0)
	r := fake_restored()
	_ = expect_code(t, archive.commit_restored(&sys, root, &r, A()), 13)
	raw := read(t, staged)
	defer delete(raw, A())
	testing.expect_value(t, string(raw), "keep")
	assert_directory_size(t, root, 2)
	marker := vpath(t, root, storage.VAULT_MARKER)
	defer delete(marker, A())
	absent(t, marker)
}

Fault_Sweep :: struct {
	n, at, marker_rename, first_remove, first_final_remove: int,
	last_data_rename, data_sync, marker_sync: int,
	crash, marker_first: bool,
}

sweep_hook :: proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
	s := (^Fault_Sweep)(data)
	s.n += 1
	if step == .Rename {
		if strings.has_suffix(path, storage.VAULT_MARKER) {
			s.marker_rename = s.n
		} else {
			s.last_data_rename = s.n
			s.data_sync = 0
		}
	}
	if step == .Sync_Dir {
		if s.marker_rename > 0 && s.marker_sync == 0 {
			s.marker_sync = s.n
		} else if s.marker_rename == 0 && s.last_data_rename > 0 && s.data_sync == 0 {
			s.data_sync = s.n
		}
	}
	if step == .Remove && s.first_remove == 0 do s.first_remove = s.n
	if step == .Remove && !strings.has_suffix(path, ".restore-tmp") && s.first_final_remove == 0 {
		s.first_final_remove = s.n
		s.marker_first = strings.has_suffix(path, storage.VAULT_MARKER)
	}
	if s.at > 0 && (s.n == s.at || (s.crash && s.n >= s.at)) do return storage.IO_ERROR
	return 0
}

@(test)
restore_commit_fault_sweep :: proc(t: ^testing.T) {
	baseline := sweep_commit(t, 0, false)
	testing.expect(t, baseline.n > 20)
	testing.expect(t, 0 < baseline.last_data_rename &&
		baseline.last_data_rename < baseline.data_sync && baseline.data_sync < baseline.marker_rename,
		"the data files must be synced before the marker is renamed")
	testing.expect(t, baseline.marker_rename < baseline.marker_sync, "the marker must be synced")
	for i in 1..=baseline.n {
		one := sweep_commit(t, i, false)
		crashed := sweep_commit(t, i, true)
		if i < baseline.marker_rename {
			testing.expect(t, one.marker_rename == 0 && crashed.marker_rename == 0,
				"a failure before the marker must stop the commit")
		}
		// A failed directory operation after marker rename must undo the
		// marker first, even when all rollback operations succeed.
		if i > baseline.marker_rename {
			testing.expect(t, one.first_final_remove > 0 && one.marker_first, "rollback must remove the marker first")
		}
	}
}

sweep_commit :: proc(t: ^testing.T, at: int, crash: bool) -> Fault_Sweep {
	root := temp(t)
	defer drop(root)
	_ = expect_code(t, storage.ensure_layout(nil, root, A()), 0)
	foreign_path := vpath(t, root, "foreign.restore-tmp")
	defer delete(foreign_path, A())
	write(t, foreign_path, "prior")
	mode := os.Permissions{.Read_User, .Write_User, .Read_Group}
	testing.expect(t, os.chmod(foreign_path, mode) == nil)
	before, be := storage.lstat(nil, foreign_path, A())
	_ = expect_code(t, be, 0)
	s := Fault_Sweep{at = at, crash = crash}
	fake := vaults.Fake_System{fault = sweep_hook, fault_data = &s}
	sys := vaults.fake_system(&fake)
	r := fake_restored()
	_ = expect_code(t, archive.commit_restored(&sys, root, &r, A()), 0 if at == 0 else 13)

	marker := vpath(t, root, storage.VAULT_MARKER)
	defer delete(marker, A())
	_, err := storage.lstat(nil, marker, A())
	defer fault.destroy(&err)
	if err.kind == .None {
		files := FILES
		for name in files[:3] {
			path := vpath(t, root, name)
			defer delete(path, A())
			_, file_err := storage.lstat(nil, path, A())
			defer fault.destroy(&file_err)
			testing.expect(t, file_err.kind == .None, "a visible marker requires every restored file")
		}
		assert_files(t, root, &r)
	}
	if at > 0 && !crash {
		testing.expect_value(t, err.kind, fault.Kind.Not_Exist)
		no_vault(t, root)
		assert_directory_size(t, root, 1)
	}
	after, ae := storage.lstat(nil, foreign_path, A())
	_ = expect_code(t, ae, 0)
	testing.expect_value(t, after.inode, before.inode)
	expect_private(t, foreign_path, mode)
	raw := read(t, foreign_path)
	defer delete(raw, A())
	testing.expect_value(t, string(raw), "prior")
	return s
}

@(test)
restore_reports_rename_onto_directory :: proc(t: ^testing.T) {
	root := temp(t)
	defer drop(root)
	if !expect_code(t, storage.ensure_layout(nil, root, A()), 0) do return
	target := vpath(t, root, storage.VAULT_FILE)
	defer delete(target, A())
	sys := storage.system()
	sys.data = t
	sys.fault = proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
		if step == .Rename && strings.has_suffix(path, "/" + storage.VAULT_FILE) {
			testing.expect_value((^testing.T)(data), os.make_directory(path), nil)
		}
		return 0
	}
	r := fake_restored()
	err := archive.commit_restored(&sys, root, &r, A())
	testing.expect(t, strings.has_prefix(err.text, "commit restore file " + storage.VAULT_FILE + ": rename "))
	testing.expect(t, strings.has_suffix(err.text, ": is a directory"))
	_ = expect_code(t, err, fault.EXIT_IO)
	info, stat_err := storage.lstat(nil, target, A())
	if expect_code(t, stat_err, 0) do testing.expect_value(t, info.kind, storage.File_Kind.Directory)
	assert_directory_size(t, root, 1)
}

@(test)
backup_writer_fault_sweep :: proc(t: ^testing.T) {
	rows := sample_entries()
	root := temp(t)
	defer drop(root)
	path := join(t, root, "fixture.zip")
	defer delete(path, A())
	s := Fault_Sweep{}
	fake := vaults.Fake_System{fault = sweep_hook, fault_data = &s}
	sys := vaults.fake_system(&fake)
	if !expect_code(t, archive.write_archive(&sys, path, PASSWORD, rows[:], A()), 0) do return
	_ = expect_code(t, storage.remove_file(nil, path, A()), 0)
	steps := s.n
	steps -= 3 // Directory open, sync and close are best effort.
	for i in 1..=steps {
		s = {at = i}
		_ = expect_code(t, archive.write_archive(&sys, path, PASSWORD, rows[:], A()), 13)
		absent(t, path)
	}
}
