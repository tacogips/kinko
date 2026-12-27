#+test
package odin_safety_examples

import "core:mem"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"

// 1. Thread argument by value: the runtime copies it, so no lifetime is shared.
Sum_Job :: struct {
	values: [4]int,
	out:    ^int, // must outlive the join, see run_sum
}

sum_worker :: proc(job: Sum_Job) {
	total := 0
	for v in job.values do total += v
	job.out^ = total
}

run_sum :: proc(values: [4]int) -> (total: int, ok: bool) {
	// lifetime: total_cell lives in this frame and destroy joins before the frame ends.
	total_cell: int
	th := thread.create_and_start_with_poly_data(Sum_Job{values, &total_cell}, sum_worker)
	if th == nil do return 0, false
	thread.destroy(th) // joins, then frees the handle
	return total_cell, true
}

// 2. Long-lived worker: heap owner with a stable address, atomic stop, stop -> destroy -> free.
Service :: struct {
	stop:      bool, // atomic
	ticks:     int,  // atomic
	th:        ^thread.Thread,
	allocator: mem.Allocator,
}

service_worker :: proc(s: ^Service) {
	for !sync.atomic_load_explicit(&s.stop, .Acquire) {
		sync.atomic_add(&s.ticks, 1)
		thread.yield()
	}
}

service_open :: proc(allocator: mem.Allocator) -> (s: ^Service, ok: bool) {
	service, err := new(Service, allocator)
	if err != nil do return nil, false
	service.allocator = allocator
	// lifetime: service is freed only in service_close, after destroy has joined.
	service.th = thread.create_and_start_with_poly_data(service, service_worker)
	if service.th == nil {
		free(service, allocator)
		return nil, false
	}
	return service, true
}

service_close :: proc(s: ^Service) {
	if s == nil do return
	sync.atomic_store_explicit(&s.stop, true, .Release)
	thread.destroy(s.th)
	free(s, s.allocator)
}

// 3. Build in a local, publish once. The cleanup never touches a named result.
Load_Error :: enum {
	None,
	Memory,
	Invalid,
}

load_names :: proc(input: []string, allocator: mem.Allocator) -> (names: []string, err: Load_Error) {
	building, alloc_err := make([]string, len(input), allocator)
	if alloc_err != nil do return nil, .Memory
	done := 0
	published := false
	defer if !published {
		for name in building[:done] do delete(name, allocator)
		delete(building, allocator)
	}
	for text in input {
		if text == "" do return nil, .Invalid
		copy, clone_err := strings.clone(text, allocator)
		if clone_err != nil do return nil, .Memory
		building[done] = copy
		done += 1
	}
	published = true
	return building, .None
}

names_destroy :: proc(names: ^[]string, allocator: mem.Allocator) {
	for name in names do delete(name, allocator)
	delete(names^, allocator)
	names^ = nil
}

// 4. Growth can fail, also halfway. Reserve first, then transfer ownership.
queue_add :: proc(queue: ^[dynamic]string, text: string, allocator: mem.Allocator) -> bool {
	if reserve(queue, len(queue) + 1) != nil do return false
	owned, err := strings.clone(text, allocator)
	if err != nil do return false
	append(queue, owned) // capacity is proven above
	return true
}

// 5. A dynamic array keeps its capacity. Hand out an exact allocation instead of `list[:]`.
even_numbers :: proc(limit: int, allocator: mem.Allocator) -> (out: []int, err: mem.Allocator_Error) {
	list := make([dynamic]int, 0, 4, allocator) or_return
	defer delete(list)
	for i := 0; i < limit; i += 2 {
		append(&list, i) or_return
	}
	exact := make([]int, len(list), allocator) or_return
	copy(exact, list[:])
	return exact, nil
}

// 6. Size arithmetic is checked before it is used.
image_bytes :: proc(width, height, channels: int) -> (n: int, ok: bool) {
	if width <= 0 || height <= 0 || channels <= 0 do return 0, false
	if width > max(int) / height do return 0, false
	pixels := width * height
	if pixels > max(int) / channels do return 0, false
	return pixels * channels, true
}

// Failure injection: refuse allocation number `fail_at`, counted from zero.
Fail_Allocator :: struct {
	backing: mem.Allocator,
	count:   int,
	fail_at: int,
}

fail_allocator :: proc(f: ^Fail_Allocator) -> mem.Allocator {
	return {fail_allocator_proc, f}
}

fail_allocator_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	f := (^Fail_Allocator)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		index := f.count
		f.count += 1
		if index == f.fail_at do return nil, .Out_Of_Memory
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old, old_size, loc)
}

// Remember every size and count a free with another one. The tracking allocator does not.
Size_Allocator :: struct {
	backing: mem.Allocator,
	sizes:   map[rawptr]int,
	wrong:   int,
}

size_allocator_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	s := (^Size_Allocator)(data)
	#partial switch mode {
	case .Free, .Resize, .Resize_Non_Zeroed:
		if old != nil {
			if s.sizes[old] != old_size do s.wrong += 1
			delete_key(&s.sizes, old)
		}
	}
	out, err := s.backing.procedure(s.backing.data, mode, size, alignment, old, old_size, loc)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if err == nil && len(out) > 0 do s.sizes[raw_data(out)] = size
	}
	return out, err
}

@(test)
thread_value_and_result :: proc(t: ^testing.T) {
	total, ok := run_sum({1, 2, 3, 4})
	testing.expect(t, ok)
	testing.expect_value(t, total, 10)
}

@(test)
service_stops_before_it_is_freed :: proc(t: ^testing.T) {
	s, ok := service_open(context.allocator)
	if !testing.expect(t, ok) do return
	for sync.atomic_load(&s.ticks) == 0 do thread.yield()
	service_close(s)
}

@(test)
every_failed_allocation_is_clean :: proc(t: ^testing.T) {
	input := []string{"a", "bc", "def"}
	for fail_at in 0 ..< 16 {
		f := Fail_Allocator{context.allocator, 0, fail_at}
		names, err := load_names(input, fail_allocator(&f))
		if err == .None {
			testing.expect_value(t, len(names), 3)
			names_destroy(&names, fail_allocator(&f))
			testing.expect_value(t, fail_at, 4)
			return
		}
		testing.expect_value(t, err, Load_Error.Memory)
		testing.expect(t, names == nil)
	}
	testing.fail(t)
}

@(test)
invalid_input_is_clean :: proc(t: ^testing.T) {
	names, err := load_names({"a", ""}, context.allocator)
	testing.expect_value(t, err, Load_Error.Invalid)
	testing.expect(t, names == nil)
}

@(test)
queue_keeps_its_items_when_growth_fails :: proc(t: ^testing.T) {
	for fail_at in 0 ..< 2 {
		f := Fail_Allocator{context.allocator, 0, fail_at}
		a := fail_allocator(&f)
		queue: [dynamic]string
		queue.allocator = a
		testing.expect(t, !queue_add(&queue, "x", a))
		testing.expect_value(t, len(queue), 0)
		testing.expect(t, queue_add(&queue, "y", a))
		testing.expect_value(t, queue[0], "y")
		delete(queue[0], a)
		delete(queue)
	}
}

@(test)
result_has_its_exact_allocation :: proc(t: ^testing.T) {
	sizes := Size_Allocator{backing = context.allocator}
	defer delete(sizes.sizes)
	a := mem.Allocator{size_allocator_proc, &sizes}
	out, err := even_numbers(9, a)
	testing.expect(t, err == nil)
	testing.expect_value(t, len(out), 5)
	delete(out, a)
	testing.expect_value(t, sizes.wrong, 0)
	testing.expect_value(t, len(sizes.sizes), 0)
}

@(test)
sizes_do_not_wrap :: proc(t: ^testing.T) {
	n, ok := image_bytes(100, 50, 4)
	testing.expect(t, ok && n == 20000)
	_, ok = image_bytes(max(int) / 2, 3, 1)
	testing.expect(t, !ok)
	_, ok = image_bytes(1 << 31, 1 << 31, 4)
	testing.expect(t, !ok)
}
