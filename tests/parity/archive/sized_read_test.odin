#+test
package parity_archive

import "core:bytes"
import "core:crypto"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"

import "../../../src/fault"
import "../../../src/storage"
import "../../fixture"

Read_Change :: enum { None, Grow, Truncate, Fail }

// Change the file through a second handle without changing the reader's offset.
change_read_file :: proc(t: ^testing.T, path: string, change: Read_Change, size: int) {
	file, err := os.open(path, {.Write, .Append})
	if !testing.expect_value(t, err, nil) do return
	defer testing.expect_value(t, os.close(file), nil)
	switch change {
	case .Grow:
		n, write_err := os.write(file, b("!"))
		testing.expect_value(t, write_err, nil)
		testing.expect_value(t, n, 1)
	case .Truncate:
		testing.expect_value(t, os.truncate(file, i64(size)), nil)
	case .None, .Fail:
		unreachable()
	}
}

Read_Case :: struct {
	size, change_at, truncate_to, calls: int,
	change: Read_Change,
	end: storage.Read_End,
}

Read_Hook :: struct {
	t: ^testing.T,
	spec: Read_Case,
	calls: int,
}

count_sized_reads :: proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
	if step != .Read do return 0
	hook := (^Read_Hook)(data)
	hook.calls += 1
	if hook.calls != hook.spec.change_at do return 0
	if hook.spec.change == .Fail do return storage.IO_ERROR
	change_read_file(hook.t, path, hook.spec.change, hook.spec.truncate_to)
	return 0
}

check_sized_read :: proc(t: ^testing.T, spec: Read_Case) {
	root := temp(t)
	defer drop(root)
	path := join(t, root, "source")
	defer delete(path, A())
	expected, ae := make([]byte, spec.size, A())
	if !testing.expect_value(t, ae, nil) do return
	defer delete(expected, A())
	for &value, i in expected do value = byte(i % 251 + 1)
	write(t, path, string(expected))
	needle := expected[:min(8, len(expected))]
	needles := [1][]byte{needle}
	wiping: fixture.Wiping
	a := fixture.wiping_allocator(&wiping, needles[:])
	hook := Read_Hook{t = t, spec = spec}
	sys := storage.System{data = &hook, fault = count_sized_reads}
	file: storage.File
	if !expect_code(t, storage.open_regular(&sys, path, &file, A()), 0) do return
	defer expect_code(t, storage.file_close(&sys, &file, A()), 0)

	data, end, err := storage.file_read_sized(&sys, &file, spec.size, a)
	if spec.change == .Fail {
		testing.expect_value(t, err.kind, fault.Kind.Path_Failed)
		want, text_err := strings.concatenate({"read ", path, ": input/output error"}, A())
		if testing.expect_value(t, text_err, nil) do testing.expect_value(t, err.text, want)
		delete(want, A())
		fault.destroy(&err)
	} else {
		_ = expect_code(t, err, 0)
		testing.expectf(t, end == spec.end, "sized read returned the wrong ending: got %v, expected %v", end, spec.end)
	}
	if spec.change == .Fail || spec.end != .Exact {
		testing.expect(t, data == nil, "failed sized read published its buffer")
	} else {
		testing.expect_value(t, len(data), spec.size)
		testing.expect(t, bytes.equal(data, expected), "sized read returned different bytes")
	}
	if len(data) > 0 do crypto.zero_explicit(raw_data(data), len(data))
	delete(data, a)
	testing.expect_value(t, hook.calls, spec.calls)
	testing.expect(t, !wiping.failed, "sized read freed unwiped source bytes")
	testing.expect(t, wiping.blocks == nil, "sized read left allocations behind")
}

@(test)
sized_read_reads_exact_bytes :: proc(t: ^testing.T) {
	chunk :: storage.READ_CHUNK
	testing.expect_value(t, chunk, 1024 * 1024)
	for spec in ([4]Read_Case{
		{size = 0, calls = 1},
		{size = 1, calls = 2},
		{size = 2 * chunk, calls = 3},
		{size = 2 * chunk + 5, calls = 4},
	}) {
		check_sized_read(t, spec)
	}
}

@(test)
sized_read_reports_short :: proc(t: ^testing.T) {
	chunk :: storage.READ_CHUNK
	// The second read succeeds with only three bytes, then the third sees EOF.
	check_sized_read(t, {size = 2 * chunk, change_at = 2, truncate_to = chunk + 3,
		calls = 3, change = .Truncate, end = .Short})
}

@(test)
sized_read_detects_growth :: proc(t: ^testing.T) {
	chunk :: storage.READ_CHUNK
	for spec in ([3]Read_Case{
		{size = 2 * chunk, change_at = 2, calls = 3, change = .Grow, end = .Grown},
		{size = 2 * chunk, change_at = 3, calls = 3, change = .Grow, end = .Grown},
		{size = 0, change_at = 1, calls = 1, change = .Grow, end = .Grown},
	}) {
		check_sized_read(t, spec)
	}
}

@(test)
sized_read_wipes_after_error :: proc(t: ^testing.T) {
	for at in ([3]int{1, 2, 4}) {
		check_sized_read(t, {size = 2 * storage.READ_CHUNK + 5, change_at = at, calls = at, change = .Fail})
	}
}

@(test)
sized_read_does_not_read_on_allocation_failure :: proc(t: ^testing.T) {
	root := temp(t)
	defer drop(root)
	path := join(t, root, "source")
	defer delete(path, A())
	write(t, path, "x")
	hook := Read_Hook{t = t}
	sys := storage.System{data = &hook, fault = count_sized_reads}
	file: storage.File
	if !expect_code(t, storage.open_regular(&sys, path, &file, A()), 0) do return
	defer expect_code(t, storage.file_close(&sys, &file, A()), 0)
	failing := mem.Allocator{procedure = proc(_: rawptr, _: mem.Allocator_Mode, _: int, _: int,
		_: rawptr, _: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
		return nil, .Out_Of_Memory
	}}
	data, _, err := storage.file_read_sized(&sys, &file, 1, failing)
	defer fault.destroy(&err)
	testing.expect_value(t, err.kind, fault.Kind.Out_Of_Memory)
	testing.expect(t, data == nil)
	testing.expect_value(t, hook.calls, 0)
}

make_test_fifo :: proc(t: ^testing.T, path: string) -> bool {
	p, ae := strings.clone_to_cstring(path, A())
	if !testing.expect_value(t, ae, nil) do return false
	defer delete(p, A())
	return testing.expect_value(t, posix.mkfifo(p, {.IRUSR, .IWUSR}), .OK)
}

@(test)
open_regular_refuses_final_symlink :: proc(t: ^testing.T) {
	root := temp(t)
	defer drop(root)
	path := join(t, root, "source")
	defer delete(path, A())
	link := join(t, root, "link")
	defer delete(link, A())
	write(t, path, "source")
	if !testing.expect_value(t, os.symlink(path, link), nil) do return
	file: storage.File
	err := storage.open_regular(nil, link, &file, A())
	defer fault.destroy(&err)
	defer expect_code(t, storage.file_close(nil, &file, A()), 0)
	testing.expect(t, err.kind == .Path_Failed && strings.has_suffix(err.text, ": too many levels of symbolic links"),
		"open_regular followed a symlink")
}

@(test)
open_regular_does_not_wait_for_fifo_writer :: proc(t: ^testing.T) {
	root := temp(t)
	defer drop(root)
	path := join(t, root, "fifo")
	defer delete(path, A())
	if !make_test_fifo(t, path) do return
	file: storage.File
	if !expect_code(t, storage.open_regular(nil, path, &file, A()), 0) do return
	defer expect_code(t, storage.file_close(nil, &file, A()), 0)
	info, err := storage.file_stat(nil, &file, A())
	if expect_code(t, err, 0) do testing.expect_value(t, info.kind, storage.File_Kind.Other)
}
