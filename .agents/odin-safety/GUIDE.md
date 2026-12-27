# Memory and thread safety in Odin

Every statement here was checked with Odin dev-2026-12 on macOS arm64, by a small program or
in the source of the core library. The rules come from a review of four Odin code bases.
Check again after a compiler update.

The safe forms are in [examples/safety_test.odin](examples/safety_test.odin).

## What finds what

| Mistake | Compiler | Plain run | Address sanitizer | Other |
|---|---|---|---|---|
| Thread gets a pointer to a local that is gone | silent | looks correct | found | `check.py` |
| `t.data` cast to the wrong type | silent | looks correct | found | poly data refuses it |
| Returned value freed in a `defer` | silent | looks correct | found | `check.py` |
| Element pointer kept over `append` | silent | looks correct | found | review |
| Temporary string used after `free_all` | silent | wrong text | **not found** | review |
| String over a local array returned | warning | wrong text | - | treat warnings as errors |
| Double free | silent | crash, or a test that still passes | found | tests with fatal bad memory |
| Leak | silent | looks correct | - | tests with fatal bad memory |
| `delete` with a shorter length | silent | looks correct | not found | `Size_Allocator` in the examples |
| Plain access to an atomic field | silent | looks correct | not found | `-vet-atomic-access`, thread sanitizer |

## 1. Threads

```odin
// Unsafe: send_view is gone when begin returns. No tool warns at compile time.
begin :: proc() -> ^thread.Thread {
	send_view := View{}
	t := thread.create(worker)
	t.data = &send_view
	thread.start(t)
	return t
}

// Exactly as unsafe: the pointer is copied, not the view.
return thread.create_and_start_with_poly_data(&send_view, worker)

// Safe: the value is copied into the thread.
th := thread.create_and_start_with_poly_data(Send_Job{id, size}, worker)
if th == nil do return .Thread
```

- A value may have up to 64 bytes (`MAX_USER_ARGUMENTS` pointers); larger ones do not compile.
  The forms with 2, 3 and 4 arguments share that limit. For more data allocate a job with one
  owner that frees it after the join.
- The copy is shallow. A slice, string, map or pointer in the value still borrows its memory.
- Creation returns nil when memory or threads run out. When a group starts only partly, tell
  the started workers to stop, destroy them, and only then return. Do not let them wait at a
  barrier for a worker that never started.
- `thread.destroy` joins and frees. Calling it for a thread that was created but not started
  starts it first, so its data must be complete.
- `self_cleanup` frees the handle by itself: never join, destroy or read it afterwards, and
  give the worker data that it owns.
- A worker does not inherit the caller's `context`. Without `init_context` it gets the default
  allocator and its own temporary allocator, which is destroyed at its end. Pass the allocator
  for results explicitly, and return nothing from the worker's temporary memory. With
  `init_context` you own the clean up of its temporary allocator.
- Results: the worker writes, the owner joins, then the owner reads. No lock is needed then.
- Shut down in this order: refuse new work, set the atomic stop flag, wake the worker, destroy
  the thread, free what it used.

## 2. Returned values and `defer`

```odin
// Unsafe in both ways.
load :: proc() -> (out: []int, err: Error) {
	out = make([]int, 4)
	defer if err != .None { delete(out); out = nil }
	if bad() do return out, .Bad // the caller receives freed memory
	if odd() do return nil, .Odd // the defer sees nil: the allocation leaks
	return
}
```

Return values are copied before a `defer` runs. Therefore a `defer` must not free, clear or
assign a named result, and must not report an error through one. The compiler rejects
only the plain form `defer err = .Late`; inside `defer if` or a block it is silent and has no effect. This also hides a failed
close, rollback or finalize: call it before the `return` and use its result.

```odin
building := make([]int, 4, allocator) or_return
published := false
defer if !published { delete(building, allocator) }
if bad() do return nil, .Bad
published = true
return building, .None
```

A `defer` that releases a local, or storage the caller passed by pointer, is fine.

## 3. Allocation and growth

- `new`, `make`, `strings.clone` let you ignore the error without a warning. Take the error.
- `append` returns the count and an error. With several items it can store a part of them, so
  do not clear the source before you compared the count.
- A map insertion without memory is silent: the key is simply missing.
- Make the fallible step first: `reserve(&list, len(list) + 1)`, then transfer or count.
- Never derive "it worked" from an optional diagnostic string. Its allocation can fail too.

## 4. Size and allocator

`delete` passes the length of a slice or string, but the capacity of a dynamic array. The
default heap ignores the size, other allocators do not, and the tracking allocator does not
report it. Keep the dynamic array as the owner, or return an exact copy. The same holds for
`strings.to_string(builder)`: the builder stays the owner. Store the allocator in the owner.
Use `#+vet explicit-allocators` at the top of a file where the default is never right.

## 5. Owners

- A copied struct shares its pointers; destroying both frees twice, and clearing one does not
  clear the other. Pass owners by pointer, move them explicitly and clear the source.
- An object whose address is known to a thread, callback or itself must not move: allocate it,
  and never keep it by value in a dynamic array or map.
- When a constructor acquires several things, register the release of each one before the next.
  `if !init(&a) || !init(&b) do return` leaks `a`.
- `destroy` accepts a partly built and an already destroyed object.

## 6. Borrowed memory

- State in the comment of the procedure whether a returned string or slice is owned, and
  otherwise when it ends. `strings.trim`, `cut` and slices alias their input; `clone`,
  `split` and `concatenate` allocate.
- Do not mix literals and owned strings in one field, unless a flag tells them apart.
- Whoever calls `free_all(context.temp_allocator)` owns every temporary value. A library
  procedure does not call it. Clone what must survive.

## 7. Shared state

- Publish with `.Release`, observe with `.Acquire`; use a mutex for more than one field.
- Fields that are atomic somewhere are atomic everywhere, except before the thread starts and
  after the join. `-vet-atomic-access` reports the rest.
- A result that arrives late carries an identity (generation or ticket). Compare it before use.

## 8. Foreign callbacks

- `proc "c"` has no context: set `context = runtime.default_context()` before any Odin call.
- User data lives until the last possible callback, also after cancel, close and failure.
- A block that outlives the call is copied; each retain has one release on every path.
- `cstring(raw_data(s))` is not terminated. Clone to a C string and refuse embedded NUL bytes.

## 9. Sanitizers

```sh
odin test PKG -debug -o:none -sanitize:address -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:FILE
ASAN_OPTIONS=detect_stack_use_after_return=1   # needed for pointers to locals
odin test PKG -debug -o:none -sanitize:thread  -out:FILE
```

On macOS the address sanitizer needs [examples/asan_darwin.odin](examples/asan_darwin.odin) in the
package, otherwise the link fails on `___asan_version_mismatch_check_v8`. A failed link looks
like a check that found nothing, so test the exit status of the build.

## 10. The checker

`check.py` finds: `THREAD-RAW`, `THREAD-PTR`, `THREAD-NIL`, `DEFER-RESULT`, `SHORT-SLICE`,
`VOLATILE`, `BOUNDS`, and with `--strict` also `ALLOC`. It reads text, not types: it misses
cases and can be wrong. `--base REF` reports only changed lines, which suits an older code base.
