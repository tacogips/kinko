#+test
package parity_archive

import "core:bytes"
import "core:os"
import "core:strings"
import "core:testing"

import archive "../../../src/archive"
import "../../../src/fault"
import "../../../src/session"
import "../../../src/storage"
import "../../fixture/stores"

@(test)
TestRestoreE2E_RoundTrip :: proc(t: ^testing.T) {
	source, target: Fixture
	prepare(t, &source)
	defer finish(&source)
	prepare(t, &target, false)
	defer finish(&target)
	fixture_values(t, &source, true)
	path := backup_to(t, &source, source.out)
	defer delete(path, A())
	if restore_from(t, &target, path) do fixture_values(t, &target, false)
}

@(test)
TestRestoreE2E_WrongPassword :: proc(t: ^testing.T) {
	source, target: Fixture
	prepare(t, &source)
	defer finish(&source)
	prepare(t, &target, false)
	defer finish(&target)
	path := backup_to(t, &source, source.out)
	defer delete(path, A())
	stdout, stderr: bytes.Buffer
	bytes.buffer_init_allocator(&stdout, 0, 0, A())
	defer bytes.buffer_destroy(&stdout)
	bytes.buffer_init_allocator(&stderr, 0, 0, A())
	defer bytes.buffer_destroy(&stderr)
	err := invoke(&target, "wrong\n", &stdout, &stderr, archive.Restore_Options{path, false, STDIN_PASSWORD})
	defer fault.destroy(&err)
	testing.expect(t, err.code == 10 || err.code == 11)
	no_vault(t, target.data)
}

@(test)
TestRestoreE2E_ExistingVaultAtTarget :: proc(t: ^testing.T) {
	source, target: Fixture
	prepare(t, &source)
	defer finish(&source)
	prepare(t, &target, password = "other-pw")
	defer finish(&target)
	fixture_values(t, &target, true, "other-pw")
	path := backup_to(t, &source, source.out)
	defer delete(path, A())
	meta := vpath(t, target.data, storage.META_FILE)
	defer delete(meta, A())
	before := read(t, meta)
	defer delete(before, A())
	_ = restore_from(t, &target, path, code = 11)
	after := read(t, meta)
	defer delete(after, A())
	testing.expect_value(t, string(after), string(before))
	fixture_values(t, &target, false, "other-pw")
}

@(test)
restore_rejects_residual_session_token :: proc(t: ^testing.T) {
	f: Fixture
	prepare(t, &f)
	defer finish(&f)
	store: stores.Fake_Store
	defer stores.destroy(&store)
	env := session.Env{store = stores.fake_store(&store), sys = &f.sys}
	if !expect_code(t, session.unlock(&env, f.data, 0, true, PASSWORD), 0) do return
	active, _, status_err := session.status(&env, f.data)
	if !expect_code(t, status_err, 0) || !testing.expect(t, active) do return

	path := backup_to(t, &f, f.out)
	defer delete(path, A())
	token := join(t, f.data, storage.LOCK_DIR + storage.PATH_SEPARATOR + storage.SESSION_TOKEN)
	defer delete(token, A())
	before := read(t, token)
	defer delete(before, A())
	for name in FILES {
		file := vpath(t, f.data, name)
		defer delete(file, A())
		if !expect_code(t, storage.remove_file(&f.sys, file, A()), 0) do return
	}
	if !expect_code(t, storage.remove_file(&f.sys, f.config, A()), 0) do return

	stdout, stderr: bytes.Buffer
	bytes.buffer_init_allocator(&stdout, 0, 0, A())
	defer bytes.buffer_destroy(&stdout)
	bytes.buffer_init_allocator(&stderr, 0, 0, A())
	defer bytes.buffer_destroy(&stderr)
	err := invoke(&f, PASSWORD + "\n", &stdout, &stderr, archive.Restore_Options{path, true, STDIN_PASSWORD})
	testing.expect(t, strings.contains(err.text, token))
	_ = expect_code(t, err, fault.EXIT_POLICY)
	testing.expect_value(t, bytes.buffer_to_string(&stdout), "")
	assert_directory_size(t, f.data, 0)
	absent(t, f.config)
	after := read(t, token)
	defer delete(after, A())
	testing.expect(t, bytes.equal(after, before))
}

@(test)
restore_rejects_unexpected_session_token_objects :: proc(t: ^testing.T) {
	source, target: Fixture
	prepare(t, &source)
	defer finish(&source)
	prepare(t, &target, false)
	defer finish(&target)
	path := backup_to(t, &source, source.out)
	defer delete(path, A())
	if !expect_code(t, storage.ensure_layout(&target.sys, target.data, A()), 0) do return
	token := join(t, target.data, storage.LOCK_DIR + storage.PATH_SEPARATOR + storage.SESSION_TOKEN)
	defer delete(token, A())
	if !expect_code(t, storage.make_dir(&target.sys, token, A()), 0) do return
	_ = restore_from(t, &target, path, true, code = fault.EXIT_POLICY)
	assert_directory_size(t, target.data, 0)
	absent(t, target.config)
	info, err := storage.lstat(&target.sys, token, A())
	if !expect_code(t, err, 0) || !testing.expect_value(t, info.kind, storage.File_Kind.Directory) do return
	if !expect_code(t, storage.remove_tree(&target.sys, token, A()), 0) do return

	missing := join(t, target.root, "missing")
	defer delete(missing, A())
	if os.symlink(missing, token) != nil {
		testing.expect(t, false, "could not create dangling session token symlink")
		return
	}
	_ = restore_from(t, &target, path, true, code = fault.EXIT_POLICY)
	assert_directory_size(t, target.data, 0)
	absent(t, target.config)
	absent(t, missing)
	info, err = storage.lstat(&target.sys, token, A())
	if expect_code(t, err, 0) do testing.expect_value(t, info.kind, storage.File_Kind.Symlink)
}

@(test)
restore_propagates_session_token_inspection_error :: proc(t: ^testing.T) {
	source, target: Fixture
	prepare(t, &source)
	defer finish(&source)
	prepare(t, &target, false)
	defer finish(&target)
	path := backup_to(t, &source, source.out)
	defer delete(path, A())
	target.fake.fault = proc(_: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
		return storage.IO_ERROR if step == .Lstat && strings.has_suffix(path, storage.SESSION_TOKEN) else 0
	}
	_ = restore_from(t, &target, path, true, code = fault.EXIT_POLICY)
	assert_directory_size(t, target.data, 0)
	absent(t, target.config)
}

@(test)
TestRestoreE2E_TamperedArchive :: proc(t: ^testing.T) {
	source, target: Fixture
	prepare(t, &source)
	defer finish(&source)
	prepare(t, &target, false)
	defer finish(&target)
	path := backup_to(t, &source, source.out)
	defer delete(path, A())
	payload := read(t, path)
	defer delete(payload, A())
	if !testing.expect(t, len(payload) > 68) do return
	payload[30 + len(NAMES[0]) + 12 + 1] ~= 255
	write(t, path, string(payload))
	_ = restore_from(t, &target, path, code = 11)
	no_vault(t, target.data)
}

@(test)
TestRestoreE2E_HostileArchives :: proc(t: ^testing.T) {
	source, target: Fixture
	prepare(t, &source, false)
	defer finish(&source)
	prepare(t, &target, false)
	defer finish(&target)
	entries := [6]archive.Entry{
		{NAMES[0], b(WITHOUT_BOOTSTRAP), 0}, {NAMES[1], b("meta"), 0}, {NAMES[2], b("vault"), 0},
		{NAMES[3], b("config"), 0}, {NAMES[4], b("marker"), 0}, {"kinko-backup/unexpected.txt", b("extra"), 0},
	}
	for count in ([3]int{6, 4, 5}) {
		if !expect_code(t, archive.write_archive(&source.sys, source.out, PASSWORD, entries[:count], A()), 0) do return
		if count == 5 {
			raw := read(t, source.out)
			defer delete(raw, A())
			if !testing.expect(t, len(raw) > 22) do return
			raw[8] = 8
			cd := central_offset(raw)
			raw[cd + 10] = 8
			write(t, source.out, string(raw))
		}
		_ = restore_from(t, &target, source.out, code = 11)
		no_vault(t, target.data)
		_ = expect_code(t, storage.remove_file(nil, source.out, A()), 0)
	}
}

@(test)
TestRestoreE2E_IncludeBootstrap :: proc(t: ^testing.T) {
	source: Fixture
	prepare(t, &source)
	defer finish(&source)
	path := backup_to(t, &source, source.out)
	defer delete(path, A())
	for include in ([2]bool{true, false}) {
		target: Fixture
		prepare(t, &target, false)
		defer finish(&target)
		if !restore_from(t, &target, path, include) do return
		if include {
			actual, expected := read(t, target.config), read(t, source.config)
			defer delete(actual, A())
			defer delete(expected, A())
			testing.expect_value(t, string(actual), string(expected))
		} else {
			absent(t, target.config)
		}
	}
}

@(test)
TestRestoreE2E_ExistingBootstrapConfigAtTarget :: proc(t: ^testing.T) {
	source, target: Fixture
	prepare(t, &source)
	defer finish(&source)
	prepare(t, &target, false)
	defer finish(&target)
	path := backup_to(t, &source, source.out)
	defer delete(path, A())
	write(t, target.config, "pre-existing-bootstrap-content\n")
	_ = restore_from(t, &target, path, true, code = 11)
	no_vault(t, target.data)
	content := read(t, target.config)
	defer delete(content, A())
	testing.expect_value(t, string(content), "pre-existing-bootstrap-content\n")
}

@(test)
TestRestoreE2E_MutationLockConflict :: proc(t: ^testing.T) {
	source, target: Fixture
	prepare(t, &source)
	defer finish(&source)
	prepare(t, &target, false)
	defer finish(&target)
	path := backup_to(t, &source, source.out)
	defer delete(path, A())
	_ = expect_code(t, storage.ensure_layout(&target.sys, target.data, A()), 0)
	lock: storage.Lock
	if !expect_code(t, storage.acquire_mutation_lock(&target.sys, target.data, &lock, A()), 0) do return
	defer storage.release_lock(&lock)
	_ = restore_from(t, &target, path, code = 12)
	no_vault(t, target.data)
}

@(test)
restore_names_file_of_failed_commit :: proc(t: ^testing.T) {
	Failure :: struct {
		step: storage.Step,
		name: string,
	}
	failures := [5]Failure{
		{.Rename, storage.META_FILE},
		{.Rename, storage.CONFIG_FILE},
		{.Rename, storage.VAULT_MARKER},
		{.Open_Dir, storage.CONFIG_FILE},
		{.Sync_Dir, storage.CONFIG_FILE},
	}
	for failure in failures {
		root := temp(t)
		defer drop(root)
		if !expect_code(t, storage.ensure_layout(nil, root, A()), 0) do return
		failed := failure
		sys := storage.system()
		sys.data = &failed
		sys.fault = proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
			failure := (^Failure)(data)
			if step != failure.step do return 0
			if step == .Rename {
				start := strings.last_index_byte(path, '/') + 1
				if path[start:] != failure.name do return 0
			}
			return storage.IO_ERROR
		}
		r := fake_restored()
		err := archive.commit_restored(&sys, root, &r, A())
		tail := strings.trim_prefix(err.text, "commit restore file ")
		end := strings.index_byte(tail, ':')
		testing.expect(t, tail != err.text && end >= 0 && tail[:end] == failure.name, err.text)
		_ = expect_code(t, err, fault.EXIT_IO)
		no_vault(t, root)
		assert_directory_size(t, root, 0)
	}
}
