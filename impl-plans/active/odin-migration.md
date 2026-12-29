# Go to Odin migration implementation plan

**Status** In progress. Final integration accepted all 32 packages. The audit requires another iteration for performance, measurement and documentation corrections. The first hosted CI run awaits an authorized push.

**Created** 2026-12-27

**Last updated** 2026-12-30

**Design reference** [Storage layout](../../design-docs/specs/architecture.md#storage-layout), [session model](../../design-docs/specs/architecture.md#lockunlock-session-model), [CLI metadata](../../design-docs/specs/command.md#cli-metadata-source-of-truth) and [security regressions](../../design-docs/specs/design-security-review-2026-11.md#verified-findings). Contract between all areas: [migration contract](../../design-docs/specs/design-odin-migration.md).

**Tracking** [Parity matrix](odin-migration-parity.md), [package manifest](odin-migration-packages.json) and [workflow constraints](../../.riela/workflows/kinko-odin-migration/CONSTRAINTS.md).

## Baseline and decisions

Port the behaviour of `main` at `0e4fdef808ce58b7e00465ebe05493baca3dd712`, version 0.1.11. Read files with `git show main:PATH`. Reconcile tests, README and specifications against the actual public dispatch and read-only Go oracle. Record differences with reasons and evidence in the design and matrix. The original audit history starts at `0676650` with the Odin scaffold and no working kinko. Keep Go source, tests and tooling out of this checkout.

The inventory covers 70 production files, 75 test files, 608 tests, one TestMain fixture and 150 subtest call sites. Paths below are proposed boundaries. The design owns exact signatures, lifetimes, platform choices and probes. Update targets when names change. Carry each existing test's assertions, tables, fixtures and platform conditions forward, including private-helper behaviour that can share one Odin implementation. Do not reintroduce duplicate parsers or a public legacy sync route.

## Iteration 2 scope

Finish all locally actionable work together on `migration/odin`. The iteration 1 audit commit `79af785f7d09197aa48b22944f650c24eee02881` satisfies the sequencing requirement for platform cleanup. The privacy rewrite preserved the audit tree (`b41fd94`). The 18 accepted packages and passing checks are the starting point. The audit reported four mid and three low findings, no high findings. A1–A7 below follow input order.

Six designers work concurrently. Each writes only `design-docs/specs/design-odin-<area>.md`. Extend existing designs in place. The table assigns all 37 partial and 13 new pending rows exactly once. G and T references in the text identify sources and regression tests on `main`, without transferring already verified rows. The [package table](#work-packages-of-iteration-2) assigns them to packages.

| Area | Open matrix IDs | Audit findings | Deliverable | Status |
|---|---|---|---|---|
| sync-iroh | C65 C66 C67 C68 C69 C70 C71 F36 F37 X20 | A1 | Encrypted peers, authenticated one-shot transport, command behavior and send verification | Designed |
| sync-run | X07 X08 X21 | — | Neutral batch execution and two-provider policy tests | Designed |
| platform-cleanup | E02 E03 F02 F11 F12 F13 X02 X03 X04 X13 X15 X22 G34 G43 | A2 | Supported application paths, fixtures, verification and deviation review | Designed |
| verification | X16 | A3 | Measured scheduling and check equivalence | Designed |
| folder-archive | C49 F15 F18 F23 X05 X09 X19 G23 G24 G26 G27 T18 T18:11 | A4 A5 | Bounded backup reads, exact record errors and folder safety evidence | Designed |
| cli-delivery | E09 F25 D02 D03 D05 D06 D10 D11 X06 | A6 A7 | Public integration, helper delivery, documentation reconciliation and platform evidence | Designed |

### Audit resolutions and acceptance checks

**A1 · mid gap · sync-iroh** — The iteration 1 audit found that `src/cli/providers.odin` registered only BWS. X12 exercised a fixture. Wave 4 registers iroh alongside BWS and verifies the [peer commands](../../.riela/workflows/kinko-odin-migration/CONSTRAINTS.md#user-decision-2026-12-27-selectable-sync-providers). Go has no peer implementation. Use G15, G39, G58, G70 and T11, T48, T64, T75 to check compatibility.

- [x] Define `peer id`, `peer allow NAME ID`, `peer list` and `peer revoke NAME`. Specify stable identity creation, validation, duplicate names and IDs, revocation and atomic encrypted persistence. Preserve unknown state across Go and BWS rewrites. Test backup, restore and password changes. Keep private bytes out of generic display, export, sync and logs. Account for `src/admin/config.odin` printing every config value, including with the old reader.
- [x] `sync push --provider=iroh --to NAME` selects and previews, prints a ticket and waits with a timeout. Authenticate before disclosing even names. Bind the intended ID and this send. Refused devices consume nothing. Serialize concurrent attempts and revalidate allowance against revocation before first content. Once content starts the send is spent even on timeout, crash or disconnect. Retrying requires a new command.
- [x] `sync pull --provider=iroh --from TICKET` verifies the sender and uses receiver-controlled preview, conflict handling and local apply. `--dry-run` receives and previews with no writes. Specify error codes, output streams, malformed tickets, cancel and disconnect outcomes. No sender-initiated receiver writes.
- [x] Pin iroh 1.x and include Cargo.lock in the small Rust helper directory. Only that directory may contain Rust. Cargo may fetch locked dependencies. Keep application logic in Odin. Specify bounded versioned pipes, length and count limits, deadlines, authenticated identity reporting, authorization before release, wipe ownership and child shutdown on every exit. No secret in argv, environment or logs. No long-lived service, mailbox, multi-peer or automatic sync.
- [x] Model authorization and at-most-once consumption in Quint. Replay through the production send controller with refusal, revocation, competing connections, timeout and disconnect on each side of first content. Reject wrong-device and reuse mutants. State model limits. Exercise real helper and CLI on two independent temporary vaults over loopback with public discovery and relays disabled, including mismatched identities, successful retry after refusal, failed reuse, dry-run, conflict and redaction.

**Shared sync behavior · sync-run** — G47–G49, G51, G54, G56, G58, G63–G68 and T48–T53, T55, T58, T60–T64, T69–T73 define the regression boundary. Account for X07 and X08 deviations individually, including the mapped-destination and deletion regressions. X21 owns the following additional obligations.

- [x] Keep one descriptor table. Select by `--provider`, then encrypted `sync.provider`, then exactly one configured provider with its name on stderr. Otherwise fail and list choices. Define what counts as configured. Reject foreign flags and unsupported leaves clearly. Keep explicit BWS behavior, state bytes and offline decisions. Test neither, either and both configured through dispatch with fake BWS.
- [x] Design a neutral one-shot batch path alongside the store interface. Reuse selection, path mapping and conflict policy. Do not assume remote projects, IDs, rereads or repeatable per-record writes. Allow additions and updates only. Reject deletions in preview and apply, resume, bootstrap, reconcile, prune, reset and other unsupported actions. No baseline, history, checkpoint or automatic resend. Test no changes outside selected keys and no partial receiver commit.
- [x] The one-shot send releases the vault lock while waiting so revocation can proceed. It rechecks authorization and local drift under lock before releasing content. The batch tests, Lean kernels, replay and mutants cover these boundaries, and the CLI loopback exercises them with the real helper (I147, I151, I152, I156–I158).

**A2 · mid gap · platform-cleanup** — D04 and G33 remain closed. X22 owns removal across the application after the preserved commit. Check G03, G05, G29, G32–G35, G40–G43, G70 and T02, T04, T27–T31, T37–T43, T74–T75 against supported behavior.

- [x] Removed Windows-only application files, branches, helpers, fixtures and active requirements. The platform review verified the existing POSIX safety and archive compatibility behavior, including `replay/vault_replace` coverage and its mutants. Pinned slap and Raven and historical evidence were preserved (I139, I140).
- [x] Reconcile X02–X04 against current design decisions and specific regressions. Recheck POSIX streams, FD timeouts, child status and cleanup, storage, stale takeover, replacement, sessions and secret handling. Rerun affected proofs, codegen freshness, model invariants, production replays and mutants. Verify compiler and archive coverage on the three supported targets.

**A3 · mid performance · verification** — X16, T31 and `scripts/package_checks.py:330–352,985–992,1288–1486`. I136 measured 2,107.15 s at six workers. Replay, scripts, Lean and tests reported 1,067.93, 1,064.98, 692.52 and 519.19 s in aggregate. These overlap and can include waits.

- [x] The runner records dependency, admission and lock waits separately from child runtime. It schedules by declared resources, reuses matching normal builds, isolates distinct modes and bounds heavy work to two places (I140, I156).
- [x] The runner self-tests cover resource isolation, reuse, failure, interrupts, deterministic reporting and missing shard coverage. Replay mutants require actual divergence. Both vault adapters retain strict vet and freshness (I119, I140).
- [ ] Time foreground `KINKO_CHECK_JOBS=1 mise run -j 1 test` and `KINKO_CHECK_JOBS=6 mise run -j 1 test` on the same final tree, Darwin arm64 host, physical build-volume TMPDIR, equivalent caches and comparable load. Compare normalized executed check multisets, per-trace coverage, mutants and oracle counts, accounting for sharding and logged equivalent reuse. Include every new check. Both must exit 0 and the entire six-worker wall time must be at most 900 seconds.

**A4 · mid performance · folder-archive** — X19, G04, G36–G38, T03, T32–T36. I137 measured large backup at 173.2 MiB versus 136.2 MiB for Go twice. `src/archive/backup.odin:191–207` clones bytes already cloned by `src/storage/tree.odin:151–165`. Growth allocations survive in `src/secret/secret.odin:105–141`.

- [x] Read regular sources directly into one final owned buffer sized from checked file metadata. Retain source identity, regular-file and link checks, read and close fault injection, timestamps and diagnostic ownership. Enforce the 64 MiB entry cap throughout, detect growth and premature EOF, and wipe temporary, failed and released allocations. Preserve archive bytes and interoperability.
- [x] Test zero, exact limit, limit plus one, short reads, growth, replacement, allocation failure, faults and wiping. Verify Go/Odin backup and restore both ways. I146 records the passed peak-memory criterion.
- [ ] Repeat [archive benchmarks](../../design-docs/specs/design-odin-folder-archive.md#benchmarks) with matched release builds, one warmup, 20 alternating samples each, small and 2,000 × 8 KiB fixtures. Report median, spread and peak RSS. Require peak memory at most Go's and time excluding KDF at most 1.2 times Go's.

**A5 · low missed fix · folder-archive** — C49, F15, G27, T19–T21. I134 found 11 differences in 16 comparisons.

- [x] In `src/folder/records.odin:120–141,166–180`, retain the actual array key and nested field spelling. Omit the struct-field prefix for non-object elements. Replace substring checks in `tests/parity/folder/records_test.odin:125–141` with exact Go messages. Compare all 16 cases through public `folder status`, including nulls, non-objects, invalid nested types and both `folders` and `FOLDERS`. Compare both streams and exits including 13 on type errors.

- [x] For X05, X09, F18, F23, G23, G24, G26 and T18 including T18:11, map folder cleanup and archive deviations to regressions. Preserve Darwin arm64 image tests with guaranteed detach and the Linux unsupported backend checks. Record Darwin arm64 runtime and Linux compiler and artifact evidence separately under D02 and D03.

**A6 · low missed fix · cli-delivery** — D10, `design-docs/specs/notes.md:35–38`. I135 confirms byte-identical independent kinko executables for each of four targets.

- [x] The release notes record the independently staged release and Homebrew executables, checksum, linkage and formula results across all targets, and packaged Darwin arm64 loopback. The user instructions describe provider precedence, the iroh recommendation, the online requirement, relay visibility and the need for separate backups (I160, I161).

- [x] E09, F25 and X06 retain the G06–G11 fake-provider environment and config checks in T05–T09. Both production descriptors passed public selection and separation checks (I156, I157). D05 records dependency and provenance evidence.
- [x] The final archives passed D02 and D03 verification. The full local D06 rehearsal passed while oracle access was denied. Default mode failed on the denied oracle (I160, I162).

**A7 · low quality · cli-delivery** — D10 owns the documentation consistency check. Domain authors provide corrections to their own designs. The serial contract applies remaining cross-document changes.

- [x] Folder cleanup instructions match the V12 and V19 regressions. A failed registration save preserves the `.gitignore` line and names the file for manual cleanup. Mountpoint cleanup checks creation identity and emptiness. The design records the residual POSIX race (I161).
- [x] The BWS, sync, session and vault designs use registered package checks and label historical TLC runs. The registered commands use the Rust simulator for expected violations and Veil for exhaustive verification (I120, I161).

### Work packages of iteration 2

The [manifest](odin-migration-packages.json) is the source for dispatch: briefs, write paths and checks. The [contract](../../design-docs/specs/design-odin-migration.md#work-packages-of-iteration-2) has the rules for working side by side. Each open row and finding belongs to exactly one package; "part of" marks a contribution that another package closes.

| Level | Package | Waits for | Content | Rows and findings | Status |
|---|---|---|---|---|---|
| 1 | `platform-cleanup` | – | Removal of the Windows code, path procedures, policy rules, import rows of all new packages | E02 E03 F02 F12 F13 X02 X15 X22 G34, A2 | accepted |
| 1 | `check-runner` | – | Scheduler, reuse, shards, report and comparison, fields of the check files | X16, A3 | accepted |
| 1 | `iroh-helper` | – | Rust program, its build and licence scripts, `mise.toml` | part of A1 and D11 | accepted |
| 1 | `sealed-value` | – | Config values sealed with the data key | part of F36 | accepted |
| 2 | `child-conversation` | platform-cleanup, check-runner | Pipes to a running child, helper lookup, D-Bus address parser, regressions N1 to N5 | F11 G43 X03 X04 X13 | accepted |
| 2 | `backup-read` | platform-cleanup, check-runner | Sized read, backup in one buffer, archive evidence | F23 X09, X19 memory, A4 | accepted |
| 2 | `folder-records` | platform-cleanup, check-runner | Go's exact record errors, folder evidence | C49 F15 F18 G23 G24 G26 G27 T18 T18:11 X05, A5 | accepted |
| 2 | `one-shot-sync` | platform-cleanup, check-runner, sealed-value | Neutral one-shot path with models, proofs and replays | part of X21 | accepted |
| 2 | `iroh-formats` | platform-cleanup, check-runner, sealed-value | Peer state, `peer` handlers, ticket, payload, frames, proofs, model | F36, part of C66 C67 C68 C69 and A1 | accepted |
| 2 | `helper-delivery` | platform-cleanup, check-runner, iroh-helper | Archives, formula and CI with the helper, tried on a frozen copy of the sources | D05, part of D06 and D11 | accepted |
| 3 | `iroh-transfer` | child-conversation, one-shot-sync, iroh-formats | Send and receive controllers, descriptor, replay | F37, part of X20 and A1 | accepted |
| 3 | `sync-evidence` | one-shot-sync | One regression for each planner and executor deviation | X07 X08 | accepted |
| 4 | `peer-cli` | cli, iroh-transfer, helper-delivery, backup-read, folder-records, sync-evidence | Registration, command gate, two vaults on loopback, exchange with Go | C65 C66 C67 C68 C69 C70 C71 E09 F25 X06 X20 X21, A1 | accepted |
| 5 | `release-evidence` | all other new packages | User documentation, final archives and packaged transfer, rehearsal of hosted CI, measurements, evidence per platform | D02 D03 D06 D10 D11, X19 timing, A6 A7 | accepted |

- All packages are dispatched together, and each starts when those it waits for have passed their own review. At most six run at once. `integrate` follows after all of them.
- `peer-cli` changes `src/cli`, which all differential runs build, and its gate runs the scenarios of every area. It therefore waits for all packages of levels 2 and 3.
- `helper:prepare` is a dependency of the verification tasks that use the Rust helper. The helper selects the pinned private toolchain under Raven, and the hosted native job prepares it explicitly.
- Lean, Veil, sanitizers, `-o:speed` and release builds of the helper are heavy. Each package starts at most one such process at a time, because more than four packages can run together.
- Packages of levels 2 and 3 run no check of the whole tree, because their siblings edit it. `helper-delivery` stages, compares and proves the offline build with a frozen copy of the Odin sources and tries the vector mode only with its own checks. `peer-cli` shows both modes of its oracle script. `release-evidence` runs alone: it stages and compares the final tree and rehearses the hosted `mise run test` without the oracle. `integrate` repeats the rehearsal after its own changes.
- Each package builds in its own `ODIN_BUILD_ROOT` below `.raven/tmp`, because `tests/differential.py` and `mise run bench` overwrite `kinko` at a fixed path. A check that fails because of a sibling's unfinished file is repeated as a whole. `run cli` waits for `peer-cli`.
- Intermediate integration runs the full live suite once. Final integration compares the one-worker and six-worker reports and checks the 900-second A3 target on the finished tree.
- D02 and D03 track final archive and platform evidence. D06 tracks the local vector-mode rehearsal and the first hosted run. Earlier native Intel Mac and Linux follow-ups are closed by the 2026-12-29 decision.

### Dependencies and handoffs

Each design lists offers and needs under `Shared interfaces`. Keep the following boundaries explicit.

| Area | Provides | Needs |
|---|---|---|
| sync-iroh | Peer handlers, descriptor, encrypted namespace, helper protocol, send controller and loopback cases | Neutral transfer boundary, scoped vault access, supervised pipes and CLI registration |
| sync-run | Batch lifecycle, selector and conflict semantics, lock boundaries and outcome mapping | Descriptor, authenticated batches, revocation callback and CLI option presence |
| platform-cleanup | Supported storage and process contracts, removal inventory and verification impact | File-level handoffs for domains, generated files and legacy design changes |
| verification | Check resource metadata, comparison method and runner self-tests | Exact program dependencies and resource-sensitive phases from each package |
| folder-archive | Sized read and wipe contract, record errors, cleanup and RSS fixtures | Storage fault injection, timing isolation and public dispatch harness |
| cli-delivery | Tree and provider registration, isolated test launches, helper delivery, docs and evidence | Command contracts, helper location and version, scheduler and domain corrections |

The existing public boundaries include these declarations. The [contract](../../design-docs/specs/design-odin-migration.md) now has the new signatures, ownership and errors, and the area designs the wire bytes, versions and limits. Where this section differs, they win.

```odin
// src/provider
Transfer_Policy :: bit_set[Deletion_Target; u8]
Batch :: struct { records: []Record, arena: secret.Arena }
// src/sync/run
sync_direction :: proc(h: ^Host, o: Direction_Options) -> fault.Error
// src/storage
Stat :: struct { kind: File_Kind, size, mtime_seconds: i64, device, inode: u64 }
file_stat :: proc(sys: ^System, file: ^File, allocator: mem.Allocator) -> (Stat, Error)
```

1. Keep accepted packages and add pending packages with disjoint write paths. Begin independent helper and peer state, neutral sync, scheduler, bounded reader, decoder and platform removals together where files permit. Assign one writer for shared storage and process files. Split cleanup by path or order overlapping edits. Preserve existing callers.
2. Connect peer policy and controller to the neutral interface and helper pipes once available. Give CLI registration, build tasks, check registration, import rules, CI and packaging each one writer. Use integration requests for changes outside assigned files. Keep proofs, model definitions, replay, mutants and negative tests with the code they check.
3. Require dedicated implementation review for each new package. Integrate serially, run the [common gates](#common-gates-and-evidence) and audit on the combined tree. Check every earlier high regression CR-01–CR-12 against its private reversion. Reconcile rows, findings, package status and complete logs. Only audit commits.

### External checks

- **Native platforms** — Run Darwin arm64. Verify Linux amd64 and arm64 by compiler and artifact checks under D03. The 2026-12-29 decision closes Intel Mac and native Linux follow-ups.
- **Hosted CI** — D06 awaits the first authorized push and hosted run. Verify vector-mode omission reporting, locked helper build and cold and restored Veil caches there. Locally require live oracle checks and an isolated oracle-denied CI-mode rehearsal with default-mode failure.

These are the only external follow-ups and do not block local acceptance. Keep evidence gaps explicit under the user decisions. No other confirmed finding is deferred. No publication, installation, live BWS, public network peer tests or changes to `dist/` are in scope.

## Iteration 1 scope

The following sections record the iteration 1 design and implementation assignments at `79af785`. For current work use the iteration 2 table above. All 18 packages passed dedicated review.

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

1. Done: eight reviewed designs, the contract, and the manifest with one package for each pending row. See [findings from the four contract reviews](#findings-and-explicit-deferrals).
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

The [platform decision](../../design-docs/user-qa/pending-windows-arm64.md) closed Windows support. Iteration 1 established the provider boundary, with production iroh and application platform removal scheduled after its audit commit.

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

The following checks remain regression requirements for the combined tree. Preserve the pinned Odin toolchain, vendored slap with licence and upstream checksums, Raven submodule, Lean 4.36.0 and Quint 0.35.0. Keep parse ownership through dispatch. Retain the remaining scaffold checks.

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

- [ ] **BWS execution and recovery.** Use V2 for every BWS push/pull, including defaults. Verify read retries, budgets, progress, preview and confirmation, preflight drift, ambiguity reconciliation, applied prefixes and atomic local pull. In `sync-run`, model plan pinning, persist-before-mutate, confirmed progress, crash and resume in Quint. Replay failure traces against Odin, including stale plans and a duplicate-apply mutant. Exchange interrupted checkpoints in both directions with the oracle on a fake provider, checking confirmed prefixes and no duplicate remote effects. Exercise read-only source bootstrap, target drift, merge and provenance, selected reset, exact adoption, durable metadata upgrade phases, orphan proofs and explicit prune acknowledgements.

- [ ] **Delivery.** Preserve version injection and dev fallback, CI triggers, timeouts, pinned actions, secret scanning and check strength. Check `scripts/dev-e2e.sh`, both Homebrew scripts, packaging, release workflow, task shortcuts, README, current specs and agent instructions/skills. Verify offline archive contents, version, checksums, formula rendering and isolated smoke checks for the four supported release and Homebrew targets. Leave `dist/` untouched. No release, installation, push, tag or git configuration changes.

## Common gates and evidence

1. Use the AGENTS Raven placement checks before output or HOME changes. Capture output paths first. Set TMPDIR to the quoted physical path of `.raven/tmp` in every check shell. Keep generated files under `.raven` and disposable foreground binaries in `raven builds run`. Retain durable evidence outside the disposable run directory. Keep minimized regression traces under tests.
2. Never touch live data, backups, configs or their keychain accounts. Never invoke installed kinko, including through mise enter/leave hooks. Disable hook activation for checks. Use absolute candidate and `~/.builds/kinko-oracle/kinko-go` paths captured before HOME isolation. Every process gets both `--kinko-dir` and `--config` plus matching `KINKO_DATA_DIR` and `KINKO_CONFIG` under a fresh private temporary root per scenario. Keep the real HOME for every process that can reach the keychain, because macOS otherwise opens a blocking dialog on the user's screen (see the workflow constraints). A private HOME is allowed only with the in-memory store or for commands that never reach the keychain. Use synthetic inputs, clean child environments, fake stores by default and cleanup limited to scenario-owned resources. Never inspect host secret values. Never change keychains or open dialogs. On macOS keep the real HOME for keychain-capable commands and /usr/bin/security. Use `KINKO_ORACLE_NO_KEYCHAIN=1` only for commands proven unable to reach the keychain.
3. At integration run `mise run build`, `mise run lint`, `ODIN_CHECK_RELEASE=1 mise run verify:safety`, `mise run verify:packages`, `mise run verify:safety` and `mise run test`, integrating the relevant Odin unit, negative, differential, proof, model, replay and mutant checks. Compile checks/tests with `-o:none` and tests with `-vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`. Keep all prior supported coverage, including the 24 four-role scenarios, both parser seeds, 15 development scenarios plus F30, `gitleaks dir --redact .` and planted-value controls. Use `-o:speed` only for benchmarks, shipped binaries and the `ODIN_CHECK_RELEASE=1` release check.
4. Run in the foreground through terminal exit. Poll yielded handles until exit. Do not start detached processes. Record command, revision, platform, final exit code, complete sanitized log path and covered rows. An incomplete log, absent oracle, unavailable platform or unrun check is never a pass. Keep the oracle immutable. Record Go fixture provenance without adding Go code.
5. Benchmark available commands against the immutable `kinko-go.bin` directly using matching synthetic small and large vaults, warmups and repeated timings. Measure startup, unlock/KDF, get, show, export, set, import, backup, restore and sync planning using release binaries, plus peak memory and binary size. Investigate clear regressions and fix or justify them with evidence.
6. On each audit, enter every confirmed finding, including low ones, with location, resolution, regression test and closure evidence. Replan all unfinished work together. Only audit commits. Finish when all rows are verified or justified in the design, all locally actionable findings are closed, cumulative checks and release build pass, delivery docs are current and the audited tree is clean.

## Progress log

### 2026-12-27 to 2026-12-28 — Design through CLI integration

The [evidence register](odin-migration-parity.md#evidence-register) preserves the individual commands, exit statuses and logs. For the full earlier narrative see `git show 79af785:impl-plans/active/odin-migration.md`.

| Evidence | Progress |
|---|---|
| P1–P9 | Surveyed main, reviewed eight area designs and reconciled the six-wave contract and test ownership. |
| I1–I42 | Integrated shared libraries, parser, storage, sync planning, session and provider checks. The production dispatcher was still pending. |
| I43–I84 | Verified archive ownership fixes, handlers, staged delivery, reference scenarios and sync benchmarks. Restored the dedicated package reviews and distinguished vector mode from live oracle checks. |
| I85–I101 | Rechecked checkpoint findings, codec performance, platform decisions and optimized builds. |
| I102–I117 | Integrated CLI, sharded production replays and secret scanning. Verified 24 four-role scenarios. F30 and acceptance remained for the final wave. |

### 2026-12-29 — Foundation and acceptance integration

The reviewed acceptance work ports the 15 development scenarios, adds the F30 metadata-upgrade scenario through the production CLI, updates the active docs and skills, and removes the replaced scaffold. The candidate preview leaves the vault and provider files unchanged. Apply verifies the replacement, removes the superseded remote record and persists the upgraded baseline. The retained gate-controller extraction and harness checks preserve their scaffold dependencies (I118).

The sync witness controls now use the shared Veil runner. The previous TLC log agrees with the new runner on eight holding properties, 69 violations and three transition-disabled controls. The old log records 336.65 s of aggregate TLC checker time, including 53.99 s for source mutants. The reviewed warm Rust/Veil gate took 115.50 s with two workers, with 83.15 s of aggregate runner time for source mutants. The measures use different timing boundaries. The macOS workflow caches the pinned Veil workspace. Strict vault replay vet runs on private copies with generated indentation normalized, and Raven codegen freshness checks the original files (I119, I120).

The acceptance benchmark runs covered all 50 registered cases. The matched 10,000-entry unchanged push and pull medians were 0.513 s and 0.701 s for Odin versus 73.43 s and 98.98 s for Go. Instrumented runs measured one encrypted configuration replacement on either implementation and two fake-provider calls in Odin versus 10,002 in Go. Online status used two calls and made no configuration replacement on either side. Darwin release links now omit the unused Foundation dependency. The matched startup probe measured 2.79 ms with dead stripping, 4.06 ms with the original Odin link and 3.68 ms for Go (I121).

The combined live gate passed in 2,106.52 s across 18 check files. It exercised all eight model and replay suites, 41 replay mutants, nine Lean kernels and 43 proof mutants, normal and sanitizer builds, 24 four-role scenarios and both live parser comparisons. The production build, package and safety checks, lint, CI secret scan and isolated smoke passed. With access to both oracle files denied, the hosted vector path passed and the default local path reported its expected failure (I122, I123).

The stored path-map probe passed in both directions through the Go and Odin CLIs. All four production release and all four Homebrew archives passed staging and byte-for-byte repacking. Independent release and Homebrew builds produced the same executable for each target. Both Darwin arm64 binaries ran locally and reported 0.1.11. The other three targets have compiler and artifact evidence under the 2026-12-28 platform decision. Optimized safety verification built 22 programs and ran 15 parity suites, seven safety examples and 77 slap tests in 609.29 s (I124–I126).

The unpacked candidate passed the packaged development gate. All 50 benchmarks passed a fresh single-sample sweep, including the 10,000-entry sync cases. The prior repeated benchmark measurements are recorded separately. Foundation and acceptance are accepted, bringing the manifest total to 18 (I121, I126–I128).

In the fresh alternating BWS comparison, decoding 20,000 records took 8.80 ms in Odin and 33.14 ms in Go. The ASCII endpoint path avoids allocating a lowercase copy when it can borrow the input. Endpoint identity for 10,000 inputs took 13.01 ms in Odin and 11.24 ms in Go. The 60-sample CLI measurements recorded version and help at 0.815 and 0.649 times Go's median (I129).

The closing integration audit reconciled all package and parity records, verified program and replay registration, and passed the repository policy and secret scan. The Git index and historical archives matched the input state (I130).

The 2026-12-29 decision closed Intel Mac and native Linux verification. Linux amd64 and arm64 retain compiler and artifact checks. The first hosted run will establish CI and cold Veil cache behavior. The full suite still needs a matched one-worker and six-worker timing comparison before assigning a parallel speedup to the runner.

### 2026-12-29 — Iteration 1 audit

The combined Darwin arm64 checkout at `aa0bc79` plus the integration changes passed the full live test task. The [matrix](odin-migration-parity.md#evidence-register) records the commands and logs in I131–I138. The optimized release gate also passed. The source inventory covers all 145 Go files at `main@0e4fdef`. No Go source or module files remain. The 18 package reviews stand. The matrix keeps the audit findings open separately from package acceptance.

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

### 2026-12-29 — Iteration 2 planning

Confirmed the audit commit and all 18 accepted packages. Assigned the seven findings, 37 partial rows and 13 additions to six areas. P10 records the planning checks. Design review, the serial contract, implementation, package review and fresh runtime evidence remained pending.

### 2026-12-29 — Iteration 2 contract

Reconciled the six reviewed designs with the older ones in the migration contract, applied the document corrections of A6 and A7 and retired the remaining Windows requirements. Closed the two low findings that the design reviews had left open: the counts of a piped read and write, and the phase of the Veil freshness check. Added 14 packages to the manifest and assigned all 50 open rows and seven findings. P11 records the checks. No build, test, proof or measurement ran in this step.

### 2026-12-29 — Iteration 2 contract revision

Resolved the four mid findings and the low finding of the contract review. `replay/iroh_send` now runs the public `sync_direction` with a scripted starter, so `src/sync/run` needs no exported `Offer`. Every brief finds the private Rust toolchain, and `bench` no longer prepares the helper. `peer-cli` waits for all earlier packages. Its oracle script has the vector mode of hosted CI, and the loopback test keeps its program copies below the Odin output root. P12 records the checks. No build, test, proof or measurement ran in this step.

### 2026-12-29 — Iteration 2 contract, second revision

Resolved the mid and the low finding of the next contract review. `helper-delivery` keeps its level but no longer runs or builds the tree that its siblings edit: it stages and compares a frozen copy of the Odin sources. The comparison of the final archives and the rehearsal of the hosted test run moved to `release-evidence`, which now closes D06 and D11. For the same reason `iroh-formats` and `iroh-transfer` leave `mise run verify:packages` to `peer-cli`. The plan now names six packages at once, as the workflow does. P13 records the checks. No proof, model or measurement ran in this step.

### 2026-12-29 — Iteration 2 contract, third revision

Resolved the mid and the low finding of the last contract review. Every pending brief sets a private `ODIN_BUILD_ROOT`, so packages that run together no longer replace each other's `kinko`. `one-shot-sync` leaves `run cli` to `peer-cli`. `backup-read` now also runs the strict vet, the import check and the safety check for `src/storage`. The same gap existed for `src/provider` in `one-shot-sync`, two packages below `src/secrets` in `child-conversation` and `tests/errno_vectors` in `platform-cleanup`. All are closed. `folder-records` no longer lists `tests/hdiutil/check.py` on its own, which fails without the runner; `run folder` includes it. P14 records the checks. No proof, model or complete measurement ran in this step.

### 2026-12-29 — Iteration 2 wave 1 integration

Accepted `platform-cleanup`, `check-runner`, `iroh-helper` and `sealed-value` after their dedicated reviews and the combined Darwin arm64 gate. The suite passed at six workers in 850.38 s on the tree based on `79af785` (I139–I142). The supported compiler targets are Darwin arm64, Linux amd64 and Linux arm64. The current archive and formula selectors use the same targets. The policy accepts lowercase Odin field names and rejects a missing helper channel when mise still contains a Rust pin.

Rust setup is scoped to the helper. The ordinary mise command left the user's Rust installation unchanged. The native helper verification requires the host standard library, and the cross-build checks require a populated target standard library. The hosted workflow keeps the macOS vector-mode selector and the real Gitleaks scan. The oracle-denial probe reported both omissions in vector mode and failed in default mode.

The next packages ready for dispatch are `child-conversation`, `backup-read`, `folder-records`, `one-shot-sync`, `iroh-formats`, `helper-delivery`. X16 keeps the final timing measurement open. The one-worker comparison, optimized full gate, complete archives with the helper, packaged loopback transfer and benchmarks belong to the remaining waves. D06 still awaits the first hosted run.

### 2026-12-29 — Iteration 2 wave 2 integration

Accepted `child-conversation`, `backup-read`, `folder-records`, `one-shot-sync`, `iroh-formats` and `helper-delivery` after their independent reviews and the combined gate. `iroh-transfer` and `sync-evidence` are ready. `peer-cli` still owns command registration and `release-evidence` owns final packaging and timing. I143–I149 record the completed commands, timings and logs.

The resource inventory now checks the folder reference invocations independently and ensures the malformed-records CLI shard reserves only keychain access. The integrator preserved allocation errors in the one-shot lock reopen and receive path mapping, moved peer state cleanup inside the lock lifetime, checked the fourth rejected peer ID vector and resolved the process fixture root before forming expected helper paths. The quiet-host A4 comparison still needs the same-run KDF baseline. The loaded-host run established the memory result.

The earlier integration findings on folder-add global flags, replay vet coverage and stale iteration 1 rows were already resolved in the combined tree. The real Gitleaks command and its planted controls verified the two new narrowly scoped exceptions. On the reviewed frozen sources, both archive layouts passed independently and matched on all supported targets. The integrated source also passed offline release staging. D06 retains the hosted-mode rehearsal and first hosted run.

Supplemental strict Odin tests passed for the ITF and Raven IR libraries. An extra strict vet run of the pinned Raven advanced fixtures exited 1 on four unused identifiers in `vendor/raven/ir/adv_tests/repair_frontend_test.odin`. This suite is outside the migration gate and needs an upstream fixture fix before it can pass with these flags. See `.raven/tmp/integrate-wave2-OojMJW/ir-advanced.log`.

#### X03 and X04 regression results

The table follows the platform cleanup design. The named runtime cases passed in I144. The independent focused evidence and the symlink regression are recorded in I145.

| Row | Test or decision | Result |
|---|---|---|
| X03.1 | `password_change_reports_unsynced_commit`, `mutant_go_sync`, and the unsynced password-change replay control | Passed. Mutants rejected |
| X03.2 | T02:553 / `preflight_order` | Passed |
| X03.3 | `fd_size_limit_and_descriptor_range` | Passed |
| X03.4 | `dbus_get_matches_godbus_wire_and_wipes` (EXTERNAL), `bus_addresses_accept_unix_sockets_only` | Passed |
| X03.5 | `mac_store_exact_protocol_and_wiping` | Passed |
| X03.6 | Existing Go limit recorded in the design | Applies without a code path |
| X03.7 | `with_confirm_keeps_shared_read_ahead`, `line_reader_eof_and_read_ahead` | Passed |
| X03.8 | Orphan wrap item cannot open a vault without the token | Existing behavior retained |
| X03.9 | `dbus_set_and_dismissal_wipe_outbound_wire`, `dbus_dismissed_unlock_and_error_replies`, `dbus_delete_matches_godbus_wire` | Passed |
| X03.10 | Windows-only decision | Retired |
| X03.11 | `zoneinfo_matches_go`, `zoneinfo_rejects_truncated_tables_and_unknown_versions`, `zoneinfo_handles_defaults_and_three_footer_rules`, `zone_source_uses_the_environment_snapshot` | Passed |
| X03.12 | Windows-only decision | Retired |
| X03.13 | `TestInitRefusesCompetingInitializer`, `TestInitHoldsMutationLockThroughBootstrapPublication`, `TestInitRefusesArtifactInspectionFailure` | Passed |
| X03.14 | `TestExplosionRechecksAuthorizationAndMounts`, `TestReinitRechecksAuthorizationAndMounts`, `TestExplosionPreservesVaultWhileSessionPublicationIsLocked` | Passed |
| X03.15 | `refresh_cannot_publish_between_expired_token_and_wrap_key_removal`, `unlock_rejects_vault_replaced_before_session_publication` | Passed |
| X04 sorted exec | `TestSelectExecSecrets`, `exec_all_reports_first_invalid_key_in_order` | Passed |
| X04 invalid stored key | `export_and_hook_reject_invalid_stored_key_before_writing` | Passed |
| X04 failed output | `failed_output_write_is_an_error` | Passed |
| X04 prune | `prune_stat_and_lstat_table`, `prune_rejects_nul_and_filesystem_errors`, `prune_keeps_broken_and_looping_links` | Passed |
| X04 multiline scan | `TestImportMultilineScaling` | Passed |
| X04 public parser text | `runtime_import_export_test.odin`, `runtime_import_multiline_test.odin`, `TestGoImportVectors` and live `oracle_errors.py` | Passed |


### 2026-12-29 — Iteration 2 wave 3 integration

Accepted `iroh-transfer` and `sync-evidence` after their dedicated reviews and the combined Darwin arm64 gate. The package import and vet registrations were present, the planner and controller builds shared the same source tree, and each production replay mutation still matched once. The iroh model and replay registrations retain separate owners. The prior Gitleaks, global-flag folder-add, replay vet and iteration 1 tracking findings were already resolved in this checkout. I150–I153 record the completed commands and review logs.

F37 and X07 are verified. The controller portion of X20 passed the production replay and the reviewer ran it with real helpers on loopback. The outstanding X08.20, X08.21, X20 and X21 evidence uses the production CLI with two descriptors and two temporary vaults. `peer-cli` is ready for dispatch. `release-evidence` waits for it and retains the final archives, packaged transfer, hosted-mode rehearsal, benchmarks and final suite comparison. Hosted CI still requires an authorized push.

#### X07 and X08 regression results

The named tests ran in the combined gate (I151). The independent review built 26 private Go-behavior or defect variants covering all 20 requested rows. Each variant compiled and failed its named test (I153).

| Row | Regression | Result |
|---|---|---|
| X07 D3 | `TestPlannerSkipRuleLeavesConflictForNextPush` | Passed. Rejected former behavior |
| X07 D5 | `TestPlannerPullLocalWinsUpdatesOnlyRemoteRecord` | Passed. Rejected former behavior |
| X07.4 | `TestPlannerMapErrorsAndOfflineProviderUseFirstStoredKey` | Passed. Rejected unordered lookup |
| X07.5 | `TestPlannerRefusesStateMemberWithWrongIdentity` | Passed. Rejected acceptance of the wrong member |
| X07.6 | `TestPlannerRefusesRelativePathsAtAllThreeInputs` | Passed. Rejected relative-path acceptance |
| X07.7 | `TestPlannerDecodesCheckpointDiscriminantsAndDigestsFailClosed` | Passed. Rejected both variants |
| X07.9 | `TestPlannerLegacyStatusPreservesValidationPrefix`, `TestLegacyValidationPrefixInStatusAndReset` | Passed. Rejected both variants |
| X07.10 | `TestPlannerPoliciesRehashButExecutionValidationRejectsTampering` | Passed. Rejected both variants |
| X07.13 | `TestPlannerOnlineStatusUsesCurrentMapForStoredLogicalIdentity` | Passed. Rejected unmapped status |
| X07.14 | `TestPlannerRequiresValuePinForEveryRemoteWrite` | Passed. Rejected removal of the pin |
| X08 R1 | `TestInterruptedPushRefusesPullAndResumesPush` | Passed. Rejected both variants |
| X08 R7 | `TestPrunePersistsOnlyFirstRemovalWhenSecondFails` | Passed. Rejected saving only at the end |
| X08 R8 | `TestBootstrapEachReadHasOneRetryLayer` | Passed. Rejected nested retries |
| X08.4 | `TestPullReadsOnlyNewRecordInMixedPlan` | Passed. Rejected rereading every record |
| X08.8 | `TestPullCompleteFollowsLastDurableFileWrite` | Passed. Rejected early completion |
| X08.9 | `TestReconcileFillsMissingBaselineLocalPathFromConfiguredMap` | Passed. Rejected both variants |
| X08.12 | `TestResetAndPruneUseCanonicalIDOrder` | Passed. Rejected both variants |
| X08.13 | `TestPruneWritesVaultOnlyWhenRemovingEmptyScope` | Passed. Rejected redundant vault writes |
| X08.14 | `TestStatelessStorePullUsesConfiguredPathMapWithoutSavingConfig` | Passed. Rejected ignoring configured maps |
| X08.15 | `TestUnclearCreateRefusesExactAndDifferentSameName` | Passed. Rejected adopting alongside a foreign record |

| Row | Direct assertion | Result |
|---|---|---|
| X07 D1 | `TestBuildPushPlanDecisionTable`, `go_exhaustive_kernel_table` | Passed |
| X07 D2 | `TestBuildPullPlanDecisionTable`, `go_exhaustive_kernel_table` | Passed |
| X07 D4 | `go_exhaustive_kernel_table` asserts the baseline result when both sides are absent | Passed |
| X07.1 | `TestBuildSyncPlanV2SelectorFenceAndEmptyMutation` exercises both formats | Passed |
| X07.2 | D1–D5 above and the decision tables | Passed |
| X07.3 | `TestCapabilitiesForPlannedActionSeparatesDeleteFromValueMutation` | Passed |
| X07.8 | `TestSyncStateEntryV2UnknownFieldRoundTrip` | Passed |
| X07.12 | `resolved_remote_writes_pin_content_in_both_formats` | Passed |
| X07.15 | `mapped_pull_rejects_local_and_remote_aliases`, `TestMappedPullCannotOverwriteThroughAnAlternateIdentity` | Passed |
| X08 R2 | `mapped-push` four-role CLI scenario | Passed |
| X08 R3 | `TestBuildBootstrapPlanEnforcesEmptyTargetMergeAndExactConflicts` | Passed |
| X08 R4 | `TestLegacySyncEngineProjectMismatchWarningAndPartialPushPersistence`, `TestLegacySyncEngineMachineMismatchStateWarnsAndUsesNeverSyncedBaseline` | Passed |
| X08 R5 | `TestSyncMetadataUpgradeResumesEverySaveWithTwoEntries` | Passed |
| X08 R6 | `TestReconcileAmbiguousMutationsUsesExactRules` | Passed |
| X08 R9 | `TestSyncPruneOwnershipRevisionAndMalformedGates`, `TestSyncPruneDuplicateRecordsRequireEveryExactIDAndPreflightBeforeDelete` | Passed |
| X08.2 | `TestProviderWithoutRereadStoresBaselinesWithoutCheckpoint` | Passed |
| X08.3 | `TestExecuteSyncPlanV2PersistsBeforeMutationAndResumesCrashAfterAction`, `TestPushOfOneNewEntryWithThousandUnchangedUsesThreeListsAndThreeSaves` | Passed |
| X08.5 | `TestApplyPushPlanDeleteFailuresTrackExactAppliedPrefix`, `TestStatelessPeerPushNeverRepeatsAnUnclearSend`, `TestPullReportsOnlyDurableEffectsAtEveryVaultReplacementFailure` | Passed |
| X08.6 | `TestLegacySyncEnginePushPersistStateFailureReportsSummary` | Passed |
| X08.7 | `TestRunSyncMissingMachineIDFailsBeforePasswordOrProvider`, `TestRunSyncClassifiesEncryptedFileReadAndMetadataFailures` | Passed |
| X08.10 | `TestDropSettledRulesMatchesDocumentedRows` | Passed |
| X08.16 | `TestSamePlanRetriesOnlyLaterUnconfirmedCreates` | Passed |
| X08.17 | `TestPullReportsOnlyDurableEffectsAtEveryVaultReplacementFailure`, `TestExecuteSyncPlanV2PullDeletionsRemainAtomicInMemory` | Passed |
| X08.18 | `TestCompletedPushPruneProofRequiresSynchronization` | Passed |
| X08.19 | `TestPeerTransferRejectsDeletionInPreviewAndExecute` | Passed |

X08.1 summarizes R1–R9. X07.11 and X08.11 describe retired code. The production CLI cases for X08.20 and X08.21 passed in wave 4 (I156–I158).

### 2026-12-29 — Iteration 2 wave 4 integration

Accepted `peer-cli` after its dedicated review and the combined Darwin arm64 gate. The production table registers BWS and iroh in that order. The typed peer group and sync options use the registered handlers and option-presence checks. The integration audit found the provider import grants, helper dependencies, replay vet entries and keychain registrations in place. The existing fixes for the secret scan, folder-add flag handling and iteration 1 tracking passed their checks. The parser vectors and the Git index stayed unchanged.

The full live suite passed in 2072 s with six workers and one heavy slot. Both parser seeds, 25 four-role scenarios, normal and sanitizer tests, proofs, models, replay and two-vault loopback passed. With the oracle directory denied, the peer package passed in explicit vector mode and named the six omitted live comparisons. Default mode failed on the denied oracle as expected. I155–I159 record the commands, exit codes, tested tree and complete logs.

`release-evidence` is ready for dispatch with final documentation, the release and Homebrew artifact comparison, packaged Darwin arm64 transfer, benchmarks and a full oracle-denied CI rehearsal. The optimized gate and matched one-worker and six-worker comparison remain with final integration. D06 still needs the first hosted CI run after an authorized push.

### 2026-12-30 — Final release evidence

Accepted `release-evidence` after its dedicated review returned no findings and the combined tree passed its functional checks. The release and Homebrew stages matched both executables and notices on Darwin arm64, Linux amd64 and Linux arm64. Both Darwin arm64 layouts passed packaged transfer. The full local vector-mode rehearsal passed and printed 96 lines naming omitted live comparisons and their counts. Default mode failed on the denied oracle. D06 retains the first hosted run after an authorized push. I160–I162 record the review evidence.

I163 records the release measurements. The archive and CLI runs alternate Odin and Go and report minimum, median, p95 and peak RSS per case. One-minute load was 33.42 to 30.95 for archive, 57.66 to 60.60 for CLI, 37.19 to 47.47 for sync and 47.82 to 37.21 for iroh. The archive review measured large backup at 311.31 ms and 92.85 MB peak RSS versus 532.31 ms and 142.90 MB for Go. Large restore measured 539.90 ms and 161.46 MB versus 678.97 ms and 198.18 MB. Their same-run KDF-adjusted ratios were 0.578 and 0.901. Small restore was 0.963× after the same adjustment. The small-backup Go median was below the standalone KDF median, so its adjusted ratio is inconclusive. The ZipCrypto diagnostic exceeded 1.2× on its recorded Go baselines for decrypt (2.065×) and encrypt (1.523×).

The sync suite met the store-provider time and fixture-call targets. At 10,000 entries it exceeded the Go RSS ceiling for unchanged push (555,483,136 versus 506,822,656 bytes), unchanged pull (540,426,240 versus 489,177,088) and online status (340,164,608 versus 243,859,456). One-shot push commit missed 1.2× load plus plan at 10 entries (1.005 ms versus 0.115 ms) and 1,000 entries (10.369 ms versus 7.970 ms). It met the target at 10,000 entries (587.401 ms versus 523.054 ms).

The packaged iroh helper took a median 27.0 ms to ready (15.9–51.0 ms, 9,830,400 bytes peak process RSS). Release to completion took 9.3 ms for 14 bytes (0.7–50.6 ms, 71,319,552 bytes) and 1.075 s for 64 MiB (0.651–1.651 s, 662,683,648 bytes). All three met their time targets. The 1,000-entry push without password preflight took 0.744 s (0.657–1.040 s, 87,670,784 bytes). The 64 MiB transfer's peak RSS remains an audit investigation.

#### Combined verification

The integration checks passed on Darwin arm64, including the production build, strict compiler checks on three targets, package closure, safety and Gitleaks. The runner now uses the system `pgrep` to find descendant groups if Seatbelt denies `ps`. All 69 runner self-tests passed with the host's normal tools inside and outside the oracle-denial sandbox (I164, I165).

| Workers | Full suite (s) | Package phase (s) | One-minute load, package start to end | Package commands | Report |
|---|---:|---:|---|---:|---|
| 1 | 5,157.40 | 5,088.86 | 26.67 to 58.08 | 695 | `.raven/tmp/integrate-final.JS22LBsX/one.json` |
| 6 | 1,512.45 | 1,429.24 | 56.84 to 46.88 | 803 | `.raven/tmp/integrate-final.JS22LBsX/six.json` |
| 6, repeat | 1,964.54 | 1,897.95 | 44.49 to 43.70 | 790 | `.raven/tmp/integrate-final.JS22LBsX/six-repeat.json` |

Both comparisons exited 0. The three suites ran the same effective inventory (I166). A3 remains open. Both six-worker runs exceeded 900 seconds, the repeat was 29.9% slower than the first, and neither start load was within three points of the one-worker load.

Aggregate package-phase waits are summed across jobs. The one-worker totals were 1,720,500.00 s for dependencies, 873,763.78 s for admission slots and 0.004 s for locks. At six workers, dependencies accounted for 529,029.04 s, slots for 240,093.32 s, heavy work for 3,968.67 s, keychain for 257.58 s, disk images for 37.66 s, Veil for 0.50 s and locks for 0.002 s. The repeat recorded 680,550.31 s for dependencies, 312,397.56 s for slots, 6,105.67 s for heavy work, 319.73 s for keychain, 43.15 s for disk images, 172.91 s for Veil and 0.003 s for locks.

Slot occupancy was 98.4% and 97.1% in the six-worker runs. At the two-heavy-process limit, the measured heavy work alone occupied 2,649.91 and 3,693.17 worker-seconds. The serial keychain resource held for 843.58 and 1,069.72 s. The archive corpus, CLI sanitizer runs and session replay were among the longest checks. The [verification design](../../design-docs/specs/design-odin-verification.md#expected-result) orders the next sharding and reservation improvements.

The optimized gate, production smoke and supplemental Raven ITF and IR tests passed (I167). The full vector-mode rehearsal on the same tree passed with the ordinary tools and reported 96 named omission entries. Default mode failed with the oracle denied. D06 now awaits the first hosted run (I168).

#### Fresh release artifacts and measurements

The fresh release and Homebrew stage directories contain archives for Darwin arm64, Linux amd64 and Linux arm64. Every checksum, embedded architecture, linkage and formula check passed. The independently built `kinko` and `kinko-iroh` executables and notices matched on each target. Both packaged Darwin arm64 layouts passed their native version and helper checks, 16 transfer cases and 100 revocation rounds, with 25 sends released before revocation in each run (I169).

| Archive and CLI case | Odin median in ms (min–p95) | Go median in ms (min–p95) | Odin / Go peak RSS in bytes |
|---|---:|---:|---:|
| Vault one-KDF control | 274.288 (145.005–567.414) | 463.685 (256.743–724.035) | 70,926,336 / 76,595,200 |
| Backup, small | 260.013 (113.703–372.228) | 388.007 (282.540–606.193) | 70,926,336 / 76,677,120 |
| Restore, small | 231.784 (108.496–376.799) | 343.622 (180.685–536.764) | 70,893,568 / 76,709,888 |
| Backup, large | 391.571 (179.898–594.014) | 427.250 (324.252–558.615) | 92,848,128 / 143,032,320 |
| Restore, large | 1,028.473 (560.565–1,468.707) | 1,245.639 (560.639–1,979.658) | 161,464,320 / 203,571,200 |
| CLI version | 7.917 (4.420–15.694) | 9.906 (5.011–13.730) | 2,932,736 / 7,569,408 |
| CLI get help | 6.467 (3.965–9.986) | 9.015 (6.567–11.610) | 2,801,664 / 8,142,848 |

The archive run took 392.99 s at a one-minute load of 44.75 to 49.94. Both small cases and large backup had a nonpositive residual for at least one program after subtracting the same-run KDF control. Large restore had positive residuals of 754.185 ms for Odin and 781.954 ms for Go, a 0.964× ratio. The in-process ZipCrypto diagnostic took 33.534 ms to decrypt and 10.392 ms to encrypt at its recorded scale, above the static Go baselines of 14.187 ms and 4.703 ms. Its peak RSS was 140,525,568 bytes. Repeat the KDF-adjusted archive timing under comparable load for the inconclusive cases. The CLI run took 261.00 s at a one-minute load of 49.94 to 45.63 and met both median targets (I170).

| Packaged iroh case | Median in seconds (min–max) | Peak process RSS in bytes |
|---|---:|---:|
| Helper start to ready | 0.0184 (0.0133–0.0426) | 9,830,400 |
| Release to done, 14 bytes | 0.0018 (0.0006–0.0175) | 71,319,552 |
| Release to done, 64 MiB | 0.7278 (0.4075–1.6385) | 666,894,336 |
| 1,000-entry push without password preflight | 0.5456 (0.4284–0.9741) | 89,063,424 |

The packaged iroh run took 118.27 s at a one-minute load of 45.63 to 42.60. All three median time targets passed (I170).

#### Final sync benchmark

The preserved final run completed in 6,888.72 s with exit 0 and a peak RSS of 971,128,832 bytes across the command. It measured all 17 cases with one warmup and 20 samples per implementation or label. The one-minute load moved from 42.60 to 40.59 on a heavily loaded, swapping host. Absolute times cannot be compared with earlier runs. The interleaved Odin and Go samples give within-run time ratios (I171).

| Store-provider case | Odin median in ms (min–p95) | Go median in ms (min–p95) | Odin / Go time | Odin / Go peak RSS in bytes |
|---|---:|---:|---:|---:|
| Unchanged push, 10 | 165.447 (117.993–281.439) | 351.619 (256.642–436.455) | 0.471× | 71,942,144 / 81,297,408 |
| Unchanged push, 1,000 | 155.721 (123.979–412.080) | 5,487.163 (3,507.701–8,473.687) | 0.028× | 124,715,008 / 155,729,920 |
| Unchanged push, 10,000 | 2,623.089 (632.314–5,034.239) | 123,934.068 (87,929.344–141,082.373) | 0.021× | 556,269,568 / 490,323,968 |
| Unchanged pull, 10 | 209.181 (133.070–654.402) | 387.740 (247.786–1,007.147) | 0.539× | 71,794,688 / 81,035,264 |
| Unchanged pull, 1,000 | 883.519 (414.659–1,343.183) | 9,381.537 (8,388.474–11,677.822) | 0.094× | 123,486,208 / 154,943,488 |
| Unchanged pull, 10,000 | 2,069.521 (991.403–3,233.108) | 114,062.202 (105,874.975–124,594.550) | 0.018× | 541,261,824 / 479,543,296 |
| Online status, 10 | 243.093 (111.167–338.129) | 342.885 (193.044–529.116) | 0.709× | 71,516,160 / 78,790,656 |
| Online status, 1,000 | 226.281 (150.436–335.471) | 382.575 (243.141–623.246) | 0.591× | 105,005,056 / 146,391,040 |
| Online status, 10,000 | 984.147 (450.154–1,501.289) | 1,488.688 (1,028.740–1,985.064) | 0.661× | 340,197,376 / 237,764,608 |
| New pull, 10 | 269.234 (123.086–490.928) | 355.427 (224.381–489.418) | 0.757× | 71,827,456 / 79,822,848 |
| New pull, 1,000 | 5,201.599 (3,966.027–7,020.418) | 6,543.572 (5,080.427–7,553.565) | 0.795× | 114,425,856 / 146,898,944 |
| New push, 10 | 447.173 (262.897–559.689) | 625.626 (383.687–741.314) | 0.715× | 71,942,144 / 83,623,936 |
| New push, 100 | 1,826.567 (1,265.964–3,775.222) | 2,738.858 (2,248.257–3,645.559) | 0.667× | 75,988,992 / 144,211,968 |

All store-provider medians were at or below Go's. Odin made at most as many fixture calls in every case and matched the remote mutation counts. Store-provider config-write counts remain unmeasured by this benchmark. The three 10,000-entry unchanged push, unchanged pull and online status cases again exceeded Go's RSS, at 1.134×, 1.129× and 1.431×. Fake BWS startup measured 5.457 ms (3.730–9.670). The startup case reports time only.

| One-shot case | 10 entries, ms (min–p95) | 1,000 entries, ms (min–p95) | 10,000 entries, ms (min–p95) | Peak RSS per benchmark in bytes |
|---|---:|---:|---:|---:|
| Push preview | 1.097 (0.865–1.486) | 7.685 (5.480–18.165) | 85.199 (67.927–278.487) | 148,668,416 |
| Load plus plan control | 0.097 (0.072–0.213) | 5.697 (4.080–8.718) | 153.677 (52.938–218.363) | 179,650,560 shared with commit |
| Push commit | 1.039 (0.873–1.451) | 8.498 (5.594–12.483) | 130.544 (69.009–179.074) | 179,650,560 |
| Pull apply | 2.987 (2.579–3.885) | 18.909 (16.282–20.865) | 177.840 (159.675–342.873) | 159,137,792 |

Against the in-process load-plus-plan control, push commit missed the 1.2× target at 10 and 1,000 entries, at 10.743× and 1.492×. The measured medians exceeded their ceilings by 0.923 ms and 1.662 ms while holding the vault lock. The 10,000-entry ratio was 0.849×. Pull apply checked exactly one vault replacement on every sample.

Final integration reused the completed foreground logs. Modification times showed no newer runtime sources, benchmark inputs or packaging inputs that would invalidate the full suite, optimized gate, archives or sync measurements. The remaining edits update status and evidence. A3, A4 timing and the measured sync and iroh memory findings remain visible for audit. D06 requires the first hosted run after an authorized push.

### 2026-12-30 — Iteration 2 audit

**Decision** Keep the plan active. The working tree based on `79af785` passed the functional and release checks. A1, A2, A5 and A6 are closed. A3 and the timing part of A4 remain open. A7's original folder and model corrections passed, but D10 needs further documentation corrections. The first hosted CI run still requires an authorized push. Linux checks end at compilation and artifact inspection by decision.

#### Evidence and coverage

Before editing these two records, the audit matched the complete input digest `e10279c13485641382a1721900a0b5bd230e0e02224bc183e2db81e853827deb` to every phase of the upstream full and optimized reports. Both gates finished successfully on Darwin arm64. The audit reused those runs, checked their verdicts and compared the effective inventories with integration. I172–I179 give the commands and logs. The audit made no source changes.

- The baseline inventory at `main@0e4fdef` contains 70 production and 75 test files, 609 test declarations including setup, 150 subtest call sites and 143 JSON tag names. T08:44 uses a synthetic provider, T11:69 groups dispatch tests, and the two T31 checks use repository policy. The migration retains the short alias `-y`. G23, G27 and G43 now name the implementation paths. No Go source or tooling remains.
- The matrix and compiled parser agree on all 61 paths and flag sets. Production help matched all 56 Go paths and both completion protocols matched 336 pairs after the documented extensions. Both binaries agreed on the streams and exits for all 16 folder-record probes. The live suite completed 25 scenarios in four roles and both parser seeds.
- All 11 Veil results explored states. Expected violations yielded 104 counterexamples. The 11 Lean registrations have production callers and 63 rejected mutants. All 11 replay adapters reached their required coverage and rejected 55 production mutants. In particular, the peer model checks authorization, single use and refusals. Production replay exercises commit and the second authorization check. The proofs concern the extracted decisions. Real pipe, transport and filesystem behaviour requires the separate integration cases.
- CR-01 through CR-12 passed on private copies and failed by assertion with their respective regressions restored. The independent release and Homebrew programs and notices matched for all three targets. The staged whitespace check reported 12 blank lines with indentation in the two generated Quint extracts. The extraction checks require the generated bytes. Hand-written files passed.

#### Fresh release comparisons

The audit ran `scripts/bench.py` through a temporary driver using the release candidate and pinned Go binary. One warmup preceded 40 startup samples, 20 archive and KDF samples and nine samples for each remaining case, alternating Go and Odin. One-minute load moved from 34.74 to 38.41. The CLI measured 5,002,944 bytes against 6,376,562 for Go. The packaged optional helper adds 3,719,384 bytes. Sync preview used a fake provider and a new pull with `--dry-run`.

| Case | Odin ms (min–p95) | Go ms (min–p95) | Median ratio | Peak RSS bytes, Odin / Go |
|---|---:|---:|---:|---:|
| `cli-version` | 7.930 (4.550–24.256) | 9.739 (5.835–34.384) | 0.814× | 2,932,736 / 7,405,568 |
| `cli-get-help` | 6.546 (4.194–10.957) | 10.034 (6.423–16.608) | 0.652× | 2,801,664 / 8,126,464 |
| `get-10-keys` | 29.679 (26.213–340.805) | 31.564 (25.690–335.778) | 0.940× | 3,620,864 / 8,830,976 |
| `show-10-keys` | 29.588 (25.185–37.562) | 34.484 (28.223–42.066) | 0.858× | 3,571,712 / 8,585,216 |
| `export-10-keys` | 29.119 (23.984–36.395) | 31.596 (25.566–135.397) | 0.922× | 3,555,328 / 8,667,136 |
| `set-10-keys` | 32.526 (27.278–56.482) | 48.864 (36.974–114.858) | 0.666× | 3,719,168 / 8,732,672 |
| `get-10000-keys` | 26.972 (23.198–46.218) | 31.776 (27.959–51.189) | 0.849× | 8,912,896 / 13,369,344 |
| `show-10000-keys` | 38.080 (28.064–73.594) | 44.688 (30.922–83.699) | 0.852× | 8,536,064 / 13,205,504 |
| `export-10000-keys` | 34.653 (29.401–53.917) | 49.284 (37.594–64.156) | 0.703× | 9,027,584 / 13,303,808 |
| `set-10000-keys` | 43.872 (32.941–95.930) | 47.165 (38.242–54.447) | 0.930× | 10,567,680 / 16,171,008 |
| `import-10000-lines` | 48.905 (33.353–80.531) | 50.270 (38.595–78.261) | 0.973× | 12,615,680 / 16,777,216 |
| `archive-backup-small` | 177.384 (106.823–325.655) | 290.600 (156.903–545.295) | 0.610× | 70,909,952 / 76,693,504 |
| `archive-restore-small` | 178.975 (95.908–242.731) | 275.488 (175.974–409.134) | 0.650× | 70,893,568 / 76,578,816 |
| `archive-backup-large` | 365.521 (219.500–645.466) | 541.880 (340.451–653.869) | 0.675× | 92,831,744 / 142,950,400 |
| `archive-restore-large` | 715.212 (326.391–1171.037) | 748.740 (426.805–1195.231) | 0.955× | 161,464,320 / 198,524,928 |
| `vault-one-kdf` | 142.058 (108.176–261.890) | 275.683 (177.001–473.418) | 0.515× | 70,893,568 / 76,611,584 |
| `import-10-lines` | 33.968 (25.094–42.419) | 36.111 (28.691–50.774) | 0.941× | 3,801,088 / 8,798,208 |
| `unlock-10` | 175.463 (146.538–304.326) | 292.966 (224.373–363.807) | 0.599× | 71,106,560 / 76,906,496 |
| `sync-preview-10` | 130.549 (117.636–236.248) | 242.013 (190.944–331.632) | 0.539× | 71,270,400 / 77,742,080 |
| `unlock-10000` | 161.817 (153.565–195.935) | 252.317 (236.301–301.721) | 0.641× | 71,106,560 / 76,840,960 |
| `sync-preview-10000` | 789.460 (346.412–1222.398) | 861.101 (612.752–1363.841) | 0.917× | 148,422,656 / 164,986,880 |

All 21 end-to-end medians and RSS peaks were below Go's in this run. KDF subtraction is unstable. The control itself backs up a small vault. Replacing the measurement with a single ratio would hide the variance.

- Small backup residuals were 35.326 ms versus 14.916 ms. Small restore gave 36.916 ms versus −0.196 ms. Of 10,000 paired bootstrap resamples with seed 42 and independently resampled control pairs, 4,005 and 5,513 respectively yielded at least one nonpositive residual.
- Large backup gave 223.462 ms versus 266.197 ms (0.839×). Large restore gave 573.154 ms versus 473.057 ms (1.212×). The middle 95% of resampled ratios spanned 0.506–1.667 and 0.856–1.568 respectively. The 2.16× restore result did not recur. The data do not establish a regression or a pass against the 1.2× limit. The older ZipCrypto baselines lack a concurrent Go sample.

#### Follow-up and acceptance criteria

- [ ] **A3, mid performance, X16.** In `scripts/check_run.py` and the suite registrations, keep two heavy places available to six workers. Wave 2 used two and filled 99.45% of worker time. Wave 4 used one, busy for 2,013.14 of 2,013.32 s, and occupied only 61.57% of worker time. New jobs consumed 302.77 of the additional 2,432.76 worker-seconds (12.4%). Jobs with shared labels grew by 2,129.99 worker-seconds as starting load rose from 38.13 to 54.96. Changes within those jobs and contention cannot be separated from load by these reports. With two heavy places the reviewed package phase occupied 98.58% of workers. Its 2,954.60 heavy seconds alone require at least 1,477.30 s and serialized keychain work took 991.11 s. Split the independent archive exchange corpus, balance individual session traces and restrict heavy reservations to the phases that require them. Reuse deterministic builds and immutable fixture setup where isolation permits. Reduce repeated setup in the two CLI sanitizer runs while retaining both modes, all oracle calls, KDF settings, traces and flushes. Compare complete one- and six-worker inventories again and require at most 900 s.
- [ ] **A4, mid verification, X19.** In `scripts/bench.py` and `tests/bench/archive.json`, interleave the control with each archive workload, retain paired samples and report residual uncertainty. Repeat all four comparisons. Validate the static per-MiB comparison against comparable baseline conditions or measure the size-dependent portion using the two live binaries. Preserve the existing memory and byte-compatibility checks.
- [ ] **A8, mid performance, X23.** I171 measured unchanged push, pull and online status at 1.134×, 1.129× and 1.431× Go's peak memory for 10,000 entries. In separate diagnostic runs the command arena used 246,825,175, 245,557,395 and 210,497,086 bytes respectively. In each, opening the stored JSON cost about 66.38 MB, typed decoding another 34,737,712 and note parsing 18,432,003 within the planner. Argon2id also requests 64 MiB from this arena. The figures describe retained allocations and overlap with peak RSS. In `src/bws/format/state_v2.odin` separate temporary parsing from retained state and preserve unknown fields. In `format.odin` and `note.odin` free per-record scratch after promoting retained strings and errors. Release password scratch after verification instead of keeping it until `src/cli/dispatch.odin` returns. Retest all three cases against Go with identical provider calls, checkpoint publications, state bytes and cleanup.
- [ ] **A9, mid performance, X24.** The 64 MiB release probe measured 428,998,656 bytes for masked get, 496,467,968 for send preview, 654,262,272 for the sender and 138,510,336 for the receiver. In a separate diagnostic build peak RSS had reached 635,387,904 bytes at the second vault read and 636,338,176 after payload encoding. The transfer uses one encoded buffer and one receive buffer in separate processes. The sender releases the first snapshot before waiting. Keep the required second locked read. In `src/storage/tree.odin`, avoid dynamic growth plus cloning for sized vault reads. In `src/vault/crypto.odin`, borrow plain ASCII envelope strings while the source lives. In `src/session/verify.odin`, use reclaimable, wiped derivation scratch. The command arena already holds 67,128,588 bytes immediately after password derivation. Verify lower peaks separately at 8, 32 and 64 MiB and retain revocation, changed-plan, wiping and error tests.
- [ ] **A10, low verification, X23.** The store-provider rows in `tests/bench/sync-run.json` count provider calls and remote changes but omit config publications required by `design-odin-sync-run.md:1730`. In a disposable copy, successful renames of config.v1.bin after setup counted one per unchanged push, unchanged pull and new pull, zero for online status and 12 and 102 for pushes creating 10 and 100 entries. The Go source predicts one, zero and 13 or 103 respectively. In `main:internal/kinko/sync_executor_v2.go:84–134` a fresh remote mutation plan saves before execution, after each action and at completion. `sync_direction_v2_run.go:185` saves final state again. The Go counts come from source inspection. Add an automated write-count check for the same fixtures, including a control that repeats a save and must fail. Keep the release timing path free of diagnostic output.
- [ ] **A11, low quality, D10.** Correct `design-docs/specs/design-odin-session-admin.md:854–855` on native Linux and completed keychain scenarios, `design-odin-verification.md:555` on Linux CI running only vet, `design-odin-secrets-shell.md:684` on D03 recording native runs, and `design-odin-migration.md:7` on closure of A3 and A4. Check those statements against the workflow and I166–I179.

**One-shot commit** At 10 and 1,000 entries I171 measured 1.039 and 8.498 ms against 0.097 and 5.697 ms for load plus plan. The additional 0.942 and 2.801 ms are unlikely to be noticeable in a command. At 10,000 entries the ratio fell to 0.849×. The control in `tests/bench/sync-run/main.odin` omits the durable lock, access revalidation and mutation reconstruction required by `src/sync/run/batch_send.odin`. Keep these checks. The two small ratios still miss the stated target. Measure the fixed lock cost separately before attributing the difference to planning.
