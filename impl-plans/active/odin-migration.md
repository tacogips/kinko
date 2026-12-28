# Go to Odin migration implementation plan

**Status** Iteration 1 audited. All 18 packages accepted. Another iteration is required.

**Created** 2026-12-27

**Last updated** 2026-12-29

**Design reference** [Storage layout](../../design-docs/specs/architecture.md#storage-layout), [session model](../../design-docs/specs/architecture.md#lockunlock-session-model), [CLI metadata](../../design-docs/specs/command.md#cli-metadata-source-of-truth) and [security regressions](../../design-docs/specs/design-security-review-2026-11.md#verified-findings). Contract between all areas: [migration contract](../../design-docs/specs/design-odin-migration.md).

**Tracking** [Parity matrix](odin-migration-parity.md), [package manifest](odin-migration-packages.json) and [workflow constraints](../../.riela/workflows/kinko-odin-migration/CONSTRAINTS.md).

## Baseline and decisions

Port the behaviour of `main` at `0e4fdef808ce58b7e00465ebe05493baca3dd712`, version 0.1.11. Read files with `git show main:PATH`. Reconcile tests, README and specifications against the actual public dispatch and read-only Go oracle. Record differences with reasons and evidence in the design and matrix. The branch starts at `a577416` with the Odin scaffold and no working kinko. Keep Go source, tests and tooling out of this checkout.

The inventory covers 70 production files, 75 test files, 608 tests, one TestMain fixture and 150 subtest call sites. Paths below are proposed boundaries. The design owns exact signatures, lifetimes, platform choices and probes. Update targets when names change. Carry each existing test's assertions, tables, fixtures and platform conditions forward, including private-helper behaviour that can share one Odin implementation. Do not reintroduce duplicate parsers or a public legacy sync route.

## Iteration 1 scope

All packages passed dedicated review and the combined iteration 1 verification. Audit follow-up and the provider iteration remain open.

### Deliverables and module status

Each planned design path below belongs to one designer. The implementation package table tracks acceptance. Ranges are inclusive. Each T suite includes every Tnn:line case, its subtests and helpers. Test counts exclude TestMain. No area may write a sibling's design or a shared file during parallel design.

| Design area | Deliverable | Matrix rows | Tests | State |
|---|---|---|---:|---|
| [cli-delivery](../../design-docs/specs/design-odin-cli-delivery.md) | CLI, test harness and delivery | C01–C06 C53–C57 E01 E03–E04 D01–D10 G01–G02 G12–G16 T01 T10–T12 T31 T48 | 37 | Designed |
| [vault](../../design-docs/specs/design-odin-vault.md) | Vault, storage and bootstrap | F01–F09 F12–F13 G05 G70 T04 T24 T74–T75 | 15 | Designed |
| [session-admin](../../design-docs/specs/design-odin-session-admin.md) | Sessions and administration | C07–C14 C16–C19 E02 F10–F11 G03 G19 G29–G30 G32–G34 G39 G43 T02 T15–T16 T23 T25 T27–T28 T30 T43 | 109 | Designed |
| [secrets-shell](../../design-docs/specs/design-odin-secrets-shell.md) | Scoped secrets and shell integration | C20–C43 E05–E06 F14 G17–G18 G28 G31 G35 G40–G42 T13–T14 T22 T26 T29 T37–T42 T44 | 158 | Designed |
| [folder-archive](../../design-docs/specs/design-odin-folder-archive.md) | Folders, backup and restore | C44–C52 F15–F23 G04 G21–G27 G36–G38 T03 T17–T21 T32–T36 | 118 | Designed |
| [bws](../../design-docs/specs/design-odin-bws.md) | BWS provider and diagnostics | C15 E07–E11 F24–F25 F33 F35 G06–G11 G20 G58 T05–T09 T54 T64 | 31 | Designed |
| [sync-plan](../../design-docs/specs/design-odin-sync-plan.md) | Sync state, selection and planning | F26–F28 F32 G47–G48 G54–G56 G64–G69 T49 T52 T60–T63 T69–T73 | 53 | Designed |
| [sync-run](../../design-docs/specs/design-odin-sync-run.md) | Sync execution and recovery | C58–C64 F29–F31 F34 G44–G46 G49–G53 G57 G59–G63 T45–T47 T50–T51 T53 T55–T59 T65–T68 | 87 | Designed |

Each document must give Odin signatures and ownership, wire bytes, errors, platform decisions, benchmark cases, tests and any models, proofs, replay and mutants for its code. Include a `Shared interfaces` section listing offers and needs. Resolve unknown library behaviour with isolated probes and record the results. The matrix names proposed counterparts, so the contract can separate packages without changing coverage IDs.

### Shared interfaces and dependencies

This table was the input for the designs. Where it differs from the [contract](../../design-docs/specs/design-odin-migration.md) or the [package table](#implementation-packages), those win.

The owner of a row must demonstrate the whole behaviour, even where a helper lives elsewhere. The G rows describe coverage of source files. They do not grant writes to every proposed target. Keep each mixed suite with one author and run cross-package assertions against the integrated binary or production adapters.

| Area | Provides | Consumes and handoffs |
|---|---|---|
| cli-delivery | Typed slap tree, globalOptions, runtimeContext, explicit flag markers, stream and exit contract, version injection, isolated differential runner, distribution checks | Own Run dispatch from G03 and registration for G30 and every group. Consume domain handlers and bootstrap lookup. Own T11 including all commands, T48 and platform evidence D02–D04. |
| vault | Bootstrap read/write, layout, Go-compatible JSON primitives, vaultMeta, kdfParams, vaultData, encryptedBlob, key operations, mutation lock and atomic replace | Extract reusable lock and metadata-save mechanics from G32 and bootstrap writer from G39. Inject entropy, process liveness and filesystem faults. Expose lock lifetime and whether rename succeeded before a directory sync failure to callers. |
| session-admin | secretStore, sessionFile, sessionPayload, sessionState, clock, credential and confirmation readers, authorized access, admin handlers and T43 fixture | Use vault transactions, folder status and CLI streams. Coordinate G03, G32, G39 and T28 with the storage API. T15 includes provider diagnostics via bws. |
| secrets-shell | Scope resolution from G39, key validation, sorted merged views, mutation handlers, import/export codecs and child environment | Use vault transactions, session access and confirmation, explicit path markers and child exit propagation. Supply shared key lookup to provider setup without a CLI dependency. |
| folder-archive | FolderRecord, FolderBackend, read-only mount guard, lifecycle handlers, ZIP and manifest readers/writers, staging | Use vault storage and credential readers. Make record decoding, containment and real backend status available without importing admin. Init and explosion check mounts before confirmation, refuse mounted folders or status errors, then revalidate the target and layout under lock. |
| bws | syncProvider, capabilities, pinned endpoints and project resolution from G63, request/response records, redacted errors, doctor and T54 fake executable | Consume resolved settings and shared lookup. Inject runner and synthetic state. Keep the legacy test entry point behind a test callback so the provider never imports execution. |
| sync-plan | Scope and note codecs, path maps, selectors, syncStateEnvelope, ownership merge, syncPlanContext, syncPlanV2, actions, preconditions, digests and pure status calculation | Accept provider records and immutable snapshots. Share checked checkpoint and upgrade shapes with sync-run through lower-level types. T62:111, the prune assertion, is written by sync-run. |
| sync-run | All seven leaf handlers, locked snapshots, checkpoint and upgrade validation, persistence, retry clock, progress, result rendering and maintenance | Use auth, vault, provider and planner interfaces. G53 supplies online/offline inputs to G69. Define F29–F30 validation in a dependency available to F28 without importing the executor. T59 includes status; the doctor canary T59:337 is written by bws. |

### Contract and implementation order

1. Done: eight reviewed designs, the contract, and the manifest with one package for each pending row. The findings of the three contract reviews, fourteen mid and seven low, and two problems found while resolving them are resolved, see [Findings](#findings-and-explicit-deferrals).
2. Start with a small foundation package for vendored slap, real shared types and helpers, isolated fixtures, build and test tasks. Give every shared path one writer. Command registration belongs to `cli-parser` and `cli`.
3. Dispatch ready packages by dependency, up to four at once with disjoint write paths and at most two heavy processes. Start independent work such as parsing, storage, provider adapters, shell codecs, archive codecs and pure planning as soon as their contracts compile. Split handlers from pure helpers when that removes a wait. Supply test doubles at the contract boundary. Keep production checks, model adapters, proofs and mutants with their implementing packages.
4. Review packages by path, then integrate serially. Link the real handlers, run cross-area suites and all gates, reconcile actual paths and evidence, and remove replaced scaffold samples. Only the audit step may commit. Carry any remaining gaps into a new iteration with their owners and evidence.

### Findings and explicit deferrals

The 15 low findings of the design reviews are fixed in the area designs. The first contract review found no high, seven mid and four low problems, the second one no high, four mid and one low, the third one no high, three mid and two low, the fourth one no high, one mid and one low. All are documents only, so the regression tests are the listed tests and checks of the packages.

| Severity | Finding | Rows | Resolution | Package, test |
|---|---|---|---|---|
| mid | Tests of preflight and prune plan were due before the code exists | T62:72,98,111 T63:78 | Moved to `sync-run` | sync-run, these tests |
| mid | Tests of command line parsing were in packages without a parser | T21:772 T37:55 T42:502,519 T44:183,211 T55:157 | Moved to `cli`. The oracle confirms that `show` ignores operands | cli, these tests |
| mid | `admin`, `folder` and `archive` had no allocator for secrets | X14 | `Host.backing`, `Target.backing`, `secret.init` | foundation, admin, folder, archive: wiping allocator tests |
| mid | The contract forbade the second split of `--exclude` items | C36 C38 T38:482 | Wording follows Go: CSV once, then split at commas | shell-codec, secrets-shell: T38:482 |
| mid | The system call table for the replay had no types | X13 X06 | `Unix_Ops`, `run_captured_unix`, `unix_runner` | process, scripted table; bws, replay |
| mid | The check runner could not express all planned checks | X16 | `main`, `step`, module, kernel and replay mutants, `[violation]`, `uses`, `program` | foundation, self-test |
| mid | T68 tests called an interface of `bws` that nobody offered | T68:16,46 T59:337 | Moved to `bws` | bws, these tests |
| low | `File_Kind` had no values | X15 | Defined, zero value is `Other` | vault |
| low | Input of a child on Windows was undefined | X13 | Refused with a clear text | process |
| low | `Doctor_Host.random` had no context | G20 T59:337 | `random_data` | bws |
| low | Leftovers in documents and manifest | – | `fault.is_path_error`, `vet` and `test` tasks, scenario checks of `archive` and `bws`, two unused paths removed | – |
| mid | Import rules with `--forbid` fail for directories of later waves and for `src/sync/model` below `src/sync`; shared directories had no rule | X16 | One table of direct imports, `tests/import_rules.json`, checked for all platforms | foundation, self-test and all packages |
| mid | Rules for `normalize_rfc3339` and for the search for vendor terms were in documents that `foundation` does not get | X14 X10 F16 | Both rules in the contract, the documents in `design_paths` | foundation, vectors and policy cases |
| mid | The scenario runner could not compare encrypted archives, follow names with a time, or express documented deviations | X17 X19 F20–F22 | Complete [scenario format](../../design-docs/specs/design-odin-cli-delivery.md#scenario-format) with `save`, `archives`, `machine_id` and `differs`; complete benchmark format; interface of `tests/oracle.py` | harness, foundation; used by seven packages |
| mid | A test of the descriptor time limit was in `admin`, the code in `input` | T28:201,558,575,590 | All four cases that call only `src/input` moved there | input, these tests |
| low | `cli-parser` did not get two designs with command structs | C07–C19 C53–C64 | Both added to `design_paths` | cli-parser |
| mid | The import table had no rows for `slap` and ignored grants to one file, so `src/cli` and `src` would have failed | X16 | Rows for `slap` and `slap/kernel`, a [closure](../../design-docs/specs/design-odin-migration.md#import-check) with grants, the rule for unused kernels only below `src` | foundation, self-test with passing and failing cases |
| mid | A scenario could not write a stale lock of this machine | X17 F12 | Placeholder `{hostname}`, a dead process ID, macOS and Linux only, a counterpart with another host, no masks for files that nobody changed. `links` is tested by the self-test | harness, [stale lock](../../design-docs/specs/design-odin-cli-delivery.md#stale-lock) |
| mid | `ODIN_CHECK_RELEASE=1` had no effect | X16 D06 | `verify:safety` then builds and runs the safety examples, all programs and all tests with `-o:speed` | foundation, self-test; delivery, CI; acceptance |
| low | T16:86 named a folder backend that `admin` does not have | T16:86 | Fake `admin.Mount_Guard` | admin, this test |
| low | `cli` waited for `delivery` without need | – | Dependency removed | – |
| high, own finding | Odin refuses two packages with one name in a program. `src/sync` collides with `core:sync`, and the drafts called several kernels `kernel` like `slap/kernel` | X16 | [Package names](../../design-docs/specs/design-odin-migration.md#package-names), checked by the kind `imports`; Lean and Quint drafts follow | foundation, self-test; all packages with a kernel |
| mid, own finding | `acceptance` would have removed `examples/gate_controller`, without which `raven-ir` cannot be built | X19 | This sample stays | acceptance, `mise run test` |
| mid | `acceptance` would have removed `tests/_port_base_common.py`, which the kept `tests/test_harness_timeout.py` imports | X19 | This file stays | acceptance, `tests/test_harness_timeout.py` in `mise run test` |
| low | `acceptance` could write all of `tests/regression`, with the traces of seven other packages | X19 | Only the eight traces of the scaffold are listed | acceptance |
| low, own finding | Four skills name removed samples as examples, but `acceptance` could not edit them in `.agents/skills` | X19 D10 | Added to its `write_paths` and brief | acceptance |
| mid, integration | Oracle-dependent scripts on the hosted macOS job needed a clean-runner path | D06 | Closed. The hosted test step selects recorded vectors. Both oracle files were inaccessible during a passing local run of the full gate. Default mode still failed with the oracle inaccessible (I64, I65) | delivery |
| mid, integration | Four archive failure paths returned diagnostics owned by `Host.backing`. Separate-allocator tests and several V5 and V7 regressions were missing | C51 C52 X09 X14 | Move owned diagnostics to the run arena and release their backing allocations. Ownership, wiping, destination and warning regressions pass (I53, I54) | archive |
| mid, integration | `src/sync/run/host.odin` rejected a second provider's flags during offline status and reset with no provider selected | C58 C62 | Use the first descriptor that supports the leaf. The two-provider regression exercises local status and checkpoint reset, and verifies that explicitly naming an incompatible provider still yields exit 11 (I68) | sync-run |
| mid, integration | `tests/test_oracle.py` omitted the names of the two suppressed live checks from its vector-mode output | D06 | Enable verbose reporting. With both oracle files inaccessible, the report names one omitted version check and one omitted completion check. Default mode still fails (I69) | foundation |
| low, integration | The parity matrix marked 82 admin rows verified before the dedicated package review | G30 G32 T16 T23 T28 and 77 test cases | Mark the rows partial and retain the passing integration evidence in I61 | admin |
| mid, integration | Three 10,000-entry reference sync benchmarks exceeded the default command timeout | X17 X19 T54 | Decode one record for generated fixture lookups and give the three cases an explicit per-command timeout. The harness tests and all 13 quick Go cases passed (I76, I78) | bws, harness, sync-run |
| low, integration | The sync benchmark report omitted fixture startup | X19 | Measure the release fake executable with `--version` in a temporary directory (I76, I77) | harness, sync-run |

The same kinds of problem were then searched for in all packages. Two more were found and fixed: T32:59 and T32:136 opened a session that `archive` cannot use, and five packages had benchmarks inside one process but no path for them.

For each future finding record severity, location, affected row, one area and package, concrete fix, regression test and closure log. Keep open findings visible through audit.

Iteration 1 covers the full command, format, suite, proof and delivery scope for macOS and Linux. Live BWS access is excluded. Adapt T08 to the fake provider and document the coverage difference. External publication, push, tagging, installation and changes to existing `dist/` archives are outside the workflow. Check staged artifacts offline. The [2026-12-28 platform decision](../../design-docs/user-qa/pending-windows-arm64.md) removes Windows release and verification for both architectures. The audit tracks removal of the retained implementation in the following iteration. The `iroh` provider is the next iteration by user decision. Unavailable platform checks stay open unless the design and matrix record an evidenced decision.

## Implementation packages

[`odin-migration-packages.json`](odin-migration-packages.json) is the source for dispatch: briefs, write paths and checks. This table is the overview. Types, owners and test layout are in the [migration contract](../../design-docs/specs/design-odin-migration.md).

| Wave | Package | Depends on | Content | Matrix rows | Status |
|---|---|---|---|---|---|
| 1 | `foundation` | – | Vendored slap, shared types, Go rules, check runner | E03 E04 D05 X14 X16 T31 and cases T02:14 | accepted |
| 2 | `vault` | foundation | Files, locks, bootstrap file and vault formats | F01–F09 F12 F13 X02 X15 G05 G70 T04 T24 T74 T75 | accepted |
| 2 | `process` | foundation | Child processes | X13 and cases T40:129 | accepted |
| 2 | `input` | foundation | Password, line and confirmation input | E02 G29 G33 G34 T27 and cases T28:201,558,575,590 | accepted |
| 2 | `cli-parser` | foundation | Command types, parser, help and completion | C02–C05 X18 G02 G12 G16 | accepted |
| 2 | `shell-codec` | foundation | Shell quoting and import scanner | F14 T39 and cases T38:11,25,39,65,96,110,128,179,189,207,218 | accepted |
| 2 | `sync-plan` | foundation | Neutral sync planning and BWS state formats | F26–F28 F32 X07 G47 G48 G54 G56 G64–G69 T49 T52 T60–T63 T69–T73 | accepted |
| 2 | `harness` | foundation | Differential scenario runner and benchmarks | X17 | accepted |
| 3 | `session` | vault, process | Session token and key stores | F10 F11 G43 T43 | accepted |
| 3 | `archive` | vault, input, harness | Backup and restore | C51 C52 F20–F23 X09 G04 G36–G38 T03 T32–T36 | accepted |
| 3 | `bws` | vault, process, sync-plan, harness | Provider interface and BWS provider | C15 E07–E11 F24 F25 F33 F35 X06 X10 G06–G11 G20 G58 T05–T09 T54 T64 and cases T15:77,98 T59:337 T68:16,46 | accepted |
| 3 | `delivery` | vault | Version, release scripts and CI | D01 D06 D08 D09 | accepted |
| 4 | `admin` | session, input, harness | Administration commands | C07–C14 C16–C19 X03 G03 G19 G30 G32 G39 T02 T15 T16 T23 T25 T28 T30 | accepted |
| 4 | `folder` | session, input, process, harness | Encrypted folders | C44–C50 F15–F19 X05 G21–G27 T17–T21 | accepted |
| 4 | `secrets-shell` | session, input, process, shell-codec, harness | Secret commands, export, import, direnv, hook and exec | C20–C43 E05 E06 X04 G17 G18 G28 G31 G35 G40–G42 T13 T14 T22 T26 T29 T37 T38 T41 T42 T44 and cases T39:215,233 | accepted |
| 4 | `sync-run` | session, input, bws, sync-plan, harness | Sync execution and maintenance | C58–C64 F29–F31 F34 X08 X12 G44–G46 G49–G53 G55 G57 G59–G63 T45–T47 T50 T51 T53 T55–T59 T65–T68 and cases T61:286 T62:72,98,111 T63:78 T72:29,91 | accepted |
| 5 | `cli` | cli-parser, admin, folder, archive, secrets-shell, sync-run, bws, harness | Dispatcher, services and main program | C01 C06 C53–C57 E01 X01 X11 G01 G13–G15 T01 T10–T12 T40 T48 and cases T02:22,40,58,76,94,111,125,553 T03:353 T13:195 T14:114 T15:266 T21:772,942 T22:178,224,256 T25:70,97,110 T26:274 T30:157,195 T35:12 T37:39,55,230,242 T42:502,519 T44:121,183,211 T55:157 | accepted |
| 6 | `acceptance` | cli, delivery | End-to-end checks, documents and removal of samples | D02–D04 D07 D10 X19 | accepted |

- A wave starts when all packages it depends on are accepted. Four packages run at once, and serial integration follows each wave.
- A package writes only its `write_paths`. Packages that can run at the same time have disjoint paths; the latest validation is P9 in the [evidence register](odin-migration-parity.md#evidence-register).
- Every package brings `tests/checks/<id>.json`. One runner reads these files, so `mise.toml` has one writer: `foundation`, and `acceptance` at the end.
- Commands plug in through two packages: `cli-parser` owns the structs and the tree, `cli` the calls. Until `cli` exists, areas test handlers directly and check their scenario files with Go in both roles.
- "Cases" are single tests that need another package than the rest of their suite, mostly because they go through `cli.run`. They are taken out of the row that lists the whole suite.
- A change that a package needs outside its paths is an integration request. A missing or wrong shared signature is one too.

## Work and acceptance checks

**Design and build prerequisites**

Probe the pinned Odin dev-2026-12 libraries and slap v1 before choosing adapters. Copy the read-only sibling's `slap/` including kernel and licence, identify revision and record any minimal patches. Use typed slap declarations and a small kinko compatibility layer. Preserve parse ownership through dispatch and release it once. Build a real kinko executable. Replace sample dependencies, proofs, specs and examples as equivalent kinko checks land, including package checks, negative cases and model/replay tasks. Keep the pinned Raven submodule, Lean 4.36.0 and Quint 0.35.0.
- [ ] **CLI.** Match Go's flag positions, equals form, explicit false and empty values, repeat handling, short aliases, `--`, help content, invalid combinations, unknown names, extra operands and no-argument behaviour. Test which failures precede preflight. Verify defaults and precedence in-process where mandatory process flags mask them. Match ordinary failure 1 and typed exits 10–16 as applicable. Preserve child exits through exec.
- [ ] **Storage.** Verify bootstrap quoting, explicit directory precedence and refusal to repoint existing config. Cover missing, partial, old and malformed layouts. Check 0700 directories, 0600 files before writing, symlink and target checks, exclusive locks, corrupt/foreign/live locks and single-winner stale takeover. Inject failures at write, fsync, close, rename and directory sync. Prove old or new complete file visibility across crash points, with cleanup and accurate post-rename outcome.
- [ ] **Interoperability.** Use Go-derived known answers and established crypto implementations, preferring `core:crypto`. Verify Argon2id bounds before allocation, password-change floors, AES-GCM context separation, legacy absent AAD, nonce length handling, Ed25519 signatures over the original payload, secure randomness, constant-time comparison and cleanup of sensitive buffers. Test deterministic bytes for field order, map sorting, escaping, omission, base64, timestamps and nesting. Cross-decrypt independently randomized output. Reject bad metadata, malformed tokens and invalid signatures without panic.
- [ ] **Sessions and administration.** Exercise fresh and repeated unlock, timeout refresh, permanent mode, expiry, invalidation, legacy key migration under lock and normal unlock without it. Test keychain preflight modes, cleanup warnings and injected failure. Match macOS `/usr/bin/security` account and stored encoding without a new prompt and verify the Linux Secret Service contract. Verify password retry, normalization, TTY no-echo, stdin/FD selection, size and timeout gates, rewrap without changing data, previous-account revocation and rollback. Cover machine ID preview/apply, diagnostics, config conflict, partial init refusal, abort and successful guarded reinit with piped input, lock-time target revalidation and folder refusal.
- [ ] **Differential harness.** Run all command scenarios across the matrix, including mixed suites and both writer orders for every writable format. Compare stdout and stderr separately, prompt order, return codes, side effects and exact deterministic JSON. Alternate writers and readers on the same absolute path so keychain identities match. Verify each side can use the other's active token, change config, lock, reopen and rotate credentials. Compare clocks and randomness by validated fields and cross-use only. Record any normalization. Include a deliberate mismatch that the harness detects. Keep logs free of input values.

**Verification responsibilities**

Review invariants before coding. In Quint, `session-admin` models authorization, expiry, lock and password change including failed revocation. The `vault` area models exclusive mutation, stale takeover, crash and atomic replacement. Replay traces through production Odin with injected clock, store and filesystem faults. Check that expired or revoked sessions cannot authorize, at most one writer owns a lock, and readers see a complete pre- or post-rename file. In `vault`, prove in Lean that accepted KDF parameters imply all caps and the exact output length, and flooring valid parameters preserves validity and minima. Compare the linked or replayed kernel with actual boundary decisions. Show rejected mutants for expiry, concurrent ownership, torn writes and a missing cap. Record state bounds and exclusions such as OS durability and library correctness. Apply these replay, mutant and limitation requirements to sync as well.

**Domain and delivery checks**

- [ ] **Scoped data and shell.** Verify path normalization, local precedence over shared values, empty versus missing, sorted displays, masking, fresh authentication and confirmation order for cross-scope output and bulk removal. Require atomic wildcard copy, move conflict handling and missing-path preview/apply with skipped diagnostics. Match POSIX, fish and Nu quoting, multiline import, exclusion, safe one-line comments, redacted parse errors, direnv path priority, Bash tracking cleanup and exec argument boundaries. In `secrets-shell`, prove that accepted environment keys exclude assignment and line delimiters in Lean, compare with production validation and reject a mutant accepting '='.

- [ ] **Folders and recovery.** Use the [folder](../../design-docs/specs/design-folder-vault.md) and [restore](../../design-docs/specs/design-restore.md) contracts. Test gitignore rollback, symlinks, lifecycle contention, foreground owner exit, soft unmount, external lock and removal. Use fakes and only test-created temporary images with guaranteed detach. Verify backup exclusions, archive names, manifest and ZIP interoperation, hostile entries, password errors, existing targets, exclusive staging, marker-last commit, rollback and optional bootstrap. Check encrypted sync and folder records survive archive round trips.

- [ ] **BWS boundaries and planning.** Follow the [operational sync contract](../../design-docs/specs/design-bws-sync.md#operational-completion-contract-2026-08-05). Exercise provider identity, endpoint and file validation, isolated child config, version/capability gates, response validation, redaction and canary cleanup using only fake bws. Retain the unavailable SDK gate. Test both state and note formats, raw unknown fields, ownership, selector fences, reserved keys, path maps, conflict and deletion rules, plan ordering, digests and preconditions. In `sync-plan`, prove in Lean that an excluded identity cannot generate a mutation, compare to Odin and reject a selector mutant. Provide a deterministic plan fixture for the executor replay. Allow legacy value writes in child argv only with both `--bws-transport=cli-legacy` and `--allow-secret-argv`, Go's warning and the exact 2.0.0 version gate. Use synthetic fakes to compare behaviour. Keep the default value-safe and fail closed. Keep legacy engine test semantics off the public dispatch path.

- [ ] **Execution and recovery.** Use V2 for every public push/pull, including defaults. Verify read retries, budgets, progress, preview and confirmation, preflight drift, ambiguity reconciliation, applied prefixes and atomic local pull. In `sync-run`, model plan pinning, persist-before-mutate, confirmed progress, crash and resume in Quint. Replay failure traces against Odin, including stale plans and a duplicate-apply mutant. Exchange interrupted checkpoints in both directions with the oracle on a fake provider, checking confirmed prefixes and no duplicate remote effects. Exercise read-only source bootstrap, target drift, merge and provenance, selected reset, exact adoption, durable metadata upgrade phases, orphan proofs and explicit prune acknowledgements.

- [ ] **Delivery.** Preserve version injection and dev fallback, CI triggers, timeouts, pinned actions, secret scanning and check strength. Port `scripts/dev-e2e.sh`, both Homebrew scripts, packaging, release workflow, task shortcuts, README, current specs and agent instructions/skills. Verify offline archive contents, version, checksums, formula rendering and isolated smoke checks for the four supported release and Homebrew targets. Leave `dist/` untouched. No release, installation, push, tag or git configuration changes.

## Common gates and evidence

1. Use the AGENTS Raven placement checks before output or HOME changes. Capture output paths first. Keep generated files under `.raven` and disposable foreground binaries in `raven builds run`. Retain durable evidence outside the disposable run directory. Keep minimized regression traces under tests.
2. Never touch live data, backups, configs or their keychain accounts. Never invoke installed kinko, including through mise enter/leave hooks. Disable hook activation for checks. Use absolute candidate and `~/.builds/kinko-oracle/kinko-go` paths captured before HOME isolation. Every process gets both `--kinko-dir` and `--config` plus matching `KINKO_DATA_DIR` and `KINKO_CONFIG` under a fresh private temporary root per scenario. Keep the real HOME for every process that can reach the keychain, because macOS otherwise opens a blocking dialog on the user's screen (see the workflow constraints). A private HOME is allowed only with the in-memory store or for commands that never reach the keychain. Use synthetic inputs, clean child environments, fake stores by default and cleanup limited to scenario-owned resources. Never inspect host secret values. Never change keychains or open dialogs. On macOS keep the real HOME for keychain-capable commands and /usr/bin/security. Use `KINKO_ORACLE_NO_KEYCHAIN=1` only for commands proven unable to reach the keychain.
3. At integration run the build, the `ODIN_CHECK_RELEASE=1` release check, `mise run verify:packages`, `mise run verify:safety` and `mise run test`, integrating the relevant Odin unit, negative, differential, proof, model, replay and mutant checks. Compile checks/tests with `-o:none` and tests with `-vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`. Keep all prior coverage. Use `-o:speed` only for benchmarks, shipped binaries and the `ODIN_CHECK_RELEASE=1` release check.
4. Run in the foreground through terminal exit. Poll yielded handles until exit. Do not start detached processes. Record command, revision, platform, final exit code, complete sanitized log path and covered rows. An incomplete log, absent oracle, unavailable platform or unrun check is never a pass. Keep the oracle immutable. Record Go fixture provenance without adding Go code.
5. Benchmark available commands against the immutable `kinko-go.bin` directly using matching synthetic small and large vaults, warmups and repeated timings. Measure startup, unlock/KDF, get, show, export, set, import, backup, restore and sync planning using release binaries, plus peak memory and binary size. Investigate clear regressions and fix or justify them with evidence.
6. On each audit, enter every high and mid finding with location, resolution, regression test and closure evidence. Replan all unfinished work together. Only audit commits. Finish when all rows are verified or justified in the design, high and mid findings are closed, cumulative checks and release build pass, delivery docs are current and the audited tree is clean.

## Progress log

### 2026-12-27 — iteration 1 planning

Retained the initial inventory and oracle observations P1–P2. Rechecked the branch and pinned baseline, replaced the six sequential increments with eight parallel designs and assigned one owner to each matrix row. [Inventory and ownership verification](odin-migration-parity.md#evidence-register) passed in P4 after correcting the root comparison in P3. No migration implementation or formal checks have run in this planning step. The reviewed contract and package manifest are pending.

### 2026-12-27 — iteration 1 contract

Reconciled the eight designs in the [contract](../../design-docs/specs/design-odin-migration.md), fixed the low review findings in the area documents, gave every matrix row a package, added rows X01 to X19 and wrote the manifest with 18 packages in six waves. The validation of manifest and matrix is P5. Only documents changed: no Odin build, test, proof, model or benchmark ran in this step.

### 2026-12-27 — iteration 1 contract, revision after review

Resolved all findings of the contract review, see [Findings](#findings-and-explicit-deferrals). Fourteen test cases changed their package; matrix, manifest and designs agree. The new interfaces were type-checked with Odin `dev-2026-12` for macOS, Linux and Windows. The rules of the check runner for instance modules and `[violation]` were tried with the drafts of `session_admin` and `bws_call` in a temporary directory. P6 has the validation. Only documents changed, and nothing of kinko was built or tested.

### 2026-12-27 — iteration 1 contract, second revision after review

Resolved the four mid findings and the low one of the second contract review, see [Findings](#findings-and-explicit-deferrals). Import rules are now one table in place of rules in each check file. The scenario format, the benchmark format and the interface of `tests/oracle.py` are complete, so their writers do not need to change them later. Four test cases moved from `admin` to `input`. The behaviour of `deps.py` was confirmed on a small tree, and the example scenario, the machine ID step and the reading of an encrypted archive with Python were tried by hand with the oracle in a temporary directory, without the keychain. The runners themselves are not written yet. P7 has the validation. Only documents changed, and nothing of kinko was built or tested.

### 2026-12-27 — iteration 1 contract, third revision after review

Resolved the three mid and two low findings of the third contract review, see [Findings](#findings-and-explicit-deferrals). While the import rules were tried with the real compiler and the real `slap`, two more problems appeared and were fixed: package names that occur twice in one program, and a sample that `raven-ir` needs. After the renaming the six kernels that the designs contain in full were extracted again. Their Lean drafts pass `raven-lean prove`, and the drafts of `sync_plan` and `sync_run` pass `quint typecheck`; no model checker ran. The stale lock scenario and its counterpart were run by hand with the oracle in a temporary directory, without the keychain. The safety examples pass with `-o:speed`. The runners are not written yet. P8 has the validation. Only documents changed, and nothing of kinko was built or tested.

### 2026-12-27 — iteration 1 contract, fourth revision after review

Resolved the mid and the low finding of the fourth contract review, see [Findings](#findings-and-explicit-deferrals). The removal of the samples was then rehearsed in a temporary copy of the checkout, to find other files that the kept tools need. With all listed samples gone and `tests/_port_base_common.py` kept, both kept Python tests, a full build of `raven-ir`, the extraction of `gate_controller` to Quint and Lean, `raven-lean prove` and a TLC run on small probes, the safety checker and the import tools pass. The tasks of `mise.toml` were not part of the rehearsal, because `foundation` and `acceptance` rewrite them. P9 has the validation. Only documents changed, and nothing of kinko was built or tested.

### 2026-12-27 — foundation integration

Accepted `foundation` on Darwin arm64 after its review closed all findings and the combined verification passed. The join contained one completed branch and no integration requests. The ownership audit found no overlapping writes between independent packages. The vendored slap files match `eda607e`, and the relocated Lean example retains the original code with its import adjusted for the new directory.

Added the required machine-specific data check and failing cases to the repository policy. The check scans tracked and nonignored untracked files and reports violations without echoing matched values. Added optimized slap tests to the release gate and applied the required build and test flags to the scaffold verification. The policy check initially matched its own pattern text, and the compiler rejected the optimization flag on the type-only `odin check` command. Both were corrected and the dependent gates reran successfully.

The Raven CLI and foundation stream helper built. The `kinko` build returned exit 1 with `unknown program kinko`, the expected diagnostic until `cli` registers the executable. Package and safety checks, the full test suite, optimized verification, ThreadSanitizer, and scaffold ITF and Quint checks passed. The [evidence register](odin-migration-parity.md#evidence-register) records I1–I12 with complete logs. Linux amd64 and Windows amd64 passed type checks. Native Linux and Windows execution, command-level oracle differentials, end-to-end scenarios and benchmarks remain pending. E03, E04 and D05 remain partial because they also require downstream implementation and runtime checks.

### 2026-12-27 — second-wave integration

Accepted `vault`, `process`, `input`, `cli-parser`, `shell-codec`, `sync-plan` and `harness` on Darwin arm64. The joined reviews had no open high or mid findings. The ownership audit found disjoint write paths, ten unique executable registrations and all 86 assigned Go cases in their intended Odin parity packages.

Shell import now uses the allocation-free key check shared with `validate_env_key`. Invalid input continues to produce a fixed diagnostic. The sync-plan design records the allocator for `format.check_name` errors. Both process helper executables now declare `package main`. The process suite checks descriptor inheritance with and without close-on-exec. The exited-child timeout with a pipe still open is covered by the scripted runner and the branch review's native probe. A maintained native regression with a pipe-holding grandchild and CPU bounds remains open as a low review finding.

All ten registered programs built normally and in release mode. The full test, package and safety gates passed. The Go oracle comparisons covered the parser, password input, subprocess behavior, shell import errors and vault exchange. The three harness scenarios passed in Go reference mode. The [evidence register](odin-migration-parity.md#evidence-register) records I13–I34, including the initial descriptor test syntax error, the subsequent Apalache startup collision and the passing reruns. The runner retries only that startup error and still requires the expected result from the model checker.

In the in-process vault benchmark, large loads and saves were slower than the recorded Go medians. An isolated profile of the 100,000-entry fixture located the cost primarily in JSON and Base64 processing, with additional time constructing maps and sorting and encoding on each save pass. Keep this open for performance acceptance with a freshly matched Go baseline. The parity checks continue to cover the existing wire bytes, error texts and secret cleanup.

The application build returned exit 1 with `unknown program kinko` pending the `cli` package. The real-candidate four-role scenarios and command benchmarks await the dispatcher and handlers. Native Linux and Windows tests remain pending for `acceptance`. The next ready packages are `session`, `archive`, `bws` and `delivery`.

### 2026-12-27 — third-wave integration

Accepted `session` and `bws` on Darwin arm64. The serial ownership audit found 12 check files, 17 unique program registrations and targets for all 99 test rows assigned to session, archive and BWS. The four branches' write paths are disjoint. The existing runner registers the programs and tests from their check files.

The combined test gate passed all registered suites, eight Lean kernels and five package models with replay. Nine scenarios passed in Go reference mode. The CLI parser matched all 2,897 evaluated oracle comparisons. The optimized gate passed, and the affected archive checks ran again after the final allocation fix.

The archive worker exited before completing its package review. Serial integration checked the handler contract, Go interchange, ZIP validation and marker-last restore. The mutant runner now requires a named sweep failure and the expected invariant diagnostic. Added coverage for case aliases and file destinations. Strict safety found an unchecked backup-source allocation. The corrected source passed the archive gate again, including 63 tests per build, the two restore-order mutants and 60,000 reads compared with 3,159 distinct Go outcomes. The optimized archive rerun and combined import and safety checks passed after that change.

BWS parity runs in parallel and now preserves the original spelling of a case-folded JSON field in type errors. The decoder allocates the per-record attributes in one arena block. The quick timing still put decoding 20,000 records at 7.24 times the recorded Go median and endpoint identity at 1.55 times. Repeat the BWS and session timings under matched load during acceptance. The archive in-process benchmark measured 64 MiB across 20 samples. The small and large command fixtures passed in Go reference mode and await candidate timings.

Delivery remains pending for D06. The clean-runner probe reproduced the missing-oracle failure before launching a program. The errno fixture passed release verification for all five targets, Homebrew verification for four targets, and runtime error checks on Darwin arm64. The application build still waits for the dispatcher. Native Linux and Windows execution, candidate keychain and four-role command scenarios, and production release smoke tests remain open. Complete commands and logs are in the [evidence register](odin-migration-parity.md#evidence-register).

### 2026-12-28 — third-wave integration review revision

Backup and restore now move allocated diagnostics to the run arena and release the source allocations on the four reviewed failure paths. The regression suite uses a separate run arena and wiping allocator to check success and failure paths. It also covers backup destinations with a link to a file inside the data directory, a link loop and a searchable-only parent, and the warning for a filename containing a tab. The archive suite exercises all 69 tests in parallel in normal, AddressSanitizer and ThreadSanitizer builds. Independent reversions confirmed that each of the four ownership checks fails when its fix is removed. The archive parity sources also passed cross-target vet (I53, I54, I56).

The manifest, plan and matrix agree on ten accepted packages and eight pending. Archive remains pending for its dedicated package review. The ownership audit found no overlapping write paths or duplicate program registrations. All 17 registered programs built. The production build still requires the dispatcher (I55).

The full repository suite passed on Darwin arm64. It checked all 12 package registrations, including the eight Lean kernels, five Quint models, replay, normal and sanitizer builds, Go oracle comparisons and scaffold checks (I57). Optimized verification, all nine Go-reference scenarios and the standalone ITF, Quint and Lean scaffold checks also passed (I58, I59). Native Linux and Windows runtime, hosted CI, production smoke tests, four-role candidate scenarios and command benchmark ratios remain open.

### 2026-12-28 — fourth-wave integration

Accepted `archive`, `delivery`, `folder`, `secrets-shell` and `sync-run` on Darwin arm64 after their dedicated package reviews and the combined gates. Archive's dedicated review confirmed the four diagnostic ownership fixes, separate backing allocator and wiping regressions, destination and warning coverage, and parallel tests. The plan, matrix and manifest now record 15 accepted packages and three pending. The ownership audit found 16 check files, 21 unique program registrations, 893 parity rows and all 402 assigned Go test names across the five domain packages audited (I60).

Admin's gateway failure occurred before its dedicated review. The existing handlers, 89 normal and sanitizer tests, session model, 13 production replay traces and three reference scenarios passed. TLC rejected the four model mutants and found all four witnesses. All four native mutants diverged from the replay. Admin remains pending for `impl-review` (I61).

The full live-oracle test gate and optimized verification passed. The combined suite exercised folder image interchange on a temporary sparsebundle, the archived folder record and omitted image storage, sync execution with the fake executable and independent peer provider, and the restored vault and archive interchange. The standalone reference run passed 23 scenarios across 230 steps with zero skips. The process and input oracle checks also passed (I62, I63, I66, I67).

Resolved D06 using the workflow's explicit vector mode. The full hosted test command passed locally with the operating system denying access to both oracle files. The parser compared 2,897 recorded Go outcomes, the archive reader ran 60,000 reads against 3,159 recorded outcomes, and session, vault, process and shell checks used their fixtures. The first vector run found that the foundation self-tests inspected oracle file metadata before honoring vector mode. After fixing those two live checks, the sandboxed and default self-tests passed in their supported modes. Default mode with the oracle inaccessible still failed. The first hosted run remains open (I64, I65).

The dedicated reviews retained low follow-ups for Windows drive-relative archive basenames, a maintained valid nested-entry ZIP deviation regression, and folder handling of blank mount details, blank plist mount points and malformed case-folded JSON fields. The native archive and folder suites passed on Darwin arm64.

`mise run build` returned exit 1 because `cli` has yet to register `kinko`. Production binary smoke, all four CLI role combinations, CLI benchmark ratios and native Darwin amd64, Linux and Windows runtime checks remain open. Candidate dispatch and its tests are owned by `cli`, and production artifacts and platform execution are owned by `acceptance`.

### 2026-12-28 — wave 4 integration review revision

Closed the two reproduced mid findings on Darwin arm64 at `a577416` with the combined migration working tree. The new two-provider test failed for both offline handlers before the fix. After the fix, offline status read the stored state and reset cleared its checkpoint while preserving its baseline. Both handlers still returned exit 11 for the foreign flag with explicit `--provider=bws` (I68).

The foundation oracle self-test reports each omitted check by name and count in hosted vector mode. The same entry point passed with the live oracle and failed in default mode when the operating system blocked both oracle files (I69).

The matrix records the 82 corrected admin rows as partial. Admin's passing integration checks remain in I61. The manifest still lists 15 accepted packages. Admin awaits its dedicated package review. The CLI brief calls for testing the same provider-flag behavior through public dispatch.

All 21 registered programs, import and safety verification, standalone ITF, Quint and Lean checks, and live process and input oracle comparisons passed. The production build still stops at the pending `kinko` registration (I70, I71).

Optimized safety verification passed, including slap, every registered program and parity suite, and the 122 sync-run tests (I72).

The full gate with the live oracle passed. It ran all 16 package check files, normal and sanitizer suites, proofs, models, replay, mutants and the remaining scaffold checks. Sync-run passed all 122 tests in each build, explored 1,024,308 distinct states and replayed 804 traces (I73).

The standalone Go-reference sweep passed all 23 scenarios. The ownership audit found one owner per changed implementation file and one registration per program. The Git index and HEAD stayed unchanged (I74, I75).

Production CLI scenarios, smoke checks and Go-to-Odin command benchmarks still require the dispatcher. Native Darwin amd64, Linux and Windows execution and the first hosted CI run remain open. This revision reran the affected vector-mode self-test with both oracle files inaccessible. The full local vector-mode run is recorded in I64.

### 2026-12-28 — sync benchmark integration revision

The generated sync benchmarks use one object per line. The fake provider finds and decodes the requested object during `secret get`. In the release probe, 24 reads per mode returned identical bytes, and median wall time dropped from 28.279 ms to 7.942 ms. A 20-sample fixture-only run measured 4.529 ms median startup (I76).

The benchmark runner applies a case timeout to both setup and measurement. The three 10,000-entry reference cases use 1,800 seconds per command. The harness self-tests verify override forwarding and the unchanged 60-second default. With both oracle files inaccessible, vector mode named all 13 omitted cases and still measured fake startup. Default mode failed for the unavailable reference cases (I76, I77).

The isolated quick reference sweep passed all 13 sync cases and the fixture startup measurement. The 10,000-entry unchanged push and pull took 69.26 s and 78.65 s. The online status measurement took 0.83 s after its 10,000-entry setup completed. Strict safety and compiler vet passed on the fake for all five release targets (I78, I79).

All 21 registered programs built, and the package and safety checks passed. The full live-oracle gate passed on Darwin arm64, including sanitizer builds, proofs, models, production replay, mutants and repository scaffold checks (I80, I81). The production build still requires CLI registration.

Optimized release verification passed, and the standalone live Go reference sweep passed all 23 scenarios with zero skips or failures. The separate scaffold and live process and input comparisons also passed (I82, I83).

The manifest, plan and matrix retain 15 accepted packages and agree with the ownership and program registration audit (I84). Admin awaits dedicated review, and production CLI dispatch and acceptance remain pending. The four-role scenarios, candidate benchmark ratios, production smoke checks, native Darwin amd64, Linux and Windows execution and the first hosted CI run remain open.

### 2026-12-28 — checkpoint integration

Accepted all twelve reopened packages after their dedicated reviews and the combined Darwin arm64 gates. The manifest, plan and parity matrix record 16 accepted packages. The dispatcher and final acceptance remain pending. All 21 registered programs built. The production build and four-role test entry point reported the missing `kinko` registration (I85, I86).

- CR-01–CR-08 and CR-12 cover initialization and purge revalidation, lock ordering, session refresh, mountpoint identity, concurrent `.gitignore` edits and restorable archive boundaries. Serial integration added the session lock around purge, verified that an active publisher prevents purge, and verified that a waiting unlock cannot publish into a replacement vault. The session-administration replay injects the password-change race at the session lock boundary (I86, I87).
- CR-09, CR-10, CR-14, CR-15, CR-24 and CR-25 cover materialized destination collisions, prune proof eligibility, provider transfer policy and single state decoding. The handler regression rejects the mapped collision during preview and apply and retains the original vault value. The sync run still accepts a valid logical path mapping and peer additions and updates (I86, I87).
- CR-11 and CR-16–CR-23 cover performance and memory. The dedicated reviews measured direct provider decode at 2.25 times Go and 78.25 MiB RSS, canonical base64 decode at 2.65 times Go, and large vault load and save at 0.76 and 1.04 times Go. At 160 checkpointed changes, peak RSS was 12.33 MiB. The 100,000-entry secret handler measured 38.09 MiB against 37.88 MiB for the reclaiming codec path. Interleaved environment tests and the subprocess capture memory check passed in serial integration (I88).
- CR-13 guards sensitive argv values and CR-26–CR-32 strengthen proof, replay and test coverage. The combined gate exercised normal, ASan and TSan suites, nine Lean kernels, eight Quint models and production replays, expected witnesses and mutants, and live oracle exchanges. Replay now distinguishes an executor continuing after a modeled stop from a trace ending normally (I86, I87).
- The quick Go reference benchmark passed all 13 sync command cases and one standalone fake startup case. The three 10,000-entry Go measurements completed in 180.10 s for unchanged push, 135.18 s for unchanged pull and 4.61 s for online status. These single-run timings were collected during verification and exclude setup. The standalone scenario sweep passed all 23 scenarios. The optimized gate, strict safety, import verification and the standalone scaffold checks also passed (I85, I86, I89, I90).

With the live oracle inaccessible, vector mode named and counted the omitted comparisons and measured fixture startup. The default oracle checks failed as expected (I91).

The final audit verified all 893 parity rows, unique program registration, write ownership and the pinned slap bytes. The Git index and release archive directory match the input state (I92).

Native Darwin amd64, Linux and Windows execution, candidate scenarios and comparative command benchmarks, production archive smoke and the first hosted workflow run remain open. The vault design records the POSIX directory identity check's final-path race for an empty replacement directory. The kernel still refuses non-directories and nonempty directories.

### 2026-12-28 — shared codec and platform integration

The PF-01–PF-05 reviews verified two-ended whitespace trimming, the contiguous Base64 fast path, and the borrowing JSON parser and its BWS integration. The contract records the input lifetime and wiping responsibilities. The BWS review measured 51.94 MiB fresh-process peak RSS and 7.314 ms median for the steady-state 20,000-record decode. The optimized gate passed on the combined tree (I94, I96).

The platform decision closes D04 and G33. Release staging and verification now cover macOS and Linux on amd64 and arm64. CI has four jobs and retains the hosted vector-mode gate. All four errno fixture tarballs passed architecture, linkage and checksum verification. The Darwin arm64 fixture ran. The migration audit still owns follow-up removal of retained platform code (I93, I95).

Package and safety verification and all 23 live Go-reference scenarios passed. The production build and candidate differential entry point confirmed the missing executable registration. The previous integration's benchmark timeout and fake lookup fixes are present, including the standalone fake startup case (I78, I89, I93, I96).

The live quick reference rerun completed the 13 sync command cases and the standalone fake startup measurement with zero skips or failures. The 10,000-entry unchanged push, unchanged pull and online status measurements completed in 125.35 s, 170.09 s and 1.64 s, excluding setup. The startup sample was 2.92 ms (I97).

Homebrew fixture archives, checksum sidecars and formula entries passed local verification for all four supported targets. Standalone ITF, Quint and Lean checks passed. In the oracle-denied test, vector mode named the two omitted comparisons and passed. Default mode failed as expected (I98, I99).

Accepted foundation and BWS after their dedicated PF-01–PF-05 reviews and the live combined gate. The full Darwin arm64 `mise run -j 1 test` exited 0 in 3,510.24 seconds. It verified the 16 registered packages, including normal and sanitizer builds, nine Lean kernels, eight Quint models with production replay and mutants, oracle comparisons and scaffold checks (I100). The next package ready is CLI. Production smoke, candidate CLI scenarios and benchmark ratios, native Darwin amd64 and Linux runtime verification, and the first hosted workflow run remain open.

The final audit found 21 unique program registrations and verified ownership and parity records across all 893 rows. The manifest and plan agree. HEAD, the index and historical release archives still match the input state (I101).

### 2026-12-28 — CLI and replay integration

The reviewed dispatcher registers the production `kinko` program. The build, package dependency checks and isolated version smoke passed on Darwin arm64 (I102).

All 24 scenarios passed in all four role combinations with 17 uses of documented deviations. This includes public archive V7 stderr, fake-provider selection, temporary keychain sessions, and restore of folder records without their images. The two folder scenarios previously compared fresh encrypted sparse-bundle bytes directly. Their snapshots now compare the encrypted members' paths, permissions and lengths, validate the token header, and detect changes to those bytes between steps of each run. The mounted image tests exercise Go/Odin content interchange (I103).

All eight production replay adapters now report coverage per shard. The runner requires complete coverage across the reports and still checks complete coverage in a serial run. BWS distinguishes failures before the scripted version probe from an unexpected result for that probe or incomplete cleanup. The focused BWS run rejected all eight production mutants and a separate check confirmed that missing and malformed traces and unavailable temporary storage exit with infrastructure status 2. Both vault replay entries passed with their coverage gates enabled (I104).

With both live oracle files inaccessible, the CLI vector gate validated 24 scenario definitions, named the omitted scenario comparisons and matched 2,888 recorded Go parser outcomes. Default mode failed with access denied (I106). The 10,000-entry benchmark timeout and repeated fake-provider parsing findings already had passing reference evidence (I97). Candidate timings remain in acceptance.

The first full run exercised all registered packages and found one admin coverage diagnostic regression (I105). The shared reporter preserves the expected diagnostics. The admin and sync replay exit regressions, cross-target replay compiler checks, standalone ITF, Quint and Lean checks, and optimized verification passed (I107, I108).

The corrected live `mise run -j 1 test` passed on Darwin arm64 in 2036.30 seconds. It covered 17 check files, nine Lean kernels and 43 proof mutants, eight Quint models, eight production replays and 41 replay mutants, normal and sanitizer tests, live oracle checks and the scaffold. Accepted the reviewed foundation and CLI packages. The status records agree on 17 accepted packages and one pending (I105, I109).

Acceptance still owns native Darwin amd64 and Linux runtime checks, production archive and Homebrew verification, comparative command benchmarks, the dev end-to-end port, current user documents and scaffold cleanup. The 2026-12-28 decision closes both Windows targets. All replay coverage and mutant checks also passed with one worker (I110). The first hosted CI run and a matched full-suite serial-versus-parallel timing comparison remain open.

### 2026-12-28 — integration review revision

The CI Gitleaks command reproduced 173 false positives. The new configuration retains default detection and exempts exact public fixture values only at the affected paths. The directory scan, Git scan of the migration commit and delivery gate passed. The delivery regression also detected a planted value in each of the 17 allowlisted files (I111).

The differential runner now shares its command scan when identifying successful folder creation. The regression exercises global flags before the subcommand and reproduces a sparse-bundle band mismatch with the original check. The build, package and safety gates passed. BWS replay and the coverage reporter now participate in cross-target vet automatically (I112, I113).

The full live test gate passed in 2,105.98 seconds on Darwin arm64. It covered normal and sanitizer tests, Lean proofs, Quint models, replays and mutants, the 24 live four-role scenarios, and 2,888 live parser comparisons. The targeted oracle-denied gate also passed in vector mode and failed as expected in default mode (I114, I115).

The optimized safety gate passed in 948.55 seconds, building all 22 programs and running 15 optimized parity suites. Standalone ITF, Quint and Lean checks passed, and isolated production smoke reported version 0.1.11 (I116).

The matrix records the completed CLI and domain coverage. F30 stays partial until a production CLI metadata upgrade scenario is added. The manifest retains 17 accepted packages with final acceptance pending. The closing audit checked program and replay registration, file ownership, repository policy, Gitleaks, and the uncommitted tree (I117).

### 2026-12-29 — Foundation and acceptance integration

The reviewed acceptance work ports the 15 development scenarios, adds the F30 metadata-upgrade scenario through the production CLI, updates the active docs and skills, and removes the replaced scaffold. The candidate preview leaves the vault and provider files unchanged. Apply verifies the replacement, removes the superseded remote record and persists the upgraded baseline. The retained gate-controller extraction and harness checks preserve their scaffold dependencies (I118).

The sync witness controls now use the shared Veil runner. The previous TLC log agrees with the new runner on eight holding properties, 69 violations and three transition-disabled controls. The old log records 336.65 s of aggregate TLC checker time, including 53.99 s for source mutants. The reviewed warm Rust/Veil gate took 115.50 s with two workers, with 83.15 s of aggregate runner time for source mutants. The measures use different timing boundaries. The macOS workflow caches the pinned Veil workspace. Strict vault replay vet runs on private copies with generated indentation normalized, and Raven codegen freshness checks the original files (I119, I120).

The acceptance benchmark runs covered all 50 registered cases. The matched 10,000-entry unchanged push and pull medians were 0.513 s and 0.701 s for Odin versus 73.43 s and 98.98 s for Go. Instrumented runs measured one encrypted configuration replacement on either implementation and two fake-provider calls in Odin versus 10,002 in Go. Online status used two calls and made no configuration replacement on either side. Darwin release links now omit the unused Foundation dependency. The matched startup probe measured 2.79 ms with dead stripping, 4.06 ms with the original Odin link and 3.68 ms for Go (I121).

The combined live gate passed in 2,106.52 s across 18 check files. It exercised all eight model and replay suites, 41 replay mutants, nine Lean kernels and 43 proof mutants, normal and sanitizer builds, 24 four-role scenarios and both live parser comparisons. The production build, package and safety checks, lint, CI secret scan and isolated smoke passed. With access to both oracle files denied, the hosted vector path passed and the default local path reported its expected failure (I122, I123).

The stored path-map probe passed in both directions through the Go and Odin CLIs. All four production release and all four Homebrew archives passed staging and byte-for-byte repacking. Independent release and Homebrew builds produced the same executable for each target. Both Darwin arm64 binaries ran locally and reported 0.1.11. The other three targets have compiler and artifact evidence under the 2026-12-28 platform decision. Optimized safety verification built 22 programs and ran 15 parity suites, seven safety examples and 77 slap tests in 609.29 s (I124–I126).

The unpacked candidate passed the packaged development gate. All 50 benchmarks passed a fresh single-sample sweep, including the 10,000-entry sync cases. The prior repeated benchmark measurements are recorded separately. Foundation and acceptance are accepted, bringing the manifest total to 18 (I121, I126–I128).

In the fresh alternating BWS comparison, decoding 20,000 records took 8.80 ms in Odin and 33.14 ms in Go. The ASCII endpoint path avoids allocating a lowercase copy when it can borrow the input. Endpoint identity for 10,000 inputs took 13.01 ms in Odin and 11.24 ms in Go. The 60-sample CLI measurements recorded version and help at 0.815 and 0.649 times Go's median (I129).

The closing integration audit reconciled all package and parity records, verified program and replay registration, and passed the repository policy and secret scan. The Git index and historical archives matched the input state (I130).

Native Darwin amd64 and Linux amd64/arm64 runtime verification remains deferred. The first hosted run will establish CI and cold Veil cache behavior. The full suite still needs a matched one-worker and six-worker timing comparison before assigning a parallel speedup to the runner.

### 2026-12-29 — Iteration 1 audit

The combined Darwin arm64 checkout at `d474250` plus the integration changes passed the full live test task. The [matrix](odin-migration-parity.md#evidence-register) records the commands and logs in I131–I138. The optimized release gate also passed. The source inventory covers all 145 Go files at `main@0e4fdef`. No Go source or module files remain. The 18 package reviews stand. The matrix keeps the audit findings open separately from package acceptance.

The audit checked 56 help paths, including the help command, all reflected flags and 336 production completion comparisons. The two parser seeds gave 5,785 matching pre-handler comparisons. The parser harness sent 439 cases to the handler boundary and excluded them from the comparison count. All 24 four-role scenarios ran, with 17 documented deviations and no skips.

Private regressions rejected reversions of the initialization and purge checks, folder attachment lock, residual session and size checks, mountpoint and directory guards, conservative gitignore cleanup, mapped destinations, prune eligibility, checkpoint scratch allocation and expiry revalidation (CR-01 through CR-12). The formal gate checked all eight model invariants exhaustively with Veil. The Rust simulator found 31 witnesses and rejected 38 model mutants. The eight adapters used production code and rejected 41 replay mutants. Nine extracted Lean kernels have direct production callers and 43 proof mutants failed. The proofs cover the extracted functions. Model replay tests the surrounding operations on sampled and fixed traces.

#### Release measurements

The audit alternated the unpacked release binary and the pinned Go binary on the same machine using isolated synthetic data. The Odin executable was 4,785,784 bytes and Go was 6,376,562 bytes. Each case had one warmup per implementation. The table reports medians in milliseconds and peak resident memory in MiB. For repeated cases it uses the longer measurement. The host was shared. The benchmarks ran separately from the test suite. Each log records the load before each case.

| Case | Samples each | Go ms | Odin ms | Go MiB | Odin MiB |
|---|---:|---:|---:|---:|---:|
| `cli-version` | 40 | 4.16 | 4.14 | 7.1 | 2.7 |
| `cli-get-help` | 40 | 4.36 | 4.04 | 7.9 | 2.6 |
| `get-10-keys` | 51 | 24.41 | 24.78 | 8.3 | 3.3 |
| `show-10-keys` | 7 | 22.23 | 21.62 | 8.2 | 3.3 |
| `export-10-keys` | 7 | 23.02 | 21.71 | 8.2 | 3.3 |
| `set-10-keys` | 7 | 33.06 | 27.88 | 8.3 | 3.4 |
| `get-10000-keys` | 51 | 25.45 | 23.75 | 12.9 | 8.4 |
| `show-10000-keys` | 51 | 26.38 | 25.60 | 13.0 | 8.5 |
| `export-10000-keys` | 51 | 25.94 | 24.20 | 13.0 | 8.0 |
| `set-10000-keys` | 7 | 33.47 | 28.86 | 15.1 | 8.0 |
| `import-10000-lines` | 7 | 36.05 | 32.74 | 15.3 | 12.2 |
| `archive-backup-small` | 7 | 166.89 | 108.74 | 73.0 | 67.5 |
| `archive-restore-small` | 7 | 128.39 | 85.51 | 73.1 | 67.5 |
| `archive-backup-large` | 11 | 216.07 | 139.79 | 136.2 | 173.2 |
| `archive-restore-large` | 7 | 392.47 | 258.14 | 189.0 | 153.9 |
| `vault-one-kdf` | 7 | 138.49 | 88.66 | 73.0 | 67.5 |
| `import-10-lines` | 51 | 25.66 | 23.27 | 8.5 | 3.6 |
| `unlock-10` | 7 | 152.40 | 109.42 | 73.3 | 67.7 |
| `sync-preview-10` | 7 | 130.46 | 81.53 | 74.0 | 67.8 |
| `unlock-10000` | 7 | 152.58 | 113.54 | 73.3 | 67.7 |
| `sync-preview-10000` | 7 | 345.53 | 195.30 | 156.4 | 141.4 |

The small get median was 0.37 ms higher across 51 samples, below the harness polling interval of 2 ms. Initial differences on show, export and small import reversed in the longer run. The sync previews used the fake provider and dry-run with 10 or 10,000 records. The archive cases used the standard small fixture and 2,000 values of 8 KiB each. The earlier endpoint comparison (I129) costs about 0.18 microseconds extra per identity after the ASCII optimization. Configuration establishes the endpoint once per provider setup, outside the record loop. Keep the URL validation and track the command timings.

#### Next iteration

| Priority | Location | Required work and evidence |
|---|---|---|
| Required feature | `src/cli/providers.odin`, `src/provider`, new sync-iroh area | Implement the encrypted peer identity and allow list, explicit one-shot sender and receiver, pinned iroh 1.x pipe helper, selection, preview and additions or updates only. Follow the [provider decision](../../.riela/workflows/kinko-odin-migration/CONSTRAINTS.md#user-decision-2026-12-27-selectable-sync-providers). Verify authorization, disconnect and timeout behavior with Quint, replay and two isolated loopback vaults without public discovery or relays. |
| Required cleanup | D04, application code, tests, proofs, models and designs | After the iteration commit, remove retained Windows-only implementation and dependencies. Keep vendored slap unchanged. Verify the four remaining target builds. |
| Mid performance | `scripts/package_checks.py`, X16 | Six workers took 2,107.15 s. Commands accounted for 1,067.93 s of replay, 1,064.98 s of scripts, 692.52 s of Lean and 519.19 s of tests. The runner reserves all slots for 20 of 42 scripts and 15 of 44 test variants. Record queue time separately from execution time, isolate only resource-sensitive phases, reuse builds and schedule independent work without weakening checks or durability. Compare one and six workers with the same checks and load. Target at most 900 s for six. |
| Mid performance | `src/archive/backup.odin` read_source, `src/storage/tree.odin` read_contents, X19 | Large backup used 37 MiB more than Go twice, exceeding the [archive budget](../../design-docs/specs/design-odin-folder-archive.md#benchmarks). The secret arena retains each growth buffer and the reader and caller both clone the bytes. Use one bounded owned read with explicit wiping and growth detection. Retest faults, exact limit, limit plus one, interoperation and matched peak RSS. |
| Low parity | `src/folder/records.odin`, C49, F15, G27 | Keep the original JSON array key spelling throughout the path and omit the struct-field prefix for a non-object element. Compare complete diagnostics for both cases through the CLI and in `records_test.odin`. |
| Low documentation | D10 | Update `notes.md` for identical release and Homebrew executable bytes. Align the detailed folder cleanup steps with V12 and V19. Replace current BWS, sync-plan, sync-run and session-admin TLC instructions with the Rust and Veil package tasks, keeping historical comparisons labeled. |
| External checks | D02, D03, D06 | When hardware is available, run the native checks on macOS amd64 and Linux amd64 and arm64, including Linux Secret Service. After publication verify hosted vector mode and cold and restored Veil caches. Neither depends on local code changes. |
