# Check Scheduling and Suite Performance

How `scripts/package_checks.py` runs every check of kinko with six workers, what makes the suite slow, and how two runs are proved to have checked the same things.

## One formal run

Since 2026-12-31 `mise run verify:formal` runs every proof, model and replay through one `raven verify`. The sections below describe the former complete run by `scripts/package_checks.py`. The runner still does that work for `mise run test:controls`.

- **Reuse.** Raven keeps a pass until one of its inputs changes. Each replay declares in `raven.json` that it reads nothing but its traces.
- **Strength.** `tests/checks` stays the declaration of the formal work. `scripts/formal_plan.py` fails if `raven.json` leaves out a proof, invariant, witness, run, replay or checked-in trace, or lowers samples, traces, steps or the seed. It also requires that the text of each control occurs exactly once, so that controls do not go stale between two runs.
- **Controls.** Deliberate faults run with `mise run test:controls`, after a change to a check, its model or the replaced lines, and before a release.
- **Proof coverage.** On 2026-12-31 every single-token fault of the ten kernels was compared with the proofs: other operators, constants, enum values and removed negations. The first run missed 342 of 1034 valid faults, for example `Delivered` and `Unclear` exchanged in `ending_of`. The tests compared the sync tables with Go already, but no theorem stated them. Each kernel now has theorems for its complete result, named `*_table` or `*_iff`, and each has a control. The repeated run misses 13, none of which changes a result: two names for one number, or `>` for `>=` where both give the same value. Repeat this comparison for a new or changed kernel.
- **Loops.** Since 2027-01-02 Raven also extracts loops over slices (`--fragment=advanced`, recorded in the header of the extraction). Three more rules are kernels with proofs for input of any length:

  | Kernel | Theorem | Promise |
  |---|---|---|
  | `src/shell/kernel` | `posix_value`, `fish_value`, `nu_value` | An independent reader for each shell returns exactly the exported bytes, and the word ends at the closing quote. So a value cannot become a command |
  | `src/admin/kernel` | `is_within_exact`, `is_within_dot` | Explosion accepts only the base itself or a path below it. The rule never faults |
  | `src/iroh/peers/kernel` | `valid_name_iff`, `hex_value_table`, `hex_round_trip` | The accepted device names, the accepted hex digits, and that an id prints and reads back |

  The theorems assume the size limits of an Odin slice and cleaned paths. `clean_path` itself is compared with Go by tests, not proved. The readers are models of the quoting rules of each shell, not the shells themselves. A package that imports `core:crypto`, `core:sync` and the like is still refused as a whole, so pure rules stay in packages of their own. Prefer named numbers to rune literals: an extraction that only needs the larger fragment for rune literals does not record it.
- **Quint 0.35.1.** Its compiler flattens the modules, renames parameters and drops unused definitions, so the reviewed syntax digests in `quint-definedness.json` changed. All 63 compiled models of 0.35.0 and 0.35.1 were compared definition by definition up to names and type annotations. Every definition was equal, and no dropped one was in use. The reviews moved to the new digests on that ground. Repeat the comparison at the next Quint version.
- **Direct proofs.** `raven verify` at `1527f16` refuses the `word-bits` line that `raven-ir` itself writes for slice lengths. `raven.json` therefore skips the admin and peers kernels, and `scripts/direct_proofs.py` runs `check-lean` and `prove` on them in the same `verify:formal` task. `scripts/formal_plan.py` fails when a proof is skipped without the `direct` mark or marked without the skip. Remove this when Raven reads the line.
- **Replay coverage.** The generated traces reach every action and outcome of every replayed model.
- **Disk.** Replays use a `storage.System` whose `flush` does nothing. The default is unchanged and forces the data onto the disk. In the measured replay these waits took about 80% of the time: `iroh_send` went from 285 s to 10 s, `sync_run` from 283 s to 15 s.

## Overview

This document covers matrix rows X16 and D10 and the audit findings A3, A12, A14 and A15. The Go reference is `repository_policy_test.go` (T31), see [Repository policy](#repository-policy-t31). Go has no counterpart for the runner itself. Shared names and the base format of check files follow the [migration contract](design-odin-migration.md#checks).

Iteration 2 built the scheduler: small jobs, phases, named resources, shards, reports and the comparison of two runs. It keeps the workers busy (98.6 percent), but the suite still needs 1,636 s instead of at most 900 s (I174). Waiting is no longer the problem. The work is too large.

Iteration 3 therefore removes repeated work and holds the heavy places for less time. No check, sanitizer mode, live comparison, key derivation cost, trace or flush goes away. [Less work](#less-work) lists the changes, [Expected result](#expected-result) says what they can reach and what they cannot.

Iteration 4 changes no runner code, model, proof or compiler flag. It lets the documentation policy read the [migration records](#migration-records-a12) in their completed place, corrects the [timing note](#timing-note-a14) for the user and removes three [blank lines](#blank-lines-a15).

### Terms

| Term | Meaning |
|---|---|
| job | One independent piece of work with one result: a test variant, a proof, a mutant, a scenario |
| phase | A part of a job that needs one reservation from its start to its end. Most jobs have one |
| group | Jobs that give one result together, for example the shards of a replay |
| command | A child process of a job |
| slot | Room for one ordinary command. `KINKO_CHECK_JOBS` sets the number |
| heavy place | One of two places for commands that need much memory. `KINKO_CHECK_HEAVY_LIMIT` can lower the number to 1, never raise it |
| resource | A named thing that only one command may use at a time |
| reservation | Slots, heavy place and resources that a phase holds while it runs |
| slot seconds | Time held times slots, summed over all phases. Called worker-seconds in the plan |
| effective check | What was checked and with which outcome, without how it was scheduled |
| full-cost derivation | Argon2id with `vault.DEFAULT_KDF`: 3 passes over 64 MiB |

### Files

| File | Change in iteration 3 |
|---|---|
| `scripts/check_run.py` | New [`execute`](#running-a-command) with CPU time per command, `work` report |
| `scripts/package_checks.py` | Two phases for test variants, shortened proofs of mutants, a first shard for each mutant, new fields `shards` (replay), `holds` (model) and `covered_by` (script) |
| `tests/oracle.py`, `tests/test_oracle.py` | `unguarded_oracle`, `Result.cpu_seconds`, `Result.footprint_bytes`, `poll` |
| `tests/differential.py` | `poll` in `Trial.command` |
| `tests/parity/archive/test_exchange.py` | Shards |
| `tests/test_package_checks.py` | Shards `runner`, `veil` and `lean`, new [self-tests](#runner-self-tests) |
| `tests/parity/sync-run/check_witnesses.py` | Removed. Its three checks become `holds` entries of the model |
| `tests/checks/*.json` | See [Registrations](#registrations) |

`check_run.py` knows nothing about Odin, Lean or Quint. `package_checks.py` imports the names that tests and scripts use, so `from package_checks import build_program, change, private_tree, run, require, CheckError, check_model_property` works. Both files use only the Python standard library.

## Diagnosis

### Measured suites

Darwin arm64, 12 cores, last runner call of each suite (I166, I174). `mise run test` adds about 62 s for the tasks around it.

| Run | Load at start, end | Elapsed | Slot seconds | Heavy place held | `keychain` held |
|---|---|---:|---:|---:|---:|
| One worker | 27, 58 | 5,089 s | 5,087 | 1,909 s | 513 s |
| Six workers | 57, 47 | 1,429 s | 8,441 | 2,650 s | 844 s |
| Six workers, repeated | 44, 44 | 1,898 s | 11,052 | 3,693 s | 1,070 s |
| Six workers, reviewed | 51, 49 | 1,574 s | 9,309 | 2,955 s | 991 s |

The same checks need 1.7 to 2.2 times as many slot seconds with six workers. The host explains this: with a load of about 50 on 12 cores a single thread got only about a fifth of a core. In the probes below 1.15 s of CPU took 4 to 7 s.

For 900 s in total, the runner has 838 s. That is 5,028 slot seconds, 1,676 s of heavy work and 838 s for each resource. The reviewed run is above all three limits.

### Where the time goes

| Kind | One worker | Reviewed run |
|---|---:|---:|
| Scenarios of the gate, 25 | 765 s | 1,530 s |
| Test variants, 53 | 1,106 s | 1,791 s |
| `raven-lean prove`, 74 | 770 s | 1,193 s |
| Replay of `session_admin` | 327 s | 784 s |
| Replay of `folder_lifecycle` | 245 s | 525 s |
| Simulator, 115 calls, each with two slots | 416 s | 520 s |
| Archive exchange | 181 s | 217 s |

**Full-cost derivations.** One derivation needs 1.15 s of CPU at `-o:none`, 3.5 s with the thread sanitizer and 0.09 s at `-o:speed`. They are nearly all the work in the gate, `dev-e2e.sh`, the tests of `admin` and `cli` and the replay of `session_admin`. The fixtures use `CHEAP_KDF`, but `init` and `password change` in production code use or raise to the full cost, and every later unlock of that vault pays it.

- 2 of 25 tests in `tests/parity/cli` take 61 of 62 s.
- The 12 generated traces of `session_admin` need between 0.0 and 16.4 s of CPU, 58 s together. The fixed one, with five unlocks and six changes, was not finished after 21 s of CPU; the shard times suggest about 24 s. Today it shares its shard with trace 0 (11.8 s).

**The oracle guard.** `kinko-go` is a shell script that starts `dscl`, `id`, `sed` and `dirname` before the Go program. A launch takes 44 to 48 ms, the program behind it 9 ms. The archive exchange launches it 3,159 times, one after another.

**Mutants.** All shards of a mutant start together, although one divergence is enough. The one-worker run needed 99 s for the mutants of `session_admin`, the reviewed run 331 s. The fixed trace alone rejects all five mutants of `session_admin` with 0.0 to 5.4 s of CPU. The first generated trace needs 13 s and rejects one of them.

**Slots without use.** The simulator holds two slots. It used 0.6 and 1.6 cores in two measured calls, and one thread instead of two needed the same CPU time.

**Heavy places without need.** A sanitizer test holds its place also while the compiler runs. `check_witnesses.py` holds a place and `veil` during its light parts. `test_package_checks.py` does so for 69 tests, of which one runs Veil. A mutated proof is checked to its end, although only one theorem counts.

## Less work

| No. | Change | Measured or known effect |
|---|---|---|
| W1 | Archive corpus calls the oracle [without the guard's start cost](#oracle-without-the-guard) and runs as [shards](#archive-exchange) | The whole script took 38 s instead of 181 to 217 s |
| W2 | [Fixed traces first](#replay-shards) for a mutant, the other shards only if they find nothing | 10 s of CPU for the five mutants of `session_admin`. In the one-worker run the first shard alone rejected 47 of all 55 mutants |
| W3 | One trace per shard for `session_admin` | The longest shard is the fixed trace alone, about 24 instead of 37 s of CPU |
| W4 | Simulator, model tests and `quint compile` take one slot | 520 slot seconds of the reviewed run |
| W5 | [Test variants](#test-variants) compile in a light phase | At most 8 to 10 s per sanitizer variant, 35 variants |
| W6 | [Proofs of mutants](#proofs-of-mutants) end after the named theorem | CPU 8.3 instead of 13.7 s, 5.0 instead of 9.4 s, 8.2 instead of 8.3 s for three mutants |
| W7 | `holds` entries replace `check_witnesses.py`, [three shards](#script-shards) for `test_package_checks.py` | A heavy place only for Veil and Lean |
| W8 | A full run does not repeat Go reference runs that the gate contains, see [`covered_by`](#covered-reference-runs) | 64 s with one worker, 90 s in the reviewed run, about half of it with the keychain |
| W9 | Two tests change their order or are split, see [Requests to the owners](#requests-to-the-owners) | About 10 full-cost derivations become 6 (estimated from the CPU time); the longest archive test is halved |

These were examined and stay as they are:

| Idea | Reason |
|---|---|
| Copy an initialized vault into every scenario | `init` is a compared step, and only the scenarios without keychain could use a copy. It would save about 35 s of CPU |
| Keychain lock per step instead of per scenario | The long steps with the keychain are the derivations of `unlock` and `password change` themselves. A step that waits for a lock would block a slot |
| Reuse the `kinko` of `build:cli` in the suite | That file can be replaced while the suite runs. One build is 6 s |
| `-o:speed` for the gate's candidate, a third heavy place, cheaper derivations, fewer traces, weaker flushes | Excluded by the project rules. The first one is an [open question for the user](#question-for-the-user) |

### Oracle without the guard

The guard does one thing: it refuses a `HOME` other than the real one, because macOS would show a dialog. `oracle.Root` already sets the real `HOME` for every child and refuses to override it, so behind `Root.run` the guard can never refuse.

```python
@lru_cache(maxsize=1)
def unguarded_oracle() -> Path: ...   # tests/oracle.py
```

- It runs `ORACLE version` once through a `Root`, thus with the guard and the same environment. An exit code other than 0 is a `RuntimeError`. Then it returns `_program(ORACLE_BIN)`. A missing guard or binary stays a `FileNotFoundError`. `lru_cache` keeps no exception, so a later call fails again.
- `Root.run` does not change. It accepts `ORACLE_BIN` for every command, as today, and gets no rule about commands. `scripts/bench.py` starts the binary through `Trial.command` and `Root.run` for all its CLI cases (`version`, `init`, `unlock`, `set`, `sync` and others), also in the check of `harness.json`. Only its case for the startup of `fake_bws` does not use `Root.run`. A rule for `restore` alone would break these cases and protect nothing.
- Only the corpus of `test_exchange.py` calls `unguarded_oracle`, always for `restore` with `KINKO_KEYCHAIN_PREFLIGHT=off`, and never in vector mode. The parser corpus gains little (23.5 against 26.9 s for 1,488 cases), because a case costs more than its launch. All other checks keep the guard.

### Archive exchange

The [folder-archive design](design-odin-folder-archive.md#sharding-the-exchange) names the properties that must survive. IDs and arguments:

| Shard `id` | `args` | Work |
|---|---|---|
| `interchange` | `--interchange` | `exchange` in its own root, both directions. Then the [fresh base](#fresh-base) in a second root |
| `corpus-1` to `corpus-6` | `--corpus K` | The part `K` of the malformed corpus |

- **Base.** All shards take the archive `base` from `tests/vectors/archive/go-corpus.json`. `make-corpus-base` gives other header bytes in each call, so shards that make their own would not share a corpus. The changed bytes do not depend on the base; two fresh bases also gave 3,159 distinct inputs. The interchange shard keeps the use of a [fresh one](#fresh-base).
- **Parts.** Input `i` of the 3,159 distinct ones belongs to part `i % 6 + 1`, thus 527, 527, 527, 526, 526 and 526 inputs. A part asks the oracle once for each of its inputs.
- **Reads.** Every part lets one Odin process read the complete list of 60,000 archives in the order of today. It compares the reads of its own inputs with Go and requires that each other input gives the same outcome in every read. So the lifetime check of the reader keeps its size and order. The 60,000 reads take 1.1 s. The parts compare 10,011, 10,010, 10,009, 9,989, 9,991 and 9,990 reads, together 60,000.
- **Records.** `{"case": "corpus", "part": K, "parts": 6, "distinct": 527, "reads": 10011}` and `{"case": "interchange", "directions": 2}`.
- `parts(count)` in the script is the only definition of the split. `--corpus` accepts 1 to 6 and `all`. Without arguments the script runs everything.

#### Fresh base

Odin makes one archive with `make-corpus-base` and reads it with `check-corpus`, as a corpus of one. The outcome must be exit code 11 with `unexpected archive entry name: kinko-backup/example`. In a live run `ORACLE` restores the same file and must give the same outcome.

#### Vector mode

With `KINKO_CI_ORACLE_MODE=vectors` no shard starts `ORACLE` or `ORACLE_BIN` or calls `unguarded_oracle`:

| Shard `id` | `args` | Work | Omission lines |
|---|---|---|---|
| `interchange` | `--interchange` | `exchange_with_vector` instead of `exchange`, as today. Then the fresh base with Odin alone against the outcome above | `omitted_live(2, "locked-vault archive interchange directions")` as today, new `omitted_live(1, "fresh archive base comparisons")` |
| `corpus` | `--corpus all` | One digest over all outcomes against `go-corpus.json`, as today | `omitted_live(3159, "malformed archive comparisons")` as today |

`--corpus 1` to `--corpus 6` fail in vector mode, because the vector has only the digest of all outcomes. The record of `interchange` has `"directions": 0` there.

### Test variants

`test_variant` becomes a generator:

1. Light, with one slot: `scripts/odin-build.py build PACKAGE -build-mode:test FLAGS`. The flags are those of today. The program is found as in `build_program`; both use one function.
2. `Needs(1, heavy=bool(sanitizer), resources=...)`: run the program in the repository root, with `TMPDIR`, `TMP` and `TEMP` set to a private directory below the output root of the variant, and `ASAN_OPTIONS` as today. `test_count` reads its output.

This is what `odin test` does in one command. With `--release` the first phase is heavy because of `-o:speed` and the second one light. A failed build ends the job; it has no test record. The compiler with `-sanitize:address` needed 1.6 GB, without it 1.1 GB, so it is an ordinary build. The heavy places are for the running sanitizer.

### Proofs of mutants

`lean_work` cuts the private copy of the proof before `raven-lean prove`. Lean reads a file from top to bottom, so the named theorem sees the same text as before.

```python
def theorem_end(lines: list[str], first: int, last: int) -> int: ...      # last line of the theorem itself
def cut_proof(file: Path, theorem: str) -> tuple[int, int]: ...           # cuts the file, returns (first, end + 1)
```

`theorem_span` stays: `first` is the line of the theorem, `last` the line of the next declaration. The lines before `last` often belong to that declaration. In 40 of the 63 registered mutants this is a doc comment. A file that ends with it does not parse, so `theorem_end` goes up from `last - 1` and passes over

- blank lines and `--` comments;
- a block that ends with `-/` and whose opening line starts with `/-`, thus `/- -/` and `/-- -/` over one or more lines. It counts `/-` and `-/` upwards, because comments can be nested;
- a line that is only an attribute `@[...]`;
- a line `set_option ... in`, `open ... in`, `omit ... in`, `include ... in` or `attribute ... in`.

It stops at the first other line and never above `first`. `cut_proof` writes `"\n".join(lines[:end]) + "\n"`. The span of the verdict is `first <= line < end + 1`, so it no longer contains lines of the next declaration.

**The newline at the end is required.** Lean 4.36.0 reports an unexpected end of input on the line after the last newline, thus on `end + 1` and outside the span. Without that newline it reports the last line of text. If the file still ends with a prefix that `theorem_end` does not know, a theorem that holds therefore fails the check, instead of counting as rejected.

The verdict does not change otherwise: exit code 1, every error in the proof file and at least one inside the span. If the theorem still holds, the cut file passes with exit code 0, and that is an error of the check. The unchanged proof always runs in full. The record of a mutant stays the same.

### Covered reference runs

A package checks its scenarios with Go in both roles before the CLI exists. The gate in `cli` starts every scenario with the same Go run and the same comparison. In a full run the first one is a repetition.

```json
{"argv": ["python", "-B", "tests/differential.py", "--scenarios", "tests/scenarios/admin", "--reference-only"],
 "needs": ["keychain"], "covered_by": "cli"}
```

- `covered_by` names the package whose check file has the script `tests/parity/cli/differential_gate.py`. It is only allowed for `tests/differential.py --scenarios PATH... --reference-only` and `tests/scenarios/folder/reference_check.py FILE...`.
- If the run contains the scripts of that package, the runner does not start the command. After the listing of the gate it requires a shard for each scenario file below the paths. A missing one fails the entry. The record has `argv` and `"covered_by": "cli"`.
- In every other run, for example `run admin`, the command runs as before.
- The seven entries are those of `admin`, `archive`, `bws`, `harness` and `sync-run` and the two of `folder`. The scripts of `harness.json` that test the harness itself stay.
- In vector mode the rule is the same, because the shards of the gate validate the same definitions and print the omitted commands.

### Requests to the owners

These tests belong to other areas. The runner does not need them, but the forecast includes them.

| File | Owner | Change |
|---|---|---|
| `tests/parity/cli/wiring_test.odin` | cli-delivery | Split `admin_password_migration_and_doctor`. A new test does the preview, the wrong password, the lock conflict, the four damaged metadata files and the applied migration on the cheap vault of `setup`. The old one keeps the refused `explosion`, the refused equal password, the change, the three refused old passwords, the unlock with the new one, `doctor` and one applied migration. No assertion is lost, and `threads` stays 1 |
| `tests/parity/archive/backup_test.odin` | folder-archive | Make two tests of the loop in `backup_enforces_restore_entry_size_limit`, one with the bootstrap file and one with the vault file. Sizes and assertions stay. It took 53 of 54 s of the suite alone |

## Jobs and dependencies

A job is registered once with its dependencies and the needs of its first phase. The order of registration stays: check files by name, then the order inside a file. The runner registers all jobs before it starts the first one. Only a listing of shards adds jobs later, directly behind itself in the order.

```text
program P ------------+--> test variant (none, address, thread)
                      +--> script or script shard
proof and freshness   (no dependency)
Lean mutant           (no dependency)
model tests, invariant, witness, model mutant (no dependency on each other)
adapter build + trace preparation --> N shard jobs --> result of the normal replay
mutant build + trace preparation  --> shard 1 --> the other shards --> result of the mutant
all jobs -----------------------------> quiet phase: scripts that need `machine`
```

| Kind | Jobs per entry |
|---|---|
| `check` | One for each of the three [compiler targets](#compiler-targets) |
| `programs` | One per package and flag set, or per `build` entry |
| `tests` | One per variant: without sanitizer and one for each sanitizer. Each has a build and a run phase |
| `lean` | One for `check-lean` and `prove`, one per mutant |
| `quint` | One for freshness and model tests, one for the invariant, one per witness, mutant and `holds` entry |
| `replay` | One for code generation freshness, trace generation and `shorten_trace`; one per shard of the normal run; for each mutant one build and one per shard |
| `scripts` | One, or a listing and one per [shard](#script-shards). None for a [covered](#covered-reference-runs) entry, only its check after the listing |

- If a dependency fails, its dependants do not run. The report lists each with `not run: <dependency>`, and the run fails. A mutant never counts as rejected because a job before it failed.
- A failed job does not stop independent jobs.
- Each mutant keeps its own private tree, build root and temporary directory. A tree has about 2 MB, so their number needs no limit. Normal model jobs keep the private copy of `specs`.

### From ready to running

| State | Thread | Next |
|---|---|---|
| waiting | none | `ready` when all dependencies passed, `not run` when one did not |
| ready | none | `running` when the reservation of the next phase is granted |
| running | one | `ready` if the job asks for another phase, else ended |

Dispatch is a procedure under the lock of `CheckRun`. It runs at the start and after each end of a phase, looks through the ready jobs in the order of [Admission](#admission), and starts each one that fits. Only then does the job go to the thread pool of size `jobs`. Each running phase holds at least one slot, so there are never more busy threads than `jobs`, and the pool has no queue of its own. The main thread waits for the end of all jobs and needs no slot.

**Phases.** The work of a job is a function or a generator. A generator does `yield Needs(...)` between two phases: the runner takes back the reservation and the thread, and the job is `ready` again with the new needs. It may continue in another thread, but always in the context (`contextvars`) of the job, so `with private_tree(...)` can span several phases. A phase takes no file lock into the next one.

| Job | Phases |
|---|---|
| Lean proof or mutant | `raven-ir` light, then `prove` heavy |
| Test variant | Build light, then the program, heavy with a sanitizer. With `--release` the build is heavy and the program light |
| Model freshness and tests | One light phase |
| Model invariant, `holds` entry | `quint compile` for the definedness review light, then `verify` heavy, with `veil` only if the engine is Veil |
| Witness, model mutant | Extraction and simulator light. Only if the simulator finds nothing: the two phases of an invariant |
| Trace preparation | One light phase |

Each phase that uses Quint opens `quint_workspace` itself. `check_model_property` keeps its name and signature for the self-tests: outside a run it goes through the phases of its generator one after another, without reservations.

**Groups.** No job waits for its shards. A group holds the jobs of one normal run or one mutant and a completion function. When its last job has ended, the function joins the results: exit codes, coverage and rejection, see [Replay shards](#replay-shards). It runs in the thread that ended the last job, before the reservation goes back and outside the lock of `CheckRun`. It may not start a command. A group also owns what its jobs share, and removes it after the function, also after a failure or an interrupt: the private tree of a mutant, and the read-only traces of an entry, whose group contains all other groups of the entry.

**One worker.** The runner uses one thread and runs the jobs in the order of registration, with dependencies first. A job with several phases continues at once, because no earlier job is left. This is the order for debugging and for the comparison.

## Admission

```python
class Needs(NamedTuple):
    slots: int = 1
    heavy: bool = False
    resources: frozenset[str] = frozenset()

class CheckRun:
    def __init__(self, jobs: int): ...
    def group(self, label, finish, parent=None) -> Group: ...   # finish(results) -> result of the check
    def submit(self, order: tuple[int, ...], label, work, *,    # order: entry, then part of the entry
               needs=Needs(), after=(), group=None) -> Job: ...
    def wait(self) -> list[Job | Group]: ...                    # starts jobs, returns after the last one
    def execute(self, argv, cwd, env, log, timeout=None): ...   # inside the phase of the calling job
    def interrupt(self): ...
```

A reservation is granted under one lock and only as a whole. It is possible if

- the slots in use plus `min(needs.slots, jobs)` are at most `jobs`,
- fewer than two heavy places are in use, or the phase is not heavy,
- none of its resources is held.

There is no call that blocks until a reservation is free. `execute` uses the one of its phase. If a command needs more than that by the table of [Weights](#weights), it is an error and the command does not start. So a job never waits for a reservation while it holds one, and there is no deadlock inside the runner. A probe with 400 random jobs of one to three phases finished with 1, 2 and 6 workers, never exceeded two heavy places and never shared a resource.

Two jobs can need the same `odin check`. The second then waits for the result of the first inside its phase. The first is already running and waits for nobody.

**Order.** Of the ready jobs the first one that fits starts, and a job that does not fit is passed over. Jobs whose next phase is heavy or needs a resource come first, then all others, each part in order of registration. So six ready heavy jobs and six ready keychain jobs occupy three threads, and a light job behind them starts at once. With one worker only the order of registration counts. No durations are stored or guessed: the simulation below gains only 3 percent from sorting by known length.

**Locks of other processes.** A phase takes a file lock only after its reservation was granted, and releases it before it ends. For Veil the order is: phase with `heavy` and `veil`, take `.checkers.lock`, date the checkers ahead, run Quint, date them again, release. The file lock now only separates two runners. The shared lock of the Quint workspace also lasts for one phase.

**Start of a child.** The first start of a new binary takes about 0.2 s on macOS. The runner therefore starts a child without its internal lock and registers it under the lock. If the run was interrupted or the replay entry was stopped in between, the new child is ended at once and the result is `cancelled`.

**Interrupt.** No new command starts, all process groups including those of grandchildren get `SIGINT`, and `SIGKILL` after 10 s. Waiting and ready jobs end with `check run interrupted`. The runner closes generators that wait for a phase, so their private trees are removed, and then the groups. The exit code is 130.

The runner normally reads the process tree with `ps`. If macOS Seatbelt denies
that executable, it walks the children of each owned process with `pgrep -P`
and looks up their process groups. The sandbox rehearsal uses the ordinary
tools and exercises the same cleanup tests as the live suite.

### Weights

| Command | Slots | Heavy | Resource |
|---|---:|---|---|
| `raven-lean prove` | 1 | yes | |
| A test program built with `-sanitize:`, and `odin-build.py test` or `run` with `-sanitize:` | 1 | yes | |
| `odin-build.py build` with `-sanitize:` | 1 | no | |
| Any compile with `-o:speed` | 1 | yes | |
| `quint verify` | 1 | yes | `veil` for Veil |
| `quint run`, `quint test`, `quint compile` | 1 | no | |
| `quint --version`, `quint veil status`, `raven-ir`, `raven-quint` | 1 | no | |
| Builds, tests without sanitizer, replay shards | 1 | no | |
| `build` of a program | from the registration | from the registration | from the registration |
| Scripts | from the registration | from the registration | from the registration |

- `command_needs(kind, argv) -> Needs` holds this table. The command line of a test program does not show its sanitizer, so `test_variant` takes the need of its second phase from the variant. A self-test compares the two for each registered variant. A Lean kind command that is not `raven-ir` is heavy, so a new Lean tool is heavy unless somebody lists it.
- The simulator keeps `--n-threads 2`, because the limits are part of the record. It has one slot, because it used 0.6 and 1.6 cores in two measured calls. All `Needs(2)` of the model and replay jobs become `Needs()`.
- `quint --version` runs once per run and executable. The check of the installation still runs for each workspace.

## Resources

| Name | Meaning | Used by |
|---|---|---|
| `keychain` | Stores or loads an item in the real keychain or Secret Service | `unlock`, `password change`, `init` with a keychain preflight other than `off`, which is the default |
| `disk-image` | Creates, mounts or detaches a real image | `folder add`, `folder unlock`, `folder lock`, `tests/hdiutil/check.py` |
| `veil` | Quint's compiled Veil checkers | `quint verify --backend veil` |
| `machine` | A quiet machine | `scripts/bench.py` |

- `machine` is not part of the admission. Such scripts run one at a time after all other jobs have ended, also after failures. Nothing has to drain in the middle of the run. The quiet phase took 0.1 to 0.2 s.
- `keychain` does not cover the cleanup of `oracle.Root.close`. It deletes accounts whose names contain a hash of the temporary data directory, so two roots never touch the same item. The experiment had such deletions next to a keychain scenario all the time.
- The rules for data safety are unchanged: real `HOME`, temporary data directories, accounts recorded in `accounts.txt`, images only in temporary directories.

### Registrations

A script entry stays an array or becomes an object. The array means: one slot, light, no resource.

```json
"scripts": [
  ["python", "-B", "tests/test_differential.py"],
  {"argv": ["python", "-B", "tests/hdiutil/check.py"], "needs": ["keychain", "disk-image"]},
  {"argv": ["python", "-B", "tests/release_scripts.py"], "heavy": true},
  {"argv": ["python", "-B", "tests/parity/cli/differential_gate.py"], "shards": true}
]
```

| Field | Values |
|---|---|
| `argv` | Required, checked like the array form |
| `needs` | Nonempty array of distinct resource names. `machine` stands alone |
| `heavy` | `true` or absent |
| `slots` | 1 to 6, default 1 |
| `shards` | `true` or absent. Not together with `needs`, `heavy` or `slots`, because each shard names its own |
| `covered_by` | Name of a check file, see [Covered reference runs](#covered-reference-runs). Not together with `shards` |

A `tests` entry gets the same optional `needs`, without `machine`. No package needs it now. An unknown field or name is an error.

A `replay` entry gets `"shards": N`, an integer from 1 to 64 that is only allowed with `"coverage": "sharded"`. The default is 6. See [Replay shards](#replay-shards). Only `replay/session_admin` sets it, to 13.

#### Properties that hold after a change

A `quint` entry gets `holds`, a nonempty array. Each element changes the specification and names a property that must then hold:

```json
"holds": [
  {"find": "m != Move_Send implies reply == \"ok\",",
   "replace": "m != Move_Send implies reply == \"ok\",\n      not(m == Move_Send and act.kind == K::Kind_Delete),",
   "property": "never_deleted"}
]
```

This shows that a witness depends on one transition: without it the counterexample is gone. The runner calls `model_property_work(entry, root, property, witness=False, mutant=element)`, so the property goes through the definedness review and Veil and must give `ok`. `find` must match once, as for a mutant. The effective record has the digest of the element.

`specs/sync_run.qnt` gets three elements with the same `find`. They are the cases of `check_witnesses.py`, which is removed:

| Property | Line added after the found one |
|---|---|
| `never_deleted` | `not(m == Move_Send and act.kind == K::Kind_Delete),` |
| `never_updated` | `not(m == Move_Send and act.kind == K::Kind_Update),` |
| `never_adopted` | `m != Move_Confirm,` |

#### Programs that Odin does not build

```json
{"name": "kinko_iroh", "build": ["python", "-B", "scripts/build-helper.py"], "heavy": true}
```

| Field of a `programs` entry | Values |
|---|---|
| `name` | Required, as today |
| `package` | An Odin package, as today. Exactly one of `package` and `build` is present |
| `build` | Command checked like `argv` of a script. It must not contain `--release` |
| `heavy`, `slots`, `needs` | Only with `build`, optional, values as for scripts. `needs` without `machine` |

The contract between the runner and the command:

- **Input.** The runner starts it in the repository root with an absolute `ODIN_BUILD_ROOT`. For a release build it appends `--release` as the last argument, and `ODIN_BUILD_ROOT` is the usual directory `release/` below the output root, as `version_env` sets it. This holds for `run --all --release`, for `program NAME --release` and so for `scripts/bench.py`. The command must fail on an argument that it does not know.
- **Output.** Exactly one line `Program: PATH` with an absolute path. The runner reads stdout and stderr as one stream, so other lines are allowed. The program must be a copy that later builds do not replace. A cache of the tool may be elsewhere below `.raven`.
- **Check.** The runner resolves the path with `resolve(strict=True)`. The result must be a regular file below the resolved `ODIN_BUILD_ROOT` that it passed, and `os.access(path, os.X_OK)` must hold. A link that leaves the root fails. The resolved path is the program.
- **Use.** `KINKO_TEST_<NAME>`, `uses` and `program NAME` work as for Odin programs. The result of `program` is the only line on stdout.
- Code that looks at packages skips these entries: the list of program packages for `vet_odin`, and the search for the adapters of a replay. `--only replay` builds such a program only if `uses` names it.

The domain names the script and pins its tools.

The existing entries have these fields. All others stay arrays.

| Script | Fields | Change in iteration 3 |
|---|---|---|
| `scripts/dev-e2e.sh`, `secrets-shell/oracle_output.py`, `peer-cli/test_oracle.py` | `keychain` | none |
| `iroh_loopback.py` | `keychain`, `slots` 4 | none |
| `differential.py --scenarios` of `admin` and `archive` | `keychain` | `covered_by` |
| `differential.py --scenarios` of `bws`, `harness` and `sync-run` | | `covered_by`, as an object |
| `folder/reference_check.py`, two entries | `keychain`, the first also `disk-image` | `covered_by` |
| `tests/hdiutil/check.py` | `keychain`, `disk-image` | none |
| `cli_differential.py` | `slots` 2. It starts six processes at a time, but uses 1.6 cores | none |
| `tests/parity/archive/test_exchange.py` | | `shards` |
| `tests/test_package_checks.py` | `heavy`, `veil` | `shards` instead of both, see [Script shards](#script-shards) |
| `sync-run/check_witnesses.py` | `heavy`, `veil` | Removed, three `holds` elements |
| `tests/release_scripts.py`, `scripts/build-helper.py --test` | `heavy` | none |
| `scripts/bench.py` | `machine` | none |
| `differential_gate.py` | `shards` | none |
| `tests/test_bench.py` in `harness.json` | | New, without a resource, for folder-archive |

A missing declaration must not go unnoticed. The runner refuses

- `scripts/bench.py` without `machine`, and `tests/hdiutil/` without `disk-image`;
- `tests/differential.py --scenarios PATH` if `scenario_needs` returns a resource for a scenario below `PATH` that the entry does not name.

`scenario_needs(case) -> frozenset[str]` in `tests/differential.py` is the only rule for scenarios. The runner and the gate import it. It finds the command with `command_name`, which skips global flags and their values.

| Resource | If the case has |
|---|---|
| `keychain` | `"keychain": true` |
| | a step `unlock` or `password change` |
| | a step `init` whose preflight mode is not `off` |
| `disk-image` | a step `folder add`, `folder unlock` or `folder lock` |

The preflight mode of a step is the last `--keychain-preflight` before `--` (with `=` or as two words), else `KINKO_KEYCHAIN_PREFLIGHT` of the step, else that of the case, else `required`. An empty value counts as `required`, as in Go. So a plain `init` needs the keychain. `lock` and `explosion` only delete the item of their own temporary directory, like the cleanup of `oracle.Root`.

For the 25 scenarios this gives `keychain` for 11, two of them also `disk-image`.

### Script shards

A sharded script supports two calls besides the normal one, which still runs everything:

```text
<argv> --list-shards      one JSON array on stdout: [{"id": "admin/sessions", "args": ["--scenario", "..."], "needs": ["keychain"]}]
<argv> <args of a shard>  runs this shard
```

- The listing is a job of its own. The runner checks it like a registration: nonempty, distinct `id`, known fields (`id`, `args`, optional `needs`, `heavy`, `slots`) and values. Everything else fails.
- Every shard is a job and must exit with 0. The list is the same for every number of workers.
- `differential_gate.py` lists one shard per file of `discover(tests/scenarios)`, with `needs` from `scenario_needs`, and one shard `parser-seed-11` with two slots. Its `id` is the path below `tests/scenarios` without the suffix.
- `--scenario FILE` calls `differential.main(["--scenarios", FILE], ...)`, so all four role combinations of a scenario stay in one process and in their order. `--parser-seed 11` calls `cli_differential` as today.
- `test_exchange.py` lists the shards of [Archive exchange](#archive-exchange). None has a resource.
- `test_package_checks.py` lists three shards, each with `--part ID`. `veil` (`heavy` and `veil`) has the tests that start the real Veil, now only `test_live_veil_rejects_an_init_with_no_states`. `lean` (`heavy`) has those that start the real Lean, now only the new `test_live_lean_cut_proof`. `runner` (light) is everything else, computed as the difference, so a new test cannot be missing in all three. A listed name that is no test, or that is in both lists, fails. Without arguments all tests run.
- In the vector mode of hosted CI the shards do what the whole script does there. The gate validates the definitions and prints the omitted comparisons. For the exchange see [Archive exchange](#archive-exchange).

## Builds

### Reuse

A normal build is identified by its resolved package path, `-o:` level, all flags, target, sanitizer and output root. A `build` entry is identified by its name, `release` and the output root; names are unique in the repository. Within a run each identity is one job, and all users depend on it. Failures are shared too. The log prints `Reused` with the command, as for `odin check` today.

These builds are never shared: another target, another set of flags, sanitizer, release (own output root below `release/`), and every build in a private tree. The build root of a mutant lies inside its tree.

The runner passes finished programs as `KINKO_TEST_<NAME>`. `oracle.build(name, release=False)` returns this path if all of these hold, and otherwise builds as before:

- `KINKO_CHECK_PROGRAM_ROOT` is set, so the script runs under the runner;
- `release` is false;
- the path is a regular file below `output_root()`.

`uses` of `cli` is `["fake_bws", "child_helper", "cli_parse"]`, so the shards of the gate build nothing. `programs` or `uses` of `archive` must name the programs that `test_exchange.py` starts (`archive_peer`), so its seven shards build nothing either. A nested `program NAME` call under the runner prints `[nested build] NAME` to stderr. The report counts these lines. The count was zero in I166 and must stay zero, so no identical build is left to remove. What repeats in the reports are the different sanitizer, target and mutant builds, and none of them can be shared.

### Compiler targets

- `vet_odin` checks `darwin_arm64`, `linux_amd64` and `linux_arm64`, each named with `-target:`. Both hosted jobs use the same target set. The 2026-12-29 decision retires Intel Mac checks.
- Checking a Darwin target on a Linux host was not tried. The first hosted run shows it.
- `odin check` skips files with `#+test`: a type error in such a file gave exit code 0. `odin build -build-mode:test` and `odin test` find it. The kind `check` therefore says nothing about these files. The kind `tests` compiles and runs them for the native platform. Native tests run on Darwin arm64. The project uses compiler and artifact checks for Linux under D03.
- Both vault adapters keep what I119 confirmed: they stay in `check` of `vault.json`, only their two generated files are normalised for the tab rule in a private copy, handwritten code gets every flag, and `check-codegen` runs before their traces are generated.

## Replay shards

- An entry with `"coverage": "sharded"` runs in `N = min(shards, traces)` shards for each number of workers. `shards` is the field of the entry, 6 without it. `traces` counts the generated and the fixed ones, so the shards are known before the traces exist. The normal run of an entry without `coverage` stays in one process with `KINKO_REPLAY_COVERAGE=1`. Its mutants use 6.
- **Order.** `prepare_replay` returns the fixed traces first, in the order of registration, then the generated ones sorted by name. So shard 1 always starts with the first fixed trace. The digest sorts by itself and does not change.
- **Split.** Shard `i` gets `traces[i::N]`. Before starting, the runner checks that the shards together contain each trace exactly once. `replay_partitions(traces, count)` is the only place with this formula. The fixed 6 in it and in `run_replay_shards`, `verify_replay` and `schedule_replay` goes away, and one function `shard_count(entry)` gives `N` to the last two.
- **`session_admin`** has `"shards": 13`: the 12 generated traces and the fixed one, each alone.
- A normal run passes if every shard exits with 0 and the joined coverage reports name the same categories and hit each of them. A missing, repeated or inconsistent report fails. This is `joined_replay_coverage`.
- **Mutants.** Shard 1 runs first. The other shards name it in `after`.
  - It finds the divergence: the stop event of the group is set, and the others end as `cancelled before start`. They have no runtime.
  - It exits with 0: the others start together. The first divergence ends the running ones and cancels the rest.
  - It ends in any other way: the others start too, and the mutant is an error whatever they find.
- A mutant is rejected only if a shard exits with 1 and prints `[violation]` or the comparison text of its adapter in `REPLAY_MISMATCH`. Exit code 2, a signal, a timeout, a decoding error or a failed build is an error, even if another shard found a divergence.
- A mutant that no shard rejects has seen every trace, as before. The change saves work only for mutants that are found.
- The flush in `src/storage/sys_posix.odin` stays. The runner sets no variable that weakens it.

## Timing report

Every command gets four times. They do not overlap, and their sum is the time from the submission of the job (first command) or the end of the previous command to the end of the command.

| Time | From, to |
|---|---|
| dependency | Submission, last dependency finished. Only for the first command of a job |
| admission | Ready, phase started. Only for the first command of a phase. Split by the first reason that blocks: `slots`, `heavy`, or the name of the resource |
| lock | Waiting for a file lock of another process, or for the same compile in another job |
| run | Start of the child, end of the child |

**CPU time.** Every command also gets `cpu`, the user plus system time of the child and of all descendants it waited for. The report has the sum for each package and kind, the total, and the share of CPU in the slot seconds. A low share means that the host was busy, a high one that the work itself is large.

### Running a command

`execute` cannot use `communicate`, because it discards the usage record of the child. It collects the child itself with `os.wait4`. One rule keeps the signals of stop, escalation and timeout away from a process number that the system may have given to somebody else:

> A child is in `self.children` exactly as long as it is not collected. `self.replay_terminated` only has children that are in `self.children`. Both change under `self.condition`, together with the collection.

`collect(child)` is the only place that collects:

1. Under the lock call `os.wait4(child.pid, os.WNOHANG)`. If the child has ended, do all of this before the lock is released: set `child.returncode` with `os.waitstatus_to_exitcode`, take `stopped = self.replay_terminated.pop(child, None)`, delete `self.children[child]`, call `self.condition.notify_all()`. Return usage and `stopped`.
2. Otherwise release the lock, sleep 0.5 ms at first and at most 50 ms, and repeat.

The order in `execute` after the start and the registration of the child:

1. `try`: if the run or the replay entry was stopped meanwhile, send `SIGKILL`. Start the timer if there is a timeout. Read `child.stdout` to its end without the lock. Call `collect`.
2. `except BaseException`, thus also for `KeyboardInterrupt`: under the lock send `SIGKILL` to the group if the child is still in `self.children`. If it was, call `collect`, then raise again. There is no blocking `wait4` here: under the lock it would stop all other jobs, and without the lock it would break the rule.
3. `finally`: cancel the timer and close `child.stdout`.

- **Timeout.** A `threading.Timer` takes the lock. If the child is still in `self.children`, it marks it as expired and kills its group. A timer that fires after the collection does nothing. The exit code is then 124 with the message of today.
- **Stop.** `stop_replay` must not call `child.poll()`, which would collect the child and lose its usage. Membership in `self.children` is enough. `finish_replay_stops` sends its `SIGKILL` under the lock to entries of `self.replay_terminated`, and by the rule none of them is collected.
- **Cancelled.** `self.cancelled_output` is set from `stopped`: true if it is not `None` and the child ended by `SIGTERM` or `SIGKILL`. Today only the last signal counts. A child that dies of `SIGTERM` at the moment of the `SIGKILL` then looks like a failure.

The separate `finally` of today, which takes the lock a second time to clean up, goes away. The other rules for stop do not change. `interrupt` does not change either: it reads the process tree without the lock and then signals the groups, because it must also reach grandchildren whose parent has ended. This ends the run.

### Contents of the report

Time in the quiet phase before a `machine` script starts counts as dependency. The end of the log shows, in this order:

1. By package: first start, last end, run time and waiting time by kind of wait.
2. By kind of check: commands, run time, CPU time, waits.
3. By resource and heavy place: time held and time somebody waited for it.
4. Use of the slots in percent, commands reused, nested builds, shards cancelled before start.
5. The ten longest jobs and the longest chain of dependent jobs.
6. `Total elapsed` as today, then failed and skipped jobs with their commands in order of registration.

The output of a command stays one block. A header names the job: `[admin tests tests/parity/admin address]`.

`KINKO_CHECK_REPORT=FILE` writes the same data as JSON with `"schema": 1`: `jobs`, `platform`, `tree`, `load` at start and end, `elapsed`, `exit`, `commands`, `outcomes`, `effective` and the sums above. The CPU fields are an addition, so the schema stays 1. `tree` is described [below](#tree-digest). The runner writes the file through a temporary file in the same directory, also after failures. It contains no output of commands. Paths are relative to the repository or start with `{build}`, `{tmp}` or `{tool}`.

`KINKO_CHECK_REPORT` must resolve to a path outside the repository, otherwise the runner fails before the first job. `.raven` is a link to the build volume, so `$TMPDIR` as set in the project rules is allowed. A report inside the repository would change `tree` for the next run.

### Comparing the work of two runs

```sh
python -B scripts/package_checks.py work OLD NEW
```

`compare` needs the same tree. `work` compares runs of different trees and never decides about success; it exits with 1 only if it cannot read a report. It also accepts a report of a failed run and prints the exit codes.

Both files hold a report or an array of them, one per runner call. `work` uses only `outcomes`, `commands`, `elapsed`, `exit` and `load`, which the reports of I166 and I174 have. It does not use `effective`, which is incomplete after a failure.

**Sums.** Only an outcome with `phases` counts. Groups, cancelled shards and jobs that did not run have none. For each entry of `phases`:

| Sum | Adds |
|---|---|
| slot seconds | `held * slots` |
| heavy place | `held` if `heavy` |
| each resource | `held` for each name in `resources` |

CPU time is the sum of `cpu` over `commands`, or `not recorded` if no command has it.

**Name of the work.** The labels are plain text and have no field for a shard, so each report first gives the names of its sharded scripts:

1. A command whose `argv` ends with `--list-shards` and whose `job` ends with ` list` belongs to a listing. Its `job` without ` list` is a base, for example `cli scripts python -B tests/parity/cli/differential_gate.py`. All runner calls of a report together give its set of bases.
2. A label that equals a base, or starts with a base and a space, becomes the base. This covers the listing and all shards. The longest base wins.
3. Otherwise, if the second word of the label is `replay`, a ` shard N` at its end is removed.
4. Every other label stays complete. Arguments such as `--seed 7 --cases 1800` are never cut.

Rule 2 is applied to a report with its own bases. A script without shards in OLD has the label that is the base in NEW, so both give the same name. Sums with the same name are added, also over several runner calls.

For rule 2 no other script of a check file may start with the complete `argv` of a sharded one. The registration refuses it. No present entry does.

**Output.** First elapsed time, slot seconds, heavy place, each resource, CPU time, load and exit codes for OLD and NEW. Then the same sums for three sets of names: in both, only in OLD, only in NEW, each with its number of names. This separates new checks from existing work, as the plan demands for the comparison with I166 and I174. A [covered](#covered-reference-runs) entry keeps its label for the check that remains, so what it saves appears in the first set.

Labels of models, Lean mutants and replay mutants contain their position. A new one in the middle of an entry therefore moves the later ones to the other two sets. The runner numbers the `holds` elements after the existing properties, and domains append.

### Tree digest

`tree` is a SHA-256 over one record for each name from `git ls-files -z --deduplicate --cached --others --exclude-standard`, sorted by bytes. Every part of a record is preceded by its length.

| Entry | Record after the name |
|---|---|
| Link, checked first | `link` and the text of `os.readlink`. Its target is not read |
| Directory with `.git`, thus a submodule such as `vendor/raven` | `repo`, its commit from `git rev-parse HEAD`, and its own `tree` |
| Other directory: submodule that is not checked out | `absent` |
| Regular file | `file` or `exec` by its execute bits, and the SHA-256 of its bytes |
| Nothing there: deleted but still in the index | `missing` |

The `tree` of the submodule replaces `git status`: it also sees a second change of a file that was already dirty. Without `.git` the runner must not ask for a commit, because Git would answer with that of kinko. The runner computes `tree` at the start and at the end. If they differ, the report has `"tree_changed": true` and `compare` fails.

## Effective inventory

`effective` is a list of records, sorted by their JSON text. Repeated records stay repeated.

| Kind | Record |
|---|---|
| `check` | Package, target, flags |
| `imports` | Selected packages |
| `programs` | Package, flags; for a `build` entry `name`, `build` and `release` |
| `tests` | Package, sanitizer, flags, number of tests |
| `lean` | Kernel, extracted file, proof; for a mutant also the digest of its registration, the theorem and `rejected` |
| `quint`, freshness | Specification, kernel, extracted file. One per file that `raven-ir check-quint` confirmed |
| `quint`, tests | Specification, main, names of the tests that passed |
| `quint`, property | Specification, main, step, property, engine that decided, verdict, limits and seed of the simulator, explored states for Veil, digest of the mutant or `holds` element, digest of the definedness review or `null` |
| `replay`, normal | Adapter, `codegen_checked` with the path of the `raven.model.json` or `null`, samples, steps, seed, number of generated and of fixed traces, digest of both together, coverage categories |
| `replay`, mutant | Adapter, digest of the mutant, digest of the traces offered, `rejected` |
| `scripts` | `argv`, shard `id`, and each `[effective]` line of its output. For a covered entry `argv` and `covered_by` |

- The number of tests comes from the line of Odin's test runner. `(?m)^Finished (\d+) tests? in ` must match exactly once with at least 1. Odin prints `Finished 1 test in` for a single test.
- For model tests the runner calls `quint test` with `--out` and reads the report: `stage` is `testing`, `errors`, `failed` and `ignored` are empty, and `passed` names at least one test. Quint itself also ends with exit code 1 for a module without tests.
- All traces offered to the shards are in the digest, the fixed regression traces included. A mutant has the same digest as the normal run of its entry.
- The digest of the traces is a SHA-256 over the sorted SHA-256 values of the `states` of each trace. Whole files cannot be compared: two runs with the same seed gave identical states for all eight models, but different bytes because of the time in `#meta`.
- A script can print `[effective] {JSON object}`. `differential.py` does so for each scenario (name, steps, role combinations, deviation uses), `cli_differential.py` for its counts and digest, `test_exchange.py` for the `distinct` and `reads` of each part. Their sums must be 3,159 and 60,000. The runner refuses an invalid line.
- A record is written only after success. Reuse, shard numbers, cancelled shards, times and worker counts are not part of it. A reused compile check gives one record per registration.

```sh
python -B scripts/package_checks.py compare "$TMPDIR/one.json" "$TMPDIR/six.json"
```

`compare` exits with 0 if schema, platform, `tree` and `effective` are equal, no tree changed during its run, and both runs have exit code 0. Otherwise it prints the differences and exits with 1. It prints wall time, load and worker count of both runs.

## Expected result

A discrete simulation used the phases and dependencies of the three measured reports. With the present rules it gives 972, 1,420 and 1,569 s. The two real six-worker runs behind the last two needed 1,429 and 1,574 s, so the model fits. Then the changes W1 to W9 were applied to the same durations.

| Durations from | Elapsed now | With W1 to W9 | Slot seconds | Heavy place held | `keychain` held |
|---|---:|---:|---:|---:|---:|
| One-worker run | 972 s | 796 s | 4,517 | 1,426 s | 479 s |
| Six-worker run | 1,420 s | 1,155 s | 6,674 | 2,015 s | 802 s |
| Reviewed run | 1,569 s | 1,289 s | 7,428 | 2,222 s | 942 s |
| **Limit for 900 s in total** | | **838 s** | **5,028** | **1,676 s** | **838 s** |

This is a forecast from before the changes. The [measured result](#measured-result) is better, because the host was less busy. The forecast says two things:

- The checks fit into 900 s if six workers inflate their durations by at most about 10 percent compared with one worker. The whole suite would then take about 860 s.
- At the load of about 50 of the measured runs they do not fit. The heavy places alone would need 1,008 to 1,111 s. No order of jobs changes that, only less work or a less busy host.

The new checks of this iteration need room too. Each domain reports the slot, heavy and keychain seconds of its new checks to the integration step.

If the measurement misses the target, A3 stays open. The integration step then reports the share of CPU time, the `work` output and the ten longest jobs, and does not change the target or remove a check. The next steps, in this order:

1. The answer to the [question for the user](#question-for-the-user).
2. Split the two `-o:speed` builds of `tests/release_scripts.py` from its light tests with `--list-shards` (cli-delivery). The proportion was not measured.
3. Further long derivation tests of `admin` in tests of their own, so that both sanitizers end earlier. This shortens the longest job, not the work.

### Measured result

The finished iteration 3 meets the target with the live gate at `-o:none`. All runs used six workers on Darwin arm64 and exited with 0.

| Run | Whole suite | One-minute load, start to end |
|---|---:|---:|
| I194, first | 564.15 s | 10.62 to 14.90 |
| I194, repeated | 560.11 s | 8.09 to 9.69 |
| I204, audit | 484.03 s | 4.09 to 5.10 |

The loads are far below the 50 or so behind the slower forecasts. No run shows how long the suite takes at such a load now.

### Question for the user

May the live gate and `scripts/dev-e2e.sh` test the shipped `-o:speed` build of `kinko` instead of a `-o:none` build?

| Durations from | W1 to W9 | With the shipped build | `keychain` held |
|---|---:|---:|---:|
| One-worker run | 796 s | 720 s | 133 instead of 479 s |
| Six-worker run | 1,155 s | 1,022 s | 227 instead of 802 s |
| Reviewed run | 1,289 s | 1,128 s | 247 instead of 942 s |

Three scenarios passed with such a build: `doctor-basics` took 5.9 instead of 67.7 s, `archive/refusals` 4.9 instead of 59.1 s and `bws/preflight` 3.6 instead of 45.5 s. The gate would compare the program that users get, with the same key derivation. The unit tests would keep `-o:none` and both sanitizers.

`AGENTS.md` and the workflow constraints allow `-o:speed` only for release checks, benchmarks and shipped binaries. This design therefore does **not** use it. The question is recorded in [pending-optimized-live-gate.md](../user-qa/pending-optimized-live-gate.md). Implementation does not wait for the answer. The table is a projection for the busy host of iteration 2. The target is met without the change, and nobody has measured the saving at the loads of the [measured result](#measured-result).

## Acceptance measurement

All three runs use the final tree of the integration step on the same Darwin arm64 host, in the foreground. The integration step starts no other check meanwhile. Work of others on the host is accepted: do not wait for a quiet machine and do not stop foreign processes.

```sh
mkdir -p .raven/tmp && export TMPDIR="$(cd .raven/tmp && pwd -P)"
run="$(mktemp -d "$TMPDIR/acceptance.XXXXXX")"
export KINKO_CHECK_HEAVY_LIMIT=2
KINKO_CHECK_JOBS=6 mise run model    # fills Quint's checker cache for all runs
KINKO_CHECK_JOBS=1 KINKO_CHECK_REPORT="$run/one.json" mise run -j 1 test
KINKO_CHECK_JOBS=6 KINKO_CHECK_REPORT="$run/six.json" mise run -j 1 test
KINKO_CHECK_JOBS=6 KINKO_CHECK_REPORT="$run/repeat.json" mise run -j 1 test
python -B scripts/package_checks.py compare "$run/one.json" "$run/six.json"
python -B scripts/package_checks.py compare "$run/one.json" "$run/repeat.json"
python -B scripts/package_checks.py work OLD "$run/six.json"    # OLD: the reports of I166 and I174
```

`mise run test` starts the runner several times (`imports`, `check`, then the rest). With `KINKO_CHECK_REPORT` set, each run adds its report to the file: the file holds a JSON array, and `compare` compares the arrays element by element. The caller uses a new file name for each suite. The runner removes the variable from the environment of its children, so that nested calls and self-tests write no report. `run --all --release` uses the same scheduler and report.

A3 is closed if

1. all three suites exit with 0 and both `compare` calls exit with 0;
2. mise prints at most 900 s for the whole suite in **both** six-worker runs. The slower one counts;
3. the inventory contains at least the baseline below plus every new check of this iteration;
4. the one-minute loads at the start of the runs differ by at most 3. If they do not match, repeat the run whose load differs;
5. a difference of more than 10 percent between the two six-worker runs is explained with the CPU share and the waits;
6. the matrix quotes load, waits by kind, build reuse, slot seconds and serialized time of each run, and the `work` comparison with I166 and I174.

| Baseline (I166) | Count |
|---|---|
| Effective package checks | 442 |
| Test variants | 53 |
| Lean kernels, rejected mutants | 11, 63 |
| Veil results, each with explored states | 11 |
| Expected violations | 104 |
| Replay adapters, rejected mutants | 11, 55 |
| Scenarios in four role combinations | 25 |
| Parser comparisons, seeds 7 and 11 | 2,897 and 2,888 |
| Archive exchange | 3,159 distinct inputs, 60,000 reads, two directions |

The number of records changes for known reasons, and `compare` is not used across trees. Shards of the exchange and of the self-tests add records, `holds` gives three `quint` records for one script, and the seven covered entries have one record each instead of the lines of their scenarios. The integration step checks the table against `effective`.

A run stopped by a failure or a timeout is no measurement. Its log is kept and named.

## Runner self-tests

All in `tests/test_package_checks.py`, with fake children and events instead of sleeping where possible. The first table is new in iteration 3, the second one exists and stays, with the changes named here: the simulator now has one slot, and the shard tests also use other counts than 6.

| Area | Test | Fails if |
|---|---|---|
| Coverage | Parts of the exchange from `parts(6)`, with one part dropped, repeated or cut by one input | It is accepted. The parts must sum to 3,159 inputs and 60,000 reads |
| Coverage | Listing of the exchange, live and in vector mode | The `id` list differs from `interchange` and `corpus-1` to `corpus-6`, or from `interchange` and `corpus` |
| Coverage | `--interchange` and `--corpus all` in vector mode with an `ORACLE` and `ORACLE_BIN` that do not exist; `--corpus 3` in vector mode | One of the first two fails, starts an oracle, or prints other omission lines than those of the [table](#archive-exchange); or the last one passes |
| Coverage | `replay_partitions` with 1, 6, 13 and 64 shards, and more shards than traces | A trace is missing or repeated, a shard is empty, or `session_admin` does not get 13 shards with one trace each |
| Coverage | 13 shards where one category is hit in only one shard; then without this shard's report | The first does not pass, or the second does |
| Coverage | `shards` of a replay: 0, 65, `true`, without `coverage` | It is accepted |
| Coverage | Mutant with fixed traces: the fake adapter diverges only on the fixed one | Another shard than 1 starts, or the digest of the offered traces lacks one |
| Coverage | Mutant that only the last shard finds; mutant that no shard finds | The first is not rejected, or the second passes or skips a trace |
| Coverage | Shard 1 with exit code 2, a signal or a timeout, and another shard with a divergence | The mutant counts as rejected |
| Coverage | `holds`: property that holds after the change; that still fails; `find` that matches twice; unknown field; empty array | The first fails, or one of the others passes |
| Coverage | `covered_by` with all scenarios listed; with a missing scenario; with a failed listing; in a run without `cli`; on another script | The command starts in the first case, does not start in the fourth, or one of the others passes |
| Coverage | Parts of `test_package_checks.py` | Their union is not the list of all tests, a test is in two parts, or a listed name is no test |
| Coverage | Proof of a mutant, cut after the named theorem, with a fake Lean: the theorem fails; it holds and the file passes; only an earlier theorem fails; an error on the line after the cut | The first is not a rejection, or one of the others is |
| Coverage | `theorem_end` before a doc comment over one and over several lines, a nested comment, `@[simp]`, `set_option ... in`, all of them together, `end`, and the end of the file; a proof whose last line ends with `/- ... -/` | It keeps one of these lines, or drops a line of the theorem |
| Coverage | All Lean mutants of the real check files, only cut | The last line kept is blank, starts with `@[` or `/-`, or ends with `-/` or ` in`; or the file has no newline at its end |
| Coverage | `test_live_lean_cut_proof`, with the real `raven-lean` in a `private_tree`. The proof has a true theorem, then a comment, `set_option linter.unusedSimpArgs false in`, a doc comment over two lines, `@[simp]` and a second theorem | The cut file does not pass with exit code 0, or `expect="theorem"` accepts it. The same for `1 + 1 = 3` in the first theorem, if it is not rejected. The third case keeps the true theorem and cuts at `last - 1`, with a newline at the end and the span up to `last`: it must exit with 1, and `expect="theorem"` must still refuse it |
| Isolation | Test variant with a sanitizer whose build waits for an event | It holds a heavy place during the build, or none during the run |
| Isolation | Two variants of one package at the same time | They share the program path or `TMPDIR` |
| Isolation | Test variant whose build fails | The program starts, or a test record exists |
| Isolation | Need of the second phase for each registered variant, with and without `--release` | It differs from the [weights](#weights) |
| Isolation | `unguarded_oracle` with a missing guard, a guard that exits with 97, a missing binary, each twice and after `cache_clear()` (in `tests/test_oracle.py`) | It returns a path |
| Isolation | `Root.run` with a fake `ORACLE_BIN` for `version`, and with `HOME` in `env` (in `tests/test_oracle.py`) | The first does not start with the real `HOME`, or the second starts. The existing quick benchmark of `harness.json`, `tests/test_differential.py` and `test_missing_live_oracle_is_an_error_by_default` stay unchanged and must pass |
| Interruption | Rejection by shard 1, then the group ends | A waiting shard started, has a runtime, or its private tree stays |
| Interruption | Interrupt between build and run of a variant, and while shards wait for shard 1 | A program starts, a directory stays, or the exit code is not 130 |
| Interruption | `execute`: exit code 3, child with a busy grandchild, timeout, stopped shard, child that closes stdout and lives on | The code is not 3, `cpu` lacks the grandchild, the code is not 124, the usage is lost, or it returns before the end |
| Interruption | `execute`: `KeyboardInterrupt` and another exception while stdout is read | A child stays in `children` or `replay_terminated`, lives on, or its stdout stays open |
| Interruption | Children that end at the moment of stop, escalation to `SIGKILL` and timeout. `send` checks under the lock that its target is in `children` | A signal goes to a collected child, an entry stays, or a child that died of `SIGTERM` after its stop does not count as cancelled |
| Reuse | Shards of the gate and of the exchange with programs from `uses` | A shard builds, or `nested_builds` is not 0 |
| Reuse | Two entries with one build identity next to a test variant of the same package | The program is built twice, or the variant reuses it |
| Report | `work` with a script that is sharded in only one report, in both, or whose listing failed; a script with `--seed 7 --cases 1800` and one with `.` at the end; replay shards 1 and 6; groups and cancelled shards without `phases`; a single report and an array; a new and a removed job; reports without `cpu`, `effective` or `slot_seconds` | A name is cut wrongly, a script or its listing is in the wrong set, a sum is wrong, or it fails |
| Report | A sharded script and another one whose `argv` starts with its complete `argv` | The registration accepts it |

The new tests in `tests/test_oracle.py` replace `ORACLE` and `ORACLE_BIN` by private files or start a Python child. They never read the real oracle and have no vector-mode skip. The only live tests there stay `test_reference_version` and `test_completion_can_receive_a_config_flag_as_a_word`, because the [rehearsal](design-odin-cli-delivery.md#rehearsal-of-the-hosted-run-d06) requires exactly these two to fail without the oracle. Shard `runner` of `test_package_checks.py` gives the same result with `KINKO_CI_ORACLE_MODE=vectors`.

Present tests:


| Test | Fails if |
|---|---|
| Two jobs with the same resource, a third with another one | The first two overlap, or the third has to wait |
| Heavy cap with six workers | More than two heavy commands run, or a light command waits although four slots are free |
| Lock order: a Veil job and two heavy scripts that use Veil | They do not finish within 5 s. The version before this change fails |
| Six ready heavy jobs and six ready keychain jobs that wait for an event, then one light job that sets it, with six workers | The light job does not start at once, or more than six threads are busy |
| Six replay entries with six shards each, then a heavy and a keychain job | One of the two waits for the end of all replays, a completion function runs twice or never, or it can start a command |
| Job with three phases: light, heavy with `veil`, light | It keeps slot, thread or resource between phases, loses its context, or its private tree is gone |
| Simulator without a counterexample | The job holds its slot while it waits for Veil |
| Command that needs more than its phase holds | It starts, or waits |
| Failed shard, failed mutant build, stopped group | Traces or the private tree stay behind |
| `machine` script with a failing and a slow job | It starts before all others have ended, or does not run after the failure |
| Dependencies: more waiting jobs than workers | A free light job does not start while others wait for a program |
| Failed program | Its tests run, or are missing in the report, or the exit code is 0 |
| Failed preparation of a replay | A mutant counts as rejected |
| Classification of commands | A Lean proof, a sanitizer test, an `-o:speed` compile or a Veil call is light. `quint --version`, `raven-ir`, or a sanitizer build is heavy. The simulator has more than one slot |
| Registrations: each field with a wrong value, `machine` with another name, `shards` with `needs` | It is accepted |
| `programs`: `package` and `build` together, neither, `heavy` with `package`, `--release` inside `build`, `needs` with `machine` | It is accepted |
| `build` command: no `Program:` line, two lines, relative path, missing file, directory, file without execute permission, link out of the root, exit code 1 | The build passes |
| `build` command in `run --all --release` and `program NAME --release` | `--release` is not the last argument, the root is not `release/`, the normal build is reused, or stdout has more than the path |
| `build` entry next to a replay and a `check` entry | `vet_odin` or the search for adapters fails, or `--only replay` builds it without `uses` |
| Inventory of the real check files | One of the scripts in [Registrations](#registrations) lost its resource |
| `scenario_needs`: `init` without a mode, with `off` or `best-effort` in the case, step or option, `["--path", "X", "folder", "unlock", "p"]`, `folder lock`, `["--path", "unlock", "status"]`, only `"keychain": true` | A resource is missing or too many |
| Compiler targets on each host name | One of the three supported targets is missing or checked twice |
| Shard list: empty, repeated `id`, unknown field, invalid JSON, exit code other than 0 | It is accepted |
| Shards of the gate | The set differs from the files below `tests/scenarios` plus the parser seed |
| Build identity: two jobs, one package; then other flags, sanitizer, release, private tree | The first pair builds twice, or any other pair is shared |
| `oracle.build` under the runner, outside it, with `release`, with a path outside the output root | It returns the wrong program |
| Replay with a bad trace, a missing category, a missing shard report, a trace assigned twice or never | It passes |
| Replay mutant with exit 2, signal, decoding error or timeout | It counts as rejected |
| Replay mutant stopped before a shard starts | The shard has a runtime, or its child stays alive |
| Same registrations with 1, 2 and 6 workers and random delays | `effective` or the order of the failure report differs |
| `compare` with a missing record, a repeated record, another tree, a tree that changed, a failed run | It exits with 0 |
| Records: one run without freshness, model tests, code generation check or one fixed trace | `compare` exits with 0 |
| Test output with 1 test, 2 tests, no line, two lines; model test report without a test | The number is wrong, or the last three pass |
| `tree` of a scratch repository: link to a directory, dangling link, submodule, changed and changed again file in it, submodule not checked out, deleted file, execute bit | It fails, or a change keeps the digest |
| Report path in the repository, and through `.raven` | The first is accepted, or the second is refused |
| Waits: job with a dependency, a full heavy place and a file lock | A wait is counted as run time, or in the wrong column |
| Interrupt during waiting, between two phases, starting, running and in the quiet phase | A child, grandchild or private tree survives, or the exit code is not 130 |

The existing tests of verdicts, definedness, Veil environment, checker protection, import rules, sanitizer variants, release flags and theorem location stay.

This area has no Quint model, Lean theorem, replay adapter, slap type or on-disk format of kinko. The scheduler is Python code of the build, and its invariants (two heavy places, one user per resource, no hold-and-wait) are covered by the tests above. Domain owners keep their invariants, proofs, adapters and mutants.

## Repository policy (T31)

`tests/repository_policy.py` keeps the two rules of `repository_policy_test.go`: at most 1,000 lines per source file and no Bitwarden SDK. Go files and module files stay forbidden. The iteration adds:

| Rule | From |
|---|---|
| `.rs`, `Cargo.toml` and `Cargo.lock` only below `helper/kinko-iroh/`. The 1,000-line limit also holds for `.rs` | this document |
| No Bitwarden SDK in `Cargo.toml` and `Cargo.lock` | this document, the counterpart of `TestDefaultBuildHasNoBWSSDKDependency`, which reads `go.mod` and `go.sum` |
| `platform_findings` with its cases | [platform-cleanup](design-odin-platform-cleanup.md#guard-against-reintroduction) |
| The vendor term `iroh` below `src/sync` | [sync-run](design-odin-sync-run.md) |

**Cargo files.** `cargo_findings(name, source)` parses both files with `tomllib` and visits every key and every string. It reports a match of the existing `SDK` expression, `bitwarden` in any case, and a dependency or package with the name `bws`. This covers renamed dependencies (`package = "..."`), tables per target, `[patch]`, and Git or registry addresses. A file that is not valid TOML is a finding. Cases in `tests/policy_cases/cargo`: `bad_` for a name in the lock file, a name in `Cargo.toml` only, `bws-sdk` for one target, a renamed dependency, a Git address in each file and invalid TOML; `good_` for a manifest and a lock file with `iroh`.

Two more rules come from [cli-delivery](design-odin-cli-delivery.md#review-of-cleanup-and-model-instructions-a7): the guard for model commands and the optional Rust pin comparison. The helper pins Rust in `helper/kinko-iroh/rust-toolchain.toml`. If mise also declares Rust and the toolchain file exists, it must provide a matching channel.

Each new rule gets a `bad_` and a `good_` case in `tests/policy_cases`. The work package `platform-cleanup` writes all rules and cases once, so no other package edits these files.

**Review of `vault_replace`.** `platform-cleanup` removes `|| ODIN_OS == .Windows` from the coverage row `unsynced`. This is correct: the row becomes stricter, the names of the categories stay, and Darwin already hits it.

## Migration records (A12)

The plan, the matrix and the manifest move together from `impl-plans/active` to `impl-plans/completed` when the migration closes. `tests/documentation.py` reads the first two only from `active`, so the policy failed after the move (I207).

### Selection

```python
RECORDS = ("odin-migration.md", "odin-migration-parity.md", "odin-migration-packages.json")

def record_directory(root) -> Path: ...  # impl-plans/active or impl-plans/completed, relative to root
def link_findings(root, records): ...    # yields "path:line: problem"
```

`record_directory` replaces the constants `PLAN` and `MATRIX`. It looks with `is_file()` for the three names in both directories below the given root. One directory must have all three and the other none. Everything else is a `ValueError`, tested in this order:

| Layout | Message |
|---|---|
| A name is in both directories | `duplicate migration records in impl-plans/active and impl-plans/completed: NAMES` |
| Both directories have records, but no name twice | `mixed migration records: NAMES in impl-plans/active, NAMES in impl-plans/completed` |
| A name is in neither directory | `missing migration records: NAMES` |

`NAMES` is sorted and joined with `, `. `read_facts(root)` reads the plan and matrix from this directory and raises the error. `findings(root)` calls `record_directory` first, yields the message as its only finding and stops, so `tests/repository_policy.py` prints one clear line, still applies its other rules and exits with 1. Errors for an unreadable or empty source stay as they are.

The manifest counts although this script does not read it. `check_uses` in `scripts/package_checks.py` takes the manifest from `active` and otherwise from `completed`. With exactly one complete set, both scripts use the same directory. `package_checks.py` does not change. Other files, such as the checkpoint reviews beside the manifest, do not count.

### Links

`findings(root)` also yields the results of `link_findings`. It reads `impl-plans/README.md`, all `design-docs/**/*.md`, the plan and the matrix. In the lines from `blocks`, which skips fenced blocks, it takes each link target `\]\(([^()\s]+)` whose file name is in `RECORDS`:

- The path, resolved from the directory of the document, must be the record in the selected directory. Otherwise: `stale migration record link TARGET`.
- A fragment must be a heading of that record. Otherwise: `unknown heading in migration record link TARGET`. The anchor is the heading without link targets, in lower case, without all characters except word characters, spaces and hyphens, and with a hyphen for each space. A repeated heading gets `-1`, `-2` and so on. Headings in fenced blocks do not count.

Links in code spans count too, so quote an old link in a fenced block. A path in plain text or in a code span is no link and is not checked. This keeps `git show 79af785:impl-plans/active/...` in the plan valid.

### The move

Links from the records to designs and to each other do not change, because both directories have the same depth. This program, run from the repository root, moves the three files and changes the link targets in the index and in `design-docs`. With the two names swapped it restores every byte:

```sh
python -IB - active completed <<'PY'
from pathlib import Path
import re
import sys

old, new = sys.argv[1:]
plans = Path("impl-plans")
records = ("odin-migration.md", "odin-migration-parity.md", "odin-migration-packages.json")
if any((plans / new / name).exists() or not (plans / old / name).is_file() for name in records):
    sys.exit("the records are not complete in one directory")
for name in records:
    (plans / old / name).rename(plans / new / name)
names = "|".join(map(re.escape, records))
target = re.compile(rf"(\]\((?:[^()\s]*/)?){old}/(?={names})".encode())
for path in (plans / "README.md", *Path("design-docs").rglob("*.md")):
    data = path.read_bytes()
    changed = target.sub(lambda match: match[1] + new.encode() + b"/", data)
    if changed != data:
        path.write_bytes(changed)
PY
```

After each run `python -B tests/repository_policy.py` must exit with 0. It names a link that was forgotten.

- **Integration** runs it in the tree, starts the complete suite, and runs it again with `completed active` before the step ends, also after a failed suite. `scripts/dispatch.py` of the workflow still reads the manifest in `active` once more before the audit. An attempt that finds the records in `completed` restores them first.
- **Audit** runs it once for good, moves the row of the index from "Active Plans" to "Completed Plans" and stages both sides of the renames.

`.riela/` keeps naming `active` and is not checked.

### Tests

They run in `facts_self_test`, which `tests/repository_policy.py` calls through `documentation.self_test`. The small tree gets the manifest, the files of `DOCUMENTS`, an index, a design and a note in `user-qa`, each of the last three with links to the records, one with a fragment.

| Case | Expected |
|---|---|
| All present cases of `read_facts`, once with the records in `active` and once in `completed` | The same `Facts` and the same `ValueError` cases |
| Correct links in each layout | `findings` is empty |
| The design says `Closes A2.` with A2 among the open findings, in each layout | Exactly the same finding, with path and line |
| Records in `completed`, links to `active`, and the reverse | One stale link for each link, in the index, the design and the note |
| A fragment without a heading; a repeated heading with `-1`; the same wrong link in a fenced block | Finding; none; none |
| No record; only the plan; no manifest | `missing`, with the names |
| Plan in one directory, matrix and manifest in the other; only the manifest in the other | `mixed` |
| Complete set in one directory and the plan, or everything, in the other | `duplicate` |

Each rejected layout is tested with `findings`, which must yield exactly the message, and with `read_facts`, which must raise it. The tests with a complete set and one more record fail for a selection that simply prefers one directory.

## Timing note (A14)

`design-docs/user-qa/pending-optimized-live-gate.md` calls the missed target current and the savings certain. Title, status, category, question and alternatives stay, and the decision stays pending. The changes:

| Place | New content |
|---|---|
| Background, last sentence of the first paragraph | "The full test suite meets its target of 900 seconds under this rule. With six workers it took 564.15 and 560.11 s (I194) and 484.03 s (I204), at one-minute loads between 4 and 15." |
| Background, text before the table | "The [verification design](../specs/design-odin-verification.md#question-for-the-user) has an older projection. It was simulated from runs of iteration 2 at loads between 27 and 58, before the changes of iteration 3 were measured. It covers only the part of the suite that the check runner controls, so its figures cannot be compared with the measured times above:" |
| Background, sentence after the table | "The limit for this part was 838 s. The suite was not measured again at such a load." |
| Alternatives, first row | "No change of the rule. The target is met, and the gate stays the slower of the two" |
| Impact | "The simulation projects a saving of 76 to 161 s on a busy host and a shorter use of the real keychain. The saving was not measured, and the target does not depend on it." |
| Awaiting | "The user's choice. No work waits for it. Until then the live gate and `dev-e2e.sh` test the `-o:none` build." |

## Blank lines (A15)

Remove the last byte, a surplus newline, from each of these files and nothing else:

- `tests/parity/foundation/json_outline_test.odin`
- `tests/parity/sync-plan/state_memory_test.odin`
- `tests/parity/sync-plan/test_memory_mutants.py`

`git diff --numstat` must show `0 1` for each, and `git diff --check ae1971b` must exit with 0 for the whole change.

## Shared interfaces

### Offered

| To | Interface |
|---|---|
| All areas | The fields `argv`, `needs`, `heavy`, `slots`, `shards`, `covered_by` for scripts, `shards` for sharded replays, `holds` for models, `needs` for tests, `build` with `heavy`, `slots` and `needs` for [programs](#programs-that-odin-does-not-build); the resource names; the listing of shards; `[effective]` lines. Check files without the new fields stay valid |
| All areas | `KINKO_TEST_<NAME>` for programs in `programs` and `uses`. `oracle.build(name)` returns the same program under the runner |
| sync-iroh | `tests/iroh_loopback.py` needs `["keychain"]` and no quiet machine. `scripts/build-helper.py --test`, the only way to run `cargo test`, is `heavy`. The helper is a program with `build`; `tests/iroh_loopback.py --bench` takes it with `--release`. Both one-shot models and adapters use the usual fields |
| sync-run, folder-archive, platform-cleanup | Focused runs as before, for example `run folder --only replay`, with the same shards as in the full suite |
| cli-delivery | `KINKO_CHECK_REPORT` and `compare` for evidence. The exit codes and the vector mode do not change |
| folder-archive, sync-run, sync-iroh | Two fields at the end of `oracle.Result`, both with a default: `cpu_seconds: float = 0.0`, user plus system time from the same `wait4` as the peak, then `footprint_bytes: int = 0` for [sync-iroh](design-odin-sync-iroh.md#memory-by-role), see the [contract](design-odin-migration.md#checks). `_reap` keeps its result for `iroh_loopback.py`; its loop moves to `_collect`, which returns the whole usage record. `Root.run(..., poll: float = 0.002)` and `Trial.command(step, program, *, timeout=oracle.DEFAULT_TIMEOUT, poll: float = 0.002)`. Defaults keep the behaviour of all present callers |
| folder-archive | The [split of the exchange](#archive-exchange) with its IDs. `tests/test_bench.py` in `harness.json`, entered together with that file |
| sync-run, sync-iroh | Benchmarks are not part of `mise run test`. They run one at a time and not beside a check run of this checkout. Foreign load is allowed. A benchmark in a check file needs `machine` |
| cli-delivery | Hosted runs print the same report. In vector mode the exchange has two shards with the omission lines in [Archive exchange](#archive-exchange), the gate shards validate definitions, and covered entries add no omission lines of their own, so the expected number of omission lines changes. `malformed archive comparisons` still appears once with 3,159. `omitted_live` does not change |
| Integration step | The [acceptance measurement](#acceptance-measurement), `work` and the limits for new checks |
| cli-delivery, integration, audit | `documentation.record_directory(root)` and the check of links to the records. A wrong layout or link fails lint |
| Integration, audit | The steps of [the move](#the-move) |

### Needed

| From | Interface |
|---|---|
| All areas | Resource needs, heavy scripts and the summed run time of each new check, in its registration or integration request. A script must not start a second runner for a program that its check file can name in `programs` or `uses` |
| All areas | Programs, fixtures and accounts in private directories. A check must not depend on the order of other checks |
| sync-iroh | The script that builds `helper/kinko-iroh` offline, accepts `--release` and prints `Program: PATH`, and the `programs` entry `kinko_iroh` in its check file |
| cli-delivery | Cargo on each hosted job that builds the helper. These are the macOS job (`mise run test` in vector mode, the release safety check, smoke) and the archives job. Both prepare Rust already. The Linux job runs only `mise run vet`, the compiler checks for the three targets. It builds and runs no program and needs no Cargo |
| cli-delivery | The entry `fresh archive base comparisons: 1` in `tests/vectors/ci-omissions.json`. `delivery-evidence` writes it from the start, see the [contract](design-odin-migration.md#work-packages-of-iteration-3) |
| cli-delivery | `scripts/check_run.py` stays in the cache key of `.github/workflows/verify.yml`. Neither the workflow nor `mise.toml` needs a change for iteration 3 |
| cli-delivery, folder-archive | The two [test changes](#requests-to-the-owners) |
| sync-run | Consent to replace `check_witnesses.py` by `holds`. Its three cases and guards stay |
| folder-archive, admin | No new check with `machine`. Measurements of memory and time belong to `mise run bench` |
| Serial contract | The work package `check-runner-3` is the only writer of the files in [Files](#files). Of `tests/checks/` it writes the files that [Registrations](#registrations), [`holds`](#properties-that-hold-after-a-change) and the replay shards name: `admin`, `archive`, `bws`, `folder`, `foundation`, `harness` and `sync-run`. `harness` and `sync-run` go to later packages afterwards. `tests/test_differential.py` goes to folder-archive for the one test that its design names. `tests/cli_differential.py` and `differential_gate.py` go to cli-delivery, which changes their omission lines |
| Serial contract | `scripts/bench.py` and `tests/test_bench.py` belong to folder-archive in this iteration, as [its design](design-odin-folder-archive.md#shared-interfaces) says. `check-runner-3` does not edit them. Order: first `Result.cpu_seconds` and `poll` in `tests/oracle.py` and `tests/differential.py`, then folder-archive. The entry of `tests/test_bench.py` in `harness.json` lands with that file |
| Serial contract | The owner of `scripts/bench.py` and the comment of `ORACLE_BIN` in `design-odin-migration.md`. Both are corrected there |

Iteration 4 needs from the others:

| From | Interface |
|---|---|
| Serial contract | One package for A12, A14 and A15. It writes `tests/documentation.py`, the timing note and the three test files. `tests/repository_policy.py` needs no change. No other package writes these files |
| cli-delivery | Its section on [status statements](design-odin-cli-delivery.md#status-statements-a11) stays valid. Only the source of plan and matrix changes |
| Integration | The complete suite once with the records in `completed` and the edited links |
| Audit | The permanent move and the index |

### Cases without a Go value

`scripts/bench.py` demands `go_ns` for a case with `program`. The one-shot transfers of sync-run have no counterpart in Go, so a case may instead have

```json
{"name": "one-shot", "program": "bench_sync_run", "labels": ["push-plan-1000"], "no_reference": "Go has no one-shot transfer"}
```

- Exactly one of `go_ns` and `labels` with `no_reference` is present. `labels` is a nonempty list of distinct names, `no_reference` a nonempty reason.
- The printed labels must equal `labels`, as they must equal the keys of `go_ns` today. The report shows the reason in place of the ratio.
- `tests/test_differential.py` has a case for each wrong form.

## Decisions

| No. | Decision | Reason |
|---|---|---|
| 1 | Named resources instead of exclusive scripts | Only the benchmark needs a quiet machine. This narrows finding TS-02, which ran keychain, disk image and timeout checks alone. The real keychain and images keep one user at a time, and the timeout checks passed under load |
| 2 | Heavy commands take one slot | The limit of two protects the memory. The second slot only kept light work waiting |
| 3 | The Rust simulator and `raven-ir` are light | They are not in the project's list of heavy tools. The simulator used 0.6 and 1.6 cores, so one slot is enough |
| 4 | Resources are declared in check files, not guessed from names | The patterns stopped the whole machine for 19 scripts that need no quiet machine. The owner knows what a check uses. The runner still refuses known mistakes |
| 5 | Six replay shards for every number of workers, 13 for `session_admin` | Both measured runs then start the same commands. Twelve shards were not faster for many short traces. The traces of `session_admin` are few and differ by more than 10 s of CPU |
| 6 | Shards of the gate by scenario | The four role combinations of a scenario compare with each other and must stay together. Scenarios are independent |
| 7 | The candidate of the gate stays at `-o:none` | Argon2id is slow there, but the project uses `-o:speed` only for release checks and benchmarks |
| 8 | No stored durations | They gain 3 percent and add state that can differ between runs |
| 9 | Threads only for admitted phases, generators for jobs with several needs, groups instead of parent jobs | A pool of six threads that block for a reservation is full after six heavy jobs, and light work waits again. One thread per job would mean hundreds |
| 10 | The rule for the resources of a scenario is in `tests/differential.py` | `command_name` is there and already knows the global flags |
| 11 | A `build` command marks its result with `Program:` | The runner reads both streams as one, so "the last line" would depend on the other output |
| 12 | `keychain` keeps one user at a time | The constraint asks for care with the real keychain |
| 13 | Shard 1 with the fixed trace alone first for a mutant | One divergence is enough. The fixed trace rejects all five mutants of `session_admin`, the first generated one only one of them |
| 14 | A sanitizer build is light, only the program is heavy | The compiler needs 1.6 instead of 1.1 GB. The sanitizer run is what the limit protects against |
| 15 | The proof of a mutant ends with the named theorem, before the comments and prefixes of the next declaration, and with a newline | Only this theorem decides. The complete proof is checked in the normal run. A cut directly before the next declaration would let 40 of 63 mutants fail for a reason of syntax |
| 16 | The corpus of the exchange calls the oracle program directly, all other checks use the guard. `Root.run` gets no rule about commands | The guard costs five times the program, 3,159 times. It only compares `HOME`, which `Root` sets itself. A rule or an additional parameter would need a change in `scripts/bench.py`, which has another owner, and would protect nothing |
| 17 | The corpus shards share the checked-in base archive | A new base has other bytes each time, so parts would belong to different corpora |
| 18 | Every corpus part reads the complete list of 60,000 archives | The reads need 1.1 s, and the test for the lifetime of the reader keeps its size and order. This is more than [folder-archive](design-odin-folder-archive.md#sharding-the-exchange) asks for |
| 19 | `holds` in the model entry instead of a script | The script held a heavy place and `veil` during its light parts, and its verdicts were not in the inventory |
| 20 | CPU time in the report | Without it nobody can tell a slow check from a busy host, which was the open point of I166 |
| 21 | `work` derives names from the labels instead of a new field | The reports of I166 and I174 have only labels, and one rule for old and new reports is enough |
| 22 | Children are collected without blocking and only under the lock | Stop, escalation and timeout send signals by process number. It must belong to our child at that moment |
| 23 | The target of 900 s stays, although the forecast misses it at a load of 50 | It is the user's criterion. The design reports the gap instead of hiding it. At lower loads the suite [meets it](#measured-result) |
| 24 | The manifest belongs to the set of records | Otherwise an old manifest in `active` would win in `package_checks.py` while the policy reads `completed` |
| 25 | No preferred directory in the policy | A leftover copy would hide the current record or be read in its place |
| 26 | The policy checks the links instead of rewriting them | The move happens once. A forgotten link is found by name |

## What was confirmed

### Iteration 4

A draft of `record_directory` and `link_findings` ran on a clone of `44f2ab2` with the planning edits. The clone was deleted.

| Question | Result |
|---|---|
| Are all links to the records valid today? | Yes, 63 links, with their fragments. 37 files were read |
| What does the move alone break? | 34 links in 14 files: the index, 12 designs and `pending-windows-arm64.md`. The contract has added a few since |
| Does the program for the move work? | Yes, on a copy with the contract edits. The policy draft had no finding in `completed`, and the way back restored every byte |
| Does the edit of the link targets suffice? | Yes. No finding, equal `Facts` and no status finding in the completed layout |
| Are wrong layouts told apart? | Yes. Seven wrong layouts gave the expected message, both valid ones were accepted |
| Do three deleted newlines satisfy the whitespace check? | Yes. `0 1` for each file, and `git diff --check ae1971b` changed from exit code 2 to 0 |

### Iteration 3

Small programs, single checks and three existing reports, on the same host with a load between about 30 and 60. All scratch files were deleted.

| Question | Result |
|---|---|
| Does the simulation describe the runner? | 1,420 and 1,569 s against 1,429 and 1,574 s measured |
| What does a full-cost derivation need? | 1.15 s of CPU at `-o:none`, 3.5 s with the thread sanitizer, 0.09 s at `-o:speed`. The address sanitizer probe did not link and was not measured |
| Does the exchange work without the guard? | Yes. The complete script passed in 38.5 s with 60,000 reads and 3,159 distinct inputs. The live part took 29.6 s. A launch takes 8.7 instead of 44 to 48 ms, with equal output |
| Can parts share a new base? | No. Two new bases had equal length and different bytes. Both gave 3,159 distinct inputs |
| Do the parts add up? | Yes, 3,159 inputs and 60,000 reads |
| How long are the traces of `session_admin`? | The 12 generated ones need 0.0 to 16.4 s of CPU, together 58 s. The fixed one was stopped after 21 s without an end |
| Which trace rejects the mutants of `session_admin`? | The fixed one all five, after 0.0 to 5.4 s of CPU. Trace 0 only one |
| Can a mutant's proof be cut directly before the next declaration? | No. A doc comment, `@[...]` or `set_option ... in` at the end is a parse error with exit code 1. Lean reports it on the last line of text if the file has no newline at its end, and on the line after it otherwise |
| Does the cut of `theorem_end` pass if the theorem holds? | Yes. All 45 theorems that the 63 mutants name were cut in the unchanged proofs. `raven-lean prove` gave exit code 0 for each |
| Does it still see the rejections? | Yes. In the log of I174 each of the 63 mutants has an error between `first` and `end`, and none has one in the lines that the cut drops before the next declaration. Four mutants were run with the cut and rejected. The other 59 were not run with it |
| Do the report labels of I166 and I174 give names? | Yes. All 568 names with time are in both, no script label starts with another one, and the slot seconds are those of the reports. In a copy with a sharded exchange its eight jobs fell together with the single one of the old report |
| Does the collection under the lock keep signals away from collected children? | Yes. In 360 commands that ended close to a stop, an escalation or a timeout, no signal went to a collected child and nothing stayed registered. One child died of `SIGTERM` while the escalation was recorded, which today's comparison does not count as cancelled. Interrupt and exception left no child |
| What do both programs say to a fresh base? | Exit code 11 and `unexpected archive entry name: kinko-backup/example` |
| Does a test program run outside `odin test`? | Yes. `odin-build.py build -build-mode:test -sanitize:address`, then the program from the repository root: 49 tests of `vault` passed. From another directory tests of `cli` and `admin` failed because of relative paths |
| What does a sanitizer build need? | Tests of `cli`: 8.0 s and 1.6 GB, without sanitizer 3.6 s and 1.1 GB |
| Does the simulator use two threads? | Hardly. One thread needed the same CPU time and at most 1 s more |
| Does `wait4` give the usage and the exit codes? | Yes. Exit codes 0, 3 and 5, a busy grandchild (0.33 s), a timeout (124), a stop (-15) and a child with closed stdout |
| How many scenarios need a resource now? | 11 of 25 the keychain, two of them also a disk image |

Not measured: the changed runner as a whole and the complete suites. The two changed tests of other owners are estimated from the number of their derivations.

### Iteration 2

Small programs and shortened runs in a scratch directory below the build output, with Odin dev-2026-12, Quint 0.35.0 and Python 3.13 on Darwin arm64.

| Question | Result |
|---|---|
| Can the exclusive tests run with others? | All 44 variants passed with five workers and without exclusive reservations (400 s, load 31 to 42) |
| Can the exclusive scripts run with others? | The oracle scripts passed in four parallel lanes, with every use of the keychain in one of them |
| Can the gate be split? | 24 of 24 scenarios passed as processes of their own, five at a time |
| Can the current runner deadlock on `.checkers.lock`? | Yes. Three jobs, nothing finished after 8 s, ended by an interrupt |
| Does the new admission finish? | 400 random jobs with up to three phases, with 1, 2 and 6 workers, limits kept |
| Do blocked jobs keep light work waiting? | No. Behind six heavy and six keychain jobs a light one started after 1 ms, with four busy threads |
| Can a generator change its thread between phases? | Yes. 40 jobs kept their context and temporary directory over three phases. Closing a waiting one removed its directory |
| Do shards need a parent thread? | No. Six groups of six shards called their completion function once each, with 1, 2 and 6 workers |
| Can `tree` read this checkout? | Yes, in 0.3 s: two links, one submodule, all files. In a scratch repository each change gave another digest |
| Does `scenario_needs` fit the scenarios? | 10 with `keychain`, 2 of them with `disk-image`, 14 without. The mode, flag and `folder lock` cases of the self-test gave the expected sets |
| What do the test runners print? | Odin: `Finished 1 test in`, `Finished 2 tests in`, exit code 1 without tests. Quint: a report with `passed`, `failed` and `ignored`, exit code 1 without tests |
| Is `-target:darwin_arm64` the same as no target on this host? | Yes for three packages, and it finds a type error |
| Are generated traces the same in each run? | States yes, for all eight models. Bytes no |
| Do more shards help? | No. 63 s with 6, 70 s with 12 |
| Does a new binary or a flush delay replay? | No. At most 0.26 s for 175 first starts, median 1 ms for 298 flushes |
| Does `odin check` see `#+test` files? | No. `odin build -build-mode:test` does |
| Does the strict check pass for `darwin_amd64`? | Yes, 72 packages in 4 s |

The complete suites with this scheduler are I166 and I174.

## Usage Examples

```sh
python -B scripts/package_checks.py run cli                     # all shards of the gate, by resource
KINKO_CHECK_JOBS=1 python -B scripts/package_checks.py run bws  # one after another
python -B tests/parity/cli/differential_gate.py --list-shards
python -B tests/parity/archive/test_exchange.py --corpus 3      # one part of the malformed corpus
python -B tests/test_package_checks.py --part runner            # self-tests without Veil and Lean
KINKO_CHECK_REPORT="$TMPDIR/report.json" python -B scripts/package_checks.py run --all --only replay
```

## References

See `design-docs/references/README.md` for external references.

- [Migration contract](design-odin-migration.md#checks)
- [Workflow constraints](../../.riela/workflows/kinko-odin-migration/CONSTRAINTS.md)
- [Parity matrix](../../impl-plans/completed/odin-migration-parity.md), rows X16, I166, I168 and I174
