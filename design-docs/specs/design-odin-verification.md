# Check Scheduling and Suite Performance

How `scripts/package_checks.py` runs every check of kinko in at most 15 minutes with six workers, and how two runs are proved to have checked the same things.

## Overview

This document covers matrix row X16 and audit finding A3. The Go reference is `repository_policy_test.go` (T31), see [Repository policy](#repository-policy-t31). Go has no counterpart for the runner itself. Shared names and the base format of check files follow the [migration contract](design-odin-migration.md#checks).

The full suite needed 2,107 s with six workers (I136), although its commands used only 2,745 s of CPU. Three things keep workers idle:

1. 20 of 42 scripts and 15 of 44 test variants reserve all workers. Only one of them measures time.
2. One of these scripts runs 24 independent scenarios in a row and takes about 650 s. Nothing else runs meanwhile.
3. A job keeps its worker thread while it waits for a helper program, for a slot or for a lock. Light work that could start stays in the queue.

The design removes the three causes and no check. The runner splits work into small jobs. A job gets a thread only after its inputs exist and its slots, heavy place and named resources were granted together.

### Terms

| Term | Meaning |
|---|---|
| job | One independent piece of work with one result: a test variant, a proof, a mutant, a scenario |
| phase | A part of a job that needs one reservation from its start to its end. Most jobs have one |
| group | Jobs that give one result together, for example the six shards of a replay |
| command | A child process of a job |
| slot | Room for one ordinary command. `KINKO_CHECK_JOBS` sets the number |
| heavy place | One of two places for commands that need much memory. The number is fixed |
| resource | A named thing that only one command may use at a time |
| reservation | Slots, heavy place and resources that a phase holds while it runs |
| effective check | What was checked and with which outcome, without how it was scheduled |

### Files

| File | Change |
|---|---|
| `scripts/check_run.py` | New. `Needs`, `CheckRun`, jobs, groups, waits, timing, report, `tree` and comparison. Knows nothing about Odin, Lean or Quint |
| `scripts/package_checks.py` | Keeps check files, builds and the check kinds. Creates jobs instead of long functions |
| `tests/test_package_checks.py` | Tests of [Runner self-tests](#runner-self-tests) |
| `tests/oracle.py`, `tests/test_oracle.py` | `build` reuses a program of the runner |
| `tests/parity/cli/differential_gate.py` | Shards |
| `tests/differential.py` | `scenario_needs` beside `command_name`, and an `[effective]` line for each scenario |
| `tests/cli_differential.py`, `tests/parity/archive/test_exchange.py` | One `[effective]` line each, see [Effective inventory](#effective-inventory) |
| `scripts/bench.py` | In-process cases [without a Go value](#cases-without-a-go-value) |
| `tests/checks/*.json` | Resource needs of existing entries, see [Registrations](#registrations) |

`package_checks.py` already has 1,568 lines, so the scheduler moves out. `package_checks.py` imports the names of `check_run.py` that tests and scripts use, so `from package_checks import change, private_tree, run, require, CheckError, check_model_property` keeps working. Both files use only the Python standard library.

## Diagnosis

Measured on 2026-12-29 on Darwin arm64 with 12 cores, temporary files on the build volume. The load average was between 15 and 58, because other work ran on the machine. These numbers choose the design. They do not replace the [acceptance measurement](#acceptance-measurement).

### Exclusive reservations

The runner decides by a pattern on the script name (`bench|timeout|keychain|hdiutil|differential|test_input|test_exchange|reference_check|oracle`) and by six package names. An experiment ran the affected checks next to each other:

| Check | Alone or in one lane | Result next to other checks | Needs |
|---|---:|---|---|
| `differential_gate.py`: 24 scenarios in four role combinations | 653 s | All 24 passed as separate processes, five at a time, 333 s in total. The serial keychain lane set that time | keychain for 10 scenarios, 2 of them also disk images |
| `test_exchange.py`, archives | 159 s | passed | nothing |
| `cli_differential.py`, one seed | 44 s | passed, 72 s of CPU | two slots |
| `test_differential.py` | 28 s | passed next to a parser and a vault run | nothing |
| `dev-e2e.sh` | 25 s | passed | keychain |
| `tests/hdiutil/check.py` | 22 s | passed | keychain, disk images |
| `vault/test_oracle_exchange.py` | 14 s | passed | nothing |
| Reference runs of `admin`, `archive`, `folder`, and `oracle_output.py` | 26 s | passed | keychain, `folder` also disk images |
| Reference runs of `bws` and `sync-run` | 16 s | passed | nothing |
| Oracle scripts of `process`, `session`, `shell-codec`, `input`, and `test_oracle.py` | 8 s | passed | nothing |
| 15 test variants of `input`, `process`, `folder`, `session`, `cli` | – | All 44 variants of all packages passed with five workers and no exclusive reservation at load 31 to 42 | nothing |
| `scripts/bench.py --quick` | 0.14 s | – | quiet machine |

The packages with exclusive tests use fake keychains and fake image tools. Their real deadlines are generous (5 s) or expect a timeout (80 ms against a child that sleeps for 2 s), so load cannot turn them into false failures.

### Heavy work

The other limit is the rule of two heavy processes.

| Kind | Commands | Sum |
|---|---:|---:|
| Lean proofs, of them 43 mutants | 52 | 359 s |
| `raven-ir` for Lean | 52 | 51 s |
| Tests with a sanitizer | 29 | 706 s |
| Veil | 8 | 12 s |
| `quint run` with the Rust simulator | 69 | 70 s |
| Scripts that start heavy work | 3 | 49 s |

Heavy work therefore needs about 560 s with two places, whatever else happens. Two details make it worse today:

- A heavy command also takes two slots. Two of them leave two of six slots for everything else. The places already bound the memory, so the second charge has no use.
- The kinds `lean` and `quint` are heavy as a whole. That includes `quint --version` (84 calls in the model checks), `raven-ir` and the Rust simulator. None of them is in the list of heavy tools of the project rules (TLC, Lean, sanitizer, `-o:speed`).

### Helper builds

The full log shows 34 normal builds of 26 packages. Eight are repeats, because `oracle.build` starts the runner again for a program that the running suite has already built: `fake_bws` 4 times, `cli_parse` and `child_helper` 3 times, `kinko` twice. The cost is small, about 1 s each. The danger is larger: parallel scenarios would overwrite a program that another one is running.

### Replay

Replay waits for durable writes and for Argon2id at `-o:none`. The normal runs of `session_admin` (239 s for 13 traces) and `folder_lifecycle` (217 s for 1,001 traces) dominate. Mutants of one adapter run one after another, although they are independent.

Six shards need as long as twelve: 63 s against 70 s for all of `folder`. New binaries and flushes are not the cause. 175 first starts of a new binary took at most 0.26 s, and a full flush on the build volume had a median of 1 ms.

### A deadlock

The runner takes Quint's checker lock (`.checkers.lock`) first and waits for a heavy place afterwards. `check_witnesses.py` and `test_package_checks.py` do the opposite: they hold a heavy place and then want the lock. If both run while a Veil check of the runner waits, nobody can continue. A probe with the current `CheckRun` and three such jobs had finished nothing after 8 s. The new [admission](#admission) makes this order impossible.

## Jobs and dependencies

A job is registered once with its dependencies and the needs of its first phase. The order of registration stays: check files by name, then the order inside a file. The runner registers all jobs before it starts the first one. Only a listing of shards adds jobs later, directly behind itself in the order.

```text
program P ------------+--> test variant (none, address, thread)
                      +--> script or script shard
proof and freshness   (no dependency)
Lean mutant           (no dependency)
model tests, invariant, witness, model mutant (no dependency on each other)
adapter build + trace preparation --> 6 shard jobs --> result of the normal replay
mutant build + trace preparation  --> 6 shard jobs --> result of the mutant
all jobs -----------------------------> quiet phase: scripts that need `machine`
```

| Kind | Jobs per entry |
|---|---|
| `check` | One for each of the three [compiler targets](#compiler-targets) |
| `programs` | One per package and flag set, or per `build` entry |
| `tests` | One per variant: without sanitizer and one for each sanitizer |
| `lean` | One for `check-lean` and `prove`, one per mutant |
| `quint` | One for freshness and model tests, one for the invariant, one per witness, one per mutant |
| `replay` | One for code generation freshness, trace generation and `shorten_trace`; one per shard of the normal run; for each mutant one build and one per shard |
| `scripts` | One, or a listing and one per [shard](#script-shards) |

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
| Model freshness and tests | `raven-ir check-quint` light, then `quint test` with two slots |
| Model invariant | `quint compile` for the definedness review with two slots, then `verify` heavy, with `veil` only if the engine is Veil |
| Witness, model mutant | Extraction light if it changes a kernel, simulator with two slots. Only if it finds nothing: the two phases of an invariant |
| Trace preparation | `check-codegen` light, then `quint run` with two slots |

Each phase that uses Quint opens `quint_workspace` itself. `check_model_property` keeps its name and signature for `check_witnesses.py`: outside a run it goes through the phases of its generator one after another, without reservations.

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

**Start of a child.** Today the runner starts children while it holds its internal lock. The first start of a new binary takes about 0.2 s on macOS and stops every other thread for that time. The new order is: start without the lock, then register the child under the lock. If the run was interrupted or the replay entry was stopped in between, the new child is ended at once and the result is `cancelled`.

**Interrupt.** As today: no new command starts, all process groups including those of grandchildren get `SIGINT`, and `SIGKILL` after 10 s. Waiting and ready jobs end with `check run interrupted`. The runner closes generators that wait for a phase, so their private trees are removed, and then the groups. The exit code stays 130.

The runner normally reads the process tree with `ps`. If macOS Seatbelt denies
that executable, it walks the children of each owned process with `pgrep -P`
and looks up their process groups. The sandbox rehearsal uses the ordinary
tools and exercises the same cleanup tests as the live suite.

### Weights

| Command | Slots | Heavy | Resource |
|---|---:|---|---|
| `raven-lean prove` | 1 | yes | |
| `odin-build.py test` with `-sanitize:` | 1 | yes | |
| Any command with `-o:speed` | 1 | yes | |
| `quint verify` | 1 | yes | `veil` for Veil |
| `quint run`, `quint test`, `quint compile` | 2 | no | |
| `quint --version`, `quint veil status`, `raven-ir`, `raven-quint` | 1 | no | |
| Builds, tests without sanitizer, replay shards | 1 | no | |
| `build` of a program | from the registration | from the registration | from the registration |
| Scripts | from the registration | from the registration | from the registration |

- `heavy_check(kind, argv)` becomes `command_needs(kind, argv) -> Needs` and holds this table. A Lean kind command that is not `raven-ir` is heavy, so a new Lean tool is heavy unless somebody lists it.
- `quint --version` runs once per run and executable. The check of the installation still runs for each workspace.

## Resources

| Name | Meaning | Used by |
|---|---|---|
| `keychain` | Stores or loads an item in the real keychain or Secret Service | `unlock`, `password change`, `init` with a keychain preflight other than `off`, which is the default |
| `disk-image` | Creates, mounts or detaches a real image | `folder add`, `folder unlock`, `folder lock`, `tests/hdiutil/check.py` |
| `veil` | Quint's compiled Veil checkers | `quint verify --backend veil` |
| `machine` | A quiet machine | `scripts/bench.py` |

- `machine` is not part of the admission. Such scripts run one at a time after all other jobs have ended, also after failures. Nothing has to drain in the middle of the run. The quiet phase takes 0.14 s today.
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
| `shards` | `true` or absent. Not together with `needs`, because each shard names its own |

A `tests` entry gets the same optional `needs`, without `machine`. No package needs it now. An unknown field or name is an error.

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

The existing entries change as follows. All others stay arrays.

| Script | Fields |
|---|---|
| `scripts/dev-e2e.sh`, `secrets-shell/oracle_output.py` | `keychain` |
| `differential.py --scenarios` of `admin` and `archive` | `keychain` |
| `folder/reference_check.py`, `tests/hdiutil/check.py` | `keychain`, `disk-image` |
| `cli_differential.py` | `slots` 2. It starts six processes at a time, but uses 1.6 cores |
| `sync-run/check_witnesses.py`, `tests/test_package_checks.py` | `heavy`, `veil` |
| `tests/release_scripts.py` | `heavy` |
| `scripts/bench.py` | `machine` |
| `differential_gate.py` | `shards` |

`exclusive_check`, `EXCLUSIVE` and `HEAVY_SCRIPTS` go away. A missing declaration must not go unnoticed, so the runner refuses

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

For the 24 scenarios this gives `keychain` for 10, two of them also `disk-image`. The result is the same without their field `keychain`.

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
- In the vector mode of hosted CI the shards do what the whole script does there: they validate the definitions and print the omitted comparisons.

## Builds

### Reuse

A normal build is identified by its resolved package path, `-o:` level, all flags, target, sanitizer and output root. A `build` entry is identified by its name, `release` and the output root; names are unique in the repository. Within a run each identity is one job, and all users depend on it. Failures are shared too. The log prints `Reused` with the command, as for `odin check` today.

These builds are never shared: another target, another set of flags, sanitizer, release (own output root below `release/`), and every build in a private tree. The build root of a mutant lies inside its tree.

The runner passes finished programs as `KINKO_TEST_<NAME>`. `oracle.build(name, release=False)` returns this path if all of these hold, and otherwise builds as before:

- `KINKO_CHECK_PROGRAM_ROOT` is set, so the script runs under the runner;
- `release` is false;
- the path is a regular file below `output_root()`.

`uses` of `cli` becomes `["fake_bws", "child_helper", "cli_parse"]`, so the shards of the gate build nothing. The manifest already allows these. A nested `program NAME` call under the runner prints `[nested build] NAME` to stderr. The report counts these lines; the target is zero.

### Compiler targets

- `vet_odin` checks `darwin_arm64`, `linux_amd64` and `linux_arm64`, each named with `-target:`. Both hosted jobs use the same target set. The 2026-12-29 decision retires Intel Mac checks.
- Checking a Darwin target on a Linux host was not tried. The first hosted run shows it.
- `odin check` skips files with `#+test`: a type error in such a file gave exit code 0. `odin build -build-mode:test` and `odin test` find it. The kind `check` therefore says nothing about these files. The kind `tests` compiles and runs them for the native platform. Native tests run on Darwin arm64. The project uses compiler and artifact checks for Linux under D03.
- Both vault adapters keep what I119 confirmed: they stay in `check` of `vault.json`, only their two generated files are normalised for the tab rule in a private copy, handwritten code gets every flag, and `check-codegen` runs before their traces are generated.

## Replay shards

- Every entry with `"coverage": "sharded"` runs in `min(6, traces)` shards, for each number of workers. Each shard is a job, and the [group](#from-ready-to-running) judges them. `traces` counts the registered and the fixed ones, so the shards are known before the traces exist. Today one worker uses another path than six (one process that checks its own coverage), so the two runs execute different things. The normal run of an entry without the field stays in one process with `KINKO_REPLAY_COVERAGE=1`.
- Shard `i` gets the traces `i, i+6, ...` of the sorted list, fixed traces last. Before starting, the runner checks that the shards together contain each trace exactly once.
- A normal run passes if every shard exits with 0 and the joined coverage reports name the same categories and hit each of them. A missing, repeated or inconsistent report fails. This is `joined_replay_coverage` as it is today.
- A mutant is rejected only if a shard exits with 1 and prints `[violation]` or the comparison text of its adapter in `REPLAY_MISMATCH`. Exit code 2, a signal, a timeout, a decoding error or a failed build is an error, even if another shard found a divergence, as today.
- After a rejection the group ends its running shards and takes the others out of the queue. A shard that never started is `cancelled before start` and has no runtime. It must not appear with its waiting time as runtime.
- The flush in `src/storage/sys_posix.odin` stays. The runner sets no variable that weakens it.

## Timing report

Every command gets four times. They do not overlap, and their sum is the time from the submission of the job (first command) or the end of the previous command to the end of the command.

| Time | From, to |
|---|---|
| dependency | Submission, last dependency finished. Only for the first command of a job |
| admission | Ready, phase started. Only for the first command of a phase. Split by the first reason that blocks: `slots`, `heavy`, or the name of the resource |
| lock | Waiting for a file lock of another process, or for the same compile in another job |
| run | Start of the child, end of the child |

Time in the quiet phase before a `machine` script starts counts as dependency. The end of the log shows, in this order:

1. By package: first start, last end, run time and waiting time by kind of wait.
2. By kind of check: commands, run time, waits.
3. By resource and heavy place: time held and time somebody waited for it.
4. Use of the slots in percent, commands reused, nested builds, shards cancelled before start.
5. The ten longest jobs and the longest chain of dependent jobs.
6. `Total elapsed` as today, then failed and skipped jobs with their commands in order of registration.

The output of a command stays one block. A header names the job: `[admin tests tests/parity/admin address]`.

`KINKO_CHECK_REPORT=FILE` writes the same data as JSON with `"schema": 1`: `jobs`, `platform`, `tree`, `load` at start and end, `elapsed`, `exit`, `commands`, `effective`. `tree` is described [below](#tree-digest). The runner writes the file through a temporary file in the same directory, also after failures. It contains no output of commands. Paths are relative to the repository or start with `{build}`, `{tmp}` or `{tool}`.

`KINKO_CHECK_REPORT` must resolve to a path outside the repository, otherwise the runner fails before the first job. `.raven` is a link to the build volume, so `$TMPDIR` as set in the project rules is allowed. A report inside the repository would change `tree` for the next run.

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
| `quint`, property | Specification, main, step, property, engine that decided, verdict, limits and seed of the simulator, explored states for Veil, digest of the mutant, digest of the definedness review or `null` |
| `replay`, normal | Adapter, `codegen_checked` with the path of the `raven.model.json` or `null`, samples, steps, seed, number of generated and of fixed traces, digest of both together, coverage categories |
| `replay`, mutant | Adapter, digest of the mutant, digest of the traces offered, `rejected` |
| `scripts` | `argv`, shard `id`, and each `[effective]` line of its output |

- The number of tests comes from the line of Odin's test runner. `(?m)^Finished (\d+) tests? in ` must match exactly once with at least 1. Odin prints `Finished 1 test in` for a single test.
- For model tests the runner calls `quint test` with `--out` and reads the report: `stage` is `testing`, `errors`, `failed` and `ignored` are empty, and `passed` names at least one test. Quint itself also ends with exit code 1 for a module without tests.
- All traces that the shards got are in the digest, the fixed regression traces included. A mutant has the same digest as the normal run of its entry.
- The digest of the traces is a SHA-256 over the sorted SHA-256 values of the `states` of each trace. Whole files cannot be compared: two runs with the same seed gave identical states for all eight models, but different bytes because of the time in `#meta`.
- A script can print `[effective] {JSON object}`. `differential.py` does so for each scenario (name, steps, role combinations, deviation uses), `cli_differential.py` for its counts and digest, `test_exchange.py` for its 60,000 reads and 3,159 distinct inputs. The runner refuses an invalid line.
- A record is written only after success. Reuse, shard numbers, cancelled shards, times and worker counts are not part of it. A reused compile check gives one record per registration.

```sh
python -B scripts/package_checks.py compare "$TMPDIR/one.json" "$TMPDIR/six.json"
```

`compare` exits with 0 if schema, platform, `tree` and `effective` are equal, no tree changed during its run, and both runs have exit code 0. Otherwise it prints the differences and exits with 1. It prints wall time, load and worker count of both runs.

## Expected result

A discrete simulation used the measured durations of all 44 test variants, 104 Lean commands, the model checks, replays, scripts and 24 scenarios: 3,690 slot seconds, 1,125 s of heavy work, 381 s with the keychain.

| Six workers | Measured durations | 25 percent slower |
|---|---:|---:|
| Heavy command takes one slot, heavy and resources first | 615 s | 769 s |
| Heavy command takes one slot, order of registration | 637 s | 796 s |
| Heavy command takes two slots, order of registration | 859 s | 1,074 s |

One worker needs about 3,440 s. The tasks before and after the runner (`lint`, `test:slap`, `build_paths.py`, `test_harness_timeout.py`, gate controller) add about 40 s, so `mise run test` should take 11 to 14 minutes. This is a forecast, not a result.

The new checks of this iteration must fit too. With 850 s for the runner, six workers have room for at most 1,700 s of heavy work and 850 s for each resource. Domains report the sums of their new checks to the integration step. If the target is missed, these steps come next, in this order. None of them removes a check:

1. Split `test_exchange.py` (159 s, one oracle process after another) into shards by part of the corpus.
2. Give `session_admin` one trace per shard. Its 13 traces differ much in length.
3. Move `raven-ir` and other light commands of new packages out of heavy reservations.

A larger heavy limit, `-o:speed` for tests, fewer traces, cheaper key derivation in scenarios and weaker flushes are excluded.

## Acceptance measurement

Both runs use the final tree of the integration step on the same Darwin arm64 host, in the foreground, without other work on the machine.

```sh
mkdir -p .raven/tmp && export TMPDIR="$(cd .raven/tmp && pwd -P)"
KINKO_CHECK_JOBS=6 mise run model    # fills Quint's checker cache for both runs
KINKO_CHECK_JOBS=1 KINKO_CHECK_REPORT="$TMPDIR/one.json" mise run -j 1 test
KINKO_CHECK_JOBS=6 KINKO_CHECK_REPORT="$TMPDIR/six.json" mise run -j 1 test
python -B scripts/package_checks.py compare "$TMPDIR/one.json" "$TMPDIR/six.json"
```

`mise run test` starts the runner several times (`imports`, `check`, then the rest). With `KINKO_CHECK_REPORT` set, each run adds its report to the file: the file holds a JSON array, and `compare` compares the arrays element by element. The caller uses a new file name for each suite. The runner removes the variable from the environment of its children, so that nested calls and self-tests write no report. `run --all --release` uses the same scheduler and report.

A3 is closed if

1. both suites exit with 0 and `compare` exits with 0;
2. mise prints at most 900 s for the whole suite with six workers;
3. the inventory contains at least what I122 and I136 list: 44 test variants, 43 Lean mutants, 8 Veil verdicts, 69 expected violations with 34 source mutants, 8 replay adapters with 41 mutants, 24 scenarios in four role combinations, 2,897 and 2,888 parser comparisons, plus every new check of this iteration;
4. the one-minute load at the start of both runs differs by at most 3, and both reports are quoted in the matrix with waits by kind.

A second six-worker run repeats the time. If it differs by more than 10 percent, state both.

## Runner self-tests

All in `tests/test_package_checks.py`, with fake children and events instead of sleeping where possible.

| Test | Fails if |
|---|---|
| Two jobs with the same resource, a third with another one | The first two overlap, or the third has to wait |
| Heavy cap with six workers | More than two heavy commands run, or a light command waits although four slots are free |
| Lock order: a Veil job and two heavy scripts that use Veil | They do not finish within 5 s. The version before this change fails |
| Six ready heavy jobs and six ready keychain jobs that wait for an event, then one light job that sets it, with six workers | The light job does not start at once, or more than six threads are busy |
| Six replay entries with six shards each, then a heavy and a keychain job | One of the two waits for the end of all replays, a completion function runs twice or never, or it can start a command |
| Job with three phases: light, heavy with `veil`, light | It keeps slot, thread or resource between phases, loses its context, or its private tree is gone |
| Simulator without a counterexample | The job holds its two slots while it waits for Veil |
| Command that needs more than its phase holds | It starts, or waits |
| Failed shard, failed mutant build, stopped group | Traces or the private tree stay behind |
| `machine` script with a failing and a slow job | It starts before all others have ended, or does not run after the failure |
| Dependencies: more waiting jobs than workers | A free light job does not start while others wait for a program |
| Failed program | Its tests run, or are missing in the report, or the exit code is 0 |
| Failed preparation of a replay | A mutant counts as rejected |
| Classification of commands | A Lean proof, sanitizer test, `-o:speed` command or Veil call is light. `quint --version` or `raven-ir` is heavy |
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

The existing tests of verdicts, definedness, Veil environment, checker protection, import rules, sanitizer variants, release flags and theorem location stay. `test_exclusive_check_waits_for_others_and_blocks_new_commands` is replaced by the resource and `machine` tests.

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

## Shared interfaces

### Offered

| To | Interface |
|---|---|
| All areas | The fields `argv`, `needs`, `heavy`, `slots`, `shards` for scripts, `needs` for tests, `build` with `heavy`, `slots` and `needs` for [programs](#programs-that-odin-does-not-build); the resource names; the listing of shards; `[effective]` lines. Check files without the new fields stay valid |
| All areas | `KINKO_TEST_<NAME>` for programs in `programs` and `uses`. `oracle.build(name)` returns the same program under the runner |
| sync-iroh | `tests/iroh_loopback.py` needs `["keychain"]` and no quiet machine. `scripts/build-helper.py --test`, the only way to run `cargo test`, is `heavy`. The helper is a program with `build`; `tests/iroh_loopback.py --bench` takes it with `--release`. Both one-shot models and adapters use the usual fields |
| sync-run, folder-archive, platform-cleanup | Focused runs as before, for example `run folder --only replay`, with the same shards as in the full suite |
| cli-delivery | `KINKO_CHECK_REPORT` and `compare` for evidence. The exit codes and the vector mode do not change |
| Integration step | The [acceptance measurement](#acceptance-measurement) and the budget for new checks |

### Needed

| From | Interface |
|---|---|
| All areas | Resource needs, heavy scripts and the summed run time of each new check, in its registration or integration request. A script must not start a second runner for a program that its check file can name in `programs` or `uses` |
| All areas | Programs, fixtures and accounts in private directories. A check must not depend on the order of other checks |
| sync-iroh | The script that builds `helper/kinko-iroh` offline, accepts `--release` and prints `Program: PATH`, and the `programs` entry `kinko_iroh` in its check file |
| cli-delivery | Cargo on every hosted job that builds the registered programs, also in the Linux job, which runs `test:parity` |
| cli-delivery | `scripts/check_run.py` in the cache key of `.github/workflows/verify.yml`. `mise.toml` needs no change for the scheduler |
| folder-archive, admin | No new check with `machine`. Measurements of memory and time belong to `mise run bench` |
| Serial contract | Settled in the [contract](design-odin-migration.md#shared-files): the work package `check-runner` is the only writer of the scheduler, the runner, `tests/oracle.py`, the three scripts with `[effective]` lines, `scripts/bench.py` and the existing files in `tests/checks` until the domain packages start. It also makes the edits of `platform-cleanup` in these files. `platform-cleanup` writes `tests/repository_policy.py` and `tests/policy_cases/` |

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
| 3 | The Rust simulator and `raven-ir` are light | They are not in the project's list of heavy tools. The simulator pays for its two threads with two slots |
| 4 | Resources are declared in check files, not guessed from names | The patterns stopped the whole machine for 19 scripts that need no quiet machine. The owner knows what a check uses. The runner still refuses known mistakes |
| 5 | Six replay shards for every number of workers | Both measured runs then start the same commands. Twelve shards were not faster |
| 6 | Shards of the gate by scenario | The four role combinations of a scenario compare with each other and must stay together. Scenarios are independent |
| 7 | The candidate of the gate stays at `-o:none` | Argon2id is slow there, but the project uses `-o:speed` only for release checks and benchmarks |
| 8 | No stored durations | They gain 3 percent and add state that can differ between runs |
| 9 | Threads only for admitted phases, generators for jobs with several needs, groups instead of parent jobs | A pool of six threads that block for a reservation is full after six heavy jobs, and light work waits again. One thread per job would mean hundreds |
| 10 | The rule for the resources of a scenario is in `tests/differential.py` | `command_name` is there and already knows the global flags |
| 11 | A `build` command marks its result with `Program:` | The runner reads both streams as one, so "the last line" would depend on the other output |
| 12 | `keychain` keeps one user at a time | The constraint asks for care with the real keychain, and its 381 s are not the longest lane |

## What was confirmed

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

Not measured: the new scheduler as a whole and the two complete suites. The durations come from separate runs of the kinds under changing load.

## Usage Examples

```sh
python -B scripts/package_checks.py run cli                     # all shards of the gate, by resource
KINKO_CHECK_JOBS=1 python -B scripts/package_checks.py run bws  # one after another
python -B tests/parity/cli/differential_gate.py --list-shards
KINKO_CHECK_REPORT="$TMPDIR/report.json" python -B scripts/package_checks.py run --all --only replay
```

## References

See `design-docs/references/README.md` for external references.

- [Migration contract](design-odin-migration.md#checks)
- [Workflow constraints](../../.riela/workflows/kinko-odin-migration/CONSTRAINTS.md)
- [Parity matrix](../../impl-plans/active/odin-migration-parity.md), rows X16, I122 and I136
