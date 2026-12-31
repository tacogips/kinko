# Odin Platform Cleanup

Removal of the Windows-only application code, and the storage, process, stream, input and session contracts that remain on macOS and Linux.

## Overview

The platform decision of 2026-12-29 limits kinko to `darwin_arm64`, `linux_amd64` and `linux_arm64`. The earlier [Windows decision](../user-qa/pending-windows-arm64.md) still applies. D04 and G33 are closed by that decision and are not reopened here. This document covers audit item A2 and the rows E02, E03, F02, F11, F12, F13, X02, X03, X04, X13, X15, X22, G34 and G43 of the [parity matrix](../../impl-plans/completed/odin-migration-parity.md).

Shared names follow the [migration contract](design-odin-migration.md). It wins where this document differs. The contract changes that the removal needs are listed under [Corrections to other documents](#corrections-to-other-documents).

Three results:

1. All Windows-only code in `src`, `replay` and `tests` goes. Behaviour on macOS and Linux does not change: no message, exit code or byte on disk differs.
2. `src/process` gains one small procedure group, a supervised child with a two-way conversation, for the peer transport helper.
3. Every deviation of X02, X03 and X04 has a disposition and a named regression. Four lack a direct one today and get it. Two more regressions cover the new code and the changed `bws` environment.

Rules for the implementer:

- Write no Windows code and no Windows test. Report no Windows finding.
- Do not change `slap/` or `vendor/raven/`. Both support Windows for other programs.
- Do not change historical evidence: `dist/`, completed plans, the user-qa file, review JSON.
- Only macOS arm64 is run natively at present. The other three targets are compiled and packaged. Do not claim more.

## Removal inventory

Two work packages write the removal, side by side and before the domain packages edit the same files. `check-runner` edits `scripts/package_checks.py`, `scripts/bench.py`, `tests/oracle.py`, `tests/differential.py`, `tests/cli_differential.py`, `tests/test_{oracle,differential,package_checks}.py` and the two scenario files, because it rewrites most of them anyway. `platform-cleanup` writes everything else below, as one change. Neither needs the other: these scripts work with the source before and after the removal.

### Files to delete

| Directory | Files |
|---|---|
| `src/admin` | `localtime_windows.odin`, `zone_abbreviations_windows.odin` |
| `src/app` | `stream_windows.odin`, `console.odin` (the UTF-16 console decoder; only the former used it) |
| `src/bws` | `config_file_windows.odin` |
| `src/cli` | `getwd_windows.odin`, `platform_windows.odin` |
| `src/folder` | `owner_exit_other.odin` (compiled on neither macOS nor Linux) |
| `src/gostd` | `compat_windows.odin` |
| `src/input` | `fd_other.odin` (`#+build windows`), `term_windows.odin` |
| `src/process` | `capture_windows.odin`, `lookup_windows.odin`, `start_windows.odin`, `windows_rules.odin` (has no build tag, so it is compiled everywhere today) |
| `src/session` | `store_windows.odin` |
| `src/storage` | `sys_windows.odin` |
| `tests` | `child_helper/helper_windows.odin`, `parity/process/probe/probe_windows.odin`, `parity/process/windows_test.odin`, `vectors/foundation/windows-clean.json` |

### Edits in `src`

| File | Edit |
|---|---|
| `admin/base_path.odin` | `is_within(path, base)` without volumes and folding. `temp_base(env)` keeps the `TMPDIR`, then `/tmp` rule and loses the `home` parameter. The first denied path is `"/"` |
| `app/app.odin` | Remove `Input.console` and the `clear_console` call. `env_lookup` compares exactly. `home_dir` reads `HOME` only |
| `archive/archive.odin` | `base_name` splits at `/`. `sync_directory` loses its `when`. `absolute` loses the unreachable third case |
| `archive/zip_write.odin` | Remove the separator conversion of entry names |
| `bws/environment.odin` | `make_home` uses `TMPDIR`, then `/tmp`. Remove `SYSTEMROOT` from the names, the `when` lines and `n`. Both loops run to `len(names)` and `count` starts at 4. The conditions `i != len(names) - 1` (lines 87 and 93) go too: they exempt the last name, which is then `SSL_CERT_DIR` (**N6**) |
| `cli/platform_posix.odin` | Remove `explorer_check` and the `app` import. The procedure has no caller |
| `cli/options.odin` | `absolute_option(cwd, raw, a)`: the only error left is out of memory, so `label` goes |
| `folder/storage.odin` | Remove the `when` block of `check_storage_id`. Keep the refusal of both `/` and `\` |
| `folder/unsupported.odin` | `when ODIN_OS == .Linux`, `BACKEND_NAME :: "linux"`. Remove `Unsupported_Error` |
| `gostd/errno.odin` | `ERRNO_TEXT_MIN :: 20` |
| `gostd/path.odin` | See [Path procedures](#path-procedures) |
| `input/prompt.odin` | The terminal name is always `/dev/tty` |
| `input/term.odin` | `\n` ends the line, `\r` is ignored. No constants needed |
| `process/capture.odin` | `complete_status(c, exit)` always uses `unix_status_text` |
| `process/capture_unix.odin` | Call `complete_status(&c, exit)` |
| `process/env.odin` | Remove `lower_equal`, `names_equal`, `fold_env_name`, the folded buffer, the `SYSTEMROOT=` entry and the `windows` parameters |
| `process/lookup_unix.odin` | Plain names `clean_path`, `is_abs_path`, `env_value(inherited, "PATH")` |
| `process/status.odin` | `exit_text(code, allocator)` without the hexadecimal form |
| `secrets/copy.odin`, `shell/direnv.odin` | Follow the new `abs_path` result |
| `secrets/display.odin`, `secrets/prune.odin` | Remove `Path_Rules`, `NATIVE_PATH`, `Stored_Path.Invalid` and the texts that only `.Invalid` could give (`cannot render all scopes: normalize stored path ...`, `normalize stored path ...`). `normalize_stored_path(raw, a)` calls `clean_path` once |
| `shell/import_export.odin` | Remove the `HANDLE` half, `extended_import_path`, `core:sys/windows` and `core:unicode/utf16`. The POSIX half moves out of its `when` |
| `storage/system.odin` | `PATH_SEPARATOR :: "/"`. The name stays, because `session`, `archive` and tests build constant paths with it |
| `storage/replace.odin` | After a rename always `.Replaced_Unsynced`, `.Open_Dir`. `stage_file` and `replace_file` know only `/` |
| `storage/tree.odin` | `remove_tree` and `remove_empty_dir` know only `/`; the volume check of `remove_tree` becomes `end == 0` |
| `sync/path_map.odin` | Remove its own `PATH_SEPARATOR` and both conversions. `mapped_local` still adds no second `/` below the root `/` |

For the removal `tests/import_rules.json` needs no change: no edge between packages disappears. The same work package adds the rows of the new packages, see the [contract](design-odin-migration.md#import-rules). The foreign libraries `kernel32` and `advapi32` disappear; `system:c` stays.

### Edits in `replay`

Only `replay/vault_replace/main.odin` has a branch. Remove `windows_committed`, its early return in `apply_step`, the `when` block after `replace_step`, its block in `compare`, and the exception `|| ODIN_OS == .Windows` in the coverage row `unsynced`. Coverage then requires a real unsynced outcome on every platform.

The two mutants in `tests/checks/vault.json` search `src/storage/replace.odin` for `op.phase = .Sync_Dir` and `if err.kind == .None do op.outcome, op.phase = .Replaced, .Done`. Each must still occur exactly once after the edit. In the prototype each did.

### Edits in `tests` and `scripts`

General rule for `when ODIN_OS != .Windows { ... }` around a test or a block: keep the body and remove the condition. For `when ODIN_OS == .Windows`: remove the branch. No assertion about macOS or Linux may disappear.

Five packages stop compiling when the source changes, so their edits belong to the same change:

| Package | Edit |
|---|---|
| `tests/parity/admin` | `localtime_test.odin`: drop the four Windows rows of `explosion_path_and_token_match_go`, keep the five others and the token assertion. Then remove the `when` around `zone_source_uses_the_environment_snapshot` |
| `tests/parity/foundation` | Drop `console_read_matches_go` with its helpers, `windows_paths_match_go` and `WINDOWS_CLEAN`. `abs_path` now returns `nil` instead of `.None` |
| `tests/parity/process` | `merge_env_rules` keeps the Unix expectation, including `=c:=p` and `=C:=q` as different names. The empty call expects no entry. `allocation_failure_cleanup` expects no `SYSTEMROOT=`. Its loop over 16 failing allocations stays |
| `tests/parity/process/benchmark` | Drop the `folded` mode, also from `benchmark.py` |
| `tests/parity/secrets-shell` | `prune_test.odin`: drop the Windows rows and the `rules` field, and rename the test to `normalizes_go_absolute_paths` |

The rest compiles before and after, and is edited in the same change:

- **Odin.** `errno_vectors/main.odin`; `fake_bws/main.odin` (`\` as separator and the `.exe` suffix of its own name); `fixture/fixture.odin` (`USERPROFILE`); `fixture/fake_bws/paths.odin`; `bench/sync-plan/main.odin`; in `parity/`: `admin/fixture.odin`, `archive/{backup_posix_test,backup_test,helpers,restore_e2e_test,restore_staging_security_test}`, `bws/{bws_config_test,config_unix_test,ownership_test}`, `cli-parser/parser_test`, `folder/{folder_test,mountpoint_test,records_test,support_test,purge_test}`, `foundation/streams/main`, `input/password_change_test`, `process/process_test` (the UTF-16 marker `wide` in `native_args_are_wiped`; the marker `needle` stays), `secrets-shell/{exec_test,import_export_test,security_test}`, `session/token_test`, `sync-plan/{checkpoint_review_test,robustness_test,sync_path_map_test,sync_plan_test,sync_scope_test,sync_selector_test,sync_state_test,sync_state_v2_test,vectors_test}`, `sync-run/{extra_maintenance_test,vault_replace_test}`, `vault/{data_test,deviations_test,storage_test,vault_test,vectors_test}`.
- **Python.**
  - `tests/oracle.py`: `_windows_peak`, the Credential Manager branch, `SYSTEMROOT`, the `ntpath` check, the `is_junction` and `os.name` conditions. `USERPROFILE` leaves `RESERVED`, because neither program reads it on macOS or Linux. The comparison with `RESERVED` still ignores case.
  - `tests/test_oracle.py`: `UserProfile` becomes `Home` in the list of refused names, so that the comparison without case stays tested. The body below `if os.name == "posix"` stays without its condition.
  - `tests/differential.py`: the platform `windows`, `os.path.isreserved`, `is_junction`, upper-case environment names. Names in `validate_env` are still compared without case.
  - `tests/test_differential.py`, `tests/test_package_checks.py`, `tests/test_harness_timeout.py`: the `skipUnless(os.name == "posix", ...)` decorators.
  - `tests/cli_differential.py`: the `PWD=/d/a/kinko` case and the escaped marker. `scripts/bench.py`: the copy branch of `startup_samples` and the junction check. The `.exe` suffix in `scripts/package_checks.py`, `parity/admin/check_regressions.py` and `parity/archive/test_commit_mutants.py`. The `os.name` conditions in `tests/release_scripts.py`. The branches in `tests/_port_base_common.py`, `parity/foundation/test_streams.py`, `parity/input/test_input.py` and `parity/process/test_oracle.py`.
- **Data.** Remove `windows` from `platforms` in `tests/scenarios/archive/round-trip.json` and `tests/scenarios/harness/backup-with-stray-file.json`. Remove the two `"posix": true` fields in `tests/vectors/input/password_change.json` together with the condition in `parity/input/test_input.py` that reads them; both rows then always run. Correct the sentences in `tests/vectors/foundation/README.md` and `tests/vectors/session/README.md`.
- `tests/test_package_checks.py` uses the invented file name `windows_windows.odin` to show that imports of files for another platform are checked. Rename it to `other_linux.odin`. The property stays tested, because the test runs on macOS.

A file whose name in this list turns out to have no branch is left as it is.

### Edit by another writer

`mise.toml` has one writer in this iteration, the work package `iroh-helper`. Its task `clean` still removes `src.exe`. That writer drops the name; the task then removes only `src` from both directories.

### What stays

| Item | Reason |
|---|---|
| `src/archive/manifest.odin`, `list_matches`: accepts `files` lists with `\` | Archives of released Go versions on Windows must restore on macOS and Linux. Test: `manifest_windows_backslashes_and_type_errors` |
| `src/sync/model/path.odin`: refuses drive letters, `\` and `\\` prefixes in paths | Interchange check on data from other devices |
| `check_storage_id` and folder names refuse `\` | Same |
| `env_name`: a name may start with `=` | Go's `os/exec` applies this on every system |
| `STORE_MAX :: 2560` in `src/session/store.odin` | The number came from the Windows credential limit. It now only bounds the buffers of the keychain stores; a wrap key needs 44 bytes. The text `secret too long` keeps its meaning. Update the comment |
| Tags `#+build darwin, linux` and suffixes `_unix`, `_posix` | They state what the file needs. Renaming would only move history |
| `tests/repository_policy.py`: finds Windows home paths | Protects against committed machine data |
| `tests/differential.py`: refuses drive letters and `\` in fixture paths | Keeps fixtures portable |
| Notes on the end of Windows support in `README.md` and the release-workflow skill | Needed by users of older releases |

### Inspected without a Windows branch

`specs/*.qnt`, `proofs/*`, `proofs/extracted/*`, all kernels, `tests/regression`, `tests/checks/*.json`, `tests/import_rules.json`, `.github`, and the adapters `bws_call`, `cli_dispatch`, `folder_lifecycle`, `session_admin`, `sync_plan`, `sync_run` and `vault_lock`. No model, proof or extracted file changes, so no code generation is needed. Freshness checks still run.

### Guard against reintroduction

`tests/repository_policy.py` gets `platform_findings(name, source)`, called for every `.odin` file below `src/`, `replay/` and `tests/`. It reports:

- a path that matches `(?:^|/|_)windows(?:_[a-z0-9]+)?\.odin$`. The start or `/` is needed for names such as `windows.odin` and `windows_rules.odin`;
- `\.Windows\b`;
- `\bcore:sys/windows\b`;
- a `#+build` line with the word `windows`;
- a foreign import of `system:*.lib`.

All patterns except the first run on `strip_comments(source)`, so a comment may mention the platform.

Message: `<name>: Windows application code is not supported`. A local variable named `windows`, as in `manifest.odin`, does not match. Cases go to `tests/policy_cases/platform/`: `bad_when.txt`, `bad_import.txt`, `bad_build.txt`, `bad_library.txt`, `bad_name.txt` (`src/x/store_windows.odin`), `bad_prefix_name.txt` (`src/x/windows_rules.odin`), `bad_plain_name.txt` (`src/x/windows.odin`), `good_manifest.txt`, `good_build.txt`, `good_comment.txt` (`.Windows` in a comment). The first line of a case is the file name, as in the other groups.

## Retained contracts

Signatures not listed here stay as they are in the source.

The work package `platform-cleanup` delivers the removal, the path procedures, `merge_env`, `Input`, N6, the guard and the import table. `child-conversation` follows it with `Piped`, `helper_path`, the D-Bus address parser and N1 to N5.

### Path procedures

`src/gostd/path.odin` has one set of names. The suffixes `_posix` and `_windows`, `volume_name_len` and `Abs_Error` are gone.

```odin
is_abs_path      :: proc(path: string) -> bool
clean_path       :: proc(path: string, allocator: mem.Allocator) -> (string, mem.Allocator_Error)
clean_slash_path :: clean_path // for names that are not local files, such as archive entries
dir_path         :: proc(path: string, allocator: mem.Allocator) -> (string, mem.Allocator_Error)
abs_path         :: proc(cwd, path: string, allocator: mem.Allocator) -> (string, mem.Allocator_Error)
```

- `clean_path` is Go's `filepath.Clean`, `dir_path` is `filepath.Dir`. The empty path becomes `.`.
- `abs_path` is lexical. It joins with `cwd` unless the path is absolute. The caller checks `env.cwd_err` first.
- The caller owns every result. NUL bytes pass through; the caller that opens the path rejects them.

`is_within :: proc(path, base: string) -> bool` in `src/admin` takes two cleaned paths and decides like Go's `filepath.Rel` followed by the `..` prefix test. `/tmp/..x` below `/tmp` is therefore refused, as in Go.

### Storage

Rows F02, F12, F13 and X15. The bytes and algorithms are those of the [vault design](design-odin-vault.md).

| Topic | Contract |
|---|---|
| Layout | `<data>/vault/{meta.v1.json,vault.v1.bin,config.v1.bin,.kinko-vault-marker,.mutation.lock}`, `<data>/lock/{session.token,.session.lock}`, `<data>/folders/`. Directories 0700, files 0600 |
| Purge | Only the listed names are accepted. A symlink, a subdirectory or another entry refuses the whole purge |
| Lock file | Created exclusively. Indented JSON `{pid, hostname, created_at}` plus LF. `<lock>.takeover` is an empty exclusive file. At most 200 retries with 10 ms pauses |
| Takeover | Only for the same host name and `Process_State.Gone`, which is `ESRCH` from `kill(pid, 0)`. `EPERM` means running. The lock is read again under the intent file before removal |
| Replacement | Temporary file in the same directory, mode, data, file sync, close, rename, directory sync. `Not_Replaced` guarantees the old file. `Replaced_Unsynced` always comes with an error and means that the new file is visible but may not survive a power loss. `Replaced` has no error |
| Sync | macOS uses `F_FULLFSYNC` and falls back to `fsync` on `ENOTSUP`. Linux uses `fsync` |
| Tree | Listing is sorted by bytes. Removal opens parents without following links. `remove_empty_dir` compares the recorded device and inode and gives `ESTALE` for a changed entry |

`Replace_Outcome`, `Replace_Phase`, `Step` and `System` keep all members. On success the phases are always `Rename`, `Open_Dir`, `Sync_Dir`, `Done`.

Ownership: `File.path` borrows. `Replace_Op` owns `staged` and its descriptors until it finishes or `abandon_replace` is called. Lists from `list_dir` go to `destroy_names`. `Lock` owns its path until `release_lock`.

The read path for A4 belongs to `folder-archive`. It may add procedures to `src/storage/tree.odin` after the removal has landed. The existing `read_contents`, `file_read` and `read_file` keep their results for all other callers. The step names `Open`, `Stat`, `Read` and `Close` stay the injection points.

### Streams

Row E03. `app.read`, `app.write`, `app.write_quiet` and `app.is_terminal` are unchanged.

- A read of 0 bytes is the end. `EINTR` repeats. One call moves at most 1 GiB.
- `app.write` on descriptor 1 or 2 with `EPIPE` ends the process by `SIGPIPE`; the shell sees 141. `write_quiet` ignores every error, including `EPIPE`.
- Errors read `read <name>: <errno text>` and `write <name>: <errno text>`, code 1. Commands recode them.
- `Input` is now `{file, stream, name, stream_eof}`. It holds no secret buffer. `destroy_input` stays, because callers defer it; it resets the value.

### Input

Rows E02 and G34, source `src/input/password.odin` and `src/input/fd_unix.odin`.

- `KINKO_PASSWORD_FD_TIMEOUT` is a Go duration. Unset, unreadable, zero or negative values give 5 s.
- `read_fd` duplicates the descriptor, sets `O_NONBLOCK`, polls until the deadline, and restores the flags on every path. The original descriptor stays open. The descriptor -1 in `Change_Options` means absent.
- More than 4096 bytes gives `password input exceeds maximum size (4096 bytes)`. The other texts are `invalid file descriptor`, `dup file descriptor: <errno text>`, `password input read timed out after <duration>` and `password input fd reported poll error`.
- Buffers are wiped before every return. The password lives only in the caller's `secret.Secret`.

### Session

Rows F11 and G43, source `src/session`.

- Item: service `kinko-session-wrap`, account `kinko-session-wrap:` plus the hexadecimal SHA-256 of `kinko.session.wrap.account.v1:<clean data path>:<session_pub_key_b64>`. The value is the 32-byte key in standard base64.
- `Store` stays the only interface to the keychain. macOS runs `/usr/bin/security` through `process.Runner` with the secret on standard input. Linux speaks the D-Bus protocol of `src/session/dbus`.
- `.session.lock` is held from the wrap key lookup to the publication of the token. Expiry removes only the token bytes that were observed. `unlock` refuses a vault whose machine ID changed.

One change makes a Linux rule testable on macOS. The parsing of one bus address moves from `src/session/store_linux.odin` to `src/session/dbus/address.odin`:

```odin
// Fills sun_path from one "unix:" entry. n counts the bytes used, including the
// final zero of a path or the leading zero of an abstract name.
parse_address :: proc(entry: string, sun_path: []byte) -> (n: int, ok: bool)
```

- It first sets every byte of `sun_path` to zero. `unix_address` did this through `addr^ = {...}`, and `decode_address` relies on it: it writes neither the final zero of a path nor the leading zero of an abstract name. A caller may therefore reuse a buffer.
- With fewer than 2 bytes it returns `0, false` before it slices.
- Every refusal returns `0, false`; the buffer then has no meaning.
- `percent_digit` and `decode_address` move along unchanged. `split_at` stays in `store_linux.odin`; the parser uses `strings.partition`, which gives the same parts.
- The rules stay: `path` and `abstract` together, a wrong escape, a NUL in a path, an empty name and an overlong name are refused. The last value of a repeated key counts.

`unix_address` sets the family, calls `dbus.parse_address(entry, addr.sun_path[:])` and returns `size_of(addr.sun_family) + n, ok`.

### Processes

Row X13, source `src/process`.

```odin
merge_env :: proc(inherited: []string, selected: []Env_Pair, secret: mem.Allocator) -> ([]string, fault.Error)
child_env :: proc(inherited: []string, selected: []Env_Pair, secret: mem.Allocator) -> ([]string, fault.Error)
```

`child_env` only calls `merge_env`; keep it, because the contract names it. The order of the result and the text `exec: environment variable contains NUL` are unchanged. Entries are owned by `secret`.

`Request`, `Result`, `Failure`, `Runner`, `run_captured`, `start_child` and `wait_child` are unchanged. The kernel `src/process/kernel` decides for captured children: the first failure wins, a child that was not reaped gets `SIGKILL` once, and the call ends only after it was reaped. Standard error is cut at 1 MiB. A closed input pipe is no failure for `run_captured`.

### Conversation with a child

`run_captured` sends one input and collects one output. The [peer helper](design-odin-sync-iroh.md) needs several messages in both directions with a decision between them. `src/process/piped_unix.odin` (`#+build darwin, linux`) provides this.

`Piped` replaces the earlier draft named `Dialogue`, which had one deadline for the whole conversation. The sync-iroh design needs a deadline per phase and a grace time at the end. [Names for sync-iroh](#names-for-sync-iroh) maps the old names.

```odin
Piped_End :: enum u8 { None, Closed, Timeout, Io }
Piped :: struct { ops: Unix_Ops, child: Unix_Child } // the zero value is a stopped conversation

piped_ops        :: proc() -> Unix_Ops // os_ops() with spawn = spawn_piped
start_piped      :: proc(path: string, argv, env: []string, secret, allocator: mem.Allocator) -> (Piped, fault.Error)
start_piped_with :: proc(ops: Unix_Ops, path: string, argv, env: []string, secret, allocator: mem.Allocator) -> (Piped, fault.Error)
piped_now        :: proc(p: ^Piped) -> i64
piped_read       :: proc(p: ^Piped, out: []byte, deadline: i64) -> Piped_End
piped_write      :: proc(p: ^Piped, bytes: []byte, deadline: i64) -> Piped_End
stop_piped       :: proc(p: ^Piped, grace_ns: i64) -> Exit
```

- **Start.** Standard input and output are pipes, close-on-exec and non-blocking on kinko's side. Standard error is the null device. `argv` includes `argv[0]`; `env` is passed as it is, and empty means an empty environment. A failure gives the `fork/exec` text of `start_child` and the zero `Piped`. `Unix_Ops` is held by value, so `Piped` can move, but it must not be used through two copies.
- **System calls.** `start_piped` is `start_piped_with(piped_ops(), ...)`. A test that replaces one callback starts from `piped_ops()`, never from `os_ops()`, whose `spawn` is `spawn_captured`: without `Request.stdin` it makes no input pipe, and it makes a pipe for errors that nobody reads. `start_piped_with` leaves `Request.stdin` nil and calls `ops.spawn` as given. After a successful spawn it asserts `pid > 0`, `stdin >= 0`, `stdout >= 0` and `stderr == -1`, so the wrong table stops the test at once.
- **Deadlines** are absolute values on the clock of `piped_now`. Each call has its own. A deadline that has passed gives `Timeout` before any system call. `piped_now` uses `ops.now`, or the monotonic clock if that is nil, as in the zero value.
- **Read** fills `out` or reports why not. `Closed` means that the stream ended first; the bytes received so far are lost to the caller. The descriptor stays open, and a later read gives `Closed` again.
- **Write** sends all bytes. After `EPIPE` it closes `p.child.stdin`, sets it to -1 and returns `Closed`. Reading still works then. `SIGPIPE` is handled by the existing `write_pipe`.
- **Both.** `EINTR` and `EAGAIN` repeat, limited by the deadline. Any other system error is `Io`. An empty slice returns `None`.
- **Counts without an error.** For a read of a slice that is not empty, 0 is `Closed`, and a count below 0 or above the slice is `Io`. For such a write, a count of 0, below 0 or above the slice is `Io`: a write that takes nothing and names no reason would otherwise repeat without a pause until the deadline.
- **Not running.** Before anything else, also before the empty slice, both return `Closed` if `p.child.pid <= 0` or their descriptor is negative. This check is required: `poll` ignores the descriptor -1 and waits for the whole time, and in the zero value the descriptors are 0.
- A result other than `None` does not end the child. The caller calls `stop_piped`, usually by `defer`. That is safe directly after `start_piped`, also if it failed.
- **Stop** returns `{}` at once if `p.child.pid <= 0`, without touching `ops` or a descriptor. Otherwise it closes the input unless that is -1 and asks for the status with pauses of 1 to 10 ms until the grace time is over. Then it sends `SIGKILL` and waits. The child is reaped on every path. At the end it closes the output and sets `p.child` to `{0, -1, -1, -1}`; `p.ops` stays, so `piped_now` keeps its clock. A second call therefore does nothing. If the status cannot be read, the code is 255.
- **At once.** `stop_piped(p, 0)` asks once, so a child that has already ended keeps its exit status, and otherwise kills without a pause. A caller that wants the child gone after a `Timeout` uses this.
- The output stays open until the child is reaped, so a child is not ended by `SIGPIPE`; output that nobody reads fills the pipe and ends in the kill.
- The rule for the kill is the kernel's: `FAILED_TIMEOUT`, `must_kill`, `KILLED`, `EXITED`. No signal goes to a process ID that was reaped.
- **Grandchildren** are not killed. They do not delay `stop_piped`, because it waits for the process and not for the end of the pipe.
- **Secrets.** Nothing is copied or kept. The caller wipes its buffers.
- If kinko itself is killed, nobody stops the child. The helper ends when its standard input ends, as the sync-iroh design demands.

`src/process/spawn_unix.odin`: the body of `spawn_captured` moves to a private `spawn_pipes(r, child, input, errors: bool, secret)`.

| Caller | `input` | `errors` | Descriptor 2 of the child | kinko's end of the output |
|---|---|---|---|---|
| `spawn_captured` | `r.stdin != nil` | true | Pipe | Blocking, as today |
| `spawn_piped` (private) | true | false | `posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", posix.O_WRONLY, {})` | `O_NONBLOCK` |

`O_WRONLY` matters: descriptor 0 uses `O_RDONLY` for the same device, and with that mode every write of the child to standard error fails with `EBADF`. Without a pipe for errors, `child.stderr` is -1. `run_captured_unix` does not change.

#### Names for sync-iroh

The [sync-iroh design](design-odin-sync-iroh.md) uses these names since 2026-12-29. The table records the change. Its own `Link` keeps its form, because `read` and `write` already take a deadline.

| Earlier draft of sync-iroh | With `Piped` |
|---|---|
| `Link` over `process.Dialogue` | `Link` over `process.Piped`; `now` is `piped_now` |
| `dialogue_limit(d, timeout_ns)` before a call | No such procedure. The call gets `deadline`, usually `piped_now(p) + timeout_ns` |
| A deadline that passes in a read or write kills the helper at once | `Piped` does not do this. On `Timeout` the adapter calls `stop_piped(p, 0)` and then returns `Link_End.Timeout`. The later `stop` of the controller does nothing |
| A failure at or after the deadline is `Timeout`, otherwise `Closed` | `None` and `Timeout` map to the same names, `Closed` and `Io` to `Closed`. No look at the clock |
| `stop`: a deadline of 5 s, then `dialogue_close` | `stop_piped(p, 5 * 1_000_000_000)`; the `Exit` is ignored |

Frames, limits, texts and the helper lookup belong to the iroh package.

## Errors and exit codes

No code or text changes on macOS and Linux. The removed texts could not occur there. `Piped_End` has no text; the caller maps it to its own command error.

## Deviation review

A passing suite does not close these rows. Each deviation needs the named regression, run on the final source. "Keep" means that the decision is confirmed as it stands.

### X02, vault

All tests are in `tests/parity/vault/deviations_test.odin`.

| ID | Disposition | Regression |
|---|---|---|
| D1 | Keep | `TestD1OrphanIntentHasBoundedRetries`; model witness `never_orphan_conflict` |
| D2 | Retire: it describes Windows only | `TestD2ReplaceDirectorySyncPlatform` keeps its POSIX half as `TestReplaceReportsDirectorySyncFailure` |
| D3 | Keep | `TestD3KdfLaneMinimumAndBounds`; theorem `accepted_iff` with its two mutants |
| D4 | Keep | `TestD4RejectNon32ByteDek` |
| D5 | Keep | `TestD5RejectInconsistentSessionKey` |
| D6 | Keep | `TestD6RejectSmallOrderAndNoncanonicalPublicKeys` |
| D7 | Keep | `TestD7TakeoverRetriesAfterLostRecreateRace` |
| D8 | Keep | `TestD8AllocationAndRandomFailures` |
| D9 | Retire: it describes Windows only | `TestD9ReaderDoesNotBlockReleaseOrReplace` keeps its POSIX assertions as `TestReaderDoesNotBlockReleaseOrReplace` |

### X03, session and administration

| # | Disposition | Regression |
|---|---|---|
| 1 | Keep | Model mutant `UNDO_SYNC = false`; replay mutant of `if outcome == .Not_Replaced ...` in `src/admin/password_change.odin`. **New N1** for the texts |
| 2 | Keep | T02:553 in the command tests |
| 3 | Keep | `fd_size_limit_and_descriptor_range` |
| 4 | Keep | `EXTERNAL` handshake in `tests/parity/session/dbus_test.odin`. **New N2** for addresses |
| 5 | Keep | `mac_store_exact_protocol_and_wiping`, account `unsafe\naccount` gives `.Invalid` |
| 6 | Keep, same as Go | None. A limit in the documentation, no code path |
| 7 | Keep | `with_confirm_keeps_shared_read_ahead`, `line_reader_eof_and_read_ahead` |
| 8 | Keep, same as Go | None. The orphaned key opens nothing without a token |
| 9 | Keep | `dbus_set_and_dismissal_wipe_outbound_wire`, `dbus_dismissed_unlock_and_error_replies`, `dbus_delete_matches_godbus_wire` |
| 10 | Retire: Windows only | None |
| 11 | Keep | The zone tests in `tests/parity/admin/localtime_test.odin` |
| 12 | Retire: Windows only | None |
| 13 | Keep | `TestInitRefusesCompetingInitializer`, `TestInitHoldsMutationLockThroughBootstrapPublication`, `TestInitRefusesArtifactInspectionFailure` |
| 14 | Keep | `TestExplosionRechecksAuthorizationAndMounts`, `TestReinitRechecksAuthorizationAndMounts`, `TestExplosionPreservesVaultWhileSessionPublicationIsLocked` |
| 15 | Keep | `refresh_cannot_publish_between_expired_token_and_wrap_key_removal`, `unlock_rejects_vault_replaced_before_session_publication` |

The numbers of retired entries are not reused.

### X04, secrets and shell

| Deviation | Disposition | Regression |
|---|---|---|
| `exec --all` in sorted order | Keep | `TestSelectExecSecrets` covers the selection. The test with invalid stored keys has only one bad key at a time, so it does not show the order. **New N4** |
| `export` and `hook enter` print nothing after an invalid stored key | Keep | `export_and_hook_reject_invalid_stored_key_before_writing` |
| A failed output write is an error | Keep | None found. **New N3** |
| `prune-missing` needs `ENOENT` from `stat` and `lstat` | Keep | `prune_stat_and_lstat_table`, `prune_rejects_nul_and_filesystem_errors`, `prune_keeps_broken_and_looping_links` |
| Linear import scanning | Keep | `TestImportMultilineScaling` |
| Public parser texts in six Go tests | Keep | The six cases in `tests/parity/shell-codec` |

`stat_result` in `src/secrets/prune.odin` recognizes a refused access by the end of the error text. The texts come from the fixed tables in `gostd`, so this is exact. It stays.

### New regressions

N1 to N4 belong to the tables above. N5 covers `Piped`, N6 the changed `bws` environment.

- **N1**, `tests/parity/admin/password_change_test.odin`, `password_change_reports_unsynced_commit`. `System.fault` fails the step `Sync_Dir` that follows the rename of the metadata file.
  1. Fail once: exit 13, message `Failed to persist password update atomically. No changes were applied.`; the old password works, the new one does not.
  2. Fail in the commit and in the rollback: exit 13, message `Failed to confirm password update, and rollback failed. The new password may already be in effect.`; exactly one of the two passwords works.
- **N2**, `tests/parity/session/dbus_test.odin`, `bus_addresses_accept_unix_sockets_only`. `parse_address` with `unix:path=/run/bus`, `unix:abstract=x`, `%2f` escapes and `unix:path=/a,guid=0` succeeds. `tcp:host=localhost,port=1`, `nonce-tcp:`, `unix:`, both keys, `%2`, `%zz`, `%00` in a path, and a name one byte too long fail. One buffer serves all cases and is filled with `0xaa` before each: after `path=/a` the byte behind the name is zero, after `abstract=x` the first byte is zero, and no old byte is left. Buffers of 0 and 1 byte give `0, false` for both keys, and 2 bytes take `abstract=x`.
- **N3**, `tests/parity/secrets-shell/security_test.odin`, `failed_output_write_is_an_error`. `Output.file` is a file opened for reading only and `name` is `/dev/stdout`. `show` and `get` exit 1 and `export` exits 13 with `write output: write /dev/stdout: bad file descriptor`. `hook enter` exits 13 with `failed to write hook tracking state`, `hook leave` with `failed to write hook cleanup`.
- **N4**, `tests/parity/secrets-shell/exec_test.odin`, `exec_all_reports_first_invalid_key_in_order`. The vault holds `2BAD`, `1BAD` and `GOOD`, stored in that order. `exec --all` exits 1 with `invalid environment key "1BAD"` and does not start the child.
- **N5**, `tests/parity/process/unix_test.odin`, `piped_*`:
  - the real cases under [What was confirmed](#what-was-confirmed), including a child whose write to standard error must succeed;
  - with `start_piped_with`, a failure of each fallible `Unix_Ops` callback, `EINTR` from `poll`, `read`, `write`, `waitpid` and `kill`, `EAGAIN` after a positive poll, `ECHILD` from the wait, and no `kill` after the child was reaped. `read` with the counts 0, -1 and one more than the slice, and `write` with the same three: `Closed`, `Io`, `Io` and three times `Io`, each after one call. One simulated child has 0 as its input descriptor, which is valid;
  - the zero value, and a `Piped` after `stop_piped`: read, write and an empty slice give `Closed`, stop gives `{}`, all without a system call and at once under a deadline 60 s away. Descriptor 0 of the test stays open;
  - after `EPIPE`: a second write gives `Closed` at once, a read still delivers what the child sends, and stop returns its exit code;
  - an allocation failure during the start; a missing program, followed by `stop_piped`; and the count of open descriptors before and after.
- **N6**, `tests/parity/bws/config_unix_test.odin`, `isolated_environment_counts_certificate_directory`. With `SSL_CERT_DIR=/certs` among the inherited variables the result has that entry, without it none. In both cases every entry is filled, and an inherited `SYSTEMROOT` does not appear. The present suite does not set the variable: it passes even if the exemption stays in the counting loop.

## Verification

### Formal checks

No Quint model and no Lean theorem changes. `stop_piped` uses the proved kernel for its only decision, the kill. The order of messages is modelled by `sync-iroh`.

Rerun for the final source:

| Check file | Reason |
|---|---|
| `vault.json` | `storage` changes. `VaultKernel` with 2 mutants; `vault_lock` and `vault_replace` with models, mutants, witnesses, 1,000 traces each and 3 replay mutants |
| `process.json` | `Capture` proof with 5 mutants, descriptor and oracle scripts |
| `session.json` | `SessionKernel` with 4 mutants, oracle exchange |
| `admin.json` | `session_admin` model and replay with 5 mutants |
| `input.json`, `secrets-shell.json`, `foundation.json` | Changed packages |
| `bws.json`, `archive.json`, `folder.json`, `sync-plan.json`, `sync-run.json`, `cli.json`, `cli-parser.json`, `shell-codec.json` | Changed files, and the `bws_call` replay uses `Unix_Ops` |

### Compiler and archive checks

1. `odin check src` with the strict flags for Darwin arm64 and both Linux targets.
2. **Test packages need a test build**, for example `odin build <package> -build-mode:test`. In this work `odin check` reported no error for `tests/parity/admin`, although a call had too many arguments; the test build reported it. The cause was not found.
3. `mise run verify:packages`, `mise run verify:safety`, then `mise run test`.
4. Release archives for the three targets, as in the [delivery design](design-odin-cli-delivery.md).

### Evidence for the matrix rows

| Row | Local evidence | Open |
|---|---|---|
| E02, G34 | Input suite and `test_input.py` on macOS arm64 and Linux compiler checks | None |
| E03 | `test_streams.py`, closed-stream checks, N3 | None |
| F02, X15 | Vault, archive and admin suites and Linux compiler checks | None |
| F11, G43 | Session suite with the injected runner and scripted D-Bus, N2. Linux compiler checks are recorded under D03. | None under D03 |
| F12, F13 | Both replays, `test_oracle_exchange.py` and Linux compiler checks | None |
| X13 | Process suite, `test_descriptors.py`, `test_oracle.py`, N5, N6 | None |
| X02, X03, X04 | The tables above | None beyond D03 |
| X22 | Empty result of the guard, reviewed list of what stays, corrected documents | None |

The 2026-12-29 decision closes Intel Mac and native Linux verification. D02 records native Darwin arm64, and D03 records Linux compiler and artifact checks.

### Benchmark

No speed gain is claimed. The aim is no regression. Use the existing programs with alternating runs: `tests/parity/process/benchmark.py` (environment and capture), `tests/bench/vault`, and the start-up rows of `scripts/bench.py`. Compare the optimized build before and after the removal, with at least 30 samples each. A median more than 5 percent slower in two repeated runs needs an explanation. Record the size of the release binaries.

## Corrections to other documents

Applied by the serial contract step on 2026-12-29 to the contract, `design-odin-{vault,session-admin,secrets-shell,bws,sync-plan,sync-iroh}.md` and `design-password-change.md`. D2 and D9 of the vault design and decisions 10 and 12 of the session-admin design are retired entries. cli-delivery and folder-archive had corrected their own documents.

What still names Windows in the current designs is intended: this document, the retired entries, the acceptance of `\` in old manifests, the refusal of drive letters in received paths, and notes that the platform was dropped. A search for `windows`, `SYSTEMROOT`, `UTF-16`, `CONIN$`, `Abs_Error`, `volume_name_len` and `GetConsoleMode` must find nothing else.

## Decisions

| # | Decision | Reason |
|---|---|---|
| 1 | One change by one writer, before the domain work | The edits touch 14 directories of `src` and change shared signatures. Split work would not compile in between |
| 2 | Remove the parameters, not only the branches | A `windows: bool` that is always false is dead code, and its tests would keep the dropped platform alive |
| 3 | `abs_path` returns `mem.Allocator_Error` | `Abs_Error.Invalid` came only from `GetFullPathNameW` |
| 4 | Keep `STORE_MAX`, `PATH_SEPARATOR` and the file suffixes | Changing them gives no benefit |
| 5 | Keep the reading of `\` in old manifests | Data safety for existing users, not platform support |
| 6 | `Piped`, not `Dialogue`, has a deadline per call and leaves the end to the caller | The phases of a peer transfer have different limits, and `done` needs a grace time. One deadline for the whole conversation, as first prototyped here, cannot express that |
| 7 | Move the D-Bus address parser to a portable package | Decision 4 of X03 has no test that runs on macOS |
| 8 | Export `piped_ops`, and do not replace a nil `spawn` silently | The caller sees which table it changes, and the assertion finds the wrong one |
| 9 | The zero `Piped` is a stopped one | `defer stop_piped(&p, ...)` is then right on every path |
| 10 | `parse_address` zeroes the buffer itself | A parser that depends on a clean buffer from its caller fails silently |

## Shared interfaces

**Offered**

| To | Interface |
|---|---|
| All areas | The removal, finished before their edits; the [path procedures](#path-procedures); the guard |
| `folder-archive` | Storage contract; permission to add the A4 read path to `src/storage/tree.odin` after the removal. `src/folder/{storage,unsupported,owner_exit_other}.odin` and `src/archive/{archive,zip_write}.odin` are edited here once |
| `sync-iroh` | [`Piped`](#conversation-with-a-child) with the [mapping of the old names](#names-for-sync-iroh), session and storage contracts |
| `sync-run` | `src/sync/path_map.odin` without separator conversion; results on macOS and Linux unchanged |

**Needed**

| From | Interface |
|---|---|
| Serial contract | Done: the [corrections](#corrections-to-other-documents), and the signatures of `abs_path`, `merge_env`, `ERRNO_TEXT_MIN`, `Input` and `Piped` in the contract |
| `verification` | Strict checks for the three supported targets, test builds for the native test packages, and review of the changed coverage row of `vault_replace`. `tests/repository_policy.py` and its cases have one writer, `platform-cleanup`, also for the rules of the other areas |
| `sync-iroh` | `stop_piped(p, 0)` in its adapter after a `Timeout`. `child-conversation` writes `piped_unix.odin`, `spawn_unix.odin` and `helper_path.odin`; `iroh-transfer` only uses them |
| `iroh-helper`, writer of `mise.toml` | `src.exe` leaves the task `clean` |
| `folder-archive` | No edit of the files above before the removal has landed |
| `cli-delivery` | Edits in `README.md` only where a statement is no longer true |

## What was confirmed

Programs ran on macOS arm64 with Odin `dev-2026-12` in a scratch directory outside the checkout. The repository was not changed. The scratch files were deleted. Tests ran without sanitizers unless stated.

| Point | Result |
|---|---|
| All `src` deletions and edits above, applied to a private copy by a script that requires each replaced text exactly once | Strict `odin check` passes for all 33 packages on all four targets. The same command reports an inserted type error |
| `clean_path`, `dir_path`, `abs_path`, `is_abs_path`, `is_within`, old against new | 1,000,000 random cases, no difference |
| `merge_env`, old against new | 200,000 random cases, no difference |
| `vault_replace` adapter without the exception | 1,000 fresh traces (seed 42) and both fixed traces pass; coverage is complete |
| Test packages against the cleaned source, with the edits for the packages that stop compiling | 742 tests in 13 packages pass: foundation 22, process 18, vault 47, secrets-shell 140, shell-codec 29, sync-plan 68, session 31, admin 98, input 21, cli-parser 14, bws 52, sync-run 128, archive 74 |
| Root help text of the old and the new binary | Equal |
| Source size | 30,239 lines before, 27,828 after in `src`. Development builds: 8,321,552 and 8,319,376 bytes |
| The guard patterns | They match 78 tracked files today. The old name pattern missed `windows_rules.odin` and `windows_test.odin`. No file matches only in a comment. The patterns with the old name rule matched none in the cleaned `src` and `replay`; the two files that the new rule adds are deleted |
| `Piped`, first prototype on the present `src/process`: 60,000 bytes of echo, 3 MB on standard error, exit code 7, short output, a silent child, a child that does not read, a closed input, unread output, no grace time, a grandchild that holds the pipe | All ten cases as specified, plain and with the address sanitizer. Every child was reaped, a second stop did nothing, and only descriptors 0 to 2 were open at the end |
| `Piped`, second prototype with the rules above: zero value, after a failed start, after a stop, after `EPIPE`, no grace time for a running and for an ended child, and 14 simulated runs that cover errors, `EINTR` and `EAGAIN` of the system calls and a child that stays alive | As specified, plain and with the address sanitizer, with the same number of open descriptors before and after |
| `/dev/null` for standard error opened with `O_RDONLY` instead of `O_WRONLY` | The child's `echo x >&2` fails and the test reports it |
| `poll` with the descriptor -1 | Waits for the whole time and returns 0 |
| `os_ops().spawn` without `Request.stdin` | `stdin` is -1 and `stderr` is a pipe |
| `parse_address` against the present code | 1,000,000 random entries, a buffer of 16 bytes that is dirty before each call: same result, length and bytes. Without the zeroing the test fails |
| `src` with the second prototype and the moved parser | Passes `odin check` with `-vet -vet-nil-deref -vet-uninitialized -vet-atomic-access` on all four targets. The 21 tests of the process package and the 31 of the session package pass |
| `isolated_environment` without `SYSTEMROOT` | 52 `bws` tests and N6 pass. With the old exemption left in both loops the suite fails. Left only in the counting loop, the suite passes and N6 fails |

Not run: the packages `folder` and `cli` with the cleaned source; the remaining edits in tests, scripts and data; proofs, model checks, replay mutants and sanitizers with the cleaned source; oracle comparisons; release builds and benchmarks; N1 to N4 as tests of the repository, and the allocation failure of N5; the edits of `tests/test_oracle.py`, `password_change.json` and `mise.toml`; the guard as part of the policy script; anything on Linux or macOS amd64.

## Usage Examples

```bash
mise run verify:packages
mise run verify:safety
mise exec -- python -B scripts/package_checks.py run vault
mise exec -- python -B scripts/package_checks.py run process
mise exec -- python -B tests/repository_policy.py
```

## References

- [Reference index](../references/README.md)
- [Migration plan](../../impl-plans/completed/odin-migration.md), item A2
- [Parity matrix](../../impl-plans/completed/odin-migration-parity.md)
- Go source on `main`: `internal/kinko/{app,bootstrap,io,password_change,password_change_fd_unix,path_prune_missing,session,vault,runtime_display,runtime_io_commands}.go`
