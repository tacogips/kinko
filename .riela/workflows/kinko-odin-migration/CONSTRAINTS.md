# Constraints for the Odin migration

Goal: replace the Go implementation of kinko with Odin on branch `migration/odin`, using slap for the CLI and Lean and Quint for formal verification. The repository contains no Go implementation, Go tests or Go tooling, and none may be added.

Done before the workflow: the branch was initialized with `ign switch` from the ign template `odin-v1`, the Go sources were removed, and `mise run test` passed on the bare template. Extend this scaffold. Remove its sample packages (`counter`, `examples`, sample specs and proofs) when kinko's own packages replace what they check. The README, `design-docs/`, `scripts/dev-e2e.sh`, `scripts/*homebrew*` and `packaging/` still describe or build Go and must be ported.

## Data safety (absolute)
- Never read, write, lock, unlock or otherwise touch the user's live vault: `~/.local/kinko`, `~/.config/kinko`, the backup `~/.local/kinko-backups`, or the keychain items that belong to them. Do not print or search for secret values, including in environment variables.
- Every kinko process you start (Go or Odin) gets an explicit `--kinko-dir` and `--config` inside a fresh temporary directory. Also set `KINKO_DATA_DIR` and `KINKO_CONFIG` to it. Never use the defaults. Never run the installed `/opt/homebrew/bin/kinko`.
- Keychain tests may only create and delete items for such a temporary data directory. Prefer an in-memory store in unit tests.
- `folder` tests mount only images they created in a temporary directory and always detach them. BWS tests use a fake `bws` executable, never the network service.

## Compatibility contract
- The specification is the Go source at `main` (`git show main:PATH`), its tests, `README.md` and `design-docs/specs/`. The oracle is the Go binary `~/.builds/kinko-oracle/kinko-go`, built from `main`; use it for differential tests. Do not modify it.
- Compatible in both directions: vault, config, metadata, session token, sync state, folder records, backup archives and bootstrap config on disk. An existing vault must open without conversion, and Go must read what Odin writes. JSON output must match Go's `encoding/json` in key order and escaping wherever bytes are signed, authenticated, compared or shown.
- Same commands, flags (including global flags before or after the subcommand, `--flag=value`, short flags, `--`), environment variables, precedence, stdout/stderr split, messages, prompts and exit codes. A deviation is allowed only when the design records it with a reason. Exact layout of `--help` may differ; its content may not lose information.
- On macOS go-keyring calls `/usr/bin/security`. Keep service names, account names and stored encodings, so that existing sessions stay valid and no new keychain prompt appears.
- No behaviour may be dropped silently, including platform coverage (macOS, Linux, Windows release targets). If Odin cannot support something, record the evidence and the decision in the design document and the parity matrix.
- Never weaken security: KDF bounds, AEAD contexts, constant-time comparison, file modes 0600/0700, atomic replace with fsync, symlink checks, locks, subprocess environment isolation, no secrets in argv, and wiping of keys and passwords where possible.

## slap, Odin and verification
- slap is at `../slap`. That repository and `../raven` are read-only to you. Copy `slap/` (with `slap/kernel` and its licence) into this repository and define the commands as slap types. Handle what slap v1 lacks in a small kinko-side layer. If the copy must change, keep the change minimal and list it in the design.
- Follow the layout and tasks of slap (template `../ign-template/odin-v1`): Odin `dev-2026-12`, Lean 4.36.0, Quint 0.35.0, Raven as pinned submodule `vendor/raven`, `mise.toml` tasks, `.claude/skills/odin-coding`, `.agents/odin-safety`. The scaffold already provides these; keep unrelated project files. `dist/` holds old release archives and stays untouched.
- Quint models the state machines that matter (at least: session lock/unlock/expiry/password change, vault mutation lock with atomic replacement and crash, sync plan/checkpoint/resume). Replay traces against the real Odin code. Lean proves the pure kernels that matter (for example bounds, parsing or masking rules, sync classification). Properties must be meaningful, not tautologies, and mutants must be shown to fail. State what the models do not cover.
- Prefer `core:` packages. No hand-written cryptography when `core:crypto` has it. Known-answer tests must come from Go.
- Build with `-o:none` for tests and `-o:speed` only for release and benchmarks. Tests use `-vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.
- `MISE_TRUSTED_CONFIG_PATHS` is set for this run. Do not run `mise trust`.

## Working rules
- `AGENTS.md` applies: English, no emojis, design documents in `design-docs/`, plans in `impl-plans/`. This workflow replaces its rule to delegate Go code to a sub-agent.
- Do not push, tag, release, install, change git config, or edit `.riela/` or files outside the repository (build output and temporary directories excepted). Only the audit step commits.
- Files of record: plan `impl-plans/active/odin-migration.md`, parity matrix `impl-plans/active/odin-migration-parity.md`, design `design-docs/specs/design-odin-migration.md`. The matrix lists every Go source file, command, flag, on-disk format and Go test with its Odin counterpart and status.
- Never weaken, skip or delete a check to make it pass. Report real exit codes; report what was not run.
- Keep the code small. Do not translate Go line by line where Odin has a simpler form with the same behaviour.
