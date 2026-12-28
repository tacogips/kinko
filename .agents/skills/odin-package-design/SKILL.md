---
name: odin-package-design
description: Decide when to split or merge Odin packages, design allocator and lifetime boundaries, and verify imports during library, application, or Rust-to-Odin migrations.
---

# Odin package design

First identify the consumers, the invariant they depend on and the code
that owns each allocation or external handle. Read the nearest AGENTS.md
and ODIN-PACKAGES.md when present. Inspect package imports and at least
one real call site before moving code.

## Choose a boundary

- Start with one directory per cohesive API. Use multiple files in that
  package for code sharing private state. Keep individual production files
  under 1,000 lines by organizing them into cohesive, responsibility-based
  units (never split mechanically by line count alone, and do not create a
  new package solely to shorten a file). Keep representation helpers
  private with `@(private)` or `@(private = "file")`. Check visibility
  from an importing package. An internal-looking directory name alone
  does not hide declarations.
- Split when consumers can avoid a platform, provider or foreign dependency,
  when two implementations share a stable contract, or when a state machine
  can be replayed without device or process setup. Identify the specific
  import the split removes. File length and old crate boundaries are weak
  evidence. Prefer merging packages that merely forward each other's state.
- Keep shared types and operations with their owner. Adapters import the
  contract. Compose concrete adapters in the host. For a cycle, move the
  composition outward or pass a small proc and context pointer with an
  explicit lifetime. Avoid generic common packages.
- Transfer borrowed slices only for a stated lifetime. Specify the allocator,
  cleanup operation, failure state and cancellation behavior for owned data.
  Keep a hot loop and its contiguous storage together. Measure allocations
  and latency before adding copies or per-element callbacks.
- Place platform code in target-specific files when the same package API
  remains meaningful. Separate the backend when headless consumers would
  otherwise import it. Keep C handles private and expose domain operations.
  Pin external source dependencies using this repository's submodule policy.

## Select a platform implementation

Keep a common API and select the implementation at build time using
`*_darwin.odin` or `#+build darwin` for Apple bindings. At runtime inject
a provider at the host boundary when a consumer needs a choice or a test
double. Keep OS switches out of inner loops. Implement only requested targets.
When adding another target, reuse behavioral tests and independently verify
ownership, cancellation, failure cleanup and native presentation.

Check direct framework imports with
`python -B .agents/skills/odin-package-design/scripts/darwin_imports.py .`.
Use `--portable relative/subtree` to forbid Apple imports even in tagged files
under that directory. This scans production source, excluding vendor and
hidden directories. Use the compiler closure check below for indirect imports.

## Verify the decision

1. Name an entry package and its allowed dependencies. From the repository
   root run the helper below through the pinned toolchain. Repeat after the
   change. Use paths relative to the repository root. Supply existing
   directories for optional required or forbidden subtrees.

   ```sh
   mise exec -- python .agents/skills/odin-package-design/scripts/deps.py src/cli/kernel
   ```

   The helper validates configured placement and runs paired preparation on every
   invocation. If either output conflicts, it exits before compiling. Address
   the conflicting entry independently before retrying. Follow
   the pre-HOME preparation sequence in AGENTS.md for isolated runs. Run
   `mise run verify:packages` to check the full package graph.

   Replace `src/cli/kernel` with the package you are checking. Reproduce local
   collection flags with `--collection name=path` for each collection.
   Pass each project-defined compiler attribute as `--attribute NAME`.
   The helper builds an object under .raven and reports the repository
   directories in the compiler's source list. For example, add
   `--forbid src/bws` to check a provider-neutral package or `--require src/storage`
   for its consumer. This is a transitive source list for one build.
   Inspect direct imports to explain a path and check the final linked
   binary separately for native dependencies.

   With Odin dev-2026-12 the compiler can read files named `*_test.odin`
   during a production build. Put `#+test` before the package declaration
   in test-only files, preserving platform conditions such as `#+build darwin`.
   Use `--forbid-tests-under src` for a production entry with local sources
   under `src/`. Supply this flag once per source tree. Use `--forbid` for
   fixture packages whose filenames do not follow the test convention.
   Confirm that `odin test` still runs the expected cases.
2. Exercise the API from an external consumer and run the affected package
   and host tests. Check failed allocation, rollback and release where
   ownership changes. Confirm the old dependency is absent from the
   intended consumer. Preserve tests that catch accidental reintroduction.
3. Keep Lean contracts and Quint models beside their owner where practical.
   Replay through the public production transitions from a separate package.
   Update the model and run repository verification if the contract changes.
   Report what the proof covers separately from native behavior.

Record the retained or removed import, lifetime rule, verification result
and any intentional semantic change. A review request alone does not
authorize a repository-wide rewrite.
