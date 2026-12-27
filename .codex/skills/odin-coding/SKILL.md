---
name: odin-coding
description: Implement, build, test and review Odin packages with mise and Raven. Holds the memory and thread safety rules for every Odin change.
---

Start with `mise install` in a trusted checkout. Run `mise exec -- odin check src`
and `mise exec -- odin check replay` for fast feedback. Use `mise run build` for the
linked application. Keep transitions in a package independent of IO.
Keep production source files focused and under 1,000 lines: when a file exceeds 1,000 lines,
refactor it into cohesive, responsibility-based files within the same package rather than
splitting arbitrarily, and update any verification or mutant-check paths accordingly.
Borrowed trace rows expire at the end of replay.

## Memory and thread safety

The mistakes below compile without a warning and usually appear to work. Follow the
rules while writing. Before you use a thread, a `defer` cleanup, an allocation that is
returned, or a foreign callback, read the matching section of
[.agents/odin-safety/GUIDE.md](../../../.agents/odin-safety/GUIDE.md) and copy the form in
`.agents/odin-safety/examples/`, which is compiled and tested.

1. **Threads.** Start with `thread.create_and_start_with_poly_data`, never with
   `thread.create` plus `t.data = &x`. Pass a value. Poly data checks the type, but a
   pointer, slice or string inside it is only copied: `poly_data(&local)` is as unsafe as
   `t.data = &local`. If a pointer is needed, name the owner in a `// lifetime:` comment
   and join before that owner ends.
2. **Thread handles.** Check the handle for nil at once. One owner stops, then calls
   `thread.destroy`, which joins, and only then frees the data. `destroy` also starts a
   thread that was never started.
3. **Returned values.** Build in a local variable, publish once on success, return an empty
   result on failure. A `defer` runs after the return values are copied: it cannot change a
   returned value or error, and freeing a named result there leaves the caller a dangling
   pointer or leaks it.
4. **Failure.** `new`, `make`, `clone`, `append`, `reserve` and map insertion can fail.
   Check the error before the first use. A failed `append` of several items can keep some
   of them. Reserve first, then move ownership or change counters.
5. **One owner.** Every allocation has one owner, one allocator and one release. Release
   with the original pointer, size and allocator. Returning `list[:]` of a dynamic array
   loses its capacity: return the array or an exact copy. Do not copy a struct that owns
   something; move it and clear the source. `destroy` takes a pointer and clears it.
6. **Borrowing.** A slice, string or element pointer dies when its buffer grows, its
   arena resets or its owner is freed. Take it again after `append` or a map insertion.
   Data from `context.temp_allocator` never outlives the call or loop that owns the reset.
7. **Shared fields.** Every access to a field that two threads use is atomic, or under the
   same mutex, or separated by a join. `volatile` does not synchronise.
8. **Foreign code.** A callback sets a valid `context`, and its user data lives until the
   last possible call. Check integer widths, NUL bytes and retain or release at the border.
9. **Numbers.** Check before the operation: `a > max(int) / b`, `a < b` before unsigned
   `a - b`, the range before a narrowing cast. Keep bounds checks on. The zero value of a
   result type must not mean success or permission.
10. **Files and processes.** Handle short reads and writes and EINTR, close every
    descriptor on every path, report a failed close or sync, and reap every child.

## Checks

- `mise run verify:safety` finds the common violations, runs the extra compiler checks and
  tests the examples. For a change in an older code base run
  `python3 -B .agents/odin-safety/check.py --base main`. Accept a finding only with a
  `// safety: <reason>` comment that states why the place is safe.
- Run every `odin test` with `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`. Without it, leaks
  and double frees pass.
- For new threads, callbacks or manual memory also run the package tests with
  `-sanitize:address` and `-sanitize:thread` (setup in the guide). Neither finds temporary
  memory that is used after its reset: that needs review.
- Test each constructor with an allocator that fails at the first, second and every later
  allocation. Let concurrency tests wait for an event, not for a time.

## Speed and delivery

Compile checks and tests without optimization (`-o:none`). Optimized builds (`-o:speed`)
belong to the release check, benchmarks and shipped binaries: a large package can take
minutes to optimize and seconds without. Run them only when `ODIN_CHECK_RELEASE=1`.
Compile a test binary once and select tests at run time with `-tests:a,b` instead of
compiling again for another `ODIN_TEST_NAMES`. Run independent checks concurrently
with bounded workers, and do not repeat a check that passed on unchanged inputs.
A check that compiles a package with generated or prepared dependencies names the task
that makes them in `depends`; prove it once in a fresh clone.
Run `mise run test` before delivery. Report model coverage and proof scope separately.
