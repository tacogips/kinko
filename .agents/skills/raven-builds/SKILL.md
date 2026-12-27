---
name: raven-builds
description: Locate Raven verification outputs and create isolated run directories when writing tests, mise tasks, or agent workflows. Use for .raven links, per-checkout storage, temporary HOME overrides, and output migration.
---

# Raven verification directories

Run from the target checkout root. Use its pinned Raven executable when
available. Substitute `.raven/raven` or `bin/raven` for `raven` below if
the project builds a local CLI. Follow the project's bootstrap task first.
A standalone installation can use `raven builds prepare` before writing.

## Disposable verification artifacts

For a foreground test, run the complete producer and its consumers inside
one command. Write disposable binaries and fixtures to the private
`RAVEN_RUN_DIR` supplied to the child.

```sh
raven builds run -- sh -eu <<'CHECK'
odin test replay -out:"$RAVEN_RUN_DIR/replay-tests"
CHECK
```

Wait for all children before returning. Raven removes this run directory on
success. Failures retain it and report its path. Set
`RAVEN_KEEP_TEST_SCRATCH=1` for one invocation to inspect successful output.
Put durable reports outside that disposable directory.

`raven quint test` removes its own complete trace set after successful replay.
For a second check, append `--after-replay PROGRAM [ARG...]` to the test.
The program runs synchronously with `RAVEN_TRACE_DIR` pointing to the same
traces. A failed check preserves the evidence and returns its exit status.
Use `RAVEN_QUINT_KEEP_ALL=1` for one run only when traces must outlive the
command. Record the printed directory and seed. Failed runs and `raven quint simulate`
retain their traces. Never pick the newest directory in a shared output tree.

## Persistent evidence and checkout copies

Prepare and capture the output before changing HOME, XDG_CONFIG_HOME or
the working directory. Resolve each checkout independently. Quote paths,
including spaces, and check the command status before using the result.

```sh
set -eu
raven builds prepare
output=$(raven home)
test -n "$output" && test -d "$output" || exit 1
```

Keep failure evidence and requested reports in the prepared output.
Use the project's hashed Odin scratch directory for temporary source
copies and compiler intermediates. Copy only required sources. Exclude
`.raven`, `_apalache-out`, workflow sessions and build products at every
depth. Never nest temporary checkouts under Raven output. Clean up only
directories created by the current run. Old working copies may contain
uncommitted edits or evidence.

## Diagnose placement

- `raven home` reports the active directory. It follows an existing link,
  preserves a real local directory and reports the configured destination
  before setup. Lookup creates nothing. Investigate a dangling link or a
  failed lookup before writing anything.
- `raven builds path` reports the configured destination. It can differ
  from the active directory until migration. Let Raven apply RAVEN_BUILD_ROOT
  or the user config at `~/.config/raven/config.toml` and derive the checkout
  hash. Never hardcode a mount, home directory, project name or hash.
- Compare existing directories by filesystem identity, for example
  `test "$output" -ef .raven`. Keep machine-specific paths out of tracked
  tests and workflow definitions.
- Without an explicit policy, preparation preserves an existing local
  directory or valid link after an isolated HOME change. With an explicit
  policy, a conflicting directory or link stops preparation. Check both
  `.raven` and `_apalache-out` before retrying.
- Use `raven builds migrate` only for an intended migration with writers
  stopped. Recheck both paths afterward. Preserve existing evidence on
  conflicts and report the failure.

Inside `raven builds run`, Quint simulation traces remain available until the outer command exits and are removed on success. Set `RAVEN_KEEP_TEST_SCRATCH=1` to retain the run, or `RAVEN_QUINT_KEEP_ALL=1` to retain simulation traces separately. Standalone simulations retain their traces.
