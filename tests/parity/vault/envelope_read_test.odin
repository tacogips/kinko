#+test
package parity_vault

import byte_slices "core:bytes"
import "core:mem"
import "core:os"
import "core:testing"
import "../../../src/fault"
import "../../../src/storage"

Envelope_Read_Hook :: struct {
	t: ^testing.T,
	fail_step: storage.Step,
	fail_at, reads, opens, stats, closes: int,
	grow, shrink: bool,
}

envelope_read_hook :: proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
	hook := (^Envelope_Read_Hook)(data)
	occurrence := 1
	#partial switch step {
	case .Open: hook.opens += 1
	case .Stat: hook.stats += 1
	case .Close: hook.closes += 1
	case .Read:
		hook.reads += 1
		occurrence = hook.reads
		if occurrence == 2 && (hook.grow || hook.shrink) {
			file, err := os.open(path, {.Write, .Append})
			if !testing.expect_value(hook.t, err, nil) do return storage.IO_ERROR
			defer testing.expect_value(hook.t, os.close(file), nil)
			if hook.grow {
				n, write_err := os.write(file, bytes("!"))
				testing.expect_value(hook.t, n, 1)
				testing.expect_value(hook.t, write_err, nil)
			} else {
				testing.expect_value(hook.t, os.truncate(file, storage.READ_CHUNK + 3), nil)
			}
		}
	}
	return storage.IO_ERROR if step == hook.fail_step && occurrence == hook.fail_at else 0
}

compare_envelope_read :: proc(t: ^testing.T, path: string, hook: ^Envelope_Read_Hook, diagnostic: string) {
	a := A()
	sys := storage.System{data = hook, fault = envelope_read_hook}
	data, err := storage.read_envelope(&sys, path, a)
	defer delete(data, a)
	defer fault.destroy(&err)

	// The reference opens after the second handle made its edit. Its Read
	// injection is once per read_file, rather than once per native read.
	ref := Envelope_Read_Hook{t = t, fail_step = hook.fail_step, fail_at = min(1, hook.fail_at)}
	ref_sys := storage.System{data = &ref, fault = envelope_read_hook}
	want, want_err := storage.read_file(&ref_sys, path, a)
	defer delete(want, a)
	defer fault.destroy(&want_err)
	testing.expectf(t, byte_slices.equal(data, want) && err.kind == want_err.kind &&
		err.code == want_err.code && err.text == want_err.text,
		"%s: got %d bytes and %v %q, expected %d bytes and %v %q",
		diagnostic, len(data), err.kind, err.text, len(want), want_err.kind, want_err.text)
	if err.kind != .None do testing.expect(t, data == nil)
	testing.expect_value(t, hook.opens, 1)
	testing.expect_value(t, hook.stats, ref.closes)
	testing.expect_value(t, hook.closes, ref.closes)
}

make_envelope_read_data :: proc(t: ^testing.T, size: int) -> []byte {
	data, err := make([]byte, size, A())
	if !testing.expect_value(t, err, nil) do return nil
	for &value, i in data do value = byte(i % 251 + 1)
	return data
}

@(test)
envelope_read_peak :: proc(t: ^testing.T) {
	root := temp_root(t)
	defer drop_root(root)
	path := join(t, root, "envelope")
	defer delete(path, A())
	for size in ([4]int{0, 1, 1024 * 1024, 2 * 1024 * 1024 + 5}) {
		expected := make_envelope_read_data(t, size)
		defer delete(expected, A())
		write(t, nil, path, string(expected))

		tracking: mem.Tracking_Allocator
		mem.tracking_allocator_init(&tracking, A(), A())
		defer mem.tracking_allocator_destroy(&tracking)
		a := mem.tracking_allocator(&tracking)
		data, err := storage.read_envelope(nil, path, a)
		if expect_ok(t, err) {
			testing.expect(t, byte_slices.equal(data, expected), "sized envelope read changed the bytes")
			testing.expect_value(t, tracking.current_memory_allocated, i64(size))
		}
		delete(data, a)
		testing.expect_value(t, len(tracking.allocation_map), 0)
		testing.expectf(t, tracking.peak_memory_allocated <= i64(size + 4096),
			"envelope read exceeded peak limit: %d bytes for a %d-byte file", tracking.peak_memory_allocated, size)

		hook := Envelope_Read_Hook{t = t}
		compare_envelope_read(t, path, &hook, "regular envelope read differs")
	}
}

@(test)
envelope_read_paths :: proc(t: ^testing.T) {
	root := temp_root(t)
	defer drop_root(root)
	path := join(t, root, "envelope")
	defer delete(path, A())
	link := join(t, root, "link")
	defer delete(link, A())
	write(t, nil, path, "envelope")
	if !testing.expect_value(t, os.symlink(path, link), nil) do return
	missing := join(t, root, "missing")
	defer delete(missing, A())
	for name in ([3]string{link, root, missing}) {
		hook := Envelope_Read_Hook{t = t}
		compare_envelope_read(t, name, &hook, "envelope path handling differs")
	}
}

@(test)
envelope_read_changed_size :: proc(t: ^testing.T) {
	root := temp_root(t)
	defer drop_root(root)
	path := join(t, root, "envelope")
	defer delete(path, A())
	expected := make_envelope_read_data(t, 2 * storage.READ_CHUNK)
	defer delete(expected, A())
	for grow in ([2]bool{true, false}) {
		write(t, nil, path, string(expected))
		hook := Envelope_Read_Hook{t = t, grow = grow, shrink = !grow}
		compare_envelope_read(t, path, &hook, "changed-size envelope read did not rewind and retry")
		info, err := storage.stat(nil, path, A())
		if expect_ok(t, err) {
			testing.expect_value(t, info.size, i64(len(expected) + 1 if grow else storage.READ_CHUNK + 3))
		}
	}
}

@(test)
envelope_read_failed_stat :: proc(t: ^testing.T) {
	root := temp_root(t)
	defer drop_root(root)
	path := join(t, root, "envelope")
	defer delete(path, A())
	write(t, nil, path, "content")
	hook := Envelope_Read_Hook{t = t, fail_step = .Stat, fail_at = 1}
	compare_envelope_read(t, path, &hook, "envelope read did not fall back after failed Stat")
	testing.expect_value(t, hook.reads, 1)
}

@(test)
envelope_read_io_failures :: proc(t: ^testing.T) {
	root := temp_root(t)
	defer drop_root(root)
	path := join(t, root, "envelope")
	defer delete(path, A())
	expected := make_envelope_read_data(t, 2 * storage.READ_CHUNK + 5)
	defer delete(expected, A())
	write(t, nil, path, string(expected))
	for at in ([3]int{1, 2, 4}) {
		hook := Envelope_Read_Hook{t = t, fail_step = .Read, fail_at = at}
		compare_envelope_read(t, path, &hook, "envelope Read fault differs")
		testing.expect_value(t, hook.reads, at)
	}
	hook := Envelope_Read_Hook{t = t, fail_step = .Close, fail_at = 1}
	compare_envelope_read(t, path, &hook, "envelope Close fault differs")
}

@(test)
envelope_read_allocation_failures :: proc(t: ^testing.T) {
	root := temp_root(t)
	defer drop_root(root)
	path := join(t, root, "envelope")
	defer delete(path, A())
	for grow in ([2]bool{false, true}) {
		expected := make_envelope_read_data(t, 2 * storage.READ_CHUNK)
		defer delete(expected, A())
		allocations := 0
		for fail_at := 0; fail_at <= allocations; fail_at += 1 {
			write(t, nil, path, string(expected))
			tracking: mem.Tracking_Allocator
			mem.tracking_allocator_init(&tracking, A(), A())
			defer mem.tracking_allocator_destroy(&tracking)
			state := Fail_Allocator{backing = mem.tracking_allocator(&tracking), fail_at = fail_at}
			a := mem.Allocator{fail_allocation, &state}
			hook := Envelope_Read_Hook{t = t, grow = grow}
			sys := storage.System{data = &hook, fault = envelope_read_hook}
			data, err := storage.read_envelope(&sys, path, a)
			if fail_at == 0 {
				allocations = state.seen
				testing.expect(t, allocations > 0)
				testing.expect_value(t, err.kind, fault.Kind.None)
				testing.expect_value(t, len(data), len(expected) + int(grow))
			} else {
				testing.expect(t, state.seen >= fail_at)
				testing.expect_value(t, err.kind, fault.Kind.Out_Of_Memory)
				testing.expect_value(t, err.text, "out of memory")
				testing.expect(t, data == nil)
			}
			fault.destroy(&err)
			delete(data, a)
			testing.expect_value(t, len(tracking.allocation_map), 0)
		}
	}
}
