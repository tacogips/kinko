#+test
package parity_archive

import "core:bytes"
import "core:os"
import "core:strings"
import "core:testing"

import archive "../../../src/archive"
import "../../../src/fault"
import "../../../src/storage"

@(test)
TestRunBackup_CreatesPasswordLockedArchive :: proc(t: ^testing.T) {
	f: Fixture
	prepare(t, &f)
	defer finish(&f)
	note := join(t, f.data, "notes.txt")
	defer delete(note, A())
	extra := vpath(t, f.data, "custom-state.json")
	defer delete(extra, A())
	session := join(t, f.data, "lock/session.token")
	defer delete(session, A())
	write(t, note, "root-note")
	write(t, extra, "{\"mode\":\"extra\"}\n")
	write(t, session, "transient")

	stdout, stderr: bytes.Buffer
	bytes.buffer_init_allocator(&stdout, 0, 0, A())
	defer bytes.buffer_destroy(&stdout)
	bytes.buffer_init_allocator(&stderr, 0, 0, A())
	defer bytes.buffer_destroy(&stderr)
	if !expect_code(t, invoke(&f, PASSWORD + "\n", &stdout, &stderr, archive.Backup_Options{f.out, STDIN_PASSWORD}), 0) do return
	path := strings.trim_space(strings.trim_prefix(bytes.buffer_to_string(&stdout), "backup written: "))
	z := open_zip(t, path)
	defer archive.destroy_zip(&z)
	if !testing.expect_value(t, len(z.entries), 8) do return
	expect_entry(t, &z, "kinko-backup/notes.txt", "root-note")
	expect_entry(t, &z, "kinko-backup/vault/custom-state.json", "{\"mode\":\"extra\"}\n")
	original := read(t, f.config)
	defer delete(original, A())
	expect_entry(t, &z, BOOTSTRAP, string(original))
	testing.expect_value(t, z.entries[0].name, NAMES[0])
	testing.expect(t, strings.contains(string(z.entries[0].data), "\"bootstrap_present\": true"))
	testing.expect_value(t, z.entries[len(z.entries) - 1].name, BOOTSTRAP)
	for name in ([2]string{"kinko-backup/lock/session.token", "kinko-backup/vault/.mutation.lock"}) {
		_, err := archive.zip_entry(&z, name)
		_ = expect_code(t, err, 11)
	}
	testing.expect_value(t, bytes.buffer_to_string(&stderr),
		"warning: this backup cannot be restored until these files are removed from the data directory: notes.txt, vault/custom-state.json\n")
	expect_private(t, path)
}

@(test)
TestRunBackup_OmitsFolderStorage :: proc(t: ^testing.T) {
	f: Fixture
	prepare(t, &f)
	defer finish(&f)
	dir := join(t, f.data, "folders/folder-id/macos.sparsebundle/bands")
	defer delete(dir, A())
	_ = expect_code(t, storage.make_dirs(nil, dir, A()), 0)
	band := join(t, dir, "0")
	defer delete(band, A())
	write(t, band, "sparse-band")
	path := backup_to(t, &f, f.out)
	defer delete(path, A())
	z := open_zip(t, path)
	defer archive.destroy_zip(&z)
	testing.expect_value(t, len(z.entries), 6)
	_, err := archive.check_manifest(&z, A())
	_ = expect_code(t, err, 0)
	for entry in z.entries do testing.expect(t, !strings.has_prefix(entry.name, "kinko-backup/folders/"))
}

@(test)
TestRunBackup_RejectsWrongPassword :: proc(t: ^testing.T) {
	f: Fixture
	prepare(t, &f)
	defer finish(&f)
	_ = backup_to(t, &f, f.out, "wrong\n", 10)
	absent(t, f.out)
}

@(test)
TestRunBackup_MutationLockConflictExitCode :: proc(t: ^testing.T) {
	f: Fixture
	prepare(t, &f)
	defer finish(&f)
	lock: storage.Lock
	if !expect_code(t, storage.acquire_mutation_lock(&f.sys, f.data, &lock, A()), 0) do return
	defer storage.release_lock(&lock)
	_ = backup_to(t, &f, f.out, code = 12)
	absent(t, f.out)
}

@(test)
TestRunBackup_WorksWhileVaultIsLocked :: proc(t: ^testing.T) {
	f: Fixture
	prepare(t, &f)
	defer finish(&f)
	token := join(t, f.data, "lock/session.token")
	defer delete(token, A())
	absent(t, token)
	path := backup_to(t, &f, f.out)
	defer delete(path, A())
	z := open_zip(t, path)
	defer archive.destroy_zip(&z)
	_, err := archive.zip_entry(&z, NAMES[2])
	_ = expect_code(t, err, 0)
	absent(t, token)
}

@(test)
TestRunBackup_OmitsBootstrapWhenConfigMissing :: proc(t: ^testing.T) {
	f: Fixture
	prepare(t, &f)
	defer finish(&f)
	_ = expect_code(t, storage.remove_file(nil, f.config, A()), 0)
	dest := join(t, f.out, "nested")
	defer delete(dest, A())
	path := backup_to(t, &f, dest)
	defer delete(path, A())
	z := open_zip(t, path)
	defer archive.destroy_zip(&z)
	r, err := archive.check_manifest(&z, A())
	_ = expect_code(t, err, 0)
	testing.expect(t, !r.has_bootstrap)
	_, missing := archive.zip_entry(&z, BOOTSTRAP)
	_ = expect_code(t, missing, 11)
}

pad_archive_source :: proc(t: ^testing.T, path: string, size: i64) -> bool {
	info, stat_err := storage.lstat(nil, path, A())
	if !expect_code(t, stat_err, 0) || !testing.expect(t, size > info.size) do return false
	file: storage.File
	if !expect_code(t, storage.open_append(nil, path, &file, A()), 0) do return false
	padding: [32768]byte
	for &c in padding do c = ' '
	ok := true
	for left := size - info.size; left > 0; {
		part := min(left, len(padding))
		if !expect_code(t, storage.file_write(nil, &file, padding[:part], A()), 0) {
			ok = false
			break
		}
		left -= part
	}
	return expect_code(t, storage.file_close(nil, &file, A()), 0) && ok
}

@(test)
backup_enforces_bootstrap_restore_entry_size_limit :: proc(t: ^testing.T) {
	check_restore_entry_size_limit(t, true)
}

@(test)
backup_enforces_vault_restore_entry_size_limit :: proc(t: ^testing.T) {
	check_restore_entry_size_limit(t, false)
}

check_restore_entry_size_limit :: proc(t: ^testing.T, bootstrap: bool) {
	source, target: Fixture
	prepare(t, &source)
	defer finish(&source)
	prepare(t, &target, false)
	defer finish(&target)
	fixture_values(t, &source, true)
	original := vpath(t, source.data, storage.VAULT_FILE)
	defer delete(original, A())
	restored := vpath(t, target.data, storage.VAULT_FILE)
	defer delete(restored, A())
	input := source.config if bootstrap else original
	output := target.config if bootstrap else restored
	entry := BOOTSTRAP if bootstrap else NAMES[2]

	if !pad_archive_source(t, input, archive.MAX_ENTRY_SIZE) do return
	path := backup_to(t, &source, source.out)
	defer delete(path, A())
	if !restore_from(t, &target, path, include = true) do return
	fixture_values(t, &target, false)
	{
		expected, actual := read(t, input), read(t, output)
		defer delete(expected, A())
		defer delete(actual, A())
		testing.expect_value(t, len(actual), archive.MAX_ENTRY_SIZE)
		testing.expect(t, bytes.equal(expected, actual))
	}

	if !pad_archive_source(t, input, archive.MAX_ENTRY_SIZE + 1) do return
	dest := join(t, source.root, "too-large")
	defer delete(dest, A())
	stdout, stderr: bytes.Buffer
	bytes.buffer_init_allocator(&stdout, 0, 0, A())
	defer bytes.buffer_destroy(&stdout)
	bytes.buffer_init_allocator(&stderr, 0, 0, A())
	defer bytes.buffer_destroy(&stderr)
	err := invoke(&source, PASSWORD + "\n", &stdout, &stderr, archive.Backup_Options{dest, STDIN_PASSWORD})
	testing.expect(t, strings.contains(err.text, entry))
	testing.expect(t, strings.contains(err.text, "maximum allowed size"))
	_ = expect_code(t, err, fault.EXIT_IO)
	testing.expect_value(t, bytes.buffer_to_string(&stdout), "")
	absent(t, dest)
}

@(test)
TestRunBackup_RejectsDestinationInsideDataDir :: proc(t: ^testing.T) {
	f: Fixture
	prepare(t, &f)
	defer finish(&f)
	dest := join(t, f.data, "exports")
	defer delete(dest, A())
	_ = backup_to(t, &f, dest, code = 11)
	absent(t, dest)
}

@(test)
backup_rejects_destination_under_case_alias :: proc(t: ^testing.T) {
	f: Fixture
	prepare(t, &f)
	defer finish(&f)
	alias := join(t, f.root, "DATA")
	defer delete(alias, A())
	_, err := storage.stat(&f.sys, alias, A())
	if err.kind == .Not_Exist {
		fault.destroy(&err)
		return // The symlink test covers alternate paths on a case-sensitive filesystem.
	}
	if !expect_code(t, err, 0) do return
	dest := join(t, alias, "exports")
	defer delete(dest, A())
	_ = backup_to(t, &f, dest, code = 11)
	absent(t, dest)
}

@(test)
backup_destination_file_rules :: proc(t: ^testing.T) {
	f: Fixture
	prepare(t, &f)
	defer finish(&f)
	meta := vpath(t, f.data, storage.META_FILE)
	defer delete(meta, A())
	outside := join(t, f.root, "outside")
	defer delete(outside, A())
	write(t, outside, "keep")
	for row in ([2]struct { path: string, code: int }{{meta, 11}, {outside, 13}}) {
		_ = backup_to(t, &f, row.path, code = row.code)
		child := join(t, row.path, "child")
		defer delete(child, A())
		_ = backup_to(t, &f, child, code = row.code)
	}
	raw := read(t, outside)
	defer delete(raw, A())
	testing.expect_value(t, string(raw), "keep")
}

@(test)
TestWritePasswordLockedZip_RejectsTooManyEntries :: proc(t: ^testing.T) {
	root := temp(t)
	defer drop(root)
	path := join(t, root, "over.zip")
	defer delete(path, A())
	entries, ae := make([]archive.Entry, 65536, A())
	if !testing.expect(t, ae == nil) do return
	defer delete(entries, A())
	sys := storage.system()
	_ = expect_code(t, archive.write_archive(&sys, path, PASSWORD, entries, A()), 13,
		"backup archive entry count 65536 exceeds zip limit")
	absent(t, path)
}

@(test)
TestRunBackup_RejectsDestinationSymlinkIntoDataDir :: proc(t: ^testing.T) {
	f: Fixture
	prepare(t, &f)
	defer finish(&f)
	if os.symlink(f.data, f.out) != nil {
		testing.expect(t, false, "could not plant directory symlink")
		return
	}
	dest := join(t, f.out, "nested")
	defer delete(dest, A())
	_ = backup_to(t, &f, dest, code = 11)
	absent(t, dest)
}

@(test)
TestRunBackup_DefaultsToCurrentWorkingDirectory :: proc(t: ^testing.T) {
	f: Fixture
	prepare(t, &f)
	defer finish(&f)
	path := backup_to(t, &f, "")
	defer delete(path, A())
	testing.expect(t, strings.has_prefix(path, f.root))
	testing.expect(t, strings.has_suffix(path, "kinko-backup-20261227T061407Z.zip"))
}

@(test)
TestCollectBackupSourceFiles_RejectsSymlinkInDataDir :: proc(t: ^testing.T) {
	f: Fixture
	prepare(t, &f)
	defer finish(&f)
	link := join(t, f.data, "symlink")
	defer delete(link, A())
	if os.symlink(f.config, link) != nil {
		testing.expect(t, false, "could not plant source symlink")
		return
	}
	entries, err := archive.collect(&f.sys, f.data, f.config, A())
	defer archive.destroy_entries(entries, A())
	_ = expect_code(t, err, 13)
}

@(test)
TestCollectBackupSourceFiles_RejectsBootstrapSymlink :: proc(t: ^testing.T) {
	f: Fixture
	prepare(t, &f)
	defer finish(&f)
	if os.symlink(f.config, f.out) != nil {
		testing.expect(t, false, "could not plant bootstrap symlink")
		return
	}
	entries, err := archive.collect(&f.sys, f.data, f.out, A())
	defer archive.destroy_entries(entries, A())
	_ = expect_code(t, err, 13)
}

@(test)
TestZipCryptoEncrypt_MatchesPKZIPVector :: proc(t: ^testing.T) {
	expected := [11]byte{0x17, 0x51, 0x30, 0xe9, 0xec, 0x40, 0xb2, 0x5b, 0x62, 0xec, 0x7a}
	actual: [11]byte
	archive.encrypt("päss", b("hello world"), actual[:])
	testing.expect_value(t, actual, expected)
	archive.decrypt("päss", actual[:], actual[:])
	testing.expect_value(t, string(actual[:]), "hello world")
}
