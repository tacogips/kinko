#+test
package parity_archive

import "core:testing"

import archive "../../../src/archive"
import "../../../src/fault"
import "../../../src/storage"
import "../../../src/vault"

@(test)
TestRestoreCheckTargetStatePolicy :: proc(t: ^testing.T) {
	source, target: Fixture
	prepare(t, &source)
	defer finish(&source)
	prepare(t, &target, false)
	defer finish(&target)
	path := backup_to(t, &source, source.out)
	defer delete(path, A())
	_ = expect_code(t, storage.ensure_layout(&target.sys, target.data, A()), 0)
	for name in FILES {
		artifact := vpath(t, target.data, name)
		defer delete(artifact, A())
		write(t, artifact, "existing")
		_ = restore_from(t, &target, path, code = 11)
		raw := read(t, artifact)
		defer delete(raw, A())
		testing.expect_value(t, string(raw), "existing")
		_ = expect_code(t, storage.remove_file(nil, artifact, A()), 0)
	}
	_ = restore_from(t, &target, path)
}

@(test)
TestRestoreCheckBootstrapPolicy :: proc(t: ^testing.T) {
	source: Fixture
	prepare(t, &source)
	defer finish(&source)
	path := backup_to(t, &source, source.out)
	defer delete(path, A())
	existing, missing: Fixture
	prepare(t, &existing, false)
	defer finish(&existing)
	prepare(t, &missing, false)
	defer finish(&missing)
	write(t, existing.config, "existing")
	_ = restore_from(t, &existing, path, true, code = 11)
	no_vault(t, existing.data)
	_ = restore_from(t, &existing, path, false)
	raw := read(t, existing.config)
	defer delete(raw, A())
	testing.expect_value(t, string(raw), "existing")
	_ = restore_from(t, &missing, path, true)
}

assert_files :: proc(t: ^testing.T, data: string, r: ^archive.Restored) {
	for name, i in FILES {
		path := vpath(t, data, name)
		defer delete(path, A())
		raw := read(t, path)
		defer delete(raw, A())
		bodies := [4][]byte{r.meta, r.vault, r.config, r.marker}
		testing.expect_value(t, string(raw), string(bodies[i]))
		expect_private(t, path)
	}
}

assert_directory_size :: proc(t: ^testing.T, data: string, count: int) {
	dir := join(t, data, storage.VAULT_DIR)
	defer delete(dir, A())
	names, err := storage.list_dir(nil, dir, A())
	defer {
		for name in names do delete(name, A())
		delete(names, A())
	}
	if expect_code(t, err, 0) do testing.expect_value(t, len(names), count)
}

@(test)
TestRestoreStageAndCommitFiles_Success :: proc(t: ^testing.T) {
	root := temp(t)
	defer drop(root)
	sys := storage.system()
	_ = expect_code(t, storage.ensure_layout(&sys, root, A()), 0)
	r := fake_restored()
	if expect_code(t, archive.commit_restored(&sys, root, &r, A()), 0) do assert_files(t, root, &r)
	assert_directory_size(t, root, 4)
}

@(test)
TestRestoreStageAndCommitFiles_FailureCleansUp :: proc(t: ^testing.T) {
	root := temp(t)
	defer drop(root)
	sys := storage.system()
	_ = expect_code(t, storage.ensure_layout(&sys, root, A()), 0)
	path := vpath(t, root, storage.CONFIG_FILE)
	defer delete(path, A())
	_ = expect_code(t, storage.make_dir(&sys, path, A()), 0)
	r := fake_restored()
	_ = expect_code(t, archive.commit_restored(&sys, root, &r, A()), 13)
	assert_directory_size(t, root, 1)
	info, err := storage.lstat(nil, path, A())
	_ = expect_code(t, err, 0)
	testing.expect_value(t, info.kind, storage.File_Kind.Directory)
	for name in ([3]string{storage.META_FILE, storage.VAULT_FILE, storage.VAULT_MARKER}) {
		file := vpath(t, root, name)
		defer delete(file, A())
		absent(t, file)
	}
}

@(test)
TestRestoreVerifyVaultUsable :: proc(t: ^testing.T) {
	f: Fixture
	prepare(t, &f)
	defer finish(&f)
	path := backup_to(t, &f, f.out)
	defer delete(path, A())
	z := open_zip(t, path)
	defer archive.destroy_zip(&z)
	r, err := archive.check_manifest(&z, A())
	if !expect_code(t, err, 0) do return
	_ = expect_code(t, archive.check_restorable(&r, PASSWORD, A()), 0)
	bad := archive.check_restorable(&r, "wrong-password", A())
	defer fault.destroy(&bad)
	testing.expect_value(t, bad.kind, fault.Kind.Decrypt_Failed)
}

@(test)
TestRestoreWriteBootstrapConfig :: proc(t: ^testing.T) {
	source, target: Fixture
	prepare(t, &source)
	defer finish(&source)
	prepare(t, &target, false)
	defer finish(&target)
	path := backup_to(t, &source, source.out)
	defer delete(path, A())
	if !restore_from(t, &target, path, true) do return
	expect_private(t, target.config)
	before := read(t, target.config)
	defer delete(before, A())
	// Clear the vault so the bootstrap-specific existing-file guard runs.
	_ = expect_code(t, storage.remove_tree(nil, target.data, A()), 0)
	_ = restore_from(t, &target, path, true, code = 11)
	after := read(t, target.config)
	defer delete(after, A())
	testing.expect_value(t, string(after), string(before))
}

@(test)
TestRestoreZipReadErrorExitCode :: proc(t: ^testing.T) {
	source, target: Fixture
	prepare(t, &source)
	defer finish(&source)
	prepare(t, &target, false)
	defer finish(&target)
	_ = restore_from(t, &target, source.out, code = 13)
	write(t, source.out, "too short")
	_ = restore_from(t, &target, source.out, code = 11)
	no_vault(t, target.data)
}

@(test)
TestRestoreParseVaultMetaBytes :: proc(t: ^testing.T) {
	f: Fixture
	prepare(t, &f)
	defer finish(&f)
	path := vpath(t, f.data, storage.META_FILE)
	defer delete(path, A())
	data := read(t, path)
	defer delete(data, A())
	meta, err := vault.parse_meta(data, A(), "unsupported restored vault version")
	defer vault.destroy_meta(&meta)
	if expect_code(t, err, 0) {
		testing.expect_value(t, meta.version, i64(1))
		testing.expect(t, meta.has_kdf)
	}
	for raw in ([3]string{`{"version":1}`, "not json", `{"version":99}`}) {
		parsed, parse_err := vault.parse_meta(b(raw), A(), "unsupported restored vault version")
		defer vault.destroy_meta(&parsed)
		switch raw {
		case `{"version":1}`:
			_ = expect_code(t, parse_err, 0)
			testing.expect_value(t, parsed.kdf, vault.DEFAULT_KDF)
		case `{"version":99}`:
			_ = expect_code(t, parse_err, 1, "unsupported restored vault version: 99")
		case:
			_ = expect_code(t, parse_err, 1)
		}
	}
}

@(test)
empty_or_failed_bootstrap_after_commit :: proc(t: ^testing.T) {
	source: Fixture
	prepare(t, &source)
	defer finish(&source)
	_ = expect_code(t, storage.remove_file(nil, source.config, A()), 0)
	path := backup_to(t, &source, source.out)
	defer delete(path, A())
	for fail in ([2]bool{false, true}) {
		target: Fixture
		prepare(t, &target, false)
		defer finish(&target)
		target.fake.fault = proc(data: rawptr, op: storage.Step, path: string) -> storage.Os_Code {
			if data != nil && op == .Sync_File && path == (^string)(data)^ do return storage.IO_ERROR
			return 0
		}
		if fail do target.fake.fault_data = &target.config
		_ = restore_from(t, &target, path, true, code = 13 if fail else 0)
		testing.expect(t, storage.is_initialized(target.data))
		if fail {
			absent(t, target.config)
		} else {
			raw := read(t, target.config)
			defer delete(raw, A())
			testing.expect_value(t, len(raw), 0)
			expect_private(t, target.config)
		}
	}
}
