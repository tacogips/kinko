# Go to Odin migration implementation plan

**Status** Completed. All 42 packages passed review. The [final audit](#2026-12-30--iteration-4-audit) closed A12–A15. D06 awaits the first hosted run after the user's push.

**Created** 2026-12-27

**Last updated** 2026-12-30

**Design reference** [Storage layout](../../design-docs/specs/architecture.md#storage-layout), [session model](../../design-docs/specs/architecture.md#lockunlock-session-model), [CLI metadata](../../design-docs/specs/command.md#cli-metadata-source-of-truth) and [security regressions](../../design-docs/specs/design-security-review-2026-11.md#verified-findings). Contract between all areas: [migration contract](../../design-docs/specs/design-odin-migration.md).

**Tracking** [Parity matrix](odin-migration-parity.md), [package manifest](odin-migration-packages.json) and [workflow constraints](../../.riela/workflows/kinko-odin-migration/CONSTRAINTS.md).

## Baseline and decisions

Port the behaviour of `main` at `0e4fdef808ce58b7e00465ebe05493baca3dd712`, version 0.1.11. Read files with `git show main:PATH`. Reconcile tests, README and specifications against the actual public dispatch and read-only Go oracle. Record differences with reasons and evidence in the design and matrix. The original audit history starts at `0676650` with the Odin scaffold and no working kinko. Keep Go source, tests and tooling out of this checkout.

The inventory covers 70 production files, 75 test files, 608 tests, one TestMain fixture and 150 subtest call sites. Paths below are proposed boundaries. The design owns exact signatures, lifetimes, platform choices and probes. Update targets when names change. Carry each existing test's assertions, tables, fixtures and platform conditions forward, including private-helper behaviour that can share one Odin implementation. Do not reintroduce duplicate parsers or a public legacy sync route.

## Iteration 4 scope

Close only A12–A15 from the [audit](#audit-findings) at `44f2ab22c74612dc75d67da54b7e83906d50ec8b`. The [closing-round rule](../../.riela/workflows/kinko-odin-migration/CONSTRAINTS.md#round-4-is-a-small-closing-round) supersedes the earlier check schedules. Extend the two existing designs briefly in parallel. Keep the verified Go mappings, Odin interfaces, proofs and models unchanged.

| Area | Partial rows | Findings | Regression references at `main` | Deliverables | Status |
|---|---|---|---|---|---|
| [verification](../../design-docs/specs/design-odin-verification.md) | D10 | A12, A14, A15 | T31 `internal/kinko/repository_policy_test.go`. No Go production file | Record selection and link tests, timing note, three file endings | Accepted (I211, I213) |
| [cli-delivery](../../design-docs/specs/design-odin-cli-delivery.md) | D08, D09, D06 (external) | A13 | G01 `cmd/kinko/main.go`, G02 `internal/build/build.go`, T01 `internal/build/build_test.go` | Reproducible release and Homebrew archives, binary path checks | Accepted (I211, I212) |

A15 is test maintenance without a new parity row. Each [package](#work-packages-of-iteration-4) needs an independent `impl-review`. Integration coordinates shared links and the final record layout. Audit owns the permanent move of the plan, matrix and manifest, index and phase updates, and local commit.

### Work packages of iteration 4

One package for each area, in one parallel wave. They write different files and wait for nothing. The [manifest](odin-migration-packages.json) has briefs, write paths and checks. The [contract](../../design-docs/specs/design-odin-migration.md#work-packages-of-iteration-4) has the order of integration and what decides each row.

| Level | Package | Waits for | Content | Rows and findings | Status |
|---|---|---|---|---|---|
| 1 | `record-closure` | – | Records in `active` or `completed`, check of the links to them, timing note, three file endings | D10, A12, A14, A15 | accepted |
| 1 | `reproducible-archives` | – | Stable source names in release programs, check for private paths, comparison of two source roots | D08, D09, A13 | accepted |

No package works on D06. It keeps `final-evidence` as the package of its local part.

### Iteration 4 acceptance checks

- [x] **A12 · mid · D10.** The policy resolves all three migration records as one set and rejects missing, mixed and duplicate layouts. Fixtures verify the same facts and claim checks in both layouts, along with links from the index, designs and user QA. Policy and the complete suite passed in the checkout with the records in `completed` (I211, I213).
- [x] **A13 · mid · D08 and D09.** I206 found 184 local references on Darwin and 186 per Linux target. The builder stages sources and maps the checkout and toolchain to stable names while preserving file, line and column. Archive inspection rejects private paths in both executables. The planted path and changed archive controls failed as expected (I211).
- [x] **Release evidence for A13.** All six archive pairs, the manifest, the sidecars and the formula matched byte for byte across roots. Both roots passed `--check-release`, `--check-homebrew`, formula syntax and `--compare`. The archive checks ran Darwin arm64 version and helper greeting and verified Linux amd64 and arm64 architecture and static linkage (I212).
- [x] **A14 · low · D10.** The [timing note](../../design-docs/user-qa/pending-optimized-live-gate.md) records 564.15, 560.11 and 484.03 s against the 900 s target. It labels the 76–161 s savings as a projection from a busy-host simulation. The user's choice stays pending and the live gate uses `-o:none` (I194, I204, I211).
- [x] **A15 · low.** Removed one surplus trailing newline each from `tests/parity/foundation/json_outline_test.odin`, `tests/parity/sync-plan/state_memory_test.odin` and `tests/parity/sync-plan/test_memory_mutants.py`. Each shows zero insertions and one deletion against `44f2ab2`. `git diff --check ae1971b` passed (I211).
- [x] **Integration.** One complete six-worker suite with two heavy slots passed in the checkout with the three records in `completed`. [The move](../../design-docs/specs/design-odin-verification.md#the-move) back to `active` restored the 38 files in its scope byte for byte. The final audit moved the three records permanently and checked the links (I213–I215).

**Deferred work.** D06 alone awaits the user's push for the first hosted workflow, helper build and cold and restored cache evidence. Keep it explicitly unverified and nonblocking. No local finding is deferred. No compiler policy change, push, installation, publication or `dist/` edits.

## Iteration 3 scope

Resolve all six findings of the [iteration 2 audit](#follow-up-and-acceptance-criteria) on `migration/odin` at `ae1971b032a02120376181246d409add31e3bab1`. Four are mid and two low. None are high. A3 and A4 timing carry forward. A4 memory, A1, A2 and A5–A7 retain their prior evidence. A11 covers the newly identified inaccurate claims. Preserve the functional port and its public, storage and provider contracts. No feature additions.

### Parallel design assignments

Start all five designs together. Each designer extends only the linked document. The table assigns the six audited partial rows and the [operator's additional one-shot timing obligation](../../.riela/workflows/kinko-odin-migration/CONSTRAINTS.md#open-after-the-audit-of-iteration-2-2026-12-30) X25 exactly once. G and T IDs reference the [Go files](odin-migration-parity.md#go-file-inventory) and [test suites](odin-migration-parity.md#test-file-inventory) at `main` for regression coverage. Their verified status stays unchanged.

| Area | Open rows | Findings | Go references | Deliverable and tests | Status |
|---|---|---|---|---|---|
| [verification](../../design-docs/specs/design-odin-verification.md) | X16 | A3 | No Go runner. T31 policy baseline | Phase scheduling, archive and replay sharding, inventory and timing controls in `tests/test_package_checks.py` | Designed |
| [folder-archive](../../design-docs/specs/design-odin-folder-archive.md) | X19 | A4 | G04 G36–G38, T03 T32–T36 | Paired backup, restore and control measurements, archive cost by size and benchmark self-tests | Designed |
| [sync-run](../../design-docs/specs/design-odin-sync-run.md) | X23 X25 | A8 A10 and operator timing | G06–G08 G46 G49 G51 G67–G69, T05–T09 T47 T53 T55 T57–T58 T72–T73 | BWS allocation lifetimes, publication checks, fixed commit cost, BWS and sync parity suites | Designed |
| [sync-iroh](../../design-docs/specs/design-odin-sync-iroh.md) | X24 | A9 | G29 G43 G70, T28 T43 T74–T75. No Go peer | Vault reads, envelope lifetime, shared password scratch, session and vault regressions, packaged loopback RSS by role | Designed |
| [cli-delivery](../../design-docs/specs/design-odin-cli-delivery.md) | D06 D10 | A11 | G01 G14, T11–T12 T41. No Go CI equivalent required | Platform and scenario evidence, documentation consistency tests and CI rehearsal | Designed, hosted run external |

### Iteration 3 acceptance checks

- [x] **A3 · mid · X16.** The reviewed six-worker run took 1,636.43 s. At two heavy slots, 2,954.60 heavy seconds and 991.11 serialized keychain seconds each independently exceed the available budget (I166, I174). In `scripts/check_run.py`, `scripts/package_checks.py` and registrations, reserve heavy and keychain resources only during phases that use them. Keep at most two heavy processes and one real keychain user. Reduce actual work too. Reuse identical builds once per input, target and mode, and immutable fixture preparation across isolated copies. Retain both CLI sanitizers and all live calls, KDF costs, durable writes and cleanup. Shard independent `tests/parity/archive/test_exchange.py` cases by stable ID and balance `replay/session_admin` one trace at a time (12 seeded plus one fixed). Preserve mutant divergence and coverage union. Fail tests for dropped or duplicate cases, mismatched reuse, resource overlap and failed or interrupted children.
- [x] **X16 timing.** Follow the [acceptance measurement](../../design-docs/specs/design-odin-verification.md#acceptance-measurement) on one final Darwin arm64 tree with equivalent warm caches and fresh reports. Run foreground `mise run -j 1 test` with `KINKO_CHECK_JOBS=1`, then 6, then repeat 6. Require successful exits and `python -B scripts/package_checks.py compare ONE SIX` for each pair. Compare actual checks including all additions, trace digests, coverage, witnesses, mutants and oracle counts across shards. Report load before and after, waits separately from execution and build reuse. Compare worker-seconds, serialized time and full wall time against I166 and I174, separating new checks from existing work under load and swap. Match starting one-minute loads within 3, explain variation above 10% and require **at most 900 s** for the whole six-worker suite. A successful inventory comparison alone cannot close A3.
- [x] **A4 · mid · X19.** Update `scripts/bench.py` and `tests/bench/archive.json` to interleave a validated one-derivation control with each live Go/Odin workload. The existing `vault-one-kdf` includes small-backup work. Quantify that overhead and avoid subtracting it as pure derivation time. Pair each implementation with its own control within the same block. Retain ordered samples and resample whole paired blocks for 95% intervals. Report raw timings, adjusted costs, nonpositive residual frequency and spread. Test pairing, missing controls, unstable denominators and a known slowdown. Repeat small and 2,000 × 8 KiB backup and restore. Measure the incremental cost by size with both binaries. Keep the 64 MiB ZipCrypto microbenchmark and label historical constants separately from live evidence. The adjusted 1.212× large restore (interval 0.856–1.568) remains unresolved. Require credible adjusted time at most 1.2× Go and peak RSS at most Go for each case. Repeat inconclusive cases by name. Retain exact-limit, growth, failure, wipe, durable restore and two-way archive tests.
- [x] **A8 · mid · X23.** In `src/bws/format/{state_v2,note,format}.odin`, separate temporary JSON and typed decode allocations. Retain only the state, original bytes, unknown fields and diagnostics required by callers. Promote surviving identities and errors before wiping per-note scratch. Test escaped input, both formats, malformed records, allocation failures, lifetime after scratch release and state round trips. Consume the shared verification cleanup from A9. Repeat the 10,000-entry unchanged push, unchanged pull and online status cases (I171 peaks of 1.134×, 1.129× and 1.431× Go). Require lower peak RSS than Go, no slower median, unchanged provider calls, mutation and publication counts, deterministic bytes and checkpoint recovery. Check all 13 store cases and fake startup.
- [x] **A9 · mid · X24.** Use checked open-handle sizes and `file_read_sized` for eligible regular vault envelopes in `src/storage/tree.odin` and vault callers. Preserve other read semantics, identity, symlink and size checks, short/grown reads and injected read/close failures. Use `gostd.json_parse_borrowed` for eligible envelope text in `src/vault/crypto.odin` only while source and document live. Test escaped and malformed fields and owned errors. In `src/session/verify.odin` give derivation a reclaimable backing outside the command arena, wipe and release it immediately on all outcomes. Check allocation failures, wrong passwords, authenticated bytes and Go interchange. Preserve both reads, the second under lock, access, revocation and plan revalidation through first content in `src/sync/run/batch_send.odin`. Compare matched packaged builds before and after at 8, 32 and 64 MiB with two private vaults, loopback only, discovery and public relays off. Report sender and receiver peaks separately and require a lower sender peak without shifting the cost to the receiver (I178 at 64 MiB, 654,262,272 and 138,510,336 bytes). Retain the existing time limits, refusal, single use, drift, disconnect, cleanup, production replay and mutants.
- [x] **A10 · low · X23.** The untimed publication check covers all 13 store fixtures. It counts successful config publications after setup and reports Go's source-derived ceiling (G51 lines 84–134 and G49 line 185). Both groups passed in the combined live suite and in the reviewed vector-mode run. Every duplicate-save control was rejected, including the new pushes whose duplicate count equals Go's. The refused rename exited 13 with zero publications (I190, I191). The final release measurements also passed (I200).
- [x] **X25 · operator · one-shot push commit.** I171 measured 10.743× and 1.492× load plus plan at 10 and 1,000 entries, exceeding the 1.2× ceilings by 0.923 and 1.662 ms. In `tests/bench/sync-run/main.odin` measure fixed durable lock cost separately from load plus plan, access revalidation and mutation reconstruction. Repeat 10, 1,000 and 10,000 entries. Report absolute lock-held time, deltas, spread and original ratios. Remove avoidable work and meet 1.2×, or justify a replacement small-input bound from measured unavoidable cost and user-visible delay. Record and enforce any replacement in the design, benchmark and matrix, preserving the original comparison and the large-input gate. Keep both reads, durable locking and all authorization checks. There is no Go one-shot baseline.
- [x] **A11 · low · D10.** The designs record completed Darwin keychain and cross-binary scenarios, the Linux vet-only job, the D03 platform evidence and the open timing findings. The documentation policy rejects the old wording and passed on the integrated records (I182, I185).

### Shared interfaces and implementation waves

These existing declarations were the starting point. The [contract](../../design-docs/specs/design-odin-migration.md) now has the exact shared types, allocation and failure ownership, the area designs the benchmark format and shard IDs, and the [package table](#work-packages-of-iteration-3) the order. Where this section differs, they win.

```odin
// src/storage
Read_End :: enum u8 { Exact, Short, Grown }
file_read_sized :: proc(sys: ^System, file: ^File, size: int, allocator: mem.Allocator) -> (data: []byte, end: Read_End, err: Error)
// src/gostd
json_parse_borrowed :: proc(doc: ^Json_Document, input: []byte, allocator: mem.Allocator, prefix := false) -> Json_Error
// src/session
verify_password :: proc(env: ^Env, dir, password: string, dek: ^vault.Dek) -> (result: Password_Result, err: fault.Error)
// src/bws/format
open_state :: proc(text: string, a: mem.Allocator) -> (model.Stored, fault.Error)
read_state :: proc(s: ^model.Stored, c: ^model.Context, a: mem.Allocator) -> (model.State, fault.Error)
```

1. **Contract.** Retain the 32 accepted manifest entries. Add pending packages with disjoint write paths and one closing package per finding and row. Preserve public callers. Assign one writer for each shared file. The verification designer applies the Linux job correction in its own document. The serial contract applies A11 edits elsewhere using the cli-delivery checklist, including the contract overview. Reconcile the BWS, vault and session designs with agreed lifetime rules.
2. **Independent work.** Start runner and shard changes, archive measurements, BWS parsing, sync diagnostics, vault and session memory work, and documentation checks concurrently where paths permit. Verification owns scheduling and exchange sharding. Folder-archive owns the common benchmark driver and takes sync-run schema requests. Sync-run owns sync fixtures and counters. Sync-iroh supplies shared verification scratch cleanup to both flows and owns the role probes. Cli-delivery owns documentation tests. Pass shared registration changes through one writer. Keep each domain's Lean, Quint, production replay, coverage and mutant work with its implementation.
3. **Dependent evidence.** After shared changes land, combine BWS and session work for X23 and vault and peer work for X24 and X25. Validate the benchmark driver with both fixture sets. Run package checks on isolated roots. Require dedicated `impl-review` for each new package before acceptance. Serial integration starts long gates early within the six-hour step budget. Preserve complete logs under `.raven/tmp`. Run the long sync benchmark last when inputs change, including the planned changes to parsing, verification and benchmark fixtures. Reuse only complete matching evidence. Recheck all CR-01–CR-12 controls and their failing variants at audit.

### Work packages of iteration 3

The [manifest](odin-migration-packages.json) is the source for dispatch: briefs, write paths and checks. The [contract](../../design-docs/specs/design-odin-migration.md#work-packages-of-iteration-3) has the order with its reasons, the rules for working side by side and what decides each row. Each open row and finding belongs to exactly one package; "part of" marks a contribution that another package or integration completes.

| Level | Package | Waits for | Content | Rows and findings | Status |
|---|---|---|---|---|---|
| 1 | `check-runner-3` | – | Less repeated work, shorter heavy phases, shards of the archive exchange and of `replay/session_admin`, CPU time and footprint in `tests/oracle.py` | X16, A3 | accepted |
| 1 | `vault-memory` | – | Sized envelope read, borrowed envelope text, scratch arena of the password check | A9, part of X23 X24 X25 | accepted |
| 1 | `state-memory` | – | `json_outline`, BWS state decoded entry by entry | A8, part of X23 | accepted |
| 1 | `delivery-evidence` | – | Check of status statements, rehearsal of the hosted run, omission inventory, split wiring test | D10, A11, part of D06 | accepted |
| 2 | `archive-timing` | check-runner-3, vault-memory | Paired groups and verdicts in `scripts/bench.py`, archive cases, stricter commit sweep | A4, part of X19 | accepted |
| 2 | `peer-memory` | check-runner-3, vault-memory | Order of the two reads in a real push, memory by role of two archives | part of X24 and A9 | accepted |
| 3 | `sync-evidence-3` | archive-timing, state-memory | No second hash in a one-shot push, publication counts, bounds of the store and one-shot cases | A10, part of X23 X25 | accepted |
| 4 | `final-evidence` | all other new packages | User documents, final archives and packaged transfer, complete rehearsal, all measurements except the suite time | X19 X23 X24 X25, D06 with its hosted part external | accepted |

- All packages are dispatched together, and each starts when those it waits for have passed their own review. `integrate` follows after all of them.
- `final-evidence` runs alone and decides X19, X23, X24 and X25. Measurements of the other packages are trials. A finding with code in one package and a measurement in another keeps its box empty until the measurement has passed.
- Integration decides X16 with the three complete suites. If it changes `src`, `helper` or `scripts`, it repeats the archives and the measurements that the change can touch.
- No package can finish the hosted part of D06.

### Combined acceptance and deferrals

Apply the [common gates](#common-gates-and-evidence). Preserve I166 and I174 coverage plus all new checks. The baseline includes 442 effective package checks, 53 test variants, 11 Lean kernels with 63 rejected mutants, 11 nonempty Veil results, 104 expected violations, 11 production replays with 55 rejected mutants, 25 four-role scenarios and both parser seeds (2,897 and 2,888 comparisons). Retain normal, sanitizer and optimized gates. For release comparisons use one warmup and 20 interleaved samples per case, matched fixtures, fake BWS and the immutable oracle. Record load, median, spread, peak RSS and paired results. Run on the busy host without waiting for quiet or stopping other work. Keep inconclusive results open and repeat the affected cases. Record exact tree, commands, terminal exits and complete sanitized logs in the matrix.

**Only external deferral — D06.** Repeat the local oracle-denied vector rehearsal with every omitted comparison named and counted, and prove default mode still fails without the oracle. After an authorized push, record the first hosted workflow result, helper build and cold and restored cache evidence. Local rehearsal cannot close D06. No local finding is deferred. Run only Darwin arm64. Linux amd64 and arm64 retain compiler and artifact verification only. Intel Mac and Windows are closed by decision. No pushes, installation, publication or changes to `dist/`.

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

- [ ] **Delivery.** Preserve version injection and dev fallback, CI triggers, timeouts, pinned actions, secret scanning and check strength. Check `scripts/dev-e2e.sh`, both Homebrew scripts, packaging, release workflow, task shortcuts, README, current specs and agent instructions/skills. Verify offline archive contents, version, checksums and formula rendering for the three supported release and Homebrew targets. Run isolated smoke checks on Darwin arm64 only. Leave `dist/` untouched. No release, installation, push, tag or git configuration changes.

## Common gates and evidence

1. Use the AGENTS Raven placement checks before output or HOME changes. Capture output paths first. Set TMPDIR to the quoted physical path of `.raven/tmp` in every check shell. Keep generated files under `.raven` and disposable foreground binaries in `raven builds run`. Retain durable evidence outside the disposable run directory. Keep minimized regression traces under tests.
2. Never touch live data, backups, configs or their keychain accounts. Never invoke installed kinko, including through mise enter/leave hooks. Disable hook activation for checks. Use absolute candidate and `~/.builds/kinko-oracle/kinko-go` paths captured before HOME isolation. Every process gets both `--kinko-dir` and `--config` plus matching `KINKO_DATA_DIR` and `KINKO_CONFIG` under a fresh private temporary root per scenario. Keep the real HOME for every process that can reach the keychain, because macOS otherwise opens a blocking dialog on the user's screen (see the workflow constraints). A private HOME is allowed only with the in-memory store or for commands that never reach the keychain. Use synthetic inputs, clean child environments, fake stores by default and cleanup limited to scenario-owned resources. Never inspect host secret values. Never change keychains or open dialogs. On macOS keep the real HOME for keychain-capable commands and /usr/bin/security. Use `KINKO_ORACLE_NO_KEYCHAIN=1` only for commands proven unable to reach the keychain.
3. At integration run `mise run build`, `mise run lint`, `ODIN_CHECK_RELEASE=1 mise run verify:safety`, `mise run verify:packages`, `mise run verify:safety` and `mise run test`, integrating the relevant Odin unit, negative, differential, proof, model, replay and mutant checks. Compile checks/tests with `-o:none` and tests with `-vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`. Keep all prior supported coverage, including the 25 four-role scenarios, both parser seeds, 15 development scenarios plus F30, `gitleaks dir --redact .` and planted-value controls. Use `-o:speed` only for benchmarks, shipped binaries and the `ODIN_CHECK_RELEASE=1` release check.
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

### 2026-12-30 — Iteration 3 planning

Reconciled `ae1971b` and the six audit findings with the operator's timing requirements. Added X25 for the measured one-shot misses. Five parallel designs cover all seven partial rows. The serial contract will assign new packages after design review. D06 is the sole external dependency.

### 2026-12-30 — Iteration 3 contract

All five designs passed their reviews with low findings only, and these are corrected in the documents. The contract settles where they disagreed. The scratch memory of the password check is a `virtual.Arena` that ends with the call, `tests/oracle.py` has one writer, and `archive-timing` waits for `vault-memory`. It also has the six A11 corrections. The manifest adds eight pending packages on four levels and leaves the 32 accepted entries unchanged. The live gate keeps testing an unoptimized build; the [question about an optimized one](../../design-docs/user-qa/pending-optimized-live-gate.md) waits for the user and blocks nothing. Checks of documents and manifest are P15, the partial rehearsal of the design step is I180. No suite, proof, model, replay or measurement ran in this step.

### 2026-12-30 — Iteration 3 contract revision

The contract review found three mid and three low points. All are corrected, and packages, order and write paths stay as they were.

- The check of `delivery-evidence` for one live scenario now has the path relative to `tests/scenarios`. The old one always ended with 2.
- `check_publications.py` builds its mutant in a temporary directory of its own below the output root. The two groups can run at the same time, and `tests/oracle.py` accepts the program.
- `tests/test_oracle.py` keeps exactly two live tests, because the rehearsal expects these names. New tests there work without the oracle.
- Changed self-tests also run in vector mode in their own package. The field order of `oracle.Result` is the same in all documents.
- `vault-memory` runs the safety checker for its directories. `state-memory`, `delivery-evidence` and `archive-timing` had the same gap for some of theirs and now do so too.

The checks are P16. No suite, proof, model, replay or measurement ran.

### 2026-12-30 — Iteration 3 wave 1 integration

Accepted `check-runner-3`, `vault-memory`, `state-memory` and `delivery-evidence` after their reviews and the combined Darwin arm64 gate. The runner review's three findings are fixed. The foundation self-test uses a private peer stub and the archive package owns the one real peer registration. A repeated replay stop keeps the original termination and escalation state. The work report prints zero CPU time for empty groups in a report that recorded CPU. The split wiring test maps T25:70, T25:97 and T25:110 to `migration_and_damaged_metadata` and retains one thread. D10 and A11 are closed.

The production build, package and safety checks, three-target compiler checks, normal and sanitizer tests, Lean, Quint, replay, differential tests and the real Gitleaks scan passed (I181–I183). The full suite took 526.98 s with six workers and two heavy places, at one-minute load 19.68 to 23.47. Its package phase took 487.77 s at load 20.77 to 26.46, with 2,907.09 slot seconds, 889.18 heavy seconds, 301.94 keychain seconds and 3,066.35 CPU seconds. It recorded 160 reuses and zero nested builds. The package phase was 350.23 s below its 838 s budget in this intermediate run. The result includes all 55 replay mutants, 63 Lean mutants, 104 expected model violations, 14 Veil verdicts, 25 four-role scenarios, both parser digests and the full archive corpus. The matching focused admin and archive runs and their forecast remain in I181. I183 gives waits by kind and the work comparisons with I166 and I174. Start loads in the historical runs were higher, so the wall-time difference alone does not quantify the runner changes. X16 and A3 need the three matched final-tree runs.

I184 passed the partial vector rehearsal for foundation, archive, cli, cli-parser, delivery and secrets-shell with 62 named omission labels. Seatbelt denied both oracle files, and the default-mode control failed on exactly the two expected live tests. The final full rehearsal and first hosted run remain open under D06.

The preserved I171 sync log finished with exit 0 and all 17 cases. Its 13 interleaved Odin-to-Go median ratios range from 0.018× to 0.795×. Heavy load and swapping rule out absolute comparisons with other runs. The newer state decoder, vault and runner files postdate the iteration 2 logs, so those logs remain historical evidence. The optimized gate, release and Homebrew archives, packaged memory results and release benchmarks were left to the final wave. The next dispatch can start `archive-timing` and `peer-memory`. `sync-evidence-3` and `final-evidence` retain their dependencies.

### 2026-12-30 — Iteration 3 wave 2 integration

Accepted `archive-timing` and `peer-memory` after the reviews and combined gate. The harness and peer CLI each register their new self-test once without resource holds. The archive benchmark program, iroh-transfer parity suite and existing covered registrations were preserved. The archive review found that a `program` case could declare `lines` even though the sample format records line deltas only for `run` cases. The validator now rejects that input, and the self-test exercises the rejection. All 51 checked-in benchmark cases still validate (I187).

The iteration 3 wave 1 build and suite logs predate the new restore code, benchmark driver and tests. The production build, import checks, safety gate and one complete live suite ran on Darwin arm64 with Linux amd64 and arm64 compiler checks (I186). The full suite took 487.24 s at one-minute load 12.67 to 14.66. Its package phase used six workers and two heavy places and took 456.65 s at load 18.08 to 15.50. It recorded 2,684.17 slot seconds, 768.98 heavy seconds, 300.58 keychain seconds and 2,966.41 CPU seconds, with 160 reuses and zero nested builds. Heavy and keychain admission waits totaled 478.32 s and 87.45 s, respectively. The inventory retained every prior proof, model, replay and test variant, all 25 four-role scenarios, both parser digests and the full archive corpus. The archive and iroh-transfer suites passed in normal, AddressSanitizer and ThreadSanitizer modes. The real Gitleaks scan and its planted controls passed. X16 still requires the matched final-tree timing runs.

The 60-block `restore-small` trial before batching the directory syncs measured 1.287× Go [1.231×, 1.309×] against 1.2×. After batching the data-file renames and retaining the separate completion marker sync, the 20-block trial measured 0.964× [0.893×, 1.077×]. The expanded fault sweep rejected all four commit mutants. The integrated quick benchmark measured both archive groups and ZipCrypto. The full X19 acceptance measurements remain with `final-evidence` (I188).

The production iroh push regression observed exactly two locked vault reads, with the first snapshot closed before waiting and no read or lock for either refused connection. Each of the three design mutants failed its expected assertion. The reviewed 8, 32 and 64 MiB trials passed with lower sender and receiver footprints at every size. X24 awaits the same measurements on the final archive (I189).

The operator's preserved sync log is I171. It contains a terminal exit 0 and all 17 cases. The 13 interleaved store medians were 0.018×–0.795× Go. The three 10,000-entry RSS misses and the two small-input commit misses remain part of that baseline. Heavy load and swapping make absolute timings incomparable across runs. The log predates the current decoder and password scratch changes, and `sync-evidence-3` has yet to add the publication counter, commit phases and limits. The long sync benchmark, final matched timing runs, optimized gate, final archives, full oracle-denied rehearsal and final packaged measurements were left to their assigned later wave. D06 still awaits the hosted run after an authorized push.

### 2026-12-30 — Iteration 3 wave 3 integration

Accepted `sync-evidence-3` after its independent review and the combined Darwin arm64 gate. The existing production command and provider registration covers this change. The counted fixture has one registration for its program, compiler checks and safety review, and each publication group runs once. The sync Quint witnesses and covered differential registration were retained. In the one-shot send path the fresh plan and its digest comparison still follow the second vault load under the durable lock, access revalidation and approval. Send-item construction uses the fresh plan to avoid rehashing the value. The executor and preflight retain their value checks, and the replay mutant still rejects removal of the digest comparison (I190, I191).

The supplied `integrate-final.JS22LBsX` logs are complete historical evidence from iteration 2. Modification times show that the build, import, safety and full-test inputs changed afterward. The newer wave 2 suite also predates the sync runtime and fixture changes. The production build, import checks, safety gate and one complete live suite passed on the wave 3 tree (I190). The suite took 486.72 s at one-minute load 7.71 to 7.49. Its package phase took 460.12 s with six workers and two heavy slots, at load 13.37 to 8.75. It logged 2,594.36 slot seconds, 694.11 heavy seconds, 278.78 keychain seconds and 3,046.15 CPU seconds, with 160 reuses and zero nested builds. Heavy and keychain admission waits totaled 695.58 s and 101.19 s. The inventory retained the prior proof, model, replay and differential coverage, including 25 four-role scenarios and both parser digests. The fixture added three compiler checks and both publication groups, which used 59.80 and 109.72 slot seconds in the live suite, with zero heavy or keychain seconds.

The I171 benchmark measured 17 cases and exited 0. The 13 interleaved store medians span 0.018× to 0.795× Go, including 0.021×, 0.018× and 0.661× for the 10,000-entry unchanged push, unchanged pull and online status. Their RSS ratios were 1.134×, 1.129× and 1.431×. One-minute load was 42.60 to 40.59, and heavy load and swapping make absolute times unsuitable for comparison with other runs. The benchmark predates the new decoder, vault scratch, phase accounting and acceptance bounds. Its ratios remain the historical baseline.

The reviewed 20-block online status trial at 10,000 entries met both limits. The Odin-to-Go time ratio was 0.433× [0.431×, 0.436×] and the peak RSS ratio was 0.589×, with 139,706,368 and 237,305,856 bytes respectively. Both programs made two provider calls and zero mutations. The one-shot commit trial also passed all enforced bounds (I192).

| Entries | I171 commit / load plus plan | Wave 3 commit / load plus plan, 95% interval | Wave 3 median lock-held time |
|---:|---:|---:|---:|
| 10 | 10.743× | 15.024× [14.492×, 15.728×] | 1.032 ms |
| 1,000 | 1.492× | 1.255× [1.237×, 1.263×] | 4.650 ms |
| 10,000 | 0.849× | 1.049× [1.044×, 1.054×] | 40.897 ms |

The small-input delay bounds include a 2 ms allowance for durable locking and access checking, as specified in the design. Work ratios with the fixed costs removed were 1.015×, 1.009× and 1.011×. At 10,000 entries the CPU ratio was 1.023× [1.018×, 1.029×]. The one-minute load was 5.65 to 5.28 for commit and 6.02 to 3.72 for status. The matrix retains both as trials with samples and intervals.

`final-evidence` is ready for dispatch. It still needs its own review, final-tree packaging and rehearsal, and the X19, X23, X24 and X25 measurements. This intermediate wave left the optimized gate, both archive layouts, packaged transfer and peer memory, archive and CLI limits, and the full current sync benchmark to the final wave. X16 still needs the matched one-worker and two six-worker runs on that final tree. Native verification ran on Darwin arm64 and compiler checks covered both Linux targets. The first hosted run still awaits an authorized push.

### 2026-12-30 — Iteration 3 final integration

Accepted `final-evidence` after its independent review with zero findings and the final combined gate. All 40 packages are accepted. No integration requests remained. The registration audit confirmed 22 check files, 29 program registrations, 18 parity suites and 11 replay adapters. The existing delivery registration runs the real secret scan, both handwritten and generated replay packages retain compiler coverage, and the prefix-aware folder-add snapshot and earlier matrix corrections remain present. Integration updated the manifest, plan, parity matrix, index and the delivery design's evidence checklist (I194–I202).

The selected serial and six-worker suites used the same final tree and two available heavy slots. The start-load spread was 2.53 and the slower six-worker run met the 900 s ceiling at 564.15 s. Both complete inventories matched the serial result. The suite runs include the full live oracle inventory and retain all proof, model, replay, sanitizer and differential coverage from I190. The optimized gate took 260.84 s at one-minute load 14.90 to 8.10. It ran the release builds and optimized test suites. The unoptimized build, package verification and safety logs of I190 still cover unchanged compiler inputs.

| Run | Full suite s | Load 1/5/15 min before to after | Package wall s | Slot s | CPU s | Heavy s | Keychain s | Reuses |
|---|---:|---|---:|---:|---:|---:|---:|---:|
| one-retry | 1,697.06 | 9.69/16.33/17.32 to 5.64/6.46/7.54 | 1,661.91 | 1,660.70 | 2,608.84 | 427.11 | 196.25 | 160 |
| six-repeat | 564.15 | 10.62/15.15/14.59 to 14.90/20.11/18.65 | 531.37 | 3,093.64 | 3,225.11 | 861.78 | 311.23 | 160 |
| six-retry | 560.11 | 8.09/12.62/15.62 to 9.69/16.33/17.32 | 528.22 | 3,003.91 | 3,301.17 | 818.70 | 322.45 | 160 |
| one | 2,038.50 | 29.75/18.72/12.66 to 4.62/10.17/12.14 | 1,997.29 | 1,995.97 | 2,767.26 | 539.80 | 265.27 | 160 |
| six | 543.01 | 4.62/10.17/12.14 to 10.62/15.15/14.59 | 514.16 | 2,756.97 | 3,122.21 | 751.58 | 270.89 | 160 |

Aggregate package-job waits, summed across jobs, are reported separately from execution.

| Run | Dependency s | Slot s | Heavy s | Keychain s | Disk image s | Veil s | Lock s |
|---|---:|---:|---:|---:|---:|---:|---:|
| one-retry | 284,267.24 | 263,634.46 | 0.00 | 0.00 | 0.00 | 0.00 | 0.00 |
| six-repeat | 77,551.89 | 77,481.61 | 753.59 | 87.76 | 10.06 | 7.29 | 0.71 |
| six-retry | 77,181.04 | 76,884.12 | 801.43 | 93.48 | 10.94 | 2.15 | 0.43 |
| one | 355,058.63 | 330,673.12 | 0.00 | 0.00 | 0.00 | 0.00 | 0.00 |
| six | 67,328.79 | 67,163.00 | 576.59 | 85.79 | 9.74 | 11.99 | 0.30 |

The six-worker wall spread was 0.7%. All three phases used one-retry 1,681.24 slot s, six-repeat 3,147.80 slot s, six-retry 3,058.16 slot s. The work reports compare the slower selected six-worker suite with I166 and I174. The historical full suites took 1,512.45 s and 1,636.43 s respectively. Current-only labels include the new checks and renamed sharded work. Historical load and swap differ, so elapsed-time differences also include host conditions.

| Baseline | Prior total slot s | Current total slot s | Prior/current shared-label slot s | Current-only label slot s | Prior/current heavy s | Prior/current keychain s |
|---|---:|---:|---:|---:|---:|---:|
| I166 | 8,602.91 | 3,147.80 | 8,498.38 / 2,871.56 | 276.25 | 2,649.91 / 861.78 | 843.58 / 311.23 |
| I174 | 9,400.25 | 3,147.80 | 9,299.31 / 2,871.56 | 276.25 | 2,954.60 / 861.78 | 991.11 / 311.23 |

The operator's recovered `bench-sync-run.log` has terminal exit 0, all 17 cases, and 13 interleaved store medians of 0.018× to 0.795× Go. The one-minute load was 42.60 to 40.59 with heavy swapping. The timing record uses the interleaved ratios because absolute times are incomparable with earlier and later runs. That log predates iteration 3 and remains the I171 baseline. The later final-evidence runs cover the changed fixtures and runner, so no long sync command was duplicated.

The final archive measurements settled both inconclusive small cases with the prescribed fresh samples. The 60-block backup and restore ratios were 0.991× [0.950×, 1.024×] and 1.090× [1.011×, 1.134×] Go. Adjusted large default-KDF restore was 0.746× [0.713×, 0.770×]. The final sync benchmarks met all store memory and timing limits, and the separate publication check passed both groups. One-shot work met the size-dependent bounds, including 1.065× [1.026×, 1.110×] CPU at 10,000 entries. Packaged peer memory passed at all three sizes. The [matrix](odin-migration-parity.md#evidence-register) points to the full comparison tables with medians, confidence intervals or sample ranges, peak bytes, load and historical references.

Both archive layouts passed on Darwin arm64, Linux amd64 and Linux arm64. Packaged loopback execution covered Darwin arm64. Linux verification covered compiler, archive and linkage checks. The full local rehearsal passed with the Go oracle denied and reported all 78 named omissions. The original CLI run measured `version` at 1.026× Go with medians of 3.583 and 3.493 ms at one-minute load 4.97 to 5.13. Independent review measured 0.710× at load 2.29. Both results remain in I199. This startup target observation belongs to CLI delivery and is separate from the archive, peer and sync verdicts.

The first hosted run, including the helper build and cold and restored cache evidence, still awaits an authorized push under D06. The optimized gate here is the existing release safety gate. The separate question of running the whole live differential gate at `-o:speed` remains with the user. After matrix and plan edits, documentation policy and Gitleaks were checked again.

### 2026-12-30 — Iteration 3 audit

**Decision** Keep the migration active. The combined tree based on `ae1971b` passed its build and functional checks. All 40 work packages remain accepted. A3, A4 and A8–A11 met their iteration 3 criteria. D08, D09 and D10 have local follow-up work. D06 still depends on an authorized push. The audit changed only the plan and parity matrix.

#### Audit findings

- [ ] **A12, mid verification, D10.** `tests/documentation.py` reads the plan and matrix only from `impl-plans/active/`. In I207 the required move to `completed/` broke the policy called by `tests/repository_policy.py`. Resolve both files from one directory, exercise active and completed layouts, reject missing or mixed records and check the links from the index and designs after the move. Run the policy and full test task on the completed layout before closing.
- [ ] **A13, mid quality, D08 and D09.** `scripts/build-target.sh` leaves absolute checkout paths in the Odin executable. I206 counted 184 references on Darwin arm64 and 186 on each Linux target in each layout, including the user home prefix for the checkout build. The other build used identical source bytes under a different root. Only the CLI differed in each pair of archives. Map local source and compiler prefixes to stable names, check both executables for local prefixes in `tests/release_scripts.py` and compare archives built from different directories for all three targets. Preserve diagnostics and native smoke tests.
- [ ] **A14, low quality, D10.** `design-docs/user-qa/pending-optimized-live-gate.md` still presents a missed target as current and 76–161 s savings as established. Those figures come from a simulation of older busy-host runs. Include the passing 564.15 and 560.11 s measurements under the existing rule, label the savings as projections and leave the optimization decision with the user. No timing at the historical load of 50 is implied.
- [ ] **A15, low quality.** The staged whitespace check reported one extra blank line at the end of each of `tests/parity/foundation/json_outline_test.odin`, `tests/parity/sync-plan/state_memory_test.odin` and `tests/parity/sync-plan/test_memory_mutants.py`. Remove the surplus newlines and check the complete iteration diff against `ae1971b`. The diagnostic exited 2 (`.raven/tmp/audit3.eKLr4gKX/diffcheck.log`). The tests themselves passed.

#### Evidence and scope

I203–I205 cover the 70 production and 75 test files at `main@0e4fdef`, 608 tests plus TestMain, 150 subtest sites and 143 JSON names. Four indirect mappings use the synthetic provider (T08:44), grouped dispatch cases (T11:69) and repository policy (T31). No Go source or tooling remains. The vendored slap sources match the sibling checkout. CR-01 through CR-12 passed with the fixes and failed by assertion when each old behaviour was restored privately.

The fresh Darwin arm64 suite took 484.03 s. All three phases matched the upstream live inventory. The reviewed optimized gate (245.37 s) used the same pre-audit tree digest `ee6dc124ee85b2ce984f07c45c4276cec99d37e6ff188f667bbab678954b448c`. The live suite ran both CLI seeds and 25 scenarios with four role combinations. All 11 Lean kernels have production callers and rejected 63 mutants. The 11 Quint models produced 14 exhaustive checks with nonzero exploration and 104 expected counterexamples. All 11 production adapters met coverage across 7,148 generated and 14 fixed traces and rejected 55 mutants. These checks cover the extracted decisions and modeled transitions. Native integration on Darwin exercises the real files, child processes, keychain and loopback. Linux evidence covers compilation and artifacts only.

I208 reuses the completed store, packaged peer and publication runs. At 10,000 entries, unchanged push, unchanged pull and online status used 0.619×, 0.617× and 0.572× Go's peak RSS. The corresponding wall ratios were 0.008×, 0.009× and 0.425×. At 10 and 1,000 entries, commit took 0.883 and 5.513 ms against 0.089 and 3.883 ms for first load plus plan (9.949× and 1.420×). The measured lock alone took 0.732 and 0.771 ms. Subtracting fixed costs left 1.016× and 1.008× the comparable work. Both met the documented 1.2× work plus 2 ms delay bound. At 10,000 entries the original wall and CPU ratios passed at 1.095× and 1.065×. The small-input fixed cost is under a millisecond per transfer at these medians.

#### Fresh iteration 3 release comparisons

A temporary driver ran `scripts/bench.py` with the freshly built Darwin arm64 CLI and the pinned Go binary. The release CLI matched the packaged checkout build byte for byte at 5,036,536 bytes against Go's 6,376,562 bytes. The optional iroh helper adds 3,719,384 bytes. Sync preview measured a new pull with a fake BWS provider and `--dry-run`. Both programs made two provider calls and zero mutations per preview. Unlock includes password derivation. The paired archive control isolates one derivation with its own command overhead.

Load is the one-minute average at each end. Ratios use medians and paired 10,000-draw bootstrap intervals. The initial small minimal-KDF intervals crossed 1.2×. Only the two independent 60-pair repeats decide those limits. Both passed. Odin used 0.406 ms more on small backup and 1.055 ms more on small restore, with CPU ratios below 0.8×. The additional archive flush and restore directory syncs protect durability and remain justified (V11 and the [archive comparison rules](../../design-docs/specs/design-odin-folder-archive.md#acceptance-of-a4)). After control subtraction, default-KDF large restore took 154.005 versus 214.784 ms, 0.717× [0.705, 0.749]. Every raw peak was below Go's. The measured startup interval also resolves the earlier 1.026× observation.

| Case | Pairs | Load before / after | Odin / Go ms | Median ratio [95% interval] | Peak RSS bytes, Odin / Go |
|---|---:|---:|---:|---:|---:|
| `cli-version` | 60 | 4.91 / 4.91 | 2.013 / 2.567 | 0.784× [0.772, 0.796] | 2,949,120 / 7,438,336 |
| `cli-get-help` | 60 | 4.91 / 4.91 | 2.013 / 2.727 | 0.738× [0.716, 0.769] | 2,834,432 / 8,126,464 |
| `get-10-keys` | 20 | 4.91 / 4.59 | 14.907 / 15.683 | 0.951× [0.874, 0.971] | 3,637,248 / 8,716,288 |
| `show-10-keys` | 20 | 4.59 / 4.59 | 14.946 / 15.432 | 0.969× [0.930, 0.995] | 3,620,864 / 8,617,984 |
| `export-10-keys` | 20 | 4.59 / 4.59 | 14.872 / 15.335 | 0.970× [0.950, 1.000] | 3,604,480 / 8,634,368 |
| `set-10-keys` | 20 | 4.59 / 4.59 | 18.727 / 19.030 | 0.984× [0.967, 0.999] | 3,751,936 / 8,830,976 |
| `import-10-lines` | 20 | 4.59 / 4.59 | 18.698 / 19.317 | 0.968× [0.942, 0.985] | 3,850,240 / 8,863,744 |
| `unlock-10` | 20 | 4.59 / 4.31 | 81.398 / 112.802 | 0.722× [0.716, 0.727] | 71,090,176 / 76,775,424 |
| `sync-preview-10` | 20 | 4.04 / 4.04 | 55.508 / 89.995 | 0.617× [0.610, 0.627] | 70,729,728 / 77,938,688 |
| `get-10000-keys` | 20 | 4.04 / 3.80 | 16.454 / 17.183 | 0.958× [0.937, 0.969] | 7,307,264 / 13,451,264 |
| `show-10000-keys` | 20 | 3.80 / 3.60 | 16.393 / 17.418 | 0.941× [0.918, 0.954] | 7,421,952 / 13,434,880 |
| `export-10000-keys` | 20 | 3.60 / 3.55 | 16.662 / 17.682 | 0.942× [0.933, 0.959] | 7,421,952 / 13,484,032 |
| `set-10000-keys` | 20 | 3.55 / 3.35 | 22.294 / 23.515 | 0.948× [0.937, 0.958] | 8,110,080 / 16,318,464 |
| `import-10000-lines` | 20 | 3.35 / 3.35 | 23.711 / 24.730 | 0.959× [0.948, 0.982] | 12,255,232 / 16,334,848 |
| `unlock-10000` | 20 | 3.35 / 3.07 | 81.371 / 111.774 | 0.728× [0.718, 0.733] | 71,090,176 / 76,808,192 |
| `sync-preview-10000` | 20 | 3.07 / 2.75 | 146.868 / 251.409 | 0.584× [0.579, 0.588] | 70,729,728 / 164,970,496 |
| `archive-minimal-kdf/backup-large` | 20 | 2.75 / 2.50 | 50.458 / 81.553 | 0.619× [0.611, 0.631] | 25,755,648 / 75,808,768 |
| `archive-minimal-kdf/backup-small` | 20 | 2.75 / 2.50 | 4.863 / 4.292 | 1.133× [1.098, 1.386] | 3,833,856 / 8,617,984 |
| `archive-minimal-kdf/control` | 20 | 2.75 / 2.50 | 3.802 / 4.593 | 0.828× [0.774, 0.899] | 3,686,400 / 8,404,992 |
| `archive-minimal-kdf/restore-large` | 20 | 2.75 / 2.50 | 158.040 / 218.859 | 0.722× [0.717, 0.725] | 77,824,000 / 114,491,392 |
| `archive-minimal-kdf/restore-small` | 20 | 2.75 / 2.50 | 10.057 / 9.244 | 1.088× [0.957, 1.271] | 3,784,704 / 8,585,216 |
| `archive-default-kdf/backup-large` | 20 | 2.50 / 2.34 | 99.018 / 162.525 | 0.609× [0.605, 0.625] | 92,864,512 / 142,868,480 |
| `archive-default-kdf/backup-small` | 20 | 2.50 / 2.34 | 54.736 / 85.748 | 0.638× [0.630, 0.646] | 70,942,720 / 76,759,040 |
| `archive-default-kdf/control` | 20 | 2.50 / 2.34 | 52.519 / 85.561 | 0.614× [0.609, 0.622] | 70,778,880 / 76,513,280 |
| `archive-default-kdf/restore-large` | 20 | 2.50 / 2.34 | 206.364 / 300.007 | 0.688× [0.678, 0.707] | 144,916,480 / 198,344,704 |
| `archive-default-kdf/restore-small` | 20 | 2.50 / 2.34 | 60.744 / 92.754 | 0.655× [0.640, 0.672] | 70,893,568 / 76,562,432 |
| `archive-minimal-kdf repeat/backup-small` | 60 | 2.44 / 2.44 | 4.642 / 4.236 | 1.096× [1.070, 1.116] | 3,833,856 / 8,486,912 |
| `archive-minimal-kdf repeat/restore-small` | 60 | 2.33 / 2.33 | 9.014 / 7.959 | 1.133× [1.098, 1.179] | 3,784,704 / 8,634,368 |

### 2026-12-30 — Iteration 4 planning

Assigned all four findings and four partial rows to two parallel designs. The [current checklist](#iteration-4-acceptance-checks) tracks closure. The earlier audit records the original failures.

### 2026-12-30 — Iteration 4 contract

Both designs passed their reviews. The two low findings on cli-delivery are corrected: `compare_roots` reads differing archives without the strict header check, and accepted names are tested on bytes instead of a repacked program with a broken signature. The contract settles three points between the areas. The digest of the two source roots covers the build inputs only, because the other package edits tests meanwhile. The suite with the completed layout runs in the checkout, and integration moves the records back for dispatch. The same short program makes the move in integration and audit. The manifest adds two pending packages on one level and leaves the 40 accepted entries unchanged. Checks are P17. No suite, build of a release, proof, model, replay or measurement ran in this step.

### 2026-12-30 — Iteration 4 integration

The operator's preserved log, I171, ends with exit 0 and all 17 sync cases. Across 13 interleaved store comparisons, Odin's medians span 0.018× to 0.795× Go. The 10,000-entry unchanged push, unchanged pull and online status were 0.021×, 0.018× and 0.661× Go. The one-minute load went from 42.60 to 40.59. Heavy load and swapping make absolute times unsuitable for comparison across runs. I200 supplies the later acceptance measurements for the current sync implementation.

The supplied `integrate-final.JS22LBsX` logs came from iteration 2 at `79af785`. Their suite predates the record-policy and release test changes, and their archives predate path mapping. The later I204 suite also precedes these changes. Those gaps require the round 4 completed-layout suite and two-root archive check. The round leaves the optimized gate, timed sync and archive benchmarks, serial comparison, packaged transfer and hosted-mode rehearsal at their existing evidence.

Both package reviews returned zero findings. The registration audit found disjoint write paths and retained the real Gitleaks scan, replay vet coverage and flag-aware folder snapshots. No registration changes were required (I211).

The first root and a separate physical copy built kinko 0.1.11 using Odin `dev-2026-12-nightly:709b1cf`, Rust 1.99.1, Zig 0.17.0, Python 3.13.18 and macOS SDK 27.3. I212 records all tool versions and the source SHA-256 `d1497065e4e56d9ccafb739abcbf213ba8e9ecbe81defc250dcb1f3918e6db48` over 1,198 build inputs by name, mode and bytes. The digest matched in both roots before and after all four successful builds. The initial checker exited 1 because Python's isolated mode hid the sibling `oracle` module. The documented `python -B` invocation then passed on all retained archives. The validation used a fresh copy of the same build inputs for the second root. Both temporary source copies and their Raven outputs were removed. The archive comparison read the actual bytes and matched both roots.

| Target | Release SHA-256 | Homebrew SHA-256 |
|---|---|---|
| Darwin arm64 | `f40d053dbd7e834e0a7263ffb947049eafa8b558ae3d18feaf4edee815967383` | `413af00239733742b52467f48bb5ef3820da7139f64294ab22ef3fc8e5b98b15` |
| Linux amd64 | `6669b9df4c726b52a4a3a1f6ad0aeb6627c605dba22f8e6053962b7fdfe823d0` | `32356e313cb0adf06783cddcd2707030418ce5d6cf2bfcf3aed2f1cb27757fef` |
| Linux arm64 | `24d76bd0ec8303d13d92f83f57939ebc4c24df811001d079877c549f88f2d700` | `187ce5b67f13a2e4bbbde179b8af88fb1679a20c3fab643720e164cfb1840f57` |

On Darwin arm64, the policy and `KINKO_CHECK_JOBS=6 KINKO_CHECK_HEAVY_LIMIT=2 mise run -j 1 test` passed in the checkout with the records in `completed`. The suite took 484.44 s at one-minute load 3.17 to 12.38, including 456.86 s for the package phase. It passed package and safety verification, all registered builds, Odin tests and sanitizer variants, Lean, Quint, replay, the real Gitleaks scan, 25 four-role scenarios and both parser seeds with zero mismatches. The move back restored 38 files byte for byte (I213).

Integration accepted `record-closure` and `reproducible-archives`. All 42 packages are accepted, A12–A15 are closed and D08–D10 are verified. The records are in `active` for dispatch. Audit owns their permanent move. D06 still awaits the user's push and the first hosted run.

### 2026-12-30 — Iteration 4 audit

**Decision** Close the migration. The [matrix](odin-migration-parity.md#evidence-register) has 902 verified rows and six justified decisions. D06 remains partial by the closing-round decision. The first hosted run after the user's push must still show the helper build and cold and restored caches.

The audit reconciled the Go file and test inventory at `0e4fdef` and the 42 accepted packages. The completed-layout suite in I213 matched all three I204 check inventories. It ran 14 exhaustive checks with nonzero exploration, found 104 expected violations and rejected 63 Lean and 55 replay mutants. All 11 adapters met coverage over 7,148 generated and 14 fixed traces. The live comparison covered 25 four-role scenarios and both parser seeds.

The current 1,198 build inputs match I212. Direct inspection of both executables in all 12 archives confirmed the path cleanup and stable source prefixes in kinko. The Darwin arm64 CLI is 5,020,024 bytes. Application sources, models and benchmarks are unchanged from `44f2ab2`. The [iteration 3 measurements](#fresh-iteration-3-release-comparisons) and the durability justification for small backups and restores still apply. The live gate stays at `-o:none`.

The plan, matrix and manifest now reside together in `completed`. The index and design links point here. The repository policy and manifest dependency checks passed in this layout. See I214–I215 for the audit logs.
