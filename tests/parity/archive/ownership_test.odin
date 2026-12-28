#+test
package parity_archive

import "core:bytes"
import "core:mem/virtual"
import "core:strings"
import "core:testing"

import archive "../../../src/archive"
import "../../../src/fault"
import "../../../src/storage"
import "../../fixture"

VAULT_VALUE :: "archive-fixture-vault-value"
BOOTSTRAP_CONTENT :: "# archive-fixture-bootstrap-content\n"

check_archive_ownership :: proc(
	t: ^testing.T, f: ^Fixture, out: ^bytes.Buffer,
	operation: union{archive.Backup_Options, archive.Restore_Options},
	code := 0, error_prefix := "",
) -> bool {
	needles := [3][]byte{b(PASSWORD), b(VAULT_VALUE), b(BOOTSTRAP_CONTENT)}
	wiping: fixture.Wiping
	backing := fixture.wiping_allocator(&wiping, needles[:])
	run: virtual.Arena
	if !testing.expect_value(t, virtual.arena_init_growing(&run), .None) do return false
	defer virtual.arena_destroy(&run)
	run_allocator := virtual.arena_allocator(&run)
	stderr: bytes.Buffer
	bytes.buffer_init_allocator(&stderr, 0, 0, A())
	defer bytes.buffer_destroy(&stderr)

	err: fault.Error
	{
		context.allocator = run_allocator
		err = invoke(f, PASSWORD + "\n", out, &stderr, operation, backing)
	}
	ok := testing.expectf(t, fault.exit_status(err) == code, "expected exit %d, got %d: %s",
		code, fault.exit_status(err), err.text)
	if code != 0 {
		testing.expectf(t, strings.has_prefix(err.text, error_prefix), "unexpected diagnostic: %s", err.text)
		testing.expect(t, err.allocator == run_allocator, "diagnostic must belong to the run arena")
	}
	// cli.run releases the arena in bulk after copying the diagnostic.
	testing.expect(t, wiping.blocks == nil, "archive handler left allocations on Host.backing")
	testing.expect(t, !wiping.failed, "archive handler left secret data in a released block")
	testing.expect(t, wiping.freed > 0, "archive handler never released memory on Host.backing")
	return ok
}

@(test)
archive_handlers_release_backing_on_success :: proc(t: ^testing.T) {
	source, target: Fixture
	prepare(t, &source)
	defer finish(&source)
	prepare(t, &target, false)
	defer finish(&target)
	fixture_values(t, &source, true, value = VAULT_VALUE)
	write(t, source.config, BOOTSTRAP_CONTENT)

	out, restore_out: bytes.Buffer
	bytes.buffer_init_allocator(&out, 0, 0, A())
	defer bytes.buffer_destroy(&out)
	bytes.buffer_init_allocator(&restore_out, 0, 0, A())
	defer bytes.buffer_destroy(&restore_out)
	if !check_archive_ownership(t, &source, &out, archive.Backup_Options{source.out, STDIN_PASSWORD}) do return
	message := bytes.buffer_to_string(&out)
	if !testing.expect(t, strings.has_prefix(message, "backup written: ")) do return
	path := strings.trim_suffix(strings.trim_prefix(message, "backup written: "), "\n")
	if !check_archive_ownership(t, &target, &restore_out, archive.Restore_Options{path, true, STDIN_PASSWORD}) do return
	fixture_values(t, &target, false, value = VAULT_VALUE)
	raw := read(t, target.config)
	defer delete(raw, A())
	testing.expect_value(t, string(raw), BOOTSTRAP_CONTENT)
}

@(test)
backup_releases_backing_on_collect_and_write_errors :: proc(t: ^testing.T) {
	source: Fixture
	prepare(t, &source)
	defer finish(&source)
	write(t, source.config, BOOTSTRAP_CONTENT)
	out: bytes.Buffer
	bytes.buffer_init_allocator(&out, 0, 0, A())
	defer bytes.buffer_destroy(&out)
	options := archive.Backup_Options{source.out, STDIN_PASSWORD}

	source.fake.fault = proc(_: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
		if step == .Read && strings.has_suffix(path, "bootstrap.toml") do return storage.IO_ERROR
		return 0
	}
	_ = check_archive_ownership(t, &source, &out, options, fault.EXIT_IO, "read backup source ")
	absent(t, source.out)

	source.fake.fault = proc(_: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
		if step == .Write && strings.has_suffix(path, ".zip") do return storage.IO_ERROR
		return 0
	}
	_ = check_archive_ownership(t, &source, &out, options, fault.EXIT_IO, "write local header for ")
	archive_path := join(t, source.out, "kinko-backup-20261227T061407Z.zip")
	defer delete(archive_path, A())
	absent(t, archive_path)
	testing.expect_value(t, bytes.buffer_to_string(&out), "")
}

@(test)
restore_releases_backing_on_zip_and_manifest_errors :: proc(t: ^testing.T) {
	source, target: Fixture
	prepare(t, &source)
	defer finish(&source)
	prepare(t, &target, false)
	defer finish(&target)
	write(t, source.config, BOOTSTRAP_CONTENT)
	extra := join(t, source.data, "extra.txt")
	defer delete(extra, A())
	write(t, extra, "extra entry")
	path := backup_to(t, &source, source.out)
	defer delete(path, A())
	if path == "" do return
	out: bytes.Buffer
	bytes.buffer_init_allocator(&out, 0, 0, A())
	defer bytes.buffer_destroy(&out)
	options := archive.Restore_Options{path, true, STDIN_PASSWORD}

	_ = check_archive_ownership(t, &target, &out, options, fault.EXIT_POLICY, "unexpected archive entry name: ")
	no_vault(t, target.data)
	absent(t, target.config)

	raw := read(t, path)
	defer delete(raw, A())
	if !testing.expect(t, len(raw) > 30) do return
	raw[0] = 0 // The local-header error includes the entry name and owns its text.
	write(t, path, string(raw))
	_ = check_archive_ownership(t, &target, &out, options, fault.EXIT_POLICY, "local header signature mismatch for ")
	no_vault(t, target.data)
	absent(t, target.config)
	testing.expect_value(t, bytes.buffer_to_string(&out), "")
}
