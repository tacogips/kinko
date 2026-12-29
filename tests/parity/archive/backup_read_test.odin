#+test
package parity_archive

import "core:bytes"
import "core:log"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

import archive "../../../src/archive"
import "../../../src/fault"
import "../../../src/storage"
import "../../fixture"

Read_Source_Change :: enum {
	Replace_File, Replace_Link, Replace_FIFO, Grow, Truncate, Fail_Stat, Fail_Read, Fail_Close, Fail_Read_And_Close,
}

Read_Source_Hook :: struct {
	t: ^testing.T,
	path, saved: string,
	change: Read_Source_Change,
	opens, stats, reads, closes: int,
}

SOURCE_BYTES :: "backup-source-wipe-fixture"
SOURCE_SIZE :: storage.READ_CHUNK + 5

backup_source_hook :: proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
	hook := (^Read_Source_Hook)(data)
	if path != hook.path do return 0
	#partial switch step {
	case .Open:
		hook.opens += 1
		#partial switch hook.change {
		case .Replace_File, .Replace_Link, .Replace_FIFO:
			if !testing.expect_value(hook.t, os.rename(path, hook.saved), nil) do return storage.IO_ERROR
			#partial switch hook.change {
			case .Replace_File: write(hook.t, path, SOURCE_BYTES)
			case .Replace_Link: testing.expect_value(hook.t, os.symlink(hook.saved, path), nil)
			case .Replace_FIFO: make_test_fifo(hook.t, path)
			case: unreachable()
			}
		}
	case .Stat:
		hook.stats += 1
		if hook.change == .Fail_Stat do return storage.IO_ERROR
	case .Read:
		hook.reads += 1
		if hook.reads == 2 {
			#partial switch hook.change {
			case .Grow: change_read_file(hook.t, path, .Grow, 0)
			case .Truncate: change_read_file(hook.t, path, .Truncate, storage.READ_CHUNK + 2)
			case .Fail_Read, .Fail_Read_And_Close: return storage.IO_ERROR
			}
		}
	case .Close:
		hook.closes += 1
		if hook.change == .Fail_Close || hook.change == .Fail_Read_And_Close do return storage.IO_ERROR
	}
	return 0
}

check_backup_source_change :: proc(t: ^testing.T, change: Read_Source_Change, bootstrap, collect: bool) {
	f: Fixture
	prepare(t, &f)
	defer finish(&f)
	vault_file := vpath(t, f.data, storage.VAULT_FILE)
	defer delete(vault_file, A())
	path := f.config if bootstrap else vault_file
	saved := join(t, f.root, "saved-source")
	defer delete(saved, A())
	write(t, path, SOURCE_BYTES)
	if !pad_archive_source(t, path, SOURCE_SIZE) do return

	hook := Read_Source_Hook{t = t, path = path, saved = saved, change = change}
	f.fake.fault_data = &hook
	f.fake.fault = backup_source_hook
	needles := [2][]byte{b(SOURCE_BYTES), b(PASSWORD)}
	wiping: fixture.Wiping
	backing := fixture.wiping_allocator(&wiping, needles[:])
	err: fault.Error
	if collect {
		entries, collect_err := archive.collect(&f.sys, f.data, f.config, backing)
		err = collect_err
		testing.expect(t, entries == nil, "collect published entries for a changed source")
		archive.destroy_entries(entries, backing)
	} else {
		out, stderr: bytes.Buffer
		bytes.buffer_init_allocator(&out, 0, 0, A())
		defer bytes.buffer_destroy(&out)
		bytes.buffer_init_allocator(&stderr, 0, 0, A())
		defer bytes.buffer_destroy(&stderr)
		err = invoke(&f, PASSWORD + "\n", &out, &stderr, archive.Backup_Options{f.out, STDIN_PASSWORD}, backing)
		testing.expect_value(t, bytes.buffer_to_string(&out), "")
		testing.expect_value(t, bytes.buffer_to_string(&stderr), "")
		testing.expect(t, err.allocator == A(), "backup diagnostic must belong to the invocation allocator")
	}
	defer fault.destroy(&err)

	parts := [4]string{"backup source changed while it was read: ", path, "", ""}
	stats, reads, closes := 1, 0, 1
	switch change {
	case .Replace_File, .Replace_FIFO:
	case .Replace_Link:
		parts = {"read backup source ", path, ": open ", path}
		stats, closes = 0, 0
	case .Grow, .Truncate:
		reads = 3
	case .Fail_Stat:
		parts = {"stat backup source ", path, ": stat ", path}
	case .Fail_Read, .Fail_Read_And_Close:
		parts = {"read backup source ", path, ": read ", path}
		reads = 2
	case .Fail_Close:
		parts = {"read backup source ", path, ": close ", path}
		reads = 3
	}
	reason := ""
	if change == .Replace_Link do reason = ": too many levels of symbolic links"
	else if parts[2] != "" do reason = ": input/output error"
	want, ae := strings.concatenate({parts[0], parts[1], parts[2], parts[3], reason}, A())
	if !testing.expect_value(t, ae, nil) do return
	defer delete(want, A())
	testing.expect(t, fault.exit_status(err) == fault.EXIT_IO, "backup accepted a changed source")
	testing.expect_value(t, err.text, want)
	testing.expect_value(t, hook.opens, 1)
	testing.expect_value(t, hook.stats, stats)
	testing.expect_value(t, hook.reads, reads)
	testing.expect_value(t, hook.closes, closes)
	fault.destroy(&err)
	testing.expect(t, wiping.blocks == nil, "backup left allocations on Host.backing")
	testing.expect(t, !wiping.failed, "backup released unwiped source bytes")
	absent(t, f.out)
}

@(test)
backup_rejects_replaced_sources :: proc(t: ^testing.T) {
	for bootstrap in ([2]bool{false, true}) {
		for collect in ([2]bool{false, true}) {
			for change in ([3]Read_Source_Change{.Replace_File, .Replace_Link, .Replace_FIFO}) {
				check_backup_source_change(t, change, bootstrap, collect)
			}
		}
	}
}

@(test)
backup_rejects_source_read_changes_and_errors :: proc(t: ^testing.T) {
	for bootstrap in ([2]bool{false, true}) {
		for collect in ([2]bool{false, true}) {
			for change in ([6]Read_Source_Change{.Grow, .Truncate, .Fail_Stat, .Fail_Read, .Fail_Close, .Fail_Read_And_Close}) {
				check_backup_source_change(t, change, bootstrap, collect)
			}
		}
	}
}

@(test)
backup_uses_size_and_time_of_open_source :: proc(t: ^testing.T) {
	f: Fixture
	prepare(t, &f)
	defer finish(&f)
	write(t, f.config, SOURCE_BYTES)
	// Set two different times explicitly, independent of clock resolution.
	stamp :: 1600000000
	before := time.unix(stamp - 10, 0)
	if !testing.expect_value(t, os.chtimes(f.config, before, before), nil) do return
	hook := Read_Source_Hook{t = t, path = f.config}
	f.fake.fault_data = &hook
	f.fake.fault = proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
		hook := (^Read_Source_Hook)(data)
		if step == .Open && path == hook.path {
			change_read_file(hook.t, path, .Grow, 0)
			after := time.unix(stamp, 0)
			testing.expect_value(hook.t, os.chtimes(path, after, after), nil)
		}
		return 0
	}
	entries, err := archive.collect(&f.sys, f.data, f.config, A())
	if !expect_code(t, err, 0) do return
	defer archive.destroy_entries(entries, A())
	entry := entries[len(entries) - 1]
	testing.expect_value(t, entry.name, BOOTSTRAP)
	testing.expect_value(t, string(entry.data), SOURCE_BYTES + "!")
	testing.expect_value(t, entry.unix_seconds, stamp)
}

@(test)
backup_collect_keeps_exact_size_memory_budget :: proc(t: ^testing.T) {
	f: Fixture
	prepare(t, &f)
	defer finish(&f)
	path := vpath(t, f.data, storage.VAULT_FILE)
	defer delete(path, A())
	size :: 8 * 1024 * 1024
	if !pad_archive_source(t, path, size) do return

	tracking: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracking, A(), A())
	defer mem.tracking_allocator_destroy(&tracking)
	a := mem.tracking_allocator(&tracking)
	entries, err := archive.collect(&f.sys, f.data, f.config, a)
	if !expect_code(t, err, 0) do return
	total: i64
	found := false
	for entry in entries {
		total += i64(len(entry.data))
		if entry.name == NAMES[2] {
			found = true
			testing.expect_value(t, len(entry.data), size)
		}
	}
	testing.expect(t, found, "collect did not return the 8 MiB vault entry")
	archive.destroy_entries(entries, a)
	overhead := tracking.peak_memory_allocated - total
	log.infof("collect peak %d bytes, entry data %d bytes, overhead %d bytes", tracking.peak_memory_allocated, total, overhead)
	testing.expectf(t, overhead <= 64 * 1024, "collect used %d bytes over its entry data", overhead)
	testing.expect_value(t, tracking.current_memory_allocated, 0)
}

@(test)
backup_reports_missing_required_files_in_order :: proc(t: ^testing.T) {
	f: Fixture
	prepare(t, &f, false)
	defer finish(&f)
	if !expect_code(t, storage.ensure_layout(&f.sys, f.data, A()), 0) do return
	for name in FILES {
		path := vpath(t, f.data, name)
		defer delete(path, A())
		want, ae := strings.concatenate({"backup required source missing: ", path}, A())
		if !testing.expect_value(t, ae, nil) do return
		defer delete(want, A())
		entries, err := archive.collect(&f.sys, f.data, f.config, A())
		testing.expect(t, entries == nil)
		archive.destroy_entries(entries, A())
		if !expect_code(t, err, fault.EXIT_IO, want) do return
		write(t, path, SOURCE_BYTES)
	}
}
