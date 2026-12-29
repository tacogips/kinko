#+test
package parity_archive

import "core:bytes"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"

import archive "../../../src/archive"
import "../../../src/fault"
import "../../../src/storage"

@(test)
backup_destination_rejects_invalid_links :: proc(t: ^testing.T) {
	f: Fixture
	prepare(t, &f)
	defer finish(&f)
	meta := vpath(t, f.data, storage.META_FILE)
	defer delete(meta, A())
	loop := join(t, f.root, "loop")
	defer delete(loop, A())
	dangling := join(t, f.root, "dangling")
	defer delete(dangling, A())
	missing := join(t, f.data, "missing-target")
	defer delete(missing, A())
	if !testing.expect(t, os.symlink(meta, f.out) == nil) do return
	if !testing.expect(t, os.symlink(loop, loop) == nil) do return
	if !testing.expect(t, os.symlink(missing, dangling) == nil) do return

	out, stderr: bytes.Buffer
	bytes.buffer_init_allocator(&out, 0, 0, A())
	defer bytes.buffer_destroy(&out)
	bytes.buffer_init_allocator(&stderr, 0, 0, A())
	defer bytes.buffer_destroy(&stderr)
	for path in ([3]string{f.out, loop, dangling}) {
		err := invoke(&f, PASSWORD + "\n", &out, &stderr, archive.Backup_Options{path, STDIN_PASSWORD})
		_ = expect_code(t, err, fault.EXIT_IO, "Failed to create backup destination directory.")
	}
	absent(t, missing)
	testing.expect_value(t, bytes.buffer_to_string(&out), "")
}

@(test)
backup_destination_rejects_near_limit_path_inside_vault :: proc(t: ^testing.T) {
	f: Fixture
	prepare(t, &f)
	defer finish(&f)
	base := join(t, f.data, "missing-parent")
	defer delete(base, A())
	path: [posix.PATH_MAX - 1]byte
	if !testing.expect(t, len(base) < len(path) - 1) do return
	copy(path[:], base)
	// Keep each component short while approaching the total pathname limit.
	for &part, i in path[len(base):] {
		part = '/' if i % 32 == 0 else 'x'
	}
	_ = backup_to(t, &f, string(path[:]), code = fault.EXIT_POLICY)
	absent(t, base)
}

@(test)
backup_destination_accepts_search_only_parent :: proc(t: ^testing.T) {
	f: Fixture
	prepare(t, &f)
	defer finish(&f)
	parent := join(t, f.root, "search-only")
	defer delete(parent, A())
	child := join(t, parent, "writable")
	defer delete(child, A())
	dest := join(t, child, "exports")
	defer delete(dest, A())
	if !testing.expect(t, os.make_directory(parent) == nil) do return
	if !testing.expect(t, os.make_directory(child) == nil) do return
	if !testing.expect(t, os.chmod(parent, {.Execute_User, .Execute_Group, .Execute_Other}) == nil) do return
	defer {
		testing.expect(t, os.chmod(parent, {.Read_User, .Write_User, .Execute_User}) == nil)
	}

	path := backup_to(t, &f, dest)
	defer delete(path, A())
	if path != "" do expect_private(t, path)
}

@(test)
backup_destination_rejects_parent_without_search_permission :: proc(t: ^testing.T) {
	f: Fixture
	prepare(t, &f)
	defer finish(&f)
	parent := join(t, f.root, "unsearchable")
	defer delete(parent, A())
	dest := join(t, parent, "exports")
	defer delete(dest, A())
	if !testing.expect_value(t, os.make_directory(parent), nil) do return
	if !testing.expect_value(t, os.chmod(parent, {.Read_User, .Write_User}), nil) do return
	out, stderr: bytes.Buffer
	bytes.buffer_init_allocator(&out, 0, 0, A())
	defer bytes.buffer_destroy(&out)
	bytes.buffer_init_allocator(&stderr, 0, 0, A())
	defer bytes.buffer_destroy(&stderr)
	err := invoke(&f, PASSWORD + "\n", &out, &stderr, archive.Backup_Options{dest, STDIN_PASSWORD})
	testing.expect_value(t, os.chmod(parent, {.Read_User, .Write_User, .Execute_User}), nil)
	_ = expect_code(t, err, fault.EXIT_IO, "Failed to create backup destination directory.")
	testing.expect_value(t, bytes.buffer_to_string(&out), "")
	absent(t, dest)
}

@(test)
backup_destination_rejects_existing_directory_without_search_permission :: proc(t: ^testing.T) {
	f: Fixture
	prepare(t, &f)
	defer finish(&f)
	if !testing.expect_value(t, os.make_directory(f.out), nil) do return
	{
		if !testing.expect_value(t, os.chmod(f.out, {.Read_User, .Write_User}), nil) do return
		defer {
			testing.expect_value(t, os.chmod(f.out, {.Read_User, .Write_User, .Execute_User}), nil)
		}
		out, stderr: bytes.Buffer
		bytes.buffer_init_allocator(&out, 0, 0, A())
		defer bytes.buffer_destroy(&out)
		bytes.buffer_init_allocator(&stderr, 0, 0, A())
		defer bytes.buffer_destroy(&stderr)

		err := invoke(&f, PASSWORD + "\n", &out, &stderr, archive.Backup_Options{f.out, STDIN_PASSWORD})
		_ = expect_code(t, err, fault.EXIT_IO, "Failed to create backup destination directory.")
		testing.expect_value(t, bytes.buffer_to_string(&out), "")
	}
	names, err := storage.list_dir(nil, f.out, A())
	defer {
		for name in names do delete(name, A())
		delete(names, A())
	}
	if expect_code(t, err, 0) do testing.expect_value(t, len(names), 0)
}

@(test)
backup_warning_quotes_nonprintable_filename :: proc(t: ^testing.T) {
	f: Fixture
	prepare(t, &f)
	defer finish(&f)
	name :: "bad\tname.txt"
	stray := join(t, f.data, name)
	defer delete(stray, A())
	write(t, stray, "extra entry")

	out, stderr: bytes.Buffer
	bytes.buffer_init_allocator(&out, 0, 0, A())
	defer bytes.buffer_destroy(&out)
	bytes.buffer_init_allocator(&stderr, 0, 0, A())
	defer bytes.buffer_destroy(&stderr)
	err := invoke(&f, PASSWORD + "\n", &out, &stderr, archive.Backup_Options{f.out, STDIN_PASSWORD})
	if !expect_code(t, err, 0) do return
	testing.expect_value(t, bytes.buffer_to_string(&stderr),
		"warning: this backup cannot be restored until these files are removed from the data directory: \"bad\\tname.txt\"\n")
	message := bytes.buffer_to_string(&out)
	if !testing.expect(t, strings.has_prefix(message, "backup written: ")) do return
	path := strings.trim_suffix(strings.trim_prefix(message, "backup written: "), "\n")
	z := open_zip(t, path)
	defer archive.destroy_zip(&z)
	expect_entry(t, &z, "kinko-backup/" + name, "extra entry")
}
