---
name: raven-ir
description: Extract executable Quint and Lean from real Odin with raven-ir, check them with independent invariants and proofs, and keep generated files fresh.
---

Odin is the source of truth. Write the transitions as ordinary Odin in the default core
fragment with `bool`, fixed-width integers, enums with a fixed backing type, value
structs, pure procedures, procedures with one leading `^State` parameter,
`if` and exhaustive `switch`. Mark arithmetic that must not wrap with
`@(raven_checked)` and compile natively with
`-custom-attribute:raven_checked,raven_wrap`. Run `mise run build:cli`, then
`raven-ir check PACKAGE`. Inspect source locations and error codes for unsupported constructs.
Keep the native compiler check enabled. Inspect `raven-ir obligations PACKAGE` for the
operations that can fault.

Use `--fragment=advanced` for fixed arrays, slices, restricted borrows,
concrete generic instances, annotated loops and recursion. Use the same
options for extraction, freshness checks and vector generation. Inspect
`raven-ir bounds --fragment=advanced PACKAGE` and give Quint an explicit
`--quint-bound PROC=K` for any missing finite limit. Include boundary
cases and distinguish bound exhaustion from arithmetic and indexing faults.
With advanced Lean output, prove both the `Except.ok` and `Except.error`
cases. Verify that caller state remains unchanged on failure.

Quint first. `raven-ir extract-quint PACKAGE -o specs/extracted/NAME.qnt`, then
write `specs/NAME_spec.qnt` by hand: it imports the extraction, chooses the inputs
(boundary values), keeps `prev`, `last`, `faulted` and `steps` variables, and
states the invariants from the intended behaviour, never by reading the code.
Include `no_overflow`, an independent statement of each transition's effect, and
reachability witnesses (deliberately violated invariants that `quint run` must
violate). Register the model and the invariant in the package check file and run
`mise run model` with the declared verification backend. Bound the depth with a `MAX_STEPS`
guard in the actions and report it. Then add a `raven.model.json` under `replay/NAME`, run `raven-quint codegen`, write the driver (apply the
decoded action to the compiled package, compare every field) and replay real
`quint run --out-itf` traces. Keep minimized failing traces in tests/regression.

Lean second. `raven-ir extract-lean PACKAGE -o proofs/extracted/Name.lean`.
Write `proofs/NameProofs.lean` with `import proofs.extracted.Name`. State the
contract independently of the implementation and quantify over every value of
the field types. A faulting procedure returns `Option`; prove that fault happens
exactly where expected. Useful tactics include `simp`, `omega`, `cases`, `rcases`, `split`,
`rfl` and structural induction. Run `raven-lean prove proofs/NameProofs.lean`
(warnings are errors, then the axiom audit: only propext, Classical.choice and
Quot.sound).

Freshness. After every Odin change re-extract and run
`raven-ir check-quint PACKAGE FILE` and `raven-ir check-lean PACKAGE FILE`; a hand
edit or a stale file fails. Never edit a generated file or a `.gen.odin` adapter.

Mutants. For each new package re-extract a mutated copy of the Odin source and
confirm that the verifier names a violated invariant, that the native replay of the
clean traces diverges (shrink with `raven-quint shrink TRACE NEW --runner BIN`),
and that the unchanged proof file fails on a named theorem. When a mutant survives, inspect its reachability and strengthen the
property or inputs if necessary. Run `mise run test`. See `src/cli/kernel` and `src/sync/run/durable`
for kinko kernels and their verification in `tests/checks`.
For additional case studies, see tab_focus and bounded_layout in Raven.

State the trust boundary with the result: translators, compiler, Lean, Quint,
its verification backend, and the C boundary are trusted; model checking covers the harness bounds;
theorems cover the extracted Lean text.
