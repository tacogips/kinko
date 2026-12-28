# BWS Provider and Diagnostics in Odin

## Overview

Shared names, owners, signatures, errors and test paths are fixed by the [migration contract](design-odin-migration.md). It wins where this document differs.

This document designs the provider boundary for sync, the Bitwarden Secrets Manager (`bws`) provider behind it, and `kinko doctor --provider=bws`. It covers matrix rows C15, E07 to E11, F24, F25, F33, F35, G06 to G11, G20, G58 and suites T05 to T09, T54 and T64.

The Go files at `main:internal/kinko/` stay the reference for logic that is not repeated here: `bws_cli_adapter.go`, `bws_client.go`, `bws_config.go`, `bws_transport.go`, `bws_sdk_*.go`, `doctor_bws.go`, `sync_provider.go`, and the three project lookups in `sync_run.go`, `sync_direction_v2_run.go` and `sync_maintenance_run.go`.

Main points:

- `src/provider` is a neutral contract. It knows no project, organisation, secret ID, note, size limit or argv. The sync engine imports only this package.
- `src/bws` implements it by starting the `bws` program once per call, in a private environment, with a deadline.
- Secret values reach argv only with `--bws-transport=cli-legacy`, `--allow-secret-argv` and exactly `bws` 2.0.0. A small kernel with Lean proofs makes this decision.
- `src/process` is one child-process helper that `bws`, `exec`, `security` and `hdiutil` can share.
- kinko opens no network connection itself. Tests use a fake `bws` only.

Text marked **confirmed** was tested for this document. See [What was confirmed](#what-was-confirmed).

## Packages

| Path | Content | Imports from this repository |
|---|---|---|
| `src/provider` | `contract.odin` (types), `classify.odin` (failure classes), `choose.odin` (leaves, provider choice), `doctor.odin` (doctor types) | `app`, `fault`, `gostd`, `process`, `secret`, `sync/model` |
| `src/process` | `lookup.odin`, `env.odin`, `windows_rules.odin`, `start_*.odin`, `signal_*.odin`, `status.odin`, `spawn_*.odin`, `capture_unix.odin`, `capture_windows.odin`. Written by the `process` package | `fault`, `gostd`, `secret`, `process/kernel` |
| `src/process/kernel` | `package capture`: pure rules for one captured child. Extracted to Lean | none |
| `src/bws` | `config.odin`, `config_file.odin`, `config_file_{unix,windows}.odin`, `url.odin`, `ip.odin`, `environment.odin`, `client.odin`, `response.odin`, `redact.odin`, `adapter.odin`, `transport.odin`, `sdk_gate.odin`, `project.odin`, `open.odin`, `doctor.odin`, `doctor_output.odin` | `provider`, `process`, `app`, `fault`, `gostd`, `secret`, `storage`, `bws/kernel`, `bws/format` |
| `src/bws/kernel` | `package transport`: transport choice and exposure rule. Extracted to Lean | none |

`src/cli/providers.odin` holds the provider table and is the only place that names both the engine and `bws`.

Import rules. `verify:packages` checks direct imports against the [import table](design-odin-migration.md#import-rules) of the contract:

- `src/sync` must not import `src/bws`. `src/provider` imports neither of them, only `src/sync/model`, which imports no provider. `src/bws/format` belongs to the [sync-plan design](design-odin-sync-plan.md#format).
- `src/bws` must not import `src/sync` or `src/sync/model` itself; it uses the aliases of `src/provider`. It still reaches `src/sync/model` through `src/provider` and `src/bws/format`, which import it. That is intended, so a check of the whole closure must not forbid it.
- `src/bws/format` imports `src/sync/model` and `src/sync/kernel`, but not `src/sync`. Nothing below `src/bws` imports `src/cli`, `src/admin`, `src/shell` or slap.
- Both kernels import nothing.

Core packages: `core:crypto/sha2`, `core:crypto` (random bytes, `zero_explicit`), `core:encoding/hex`, `core:strings`, `core:time`, `core:sys/posix`, `core:sys/windows`. No `core:os` process procedure is used.

## The provider boundary

### Contract

`Capability`, `Boundary`, `Attribute` and `Record` are declared in `src/sync/model`, so that planning needs no provider package. `src/provider` has aliases with the same names. Their meaning is fixed here.

```odin
package provider

Capability   :: enum u8 { Read, Reread, Write, Delete }
Capabilities :: bit_set[Capability; u8]

Boundary :: struct {
	identity:   string,      // digest; changes when the other side changes
	realm:      string,      // opaque part of entry IDs, may be empty
	attributes: []Attribute, // ordered, for this provider's own persisted format
}
Attribute :: struct { name, value: string }

Record :: struct {
	id, name, metadata, revision: string,
	value: string, // secret
	attributes: []Attribute,
}
Mutation :: struct { identity: model.Identity, id, name, metadata, value: string } // id is empty for a new record
Batch    :: struct { records: []Record, arena: secret.Arena }
```

| Capability | Meaning | Text in errors and plans |
|---|---|---|
| `Read` | `list` returns the other side's records now | `read` |
| `Reread` | One record can be read again by ID, also from a later process | `reread` |
| `Write` | kinko can create and update records without exposing values, or with the user's consent | `value-safe-mutation` |
| `Delete` | kinko can delete a record there | `delete` |

`capability_name` returns these texts. The Go names must stay because plan JSON contains `required_capabilities`. The planner must not list `reread` for BWS: Go does not know it, and the plan digest would change.

Transfer deletion policy is independent of remote capabilities. BWS permits both local and remote deletion. A provider with an empty policy permits additions and updates only. Remote deletion also requires the remote `Delete` capability.

The engine always fills `Mutation.identity`. `bws` ignores it and puts nothing of it into argv, environment or messages.

What the engine may assume:

- `list` may be the only chance to see the other side. Without `Reread` the engine must not plan a checkpoint that needs a later read, must not resume one, and must report an unclear result as unclear.
- An empty `realm` is normal. So is a record without an ID, if the provider has neither `Reread` nor `Delete`.
- A provider without `Write` cannot be the target of a push made by this engine. A peer that receives a batch and applies it itself will need a further capability and procedure. The iroh iteration adds them; nothing here has to change for that.

```odin
Provider :: struct {
	data:         rawptr,
	capabilities: Capabilities,
	transfer_policy: Transfer_Policy,
	boundary:     Boundary,
	state_key:    string, // key of the stored state in the encrypted config
	list:   proc(data: rawptr, allocator: mem.Allocator) -> (Batch, Fault),
	reread: proc(data: rawptr, id: string, allocator: mem.Allocator) -> (Batch, Fault), // one record
	create: proc(data: rawptr, m: Mutation, allocator: mem.Allocator) -> (Batch, Fault),
	update: proc(data: rawptr, m: Mutation, allocator: mem.Allocator) -> (Batch, Fault),
	remove: proc(data: rawptr, id: string, allocator: mem.Allocator) -> Fault,
	close:  proc(data: rawptr),
}
Deletion_Target :: enum u8 { Local, Remote }
Transfer_Policy :: bit_set[Deletion_Target; u8]
allows_deletion :: proc(p: ^Provider, target: Deletion_Target) -> bool
destroy_batch :: proc(b: ^Batch) // wipes and frees the arena; a second call does nothing
require :: proc(p: ^Provider, needed: Capabilities, allocator: mem.Allocator) -> Fault
```

- `data` of a BWS provider is an `Adapter` that `open` allocates on `backing`. Together with it `backing` owns its strings (version, project, child config), and every string and slice of `Provider.boundary`. `close` frees them all and then the `Adapter`. Nothing of the provider may be used after `close`; the engine clones what it keeps.
- `allocator` owns the text of `Fault.err` and nothing else. The records are in `Batch.arena`, which the provider creates for each call from its own `backing` allocator, fixed when it was opened. A caller that keeps a string of a record, for example an ID, clones it before `destroy_batch`.
- With a fault the batch is empty and its arena is already wiped and freed.
- `require` checks in the order read, reread, value-safe-mutation, delete. The caller asks for one capability at a time where Go's order differs. A nil provider gives `sync provider capability unavailable: provider is not configured`, a missing one `sync provider capability unavailable: value-safe-mutation`.
- A procedure without its capability is never nil. It returns a fault with class `Refused`.
- `payload_supported(kind)` accepts only `secret-entry/v1`. Otherwise `unsupported sync payload: "x"` with `%q`.

### Faults

```odin
Class :: enum u8 { None, Rejected, Transient, Timeout, Bad_Response, Not_Found, Refused }
Fault :: struct { err: fault.Error, class: Class, retry_after_s: i64 }

retryable       :: proc(f: Fault) -> bool // Transient or Timeout; reads only
outcome_unknown :: proc(f: Fault) -> bool // Timeout or Bad_Response after a mutation
classify_text   :: proc(message: string) -> (transient: bool, retry_after_s: i64)
```

Go's engine searches error texts and compares with BWS sentinels. In Odin the provider sets the class and the engine reads only the class. `classify_text` is the text part of `defaultSyncRetryClassifier` with `parseSyncRetryAfter`, unchanged, in Go's order of markers; it names no vendor. sync-run keeps the policy, budget and delays. As with `strconv.Atoi`, a retry-after text that is not a whole number in `i64` is skipped: the next marker is tried, and without one the value is 0. The delay is capped in whole seconds before it is turned into nanoseconds. Go multiplies first, which wraps for more than 9,223,372,036 seconds (**confirmed**).

`Not_Found` replaces `errBWSSyncSecretNotFound`. As in Go, the CLI adapter never returns it, because `bws` gives no reliable signal for it and a permission error must not look like a deletion. Only fakes produce it.

### Provider table

This is the one provider table of the program. `src/cli/providers.odin` lists the rows.

```odin
Leaf   :: enum u8 { Push, Pull, Bootstrap, Status, Reset, Reconcile, Prune }
Leaves :: bit_set[Leaf; u8]

Descriptor :: struct {
	name, label:   string,   // "bws", "BWS"
	config_prefix: string,   // "sync.bws."
	state_key:     string,   // "sync.bws.v1"; empty if it depends on the opened provider
	leaves:        Leaves,   // sync commands this provider supports; bws: all seven
	flags:         []string, // flags that only this provider accepts
	check_args: proc(args: []Option, allocator: mem.Allocator) -> fault.Error, // no I/O, before preflight
	configured: proc(s: ^Settings) -> bool,          // no I/O
	open:       proc(s: ^Settings, purpose: Purpose, allocator: mem.Allocator) -> (Provider, Fault),
	doctor:     proc(h: ^Doctor_Host, options: Doctor_Options, allocator: mem.Allocator) -> fault.Error, // nil: none
	format:     ^model.Format, // names, metadata and state JSON; for bws &format.FORMAT of src/bws/format
}
Purpose  :: enum u8 { Transfer, Maintain, Bootstrap }
Option   :: struct { name, value: string, changed: bool } // flag name without dashes
Settings :: struct {
	env:            app.Environment,
	config, shared: map[string]string, // borrowed from the vault snapshot
	options:        []Option,
	stderr:         app.Output,
	runner:         process.Runner,
	backing:        mem.Allocator, // blocks of the secret arenas, see Memory
}
```

- The engine builds messages from `label`: `Could not list BWS secrets.`, `BWS completion sync did not complete.`
- `format` is the table of the [sync-plan design](design-odin-sync-plan.md#format). BWS names, notes (F32) and state live in `src/bws/format`, so the engine never parses them.
- The state key comes from the opened provider. Offline `status` and `reset` open no provider and use `Descriptor.state_key`. For `bws` both are `sync.bws.v1`. Both may be empty: the provider then keeps no state, as decided for `iroh`.
- State of another provider lives under `sync.<name>.`. Go and BWS sync keep the encrypted config as a string map and write unknown keys back, so they ignore and preserve it. The bytes under `sync.bws.v1` do not change.
- For BWS, `attributes` of a boundary are `endpoint`, `organization_id`, `project_id`, in this order, and `realm` is the project ID. A record has `organization_id` and `project_id`. sync-plan maps them to the Go JSON names, so plan, state and checkpoint bytes stay the same.

### Provider choice

This extends Go (user decision of 2026-12-27). The rules, message texts and the check of foreign arguments are those of the [cli-delivery design](design-odin-cli-delivery.md#sync-providers). This package implements them:

```odin
Choice_Source :: enum u8 { Flag, Config, Only_Configured }

choose_provider :: proc(table: []Descriptor, leaf: Leaf, flag, stored: string, configured: []string, allocator: mem.Allocator) -> (index: int, source: Choice_Source, err: fault.Error) // pure
choose     :: proc(table: []Descriptor, leaf: Leaf, flag: string, s: ^Settings, allocator: mem.Allocator) -> (^Descriptor, Choice_Source, fault.Error)
leaf_error :: proc(table: []Descriptor, leaf: Leaf, allocator: mem.Allocator) -> fault.Error
check_foreign_args :: proc(table: []Descriptor, index: int, args: []Option, allocator: mem.Allocator) -> fault.Error
```

`choose` collects `sync.provider`, trimmed with `gostd.trim_space`, and the configured names, then calls `choose_provider`. With a nonempty flag it reads neither, so the handler calls it with `s = nil` before authentication.

1. `--provider` wins. An unknown name, or a provider without this leaf, gives `leaf_error`.
2. Else `sync.provider`. An unknown name gives 11 `Unsupported sync provider "x" in sync.provider; choices: bws.` A provider without this leaf gives `leaf_error`.
3. Else, if exactly one provider of the whole table is configured: use it, and the handler prints `Using sync provider bws, the only one configured.` to stderr. Without this leaf: `leaf_error`, no notice.
4. Else 11 `No sync provider selected. Use --provider or set sync.provider; choices: bws.`

`choices` are the rows that support the leaf, in table order, joined with `, `. `leaf_error` has code 11 and these texts. `{p}` is `--provider=` and the name for each row that supports the leaf, joined with ` or `, so with `bws` alone each text is Go's:

| Leaf | Text |
|---|---|
| `Push`, `Pull` | `Completion sync requires {p}.` |
| `Bootstrap` | `Bootstrap requires {p}.` The CLI check before preflight adds ` and a valid --from-machine-id` before the period |
| `Status` | `Online status requires {p}.` |
| `Reset` | `Reset supports only {p}.` |
| `Reconcile`, `Prune` | `Reconcile requires {p}.`, `Prune requires {p}.` |

`bws` is configured if one of these holds:

- `KINKO_BWS_ACCESS_TOKEN` is not empty in the environment or in the shared scope. It is not trimmed, because `resolve_token` does not trim either.
- An encrypted key with the prefix `sync.bws.` has a value that is not empty after `gostd.trim_space`. This includes the state `sync.bws.v1`. White space alone does not count, because `first_nonempty` ignores it too.

Other variables and `~/.bws/config` do not count.

Steps 2 to 4 need the open vault. A command without `--provider` therefore asks for the password first, where Go stops with `Completion sync requires --provider=bws.` The rule applies to `push`, `pull`, `bootstrap`, `reconcile`, `prune` and `status --online`. `reset` and offline `status` keep Go's behaviour, and plain `doctor` stays the vault doctor.

## Child processes

### Interface

```odin
package process

Request :: struct {
	path:           string,   // resolved
	argv, env:      []string, // argv[0] included; KEY=VALUE
	stdin:          []byte,   // nil: the null device
	timeout_ns:     i64,      // 0: no deadline
	stdout_limit:   int,
}
Failure :: enum u8 { None, Start, Timeout, Too_Large, Io }
Result  :: struct {
	stdout, stderr:   []byte, // in the secret allocator
	stderr_truncated: bool,   // stderr had more than the kept 1 MiB
	failure: Failure,
	code:    int,
	text:    string, // "" on success, else "exit status 3", "signal: killed", "fork/exec ...", "read output: ..."
}
Runner :: struct {
	data: rawptr,
	run:  proc(data: rawptr, r: Request, secret, allocator: mem.Allocator) -> Result,
}
```

- `run_captured` is the production procedure. Tests put a scripted procedure in `Runner`.
- `look_path`, `child_env`, `start_child` and `wait_child` of the [secrets-shell design](design-odin-secrets-shell.md#exec-c43-e06) are in this package too. Exit and signal texts are its tables.
- Go's `exec.LookPath` also checks names that contain `/`, and bws reports that error: `exec: "/x/bws": stat /x/bws: no such file or directory`, for a directory `exec: "/x": is a directory`, without permission `exec: "/x": permission denied`. `find_program` checks such names and otherwise calls `look_path`.

### Exit status

`status.odin` decodes the integer of `waitpid` for every caller: `run_captured` and `wait_child`, and with them bws, `exec`, `security` and `hdiutil`.

```odin
Exit :: struct { code, signal: int, core: bool } // code is valid if signal is 0
decode_status :: proc "contextless" (status: i32) -> Exit
```

- `signal = status & 0x7f`, `core = (status & 0x80) != 0`, `code = (status >> 8) & 0xff`.
- Do not use `posix.WEXITSTATUS`, `WTERMSIG` or `os.process_wait`. On Darwin `WEXITSTATUS` of `core:sys/posix` is `x >> 8` without a mask, and `os.process_wait` returns the unmasked `si_status` of `waitid`: 16751916 for exit 44.
- No option asks for stopped or continued children, so `0x7f` in the low bits does not occur. If it does, treat it as `Io`.
- In the probes `waitpid` itself never had bits above 15 set, also not after `exit(300)` or `exit(16751916)`. The mask makes the result independent of that.

### Start on macOS and Linux

`core:sys/posix` declares `posix_spawn` with raw pointers and has no file actions, so `spawn_unix.odin` declares them. The type is a pointer on macOS and an 80-byte, 8-aligned block in glibc and musl.

1. Search path, argv and environment for NUL. Path or argv: `fork/exec <path>: invalid argument`. Environment: `exec: environment variable contains NUL`.
2. Make two pipes and set close-on-exec on all four ends. If an end is below 3, move it with `F_DUPFD_CLOEXEC` to 3 or higher. Otherwise `adddup2` onto the same number would keep close-on-exec.
3. File actions: open `/dev/null` as 0, or with `Request.stdin` duplicate the read end of a third pipe there, see [folder-archive](design-odin-folder-archive.md#needed); `adddup2` the write ends to 1 and 2.
4. `posix_spawn`. The error is the return value: `fork/exec <path>: <errno text>`.
5. Destroy the actions and close the write ends in kinko, also after an error.

### Reading, deadline and end

All of this is `run_captured_unix`. It makes its system calls through the table `process.Unix_Ops`, whose signatures are in the [contract](design-odin-migration.md#child-processes); `spawn` of that table is steps 2 to 5 above. The loop feeds events to `capture.step` and stops when `capture.done` holds:

- `poll` both read ends with the remaining time. Read up to 64 KiB. Zero bytes mean the stream is closed. `poll`, `read` and `waitpid` are repeated on `EINTR`; the remaining time is computed again before each `poll`.
- When both streams are closed, call `waitpid` with `NOHANG`, with a pause of 1 ms that doubles up to 10 ms and is never longer than the remaining time, because a child can close its streams and go on. Check the deadline after each try.
- At the deadline, at more than `stdout_limit` bytes, or on a read error, do this in order:
  1. Call `waitpid` with `NOHANG`. If it returns the child, feed `EXITED`. The child can have ended long ago while a grandchild holds a stream.
  2. If `capture.done` holds now, the call was complete. Else feed the failure. The first failure is kept.
  3. If `must_kill` holds, send `SIGKILL`, feed `KILLED`, call `waitpid` without `NOHANG` and feed `EXITED`.
- So a child that is known to have ended gets no signal. If it ends between steps 1 and 3, the signal goes to a zombie that is still ours and has no effect.
- If `waitpid` fails with anything but `EINTR`, for example `ECHILD` because kinko was started with `SIGCHLD` ignored, feed `FAILED_IO` first and `EXITED` after it, never the other way round: `EXITED` alone could complete the call as a success. The text is `wait: <errno text>`, and no signal is sent.
- After a failure do not wait for the end of the streams. Close the read ends.
- stderr is read to its end, but only the first 1 MiB is kept. If there was more, set `stderr_truncated`.

bws uses `stdout_limit` = 256 MiB. Go has no limit.

One difference to Go is deliberate. Go waits for the end of both streams even after it killed the child. A grandchild that keeps a pipe open can then block kinko forever, with the mutation lock held. In Odin the deadline ends the call and the result is a timeout (**confirmed** on both sides).

### Windows

`Request.stdin` must be nil here. Otherwise nothing is started, and the result is `Start` with `standard input for a captured child is not supported on Windows`, see the [contract](design-odin-migration.md#child-processes).

`capture_windows.odin` uses `CreateProcessW` with the resolved path, the handle list, the environment block and the rules of the secrets-shell design. The same kernel decides.

1. `CreatePipe` twice without security attributes, so no end is inheritable. Open `NUL` for reading in the same way. Then set `HANDLE_FLAG_INHERIT` with `SetHandleInformation` on the two write ends and on `NUL` only. The read ends never have it.
2. Right after `CreateProcessW` returns, also after a failure, save `GetLastError`, then close `NUL` and both write ends in kinko, and overwrite the UTF-16 command line and environment block. With a write end left open in kinko, `PeekNamedPipe` would never report `ERROR_BROKEN_PIPE`, and every call would run into its deadline. Close the thread handle too.
3. Loop without a thread. For each open pipe call `PeekNamedPipe`, then `ReadFile` for at most the bytes it reported. `ERROR_BROKEN_PIPE` from either means closed. If a pass read something, start the next pass at once.
4. If a pass read nothing, pause for 1 ms, doubled up to 10 ms and never longer than the remaining time; a read resets it. While the child runs, the pause is `WaitForSingleObject(process, ms)`; `WAIT_OBJECT_0` feeds `EXITED`, and `GetExitCodeProcess` gives the code. After `EXITED` the pause is `Sleep(ms)`: the handle of an ended process stays signalled, so waiting for it would return at once and the loop would use a whole core while a grandchild holds a pipe.
5. On a failure use the order of macOS and Linux: `WaitForSingleObject(process, 0)`, feed the failure, and if `must_kill` holds call `TerminateProcess`, feed `KILLED`, call `WaitForSingleObject(process, INFINITE)` and feed `EXITED`. `TerminateProcess` fails with `ERROR_ACCESS_DENIED` if the child ended in the meantime. Ignore its result and wait and feed `EXITED` in this case too; the first failure stays.
6. Close the process handle and both read ends on every path.

The calls type-check for `windows_amd64`; nothing was run there.

## Configuration

### Precedence (E08, F24)

```odin
Config_Options :: struct { config_file, profile, server_url, organization_id, project_id: string, allow_test_loopback: bool } // no flag sets organization_id
Endpoints      :: struct { base, api, identity: string } // canonical text, "" if absent
Runtime_Config :: struct { config_file, profile, organization_id, project_id: string, endpoints: Endpoints, identity: [64]byte }

resolve_config :: proc(o: Config_Options, encrypted: map[string]string, env: app.Environment, allocator: mem.Allocator) -> (Runtime_Config, fault.Error)
```

| Setting | Order |
|---|---|
| File | `--bws-config-file`, `KINKO_BWS_CONFIG_FILE`, `sync.bws.config_file`, then `$HOME/.bws/config` if `HOME` is set and `lstat` finds it |
| Profile | `--bws-profile`, `KINKO_BWS_PROFILE`, `sync.bws.profile`, `default` |
| Server | `--bws-server-url`, `KINKO_BWS_SERVER_URL`, `sync.bws.server_url`, then `server_base`, `server_api`, `server_identity` of the file, then the `vault`, `api` and `identity` hosts of `bitwarden.com` |
| Organisation | `o.organization_id` (only callers inside kinko), `KINKO_BWS_ORGANIZATION_ID`, `sync.bws.organization_id`, `organization_id` of the file |
| Project | `--project-id`, `KINKO_BWS_PROJECT_ID`, `sync.bws.project_id`, `project_id` of the file |

- `first_nonempty` trims with `gostd.trim_space` and takes the first value that is not empty.
- The three endpoints of the file go through `first_nonempty` with the Bitwarden host as the last value. So `server_base = "  https://h  "` is accepted as `https://h`, and `server_base = "   "` gives the default. `organization_id` and `project_id` of the file are used as the parser returned them: white space inside quotes stays and becomes part of the identity.
- The parent's `BWS_*` variables are never read, except for the notice about `BWS_ACCESS_TOKEN`.
- All errors here have code 1 and are printed as they are.
- `allow_test_loopback` permits `http` for `localhost` and for addresses that Go's `net.ParseIP(host).IsLoopback()` accepts: `127.0.0.0/8`, `::1` and also `::ffff:127.0.0.1`, but no address with a zone, such as `::1%en0`. Do not reuse the port of `netip.ParseAddr` for this without rejecting zones. Only tests set it. No flag, variable or build option reaches it.

### Config file (F25)

Read in this order. Each failure stops.

1. `lstat` of the path as given: `inspect BWS config: lstat <path>: <errno text>`. A link: `BWS config must not be a symlink`.
2. `open` of `gostd.clean_path(path)`: `open BWS config: open <path>: <errno text>`.
3. `fstat`: `inspect opened BWS config: ...`. Another device or inode than in step 1: `BWS config changed while being opened`.
4. Not a regular file, or permission bits other than 0600: `BWS config must be a regular file with mode 0600`.
5. Owner is not `getuid`: `BWS config must be owned by the current user`.
6. Parse from the open descriptor.

Open with `O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC`. Go uses a plain open, which would block on a FIFO. If a link appears between steps 1 and 2, `ELOOP` gives the text of step 3.

On Windows Go never sees mode 0600, so it rejects every config file at step 4. Odin does the same: use `--bws-server-url`, variables or encrypted settings there.

Parser, following `parseBWSConfig`:

- Lines end at LF. A line of 65,536 bytes or more without its LF gives `read BWS config: bufio.Scanner: token too long`, also when it is the last line and has no LF; 65,535 bytes are accepted (**confirmed** for both, with a file, at the start and after another line). An error in an earlier line wins.
- Trim each line. Skip it if it is empty or starts with `#` or `;`. There are no trailing comments.
- `[...]`: trim, remove quotes of both kinds from the two ends, then remove the prefix `profiles.`. Lines before the first section belong to `default`.
- Any other line needs `=`, also in other profiles: `parse BWS config line N: expected key=value`. Split at the first one and trim both parts.
- In the chosen profile a second key fails: `parse BWS config line N: duplicate key "k" in profile "p"`, both with `%q`. An empty key counts.
- Remove one pair of equal quotes around a value. There are no escapes.

| Input | Result |
|---|---|
| `[profiles."default"]` then `project_id=q` | not read; the profile is `"default` |
| `["profiles.default"]` then `project_id=q` | `q` |
| `project_id = a = b # c` | `a = b # c` |
| `project_id='a"` | `'a"` |
| `=x`, `=y` | line 2: duplicate key `""` in profile `"default"` |
| byte order mark before `project_id=a` | not read |
| `[default` | line 1: expected key=value |

### URLs

`url.odin` ports what kinko uses of Go 1.27.3 `net/url`: `Parse`, `Hostname`, `Port`, `EscapedPath` and `String`. `ip.odin` ports the errors of `netip.ParseAddr`. Differences would change the provider identity and make saved state unusable. The order matters:

1. Cut at the first `#`. Errors of the first part quote only that part; an error in the fragment quotes the whole text.
2. Reject bytes below 0x20 and 0x7f. `*` alone is a path.
3. Read the scheme, then cut at the first `?`. A rest without a leading `/` is opaque if there is a scheme. Otherwise a `:` in its first segment is an error.
4. After `//`, the authority ends at the next `/`. Userinfo ends at the last `@`. Parse the host first, then the user name and the password separately.
5. For `http` and `https` the port begins at the first `:` of the host, so `h:443:443` is an error. For other schemes it begins at the last one.
6. In brackets only IPv6 is valid. A zone starts at `%25`.
7. `raw_path` is kept if escaping the decoded path gives another text.

Bytes that need no escape, besides letters, digits and `-._~`: in a path `$&+,/:;=@`, in a host or zone `!"$&'()*+,:;<=>[]`. `EscapedPath` returns `raw_path` if it contains only path bytes or `!'()*[]%`.

Canonical form of an endpoint, following `canonicalizeBWSEndpoint`: lower-case host, no port 443 for `https` and, with `allow_test_loopback`, no port 80 for `http`, brackets for IPv6, and the *escaped* path without trailing slashes, which is then escaped again when printed. So `/a%20b` becomes `/a%2520b`. This looks wrong but is part of the identity and of the child config. With a server URL, `/api` and `/identity` are added to the *decoded* path.

| Server URL | Base | API |
|---|---|---|
| `https://Vault.Example.COM:443/` | `https://vault.example.com` | `https://vault.example.com/api` |
| `https://h/a%20b/` | `https://h/a%2520b` | `https://h/a%2520b/api` |
| `https://h/%2F` | `https://h/%252F` | `https://h/api` |
| `https://h/[a]` | `https://h/%5Ba%5D` | `https://h/%255Ba%255D/api` |
| `https://[fe80::1%25en0]/` | `https://[fe80::1%25en0]` | `https://[fe80::1%25en0]/api` |
| `https://É.example/` | `https://%C3%A9.example` | `https://%C3%A9.example/api` |
| `https://h?`, `https://h#`, `https://h:` | `https://h` | `https://h/api` |

| Error | Cause |
|---|---|
| `parse BWS server URL: parse "U": E` | Server URL does not parse |
| `parse BWS endpoints: parse "U": E` | Values of the file. All failures, joined with LF, in the order base, api, identity |
| `BWS base endpoint must be an absolute URL` | No scheme or no host |
| `BWS base endpoint must use HTTPS` | Another scheme |
| `BWS base endpoint must not contain userinfo, query, or fragment` | An empty `?` or `#` is accepted |

One deviation: a parse error does not show userinfo. Go prints the password of `https://u:p@h:abc`. The rule works on the URL text alone, before `%q`, so it also holds for errors that come before the host is known:

- The authority starts after the first `://` that has no `/`, `?` or `#` before it, else after a leading `//`, else at the start of the text (for `1u:p@h`, where Go reports a colon in the first path segment). It ends before the next `/`, `?` or `#`, or at the end.
- If it contains `@`, replace everything up to its last `@` with `[REDACTED]`: `parse "https://[REDACTED]@h:abc": invalid port ":abc" after host`.
- An `@` later in the text, as in `https://h:x/a@b`, changes nothing.
- An escape error from the userinfo itself reads `invalid URL escape "[REDACTED]"`, because Go quotes a part of the password there.
- In `https://u:p/w@h` the authority is `u:p` by the rules of URLs. There is no userinfo to redact, and the text is Go's.

### Identity (F24)

The identity is lower-case hex SHA-256 of these parts joined with NUL: `kinko.bws.provider.v1`, base, api, identity, organisation, project.

| Input | Identity |
|---|---|
| Defaults | `3a5b6fbf238c4dde93c2c7a94d0eb79e660a3289a0031ffc76eb8bf112cef29c` |
| Defaults, `org`, `proj` | `c24b77e7adf1421cff219f704a199a6bfa39f3c4144da55e84c2dd201826c4b1` |

## The bws client

### Token and program (E07)

```odin
resolve_token :: proc(env: app.Environment, shared: map[string]string, stderr: app.Output) -> (string, fault.Error) // borrows
```

- `KINKO_BWS_ACCESS_TOKEN` of the environment comes before the shared secret of that name. With both: `NOTICE: KINKO_BWS_ACCESS_TOKEN is set; the shared secret of the same name is ignored.`
- None: 11 `BWS access token is required from KINKO_BWS_ACCESS_TOKEN or the shared secret of the same name.`
- Creating the client: an empty token fails with `BWS access token must not be empty`. Then, if the parent has `BWS_ACCESS_TOKEN`: `NOTICE: parent BWS_ACCESS_TOKEN is ignored for kinko sync.` Then find `KINKO_BWS_BIN`, else `bws`.
- Not found: `bws binary missing: install the Bitwarden Secrets Manager CLI or set KINKO_BWS_BIN: <lookup error>`. The local check of the doctor says `bws binary missing: <lookup error>`.

### Private environment (E09, F25)

Each call, also `--version`, makes a new directory `kinko-bws-<random>` in `TMPDIR`, else `/tmp`, and removes it afterwards.

- `mkdir` with mode 0700 and a random decimal suffix, up to 10,000 tries on `EEXIST`. Then `.bws` with 0700 and `.bws/config` with `O_CREAT | O_EXCL | O_NOFOLLOW`, mode 0600. Use `chmod` on the first directory as Go does.
- Failure: `prepare isolated BWS environment: <path error>`. The version check uses the same procedure and text.
- On Windows the parent directory comes from `GetTempPathW`, and `SYSTEMROOT` is added by the environment rules of the secrets-shell design.
- Remove with a walk that does not follow links. `bws` may have written state files there.
- Environment, in this order: `BWS_ACCESS_TOKEN`, `HOME` (the directory), `BWS_CONFIG_FILE`, `BWS_PROFILE=default`, then `PATH`, `TMPDIR`, `LANG`, `LC_ALL`, `LC_CTYPE`, `SSL_CERT_FILE`, `SSL_CERT_DIR` if the parent has a nonempty value. Nothing else.

Child config, with `%q` for the values. A line without a value is left out:

```text
[profiles.default]
server_base = "https://vault.bitwarden.com"
server_api = "https://api.bitwarden.com"
server_identity = "https://identity.bitwarden.com"
state_opt_out = "true"
```

`build_child_env` (real `HOME`, no config) exists in Go only for the old engine and the live test. It is ported as a test support procedure for T06:60, not as product code.

### Calls (F33)

| Operation | Arguments before `--output json --color no` |
|---|---|
| Projects | `project list` |
| List | `secret list PROJECT` |
| Read | `secret get ID` |
| Create | `secret create NAME VALUE PROJECT --note NOTE` |
| Update | `secret edit ID --value VALUE --note NOTE` |
| Delete | `secret delete ID...`; no call for an empty list |

`argv[0]` is the resolved path. Standard input is `/dev/null`. The timeout of 30 seconds and the output limit are fields of the client, so tests can lower them.

| Failure | Text | Class |
|---|---|---|
| Client without runner, path or timeout | `BWS client is not initialized` | `Refused` |
| Timeout | `bws command timed out after ` and `gostd.format_duration(client.timeout)`, so `30s`, in a test `300ms` | `Timeout` |
| Other failure with stderr | `bws command failed: <stderr>: <status text>` | `classify_text` of the whole text |
| Other failure without stderr | `bws command failed: <status text>` | the same |
| Other failure, stderr was cut | `bws command failed: error output exceeds 1048576 bytes: <status text>` | the same, from the part that was kept |
| Too much output | `bws command failed: output exceeds 268435456 bytes` | `Bad_Response` for a mutation, else `Rejected` |
| Read or `waitpid` error | `bws command failed: read output: <errno text>`, `bws command failed: wait: <errno text>` | as for too much output |
| Response | `bws returned invalid JSON: ...` | `Bad_Response` |

stderr is redacted, then trimmed. The status text is redacted too. If `stderr_truncated` is set, none of stderr is shown: the cut can split a secret, and no rule for removing the rest is safe for every overlap of token and value. The kept part is only given to `classify_text`, which returns a flag and a number. The version check uses the same text after `while inspecting version: `.

**Redaction.** Sort the values by length, longest first and stable. Skip empty ones. Replace each one in turn, everywhere, with `[REDACTED]`. The token is always in the list, for create and update also the value. A later value can match inside an earlier replacement; keep this, it leaks nothing. Example: `abcabcab ab` with `ab`, `abc`, `[` gives `[REDACTED]REDACTED][REDACTED]REDACTED][REDACTED]REDACTED] [REDACTED]REDACTED]`.

**Responses.** Decode with `gostd.json_parse` and these member names, compared as Go does (without regard to case; the last one wins; `null` leaves the field; unknown members are ignored):

- Secret: `id`, `organizationId`, `projectId`, `key`, `value`, `note`, `creationDate`, `revisionDate`.
- Project: `id`, `name`.

| Check, after `bws returned invalid JSON: ` | Text |
|---|---|
| Output is only white space | `empty response` |
| Syntax | Text of `gostd`, for example `unexpected end of JSON input` |
| Wrong type at the top | `json: cannot unmarshal object into Go value of type []kinko.bwsSecret` |
| Wrong type of an element | `json: cannot unmarshal number into .0 of type kinko.bwsSecret` |
| Wrong type of a field in a list | `json: cannot unmarshal number into Go struct field .0.id of type string` |
| Wrong type of a field in one secret | `json: cannot unmarshal number into Go struct field bwsSecret.id of type string` |
| `null` as a list | `project list must be an array`, `secret list must be an array` |
| Project without ID | `project at index N has no id` |
| Secret in a list | `secret at index N: missing id`, `... missing revisionDate`, or `secret at index N has a mismatched projectId` |
| One secret | `fetched secret: missing id`, also `created secret: `, `edited secret: ` |
| Answer to a mutation | `mutation response does not match request fields: id, projectId, key, value, note`, only the wrong ones, in this order |

Syntax errors win over type errors, and the first type error wins. IDs and revisions are trimmed only for the check. The answer to a delete is not read.

### Version gate (E10)

`--version` runs alone, without the output flags. Trim, remove a leading `bws`, trim again. An empty rest, or one with space, tab, CR or LF, gives `unrecognized BWS CLI version output "x"` with the trimmed output in `%q`. Reading and deleting work with any version; only exactly `2.0.0` may create or update.

Failure of the check: `bws command failed while inspecting version: ` and the redacted stderr, or the status text if stderr is empty.

### Adapter and transport (E10, G11)

```odin
Mode    :: enum u8 { Auto, Cli_Legacy }
Adapter :: struct {
	client:        Client,
	version:       string,
	exact, warned: bool,
	project:       string,
	stderr:        app.Output,
	transport:     u8, // of the kernel; READ_ONLY until open or a test sets it
	backing:       mem.Allocator,
}

validate_transport_selection :: proc(mode: string, allow_secret_argv: bool, allocator: mem.Allocator) -> fault.Error
select_transport :: proc(mode: string, allow_secret_argv: bool, safe, cli: ^provider.Provider, allocator: mem.Allocator) -> (selected: provider.Provider, transport: u8, err: fault.Error)
adapter_provider :: proc(a: ^Adapter, boundary: provider.Boundary) -> provider.Provider // Read, Reread, Delete
```

`validate_transport_selection` accepts an empty mode and `auto`. For `cli-legacy` without the flag: `value-safe BWS mutation transport is unavailable: cli-legacy also requires --allow-secret-argv`, kind `Secure_Mutation_Unavailable`. Else `unsupported BWS transport mode "x"`.

`transport.choose` of the kernel decides:

| Mode | Acknowledged | Safe transport | CLI | Result |
|---|---|---|---|---|
| `cli-legacy` | no | any | any | error above |
| `cli-legacy` | yes | any | no | `legacy BWS CLI transport is unavailable` |
| `cli-legacy` | yes | any | yes | CLI with `Read`, `Reread`, `Delete`, `Write` |
| `auto` | any | yes | any | safe transport |
| `auto` | any | no | yes | CLI without `Write` |
| `auto` | any | no | no | `value-safe BWS mutation transport is unavailable` |

`select_transport` works on any `Provider`. It never looks at `data`, because tests pass stubs that are not an `Adapter`, and it changes neither argument. It returns a copy and the result of the kernel:

| `transport` | Copy of | Capabilities | `create` and `update` |
|---|---|---|---|
| `ARGV` | `cli` | plus `Write` | unchanged |
| `VALUE_SAFE` | `safe` | unchanged | unchanged |
| `READ_ONLY` | `cli`, or `safe` if there is no CLI | minus `Write` | `refuse_mutation`, which returns the text of step 1 below, class `Refused` |

`open` is the only product code that turns the result into permission. It made the adapter, so it holds a typed `^Adapter` and needs no cast:

```odin
selected, transport, err := select_transport(mode, ack, safe, &cli, allocator)
if err.kind != .None { /* close cli and safe, return */ }
adapter.transport = transport
```

An adapter that nobody assigned stays `READ_ONLY` and refuses at step 1, so a forgotten assignment exposes nothing (**confirmed** with a small program, also with a stub).

`select_transport` closes nothing. Its caller owns both arguments. `open` closes both after an error and the one that was not selected after a success; the selected copy is closed once, by the engine, and the original must not be closed as well. Today `safe` is always nil.

A safe provider without `Write` counts as no safe transport. In automatic mode it replaces a missing CLI for reading, so the caller passes `cli = cli != nil || safe != nil` there. `sdk_gate.odin` never returns a provider. Its text is `BWS SDK transport is not compiled; license acceptance and target validation are required`, and with `-define:KINKO_BWS_SDK=true` `BWS SDK transport gate is not accepted for this build`.

Create and update run in this order, and nothing may be reordered:

1. Transport other than `ARGV`: `value-safe BWS mutation transport is unavailable`.
2. Validate the request: `BWS mutation project id is required`, `BWS update secret id is required`, `BWS mutation name is required`, more than 262,144 bytes `BWS secret value exceeds provider limit`.
3. Version: `BWS CLI version is not approved for mutation: inspected "X"; exact 2.0.0 is required`.
4. The warning, once per adapter: `WARNING: legacy BWS CLI mutation exposes secret values in the child process argument list.`
5. If `transport.may_expose(adapter.transport, adapter.exact)` is false, refuse with the text of step 1. This is a normal check, not an `assert`, which a build can disable. Then build argv. This is the only procedure that puts a value into argv.

In Go the plain adapter can also create, which only T05:126 uses. That test sets the transport field to `ARGV`. T05:163 compares `data` and `create` of the selected provider, where Go compares the pointer.

An empty ID for a delete gives `BWS delete secret id is required`. The adapter uses its field `project`, so the engine never passes one. `open` sets it together with the boundary after the project is known; the doctor sets it before `list`. `list_projects` is a procedure of the adapter and not part of `Provider`.

### Opening for a command

`open` follows the three Go lookups. The order is config, token, client, version, project, transport.

| Purpose | Project missing | Version check | Transport |
|---|---|---|---|
| `Transfer` (push, pull) | List projects. Exactly one is used without a message, and the config is resolved again with it. A list error gives 16 `Could not list BWS projects. <error>`, else 11 `BWS project id is required unless exactly one project is accessible.` | yes | as selected |
| `Maintain` (status online, reconcile, prune) | 1 `BWS project id is required for online sync maintenance`, before the token | yes | as selected |
| `Bootstrap` | List projects. A list error gives 16 as above. Exactly one: `NOTICE: using the only accessible BWS project <ID>.` Else 11, text below | no | none: the plain adapter with `Read`, `Reread`, `Delete` |

- `project.odin` has the lookup of `Bootstrap`, Go's `resolveBWSProjectID`: `resolve_project :: proc(client: ^Client, env: app.Environment, config: map[string]string, flag: string, stderr: app.Output, allocator: mem.Allocator) -> (string, fault.Error)`. Only this package and its tests call it.
- The bootstrap text is `BWS project id is required from --project-id, KINKO_BWS_PROJECT_ID, config key sync.bws.project_id, or an access token with exactly one project.`
- `Bootstrap` resolves the config twice, as Go does: first with `--project-id` as given, then with the resolved project as `o.project_id`. The second result supplies the child config, `Boundary.identity`, `Boundary.realm` and the attributes. So the resolved project replaces another `project_id` of `.bws/config`, which would otherwise change the identity. The second call can fail like the first, for example if the file changed.
- A client or version failure gives 16 `BWS provider is unavailable. <error>`.
- `Bootstrap` ignores the BWS flags except `--project-id`, and it resolves the token before the config.
- The bootstrap lookup reads flag, variable and encrypted config, but not the file. A project that is set only in the file still leads to a list call. Keep this.

## Doctor (C15, G20)

```odin
Doctor_Options :: struct { provider: string, online, check_write, yes, json: bool }
Doctor_Host :: struct {
	data:   rawptr,
	open:   proc(data: rawptr) -> (^Doctor_Snapshot, fault.Error), // password, lock, load
	close:  proc(data: rawptr, s: ^Doctor_Snapshot),
	path_map_count: proc(s: ^Doctor_Snapshot) -> (int, fault.Error),
	runner: process.Runner,
	random: proc(data: rawptr, out: []byte) -> bool, // storage.System.random
	random_data: rawptr,                             // storage.System.data
	stdout, stderr: app.Output,
	env:    app.Environment,
	backing: mem.Allocator, // as in Settings
}
Doctor_Snapshot :: struct { config, shared: map[string]string, state_format: i64 } // borrowed until close
Check :: struct { name, status, detail, cleanup_id: string }
```

These types are in `src/provider/doctor.odin`. sync-run fills the host with its locked snapshot, sync-plan supplies the path maps. So the doctor imports neither.

Options are checked first: 11 `Doctor provider mode requires --provider=bws.`, then 11 `--check-write requires both --online and --yes.` Then these checks, in order. A failing step ends the list.

| Check | Status and detail | Error |
|---|---|---|
| `config` | `ok`, `profile=NAME` | config error, 1, no check |
| `endpoint` | `ok`, API endpoint | |
| `project` | only if missing: `warning`, `project id is not configured` | |
| `state` | `ok`, `absent` or `format=N` | |
| `path-maps` | `ok`, `count=N` | error of the maps |
| `binary-version` | `ok` for 2.0.0, else `warning`; the version | 16 `BWS binary/version check failed. <error>`, no check |
| `transport` | `warning`, `value-safe mutation transport is not compiled; read and revision-checked delete are available` | |
| `credentials` | no token: `failed`, `missing-credentials`. Offline also `warning`, `not configured`, and exit 0 | online: 11 token text |
| `online-auth` | `ok`, `accepted`, else `failed`, category | 16 |
| `project-access` | only on failure here: `failed`, `project-not-found-or-unassigned` | 16 |
| `online-read` | on failure `failed`, category; `provider-failure` becomes `read-forbidden` | 16 |
| `project-access`, `online-read` | `ok`, `assigned`, then `ok`, `allowed` | |
| `online-write` | without `--check-write`: `warning`, `unknown-not-tested` | |
| `write-canary` | see below | 16 `BWS online diagnostic failed: write-check-failed.` |

- Errors of online checks are `BWS online diagnostic failed: CATEGORY.` The provider text is only the hidden cause.
- With a token the version is read twice, once without the token and once by the adapter. The second failure has the same text.
- The checks are always printed, also after a wrong password: text prints nothing, JSON prints `{"checks":[]}`. If printing fails, 13 `Could not write BWS doctor output.` replaces the error.
- Text line: `STATUS NAME: DETAIL`, with ` cleanup-id=ID` if there is one. JSON is compact, with HTML escapes, LF at the end and the members `name`, `status`, `detail`, `cleanup_id`; the last two are left out when empty.
- `classify_doctor_error` searches the lower-case text for the marker lists of `classifyDoctorBWSError`, in that order.

**Write canary.**

```odin
run_write_canary :: proc(p: ^provider.Provider, project: string, random: proc(data: rawptr, out: []byte) -> bool, random_data: rawptr, allocator: mem.Allocator) -> (provider.Check, fault.Error)
```

`project` is only checked for being empty. `Check.detail` is a literal. `Check.cleanup_id` is cloned from `created.records[0].id` into `allocator` directly after a successful create, before `destroy_batch` and before the read back; the record itself is gone when the check is printed. If the clone fails, the record is deleted, then the out-of-memory error is returned. After a successful delete the clone is freed and the field is empty. Both batches are destroyed on every path.

It needs `Read`, `Reread`, `Delete` and `Write`, because it reads the record back by its ID; else `failed`, `value-safe mutation capability unavailable`. The doctor uses the plain adapter, so in the released program it always ends here, as in Go. With an injected provider: name `kinko_doctor_` and 16 hex digits, value 16 hex digits, note `kinko doctor value-safe write canary`.

| Step fails | Detail | Cleanup ID |
|---|---|---|
| Capability | `value-safe mutation capability unavailable` | none |
| Empty project | `project id is required`, also the text of the error | none |
| Random bytes | empty; error `generate doctor canary identity: random source failed`. Go 1.27 ends the process instead | none |
| Create | `canary create failed` | none |
| Read back | `canary read-back failed; cleanup required` | yes |
| Delete | `canary delete failed; cleanup required` | yes |
| none | `create/read/delete succeeded`, status `ok` | none |

## Memory

The response buffer and decoded records share the call's secret arena.
Unescaped ASCII names and values may alias the response buffer. Escaped and
non-ASCII text use document blocks in the same arena. Keep the response bytes
alive and unchanged while using any returned records or projects. Destroying
the batch wipes both the response and the document blocks. Field lookup checks
exact names before applying Go-compatible case folding.

- `secret` allocators are `secret.Arena` values. The token, environment strings, native argv, both output buffers and all records live there.
- Three allocators have separate jobs:

| Allocator | From | Holds |
|---|---|---|
| `backing` | `Settings.backing` or `Doctor_Host.backing`, stored in the adapter. The heap in the program, the tracking allocator in tests | Blocks of the secret arenas; until `close` also the `Adapter`, its strings and the `Boundary`. Not the run arena of the CLI: it frees only at the end, and each retry of a large list would stay in memory |
| Arena of one call | made by the call on `backing` | Token copy, environment, argv, output, records |
| `allocator` | parameter of each call | `Fault.err`, `Check.cleanup_id`, nothing secret |

- Each call has its own arena. `Batch` owns the arena of the call that made it and remembers its `backing`, so `destroy_batch` needs no allocator. It is idempotent. A `Record` borrows from its batch. `remove`, a refused call and a failed call wipe and free their arena before they return.
- The client borrows the token from the vault snapshot. The snapshot must live longer than the provider.
- Overwrite the native argv and environment right after `posix_spawn` returns; the child has its copy.
- Error texts are built from redacted text only and are owned by `allocator`. `Boundary` belongs to `backing` until `close`.
- Every allocation error returns a static `out of memory` error. Cleanup of the directory, descriptors and child runs by `defer` on every path. The deferred removal is registered before the first file is written.

## slap types

The slap structs belong to cli-delivery. It passes the provider flags of the leaf as `[]provider.Option` with `changed`. An empty value counts as absent for `open`, but a changed flag counts for `check_foreign_args`:

| Flag | Option | Note |
|---|---|---|
| `--bws-config-file`, `--bws-profile`, `--bws-server-url`, `--project-id` | same name | |
| `--bws-transport` | `bws-transport` | default `auto` |
| `--allow-secret-argv` | `allow-secret-argv` | `true` |

`check_args` of the BWS row is `validate_transport_selection`. cli-delivery calls it before preflight and hides the text behind `Invalid sync options.`, as Go does. The doctor takes no BWS flags; it reads variables and encrypted settings only.

## Errors and exit codes

| Code | Cases |
|---|---|
| 1 | Config, file and URL errors, missing project in `Maintain` |
| 11 | Provider choice, missing token, missing project, doctor options |
| 13 | Doctor output |
| 16 | Client, version, list and diagnostic failures |

`provider_error(message, err)` makes `MESSAGE <trimmed error>` with code 16. Password, lock and metadata errors come from the other areas unchanged.

## Decisions and deviations

| No. | Decision | Difference to Go |
|---|---|---|
| 1 | Provider choice by config and by the only configured provider | New messages. Without `--provider` the password is asked first |
| 2 | The deadline ends a call even if a grandchild holds a pipe | Go waits without limit, or reports success late |
| 3 | At most 256 MiB of output, 1 MiB of stderr; stderr that was cut is not shown | Go has no limit |
| 4 | Userinfo in URL parse errors is redacted, also inside an escape error | Go prints it |
| 5 | Config file opened with `O_NOFOLLOW` and `O_NONBLOCK` | Go blocks on a FIFO |
| 6 | Failure classes instead of text search in the engine | None visible |
| 7 | Doctor keeps the double `credentials` line, the double version check and the canary that cannot succeed | None |
| 8 | No mapping of provider texts to `Not_Found` | None |
| 9 | T08 runs on the fake only | The live test is not ported; real CRUD against Bitwarden is not covered |
| 10 | One decoder for the status of `waitpid` instead of `core:sys/posix` | None; without it Darwin could show other codes |
| 11 | `select_transport` returns the transport, and `open` stores it in its adapter | None |

## What was confirmed

Checked on macOS arm64 with Odin `dev-2026-12` and Go 1.27.3. The programs were in a temporary directory and are deleted.

| Subject | Result |
|---|---|
| `posix_spawn` with pipes, in Odin | Separate streams, exit 7, SIGTERM, 20 MB on both streams at once, deadline, grandchild with an open pipe, child that closes its streams and sleeps, output limit. `ENOENT`, `EACCES` and `ENOEXEC` are return values. About 1.9 ms per `/usr/bin/true` with `-o:none` |
| Exit status on macOS | `waitpid` gave 0x2c00 for `exit 300`, `exit(300)` and `exit(16751916)`, 0xff00 for `exit(-1)`. `decode_status` with 0, 0x2c00, 0xff9d2c00, 0x01002c00, 0xffffff00, 9 and 0x8b gives 0, 44, 44, 44, 255, signal 9, and signal 11 with core dump |
| `waitpid` before the signal | `sleep 2 & exit 0` and `exit 3` with a deadline of 300 ms: failure after 300 ms, no signal, status of the child known. `sleep 2`: one signal. A `SIGALRM` during the wait gave `EINTR` once, and the repeated call the status |
| `select_transport` with stubs, clone of the cleanup ID | Small Odin tests with `-vet` and fatal bad memory |
| Fixture on two file systems | A hard link from the build output to `/tmp` fails with `EXDEV`. A symbolic link works, and `argv[0]` is the path of the link |
| Limits in Go | Config lines of 65,534 to 65,537 bytes with and without LF, loopback addresses, `strconv.Atoi` at the limits, and 14 URL errors with `@` in several places |
| Declarations for Linux and Windows | Type-check for `linux_amd64` and `windows_amd64`, including the pipes, the pause and the clean up after `CreateProcessW`. Not run |
| Go with a grandchild on the pipe | A 300 ms deadline returned after 2 s: success if the child had exited, else `signal: killed` |
| URL port, Odin prototype against the Go code | 300,000 generated URLs. All results and error texts equal |
| `unicode.to_lower` | Equal to Go for all code points |
| Config parser, JSON decoding texts, redaction, identities, URL table | Taken from output of the Go code. Texts of file errors, lookup errors and response checks were read in the source |
| Doctor | 19 cases run in Go with a script as `bws`. Read in the source only: `format=N`, a path map error, an output error, and the canary steps after the capability check |
| Preflight texts | Oracle, with temporary directories |
| Quint model | TLC, whole state space: 1,697 states, no violation. Five witnesses reached |
| Lean | Both proof files pass `raven-lean prove` |
| Mutants | 13 of 13 in Quint and 7 of 7 in Lean rejected. The theorem added for the exit before a failure also rejects `must_kill` without its check of `reaped` |

Not checked: any code on Linux or Windows, the replay adapter, the real `bws` program, and the canary steps.

## Tests

### Fake `bws` (T54, E11)

`tests/fake_bws` is an Odin program. The test task builds it once below `.raven`. The fixture makes a fresh directory with one name for each scenario: `stub-success`, `stub-stateful`, `stub-garbage`, `stub-nonzero`, `stub-slow`, `stub-remote`, `stub-partial` and `stub-partial-delete`. It finds the scenario and its files from `argv[0]`, because kinko passes the resolved path there and nothing else reaches the child. The oracle can use the same program.

- On macOS and Linux the names are symbolic links to the absolute path of the program. Hard links, as in Go, fail with `EXDEV` when `.raven` and `TMPDIR` are on different file systems, as on the development machine. A copy would work, but on Linux a program that was just written can fail with `ETXTBSY` while another test thread starts a child.
- On Windows links need a privilege. There the fixture copies the program once per directory as `stub-success.exe` and hard-links the other names, also with `.exe`, to this copy. The program removes `.exe` before it reads the scenario.
- Files: `calls.log` (one `call` per start), `mutations.log` (`create NAME`, `edit ID`, `delete`), `remote.json`, `state.json`.
- Exit codes: 9 if the token is not `fixture-kinko-token` or `KINKO_BWS_ACCESS_TOKEN` or `PARENT_ONLY_MARKER` is set; 5 without the four output arguments; 7 for a malformed create or edit; 8 for too few arguments; 6 for an unknown command; 4 for a simulated failure.
- Follow `buildStubBWS` for the answers. `slow` sleeps 2 seconds.
- For the doctor, a file `mode` next to the program changes the answers. It has lines `key=value`: `empty_token`, `version`, `version_exit`, `version_stderr`, `projects`, `projects_stderr`, `list_stderr`. A nonempty `..._stderr` value is printed, and the exit code is 4.
- The sync benchmarks set `remote_format=lines` in `mode` and generate `remote.json` with one compact JSON object per line, a unique ASCII ID as its first member, and the array delimiters on separate lines. The fake finds the ID in that layout and decodes one object for `secret get`. It uses array decoding for other layouts. The `list` response is the array verbatim, and every call is logged.
- The doctor inspects the version once with an empty `BWS_ACCESS_TOKEN`, see [Doctor](#doctor-c15-g20). `buildStubBWS` checks the token before `--version` and would exit with 9. With `empty_token=version` an empty token is accepted for `--version` only. Every other call needs `fixture-kinko-token`, and a token that is neither empty nor right always gives 9. Without the line the check is as strict as in Go.

`tests/fixture/fake_bws` has `fake_bws_paths` and `assert_no_fixture_leak`. The vault setup helpers are in `tests/fixture/vaults`. The old engine is not ported, so there is no `run_legacy_engine`.

### Parity suites

| Suite | File in `tests/parity/bws` | Cases |
|---|---|---|
| T05 | `bws_cli_adapter_test.odin` | 14 version gate, 41 redaction and environment, 59 pinned config and cleanup, 99 config bytes, 126 validation, gate and warning, 163 both acknowledgements |
| T06 | `bws_client_test.odin` | 15, 60, 83, 116, 164, 190, 236, 302, 330, 350, 403, 501, 583 |
| T07 | `bws_config_test.odin` | 11, 44, 68, 100, 124 |
| T08 | `fake_bws_ownership_test.odin` | 44 as `fake_bws_crud_ownership_scoped` |
| T09 | `bws_transport_test.odin` | 9, 35, 52 |
| T64 | `sync_provider_test.odin` | 9, 20, 35 |
| T54 | `fake_bws_helpers_test.odin` | Native tests of fixture routing, version, record lookup, partial changes and captured stderr |
| T15 | `doctor_test.odin` | 77, 98: classification and output of the doctor |
| T59 | `doctor_test.odin` | 337: `run_write_canary` with a scripted provider, success and a failing delete |
| T68 | `project_test.odin` | 16, 46: `resolve_project` with a scripted runner: flag, variable, config, the only project; none and a failing list |

T08 keeps the ownership rules: snapshot of existing IDs, prefix `kinko-real-test-` with 32 hex digits, note `{"owner":"kinko-real-bws-test","run_prefix":"..."}`, refusal to touch foreign IDs. The manifest (F35) is written with mode 0600 before the first create and after each change: `project_id`, `run_prefix`, `secret_ids`, sorted, two spaces of indentation, LF at the end. It is removed when no ID is left. The `KINKO_TEST_*` variables are not read.

### Additional tests

- URL table above, plus the replay of 2,000 generated URLs with stored Go results.
- Every row of the config, response and doctor tables, text and JSON.
- `.bws/config` with white space inside quotes: `server_base = "  https://h  "`, `server_base = "   "`, `organization_id = " org "` and `project_id = "   "`. Compare endpoints and identity with stored Go results.
- URL errors with `@` in userinfo, path and query, without a scheme and without `//`, with a bad port, and with a bad escape in name and password. No output may contain the password.
- Loopback: the addresses under [What was confirmed](#what-was-confirmed), and `http://localhost:80`.
- `decode_status` with the values listed there, among them two with bits above 15 set, on every platform with `waitpid`.
- `classify_text` with retry-after values of `9223372036854775807`, `9223372036854775808`, `+5`, `-1` and `1_0`.
- stderr of more than 1 MiB with the token across the cut: neither the token nor a part of it appears, and `status 503` at the start still gives `Transient`.
- `process`: all cases of the first row under [What was confirmed](#what-was-confirmed), NUL in path, argv and environment, closed descriptors 0 to 2, and no descriptor or child left after each.
- A failed allocation at each step of a call leaves no directory, child or descriptor.
- A canary with a scripted provider that fails at each step, an empty project and a failing random source. The cleanup ID is compared after both batches are destroyed.
- `select_transport`: each row of its table with stubs, an adapter without the assignment, and a count of `close` calls of both providers through `open`.
- A child that ended while a grandchild holds a pipe: no signal, the deadline is kept, and the process time of kinko stays below 50 ms. On Windows this is the test against the busy loop.
- `choose`: every rule and every leaf text, with a second fake descriptor that supports only `Push` and `Pull` and whose provider has only `Read`; tokens and config values of white space alone. cli-delivery's `sync_provider_choice_test.odin` covers the same through the CLI. The planner tests of sync-plan should use it too.
- A scan of argv, environment and all outputs of every fake call for the fixture values. A value may appear only in argv of `create` and `edit` under `cli-legacy`.
- Differential scenarios in `tests/scenarios/bws/`: the doctor cases, with password input and a script or the fake as `KINKO_BWS_BIN`, and the preflight texts.

## Quint model

`specs/bws_call.qnt` ([draft](#quint-draft)) covers up to three calls of one adapter: consent, version, warning, private directory, child, streams, deadline and outcome.

| Invariant | Meaning |
|---|---|
| `consent` | A value in argv implies `cli-legacy` with its flag, version 2.0.0 and one warning |
| `one_warning` | At most one warning |
| `nothing_left` | Between calls there is no directory and no running child |
| `kill_owned` | No signal after the process ID was given back, at most one, and only after a failure |
| `complete_success` | Success only with exit 0, both streams closed and no failure |
| `timeout_reported` | A call with a child reports a timeout exactly if the deadline was its first failure |
| `ambiguity` | A mutation is unclear exactly if its child ran and neither a good answer nor a failing exit status is known. This includes too much output and a read error |
| `refused_early` | A refused call starts no child |

`outcome` of the model is the table under [Calls](#calls-f33): a deadline gives `Timed_Out`; `Too_Large` and `Io` give `Bad_Response` for a mutation and `Failed` (class `Rejected`) for a read; a failing exit status gives `Failed`.

Witnesses, which must be violated: a value was exposed, a result was unclear, a pipe outlived a child that ended well and no signal was sent, a write with too much output was unclear, and a later write had no second warning.

Verify with `raven-quint verify specs/bws_call.qnt --main bws_call --invariant safe --backend tlc`. It picks a free port.

**Replay adapter**, `replay/bws_call/main.odin`. `begin` calls the real adapter through the `Provider` procedures. Its runner is `process.unix_runner(&ops)`, which is the real `run_captured_unix`. The adapter fills `process.Unix_Ops` from the variable `event` of the trace; `ctx` points to its cursor. `write` is never called, because `bws` has no input, and `close` does nothing. The output limit of the client is 1 KiB here. A cursor points to the next event of the call:

| Next event | What the table does |
|---|---|
| `start`, `start_fails` | `spawn` returns a process ID, or `EACCES` |
| `exit_good`, `exit_bad` | Remember the status 0 or 1 and go on to the next event. From now on `waitpid` returns the child |
| `close_streams` | `poll` reports both ends; `read` gives the answer that the later `complete_good` or `complete_bad` needs, then 0 bytes |
| `deadline` | `poll` or `sleep` moves `now` past the deadline |
| `too_large` | `poll` reports stdout, `read` gives more than the limit |
| `read_error` | `poll` reports stdout, `read` fails with `EIO` |
| `kill_and_reap` | `kill` adds one to the count, and `waitpid` without `NOHANG` returns status 9 |

Exit events are taken by whichever of `poll` and `waitpid` runs next. `waitpid` returns the plain status: 0 for exit 0, `0x100` for exit 1, 9 after the signal. Until an exit event was taken, `waitpid` with `no_hang` returns 0 as `reaped`. A call without `NOHANG` in that state, or a `kill` after the child was returned, fails the replay. So after `exit_good`, `deadline` the real code must find the child with its first `waitpid` and send nothing, as `kills == 0` in the model says. Every second call of `poll`, `read` and `waitpid` first fails with `EINTR`.

One real call covers all steps from `begin` to the end of the call, so the adapter compares there and not in between: `warnings`, `directory`, `kills`, `result` with the class, `ambiguous` with `outcome_unknown`, and whether a value was in argv. For the last one `spawn` searches `r.argv` for the value of the mutation, and for `directory` it notes `HOME` of `r.env`. The version check is a child of its own that the model does not have: `spawn` recognises `--version`, and the table answers it with 2.0.0 or another version, as `exact` says, without moving the cursor. `status_ok` is not compared after a signal. A trace that stops inside a call is compared up to the last complete call.

Mutants for the replay: skip the version check, warn on each write, do not remove the directory after a timeout, send the signal without the first `waitpid`, signal after `waitpid` returned the child, report too much output of a write as `Rejected`, do not repeat `waitpid` after `EINTR`, return success at exit without the end of the streams.

## Lean theorems

Extract both kernels with `raven-ir extract-lean` and prove them with `raven-lean prove`. Drafts are in the [appendix](#appendix-checked-drafts).

| File | Theorem | Statement |
|---|---|---|
| `proofs/TransportProofs.lean` | `exposure_needs_consent` | A value may be exposed if and only if the mode is `cli-legacy`, the flag is given, a CLI exists and the version is exact |
| | `auto_never_argv`, `ack_ignored_in_auto`, `unknown_mode_rejected` | Automatic mode has no way to argv |
| `proofs/CaptureProofs.lean` | `success_is_complete` | A call without failure ends only after exit and both stream ends |
| | `kill_only_owned`, `failure_is_killed` | The signal goes to a process that is still ours, and it always goes out |
| | `exited_is_never_killed` | Once the exit was seen, no later event leads to a signal |
| | `failure_sticks`, `monotone`, `done_is_final` | The first failure wins and nothing is taken back |
| | `failure_ends_with_exit` | After a failure the exit of the child ends the call, whatever the streams do |

The proofs cover the extracted text. They do not cover the comparison with `2.0.0`, the system calls, their order in `capture_*.odin`, `decode_status` or the compiler. The replay covers the order on macOS and Linux.

## Benchmarks

Build with `-o:speed`, compare with `kinko-go.bin`, both with the same fake `bws`, one warm-up and 20 runs, median and peak memory.

| Case | Purpose |
|---|---|
| `doctor --provider=bws` offline | Config, one KDF, two child starts |
| `doctor --provider=bws --online` | Four child starts |
| Decode a list of 20,000 secrets of 1 KB (22.7 MB) | Go needed 27 ms for the JSON decoding alone |
| 1,000 captured starts of the fake | Cost per call |
| 10,000 canonical URLs and identities | Pure code |

Targets: no command slower than Go by more than 10 percent. The list decoding may take up to twice Go's time if the whole command still meets the target.

## Security notes

- With `cli-legacy`, other processes of the same user can see values in the process list. This is Go's behaviour, needs both flags and prints the warning.
- The token is in the environment of `bws` only. It is never in argv, files or messages.
- Wiping covers memory of kinko, not pipe buffers or the memory of `bws`.
- For the README, in place of the Go TLS baseline: "kinko opens no network connections. The `bws` program makes all TLS connections with its own trust store; keep it updated. kinko pins the endpoints it passes to `bws` and accepts only HTTPS."

## Shared interfaces

### Offered

| To | Interface |
|---|---|
| sync-plan, sync-run | `provider.Provider`, `Record`, `Batch` with `destroy_batch`, `Mutation`, `Boundary`, `Capabilities`, `require`, `payload_supported`. Strings of a record end with its batch |
| sync-run | `provider.Fault`, `retryable`, `outcome_unknown`, `classify_text`; `choose`, `check_foreign_args`; `Descriptor.open` with a `Purpose`, which replaces `directionV2Provider`, `maintenanceBWSProvider` and the setup in bootstrap |
| sync-run | `bws.DESCRIPTOR` for tests that call a handler with the fake `bws`. The program code of `src/sync` never imports `src/bws` |
| cli-delivery | `provider.Descriptor`, `Leaf`, `Option`, `choose_provider`, `leaf_error`; `bws.DESCRIPTOR` for the table with `check_args` and the doctor |
| all sync tests | Fake `bws`, a second fake provider with only `Read` |

### Needed

| From | Need |
|---|---|
| foundation | `secret.Arena`; `gostd` JSON with Go's type errors, `quote`, `trim_space`, `clean_path`, `errno_text` |
| process | All of [Child processes](#child-processes) |
| vault | `gostd` JSON with the type names `kinko.bwsSecret`, `[]kinko.bwsSecret`, `kinko.bwsProject`, `[]kinko.bwsProject` and field paths as shown, `quote`, `trim_space`, `clean_path`, `errno_text`; `storage` path error texts |
| cli-delivery | Flags as `[]provider.Option`, the provider table, `format_duration`; the selection rules and texts. A `backing` allocator that is not the run arena. |
| sync-plan | `src/bws/format` with `FORMAT`, `src/sync/model` with `Format` and the shared types, path map count, mapping of `attributes` to the persisted JSON names |
| sync-run | A locked snapshot behind `Doctor_Host`; use of classes instead of texts; no resume without `Reread` |

## Usage Examples

```bash
# Temporary vault, real HOME, fake bws.
tmp=$(mktemp -d)
k() { bin/kinko --kinko-dir "$tmp/vault" --config "$tmp/bootstrap.toml" "$@"; }
export KINKO_DATA_DIR="$tmp/vault" KINKO_CONFIG="$tmp/bootstrap.toml"
export KINKO_BWS_BIN="$tmp/fake/stub-success" KINKO_BWS_ACCESS_TOKEN=fixture-kinko-token

k doctor --provider=bws --json
k doctor --provider=bws --online
k sync push --provider=bws --dry-run
k sync push --provider=bws --bws-transport=cli-legacy --allow-secret-argv --yes
```

## References

- [BWS sync design](design-bws-sync.md), [command interface](command.md), [architecture](architecture.md), [shared keys](design-shared-keys.md)
- [cli-delivery](design-odin-cli-delivery.md), [secrets-shell](design-odin-secrets-shell.md), [session-admin](design-odin-session-admin.md), [sync-plan](design-odin-sync-plan.md) and [vault](design-odin-vault.md) designs
- [Migration plan](../../impl-plans/active/odin-migration.md), [parity matrix](../../impl-plans/active/odin-migration-parity.md)
- [Design references](../references/README.md), with the Bitwarden CLI and access token pages

## Appendix: checked drafts

These files passed the checks reported above. The implementer moves them to the paths given and then deletes this appendix. They are kept here because this document is the only file the design step may write.

### Transport kernel

`src/bws/kernel/kernel.odin`:

```odin
// Pure transport choice of the BWS provider. Raven extracts this package to Lean.
package transport

AUTO :: u8(0)
CLI_LEGACY :: u8(1)

ACK_MISSING :: u8(0)
UNAVAILABLE :: u8(1)
READ_ONLY :: u8(2)
VALUE_SAFE :: u8(3)
ARGV :: u8(4)
UNSUPPORTED :: u8(5)

// choose picks the transport. safe means a transport that keeps values out of argv.
choose :: proc(mode: u8, acknowledged, safe, cli: bool) -> u8 {
	if mode == CLI_LEGACY {
		if !acknowledged {
			return ACK_MISSING
		}
		if !cli {
			return UNAVAILABLE
		}
		return ARGV
	}
	if mode != AUTO {
		return UNSUPPORTED
	}
	if safe {
		return VALUE_SAFE
	}
	if cli {
		return READ_ONLY
	}
	return UNAVAILABLE
}

// may_expose is the only gate in front of a call with a secret value in argv.
may_expose :: proc(transport: u8, version_exact: bool) -> bool {
	return transport == ARGV && version_exact
}
```

### Capture kernel

`src/process/kernel/kernel.odin`:

```odin
// Pure rules for one captured child process. Raven extracts this package to Lean.
package capture

NONE :: u8(0)
TIMEOUT :: u8(1)
TOO_LARGE :: u8(2)
IO :: u8(3)

EXITED :: u8(0) // waitpid returned the child
OUT_CLOSED :: u8(1)
ERR_CLOSED :: u8(2)
KILLED :: u8(3) // SIGKILL was sent
FAILED_TIMEOUT :: u8(4)
FAILED_TOO_LARGE :: u8(5)
FAILED_IO :: u8(6)

State :: struct {
	reaped, out_closed, err_closed, killed: bool,
	failure: u8,
}

done :: proc(s: State) -> bool {
	return s.reaped && (s.failure != NONE || (s.out_closed && s.err_closed))
}

// must_kill holds only while the process ID is still ours.
must_kill :: proc(s: State) -> bool {
	return s.failure != NONE && !s.reaped && !s.killed
}

// step applies one event. The first failure wins, and a finished call does not change.
step :: proc(s: State, event: u8) -> State {
	next := s
	if done(s) {
		return next
	}
	if event == EXITED {
		next.reaped = true
	} else if event == OUT_CLOSED {
		next.out_closed = true
	} else if event == ERR_CLOSED {
		next.err_closed = true
	} else if event == KILLED {
		if must_kill(s) {
			next.killed = true
		}
	} else if s.failure == NONE {
		if event == FAILED_TIMEOUT {
			next.failure = TIMEOUT
		} else if event == FAILED_TOO_LARGE {
			next.failure = TOO_LARGE
		} else if event == FAILED_IO {
			next.failure = IO
		}
	}
	return next
}
```

### Lean drafts

`proofs/TransportProofs.lean`, with the extraction in `proofs/extracted/Transport.lean`:

```lean
import proofs.extracted.Transport
open Transport

/-- A value reaches argv exactly with both opt-ins, a CLI and the exact version. -/
theorem exposure_needs_consent (mode : UInt8) (ack safe cli exact : Bool) :
    may_expose (choose mode ack safe cli) exact = true ↔
      mode = CLI_LEGACY ∧ ack = true ∧ cli = true ∧ exact = true := by
  simp only [may_expose, choose, Id.run, CLI_LEGACY, pure]
  repeat' split
  all_goals simp_all

/-- Automatic choice never falls back to argv. -/
theorem auto_never_argv (ack safe cli : Bool) : choose AUTO ack safe cli ≠ ARGV := by
  cases ack <;> cases safe <;> cases cli <;> decide

/-- The acknowledgement flag alone changes nothing in automatic mode. -/
theorem ack_ignored_in_auto (safe cli : Bool) : choose AUTO true safe cli = choose AUTO false safe cli := by
  cases safe <;> cases cli <;> decide

theorem unknown_mode_rejected (mode : UInt8) (ack safe cli : Bool) (a : mode ≠ AUTO) (b : mode ≠ CLI_LEGACY) :
    choose mode ack safe cli = UNSUPPORTED := by
  simp_all [choose, Id.run, pure, AUTO, CLI_LEGACY, UNSUPPORTED]
```

`proofs/CaptureProofs.lean`, with the extraction in `proofs/extracted/Capture.lean`:

```lean
import proofs.extracted.Capture
open Capture

/-- Success needs the exit status and the end of both streams. -/
theorem success_is_complete (s : State) (h : done s = true) (ok : s.failure = NONE) :
    s.reaped = true ∧ s.out_closed = true ∧ s.err_closed = true := by
  simpa [done, Id.run, pure, NONE, ok] using h

/-- No signal is sent after the process ID was given back, and never twice. -/
theorem kill_only_owned (s : State) (h : must_kill s = true) :
    s.reaped = false ∧ s.killed = false ∧ s.failure ≠ NONE := by
  simp [must_kill, Id.run, pure, NONE] at *
  simp [h]

/-- The first failure wins. -/
theorem failure_sticks (s : State) (e : UInt8) (h : s.failure ≠ NONE) :
    (step s e).failure = s.failure := by
  simp only [step, Id.run, NONE, pure] at *
  repeat' split
  all_goals simp_all

/-- Observations are never taken back. -/
theorem monotone (s : State) (e : UInt8) :
    (s.reaped = true → (step s e).reaped = true) ∧ (s.killed = true → (step s e).killed = true) ∧
    (s.out_closed = true → (step s e).out_closed = true) ∧ (s.err_closed = true → (step s e).err_closed = true) := by
  simp only [step, Id.run, pure]
  repeat' split
  all_goals simp_all

/-- A finished call stays as it is. -/
theorem done_is_final (s : State) (e : UInt8) (h : done s = true) : step s e = s := by
  simp [step, Id.run, pure, h]

/-- After a failure the exit of the child is enough; an open stream cannot hold the caller. -/
theorem failure_ends_with_exit (s : State) (h : s.failure ≠ NONE) : done (step s EXITED) = true := by
  cases hd : done s with
  | true => rw [done_is_final s EXITED hd]; exact hd
  | false =>
    have hs : step s EXITED = { s with reaped := true } := by simp [step, Id.run, pure, hd, EXITED]
    simp [NONE] at h
    simp [hs, done, Id.run, pure, h]

/-- A failed call whose child still runs always gets its signal. -/
theorem failure_is_killed (s : State) (h : s.failure ≠ NONE) (r : s.reaped = false) (k : s.killed = false) :
    must_kill s = true ∧ (step s KILLED).killed = true := by
  simp [NONE] at h
  simp [must_kill, step, done, KILLED, Id.run, pure, h, r, k]

/-- A child whose exit was seen is never signalled, whatever comes later. -/
theorem exited_is_never_killed (s : State) (e f : UInt8) (h : s.reaped = true) :
    must_kill (step (step s e) f) = false := by
  have h2 := (monotone (step s e) f).1 ((monotone s e).1 h)
  simp [must_kill, Id.run, pure, h2]
```

### Quint draft

`specs/bws_call.qnt`:

```quint
// Calls of the bws client: consent, warning, environment directory, child and outcome.
module bws_call {
  type Op = Read | Write | Delete
  type Child = Absent | Alive | Reaped
  type Trouble = Nothing | Timeout | Too_Large | Io // the failures of the capture kernel
  type Result = Pending | Refused | Good | Failed | Timed_Out | Bad_Response

  var event: str       // last action with its input, for the replay
  var legacy: bool     // cli-legacy with its acknowledgement
  var exact: bool      // inspected version is 2.0.0
  var op: Op
  var active: bool
  var warnings: int
  var directory: bool  // the private environment directory exists
  var child: Child
  var streams_open: bool
  var status_ok: bool
  var failing: Trouble
  var kills: int       // signals sent in this call
  var result: Result
  var ambiguous: bool
  var exposed: bool    // some child had a value in argv
  var bad_kill: bool   // a signal went to a process ID that was given back
  var calls: int
  var cut: bool        // the call ended while a stream was open

  val MAX_CALLS = 3

  // What the client reports for a child that is gone.
  pure def outcome(o: Op, f: Trouble, ok: bool, json_ok: bool): Result =
    if (f == Timeout) Timed_Out
    else if (f != Nothing) { if (o == Read) Failed else Bad_Response }
    else if (not(ok)) Failed
    else if (json_ok or o == Delete) Good
    else Bad_Response

  action init = all {
    nondet l = Set(true, false).oneOf()
    legacy' = l,
    nondet e = Set(true, false).oneOf()
    exact' = e,
    event' = "init",
    op' = Read, active' = false, warnings' = 0, directory' = false, child' = Absent,
    streams_open' = false, status_ok' = false, failing' = Nothing, kills' = 0, result' = Pending,
    ambiguous' = false, exposed' = false, bad_kill' = false, calls' = 0, cut' = false,
  }

  action keep_config = all { legacy' = legacy, exact' = exact }

  action begin(o: Op): bool = all {
    not(active), calls < MAX_CALLS,
    keep_config, op' = o, calls' = calls + 1, event' = "begin", kills' = 0,
    streams_open' = false, status_ok' = false, failing' = Nothing, child' = Absent,
    ambiguous' = false, exposed' = exposed, bad_kill' = bad_kill, cut' = false,
    if (o == Write and not(legacy and exact)) all {
      active' = false, result' = Refused, warnings' = warnings, directory' = false,
    } else all {
      active' = true, result' = Pending, directory' = true,
      warnings' = if (o == Write and warnings == 0) 1 else warnings,
    }
  }

  action finish(e: str, r: Result): bool = all {
    event' = e, active' = false, result' = r, directory' = false,
    ambiguous' = (op != Read and (r == Timed_Out or r == Bad_Response)),
    keep_config, op' = op, calls' = calls, warnings' = warnings, kills' = kills,
    exposed' = exposed, bad_kill' = bad_kill, cut' = streams_open,
    child' = child, streams_open' = false, status_ok' = status_ok, failing' = failing,
  }

  action start_fails = all { active, child == Absent, finish("start_fails", Failed) }

  action running(e: str, c: Child, s: bool, ok: bool, f: Trouble, k: int, x: bool, b: bool): bool = all {
    event' = e, child' = c, streams_open' = s, status_ok' = ok, failing' = f, kills' = k,
    exposed' = x, bad_kill' = b,
    active' = active, result' = result, directory' = directory, ambiguous' = ambiguous,
    keep_config, op' = op, calls' = calls, warnings' = warnings, cut' = cut,
  }

  action start = all {
    active, child == Absent,
    running("start", Alive, true, false, Nothing, kills, exposed or op == Write, bad_kill),
  }
  action close_streams = all {
    active, child != Absent, streams_open, failing == Nothing,
    running("close_streams", child, false, status_ok, failing, kills, exposed, bad_kill),
  }
  // The real call sees the exit at the next waitpid, also at the one before a failure is recorded.
  action exit(ok: bool): bool = all {
    active, child == Alive, failing == Nothing,
    running(if (ok) "exit_good" else "exit_bad", Reaped, streams_open, ok, failing, kills, exposed, bad_kill),
  }
  // An open stream can outlive the child, and a child its streams. Only a deadline is possible in the latter case.
  action trouble(f: Trouble): bool = all {
    active, child != Absent, failing == Nothing,
    if (f == Timeout) (child == Alive or streams_open) else streams_open,
    running(if (f == Timeout) "deadline" else if (f == Too_Large) "too_large" else "read_error",
      child, streams_open, status_ok, f, kills, exposed, bad_kill),
  }
  action kill_and_reap = all {
    active, failing != Nothing, child == Alive,
    running("kill_and_reap", Reaped, streams_open, false, failing, kills + 1, exposed, bad_kill or child != Alive),
  }
  action complete(json_ok: bool): bool = all {
    active, child == Reaped,
    failing != Nothing or not(streams_open),
    finish(if (json_ok) "complete_good" else "complete_bad", outcome(op, failing, status_ok, json_ok)),
  }

  action step = any {
    nondet o = Set(Read, Write, Delete).oneOf()
    begin(o),
    start_fails, start, close_streams, kill_and_reap,
    nondet ok = Set(true, false).oneOf()
    any { exit(ok), complete(ok) },
    nondet f = Set(Timeout, Too_Large, Io).oneOf()
    trouble(f),
  }

  val ended = not(active) and child == Reaped // a call that had a child

  val consent = exposed implies (legacy and exact and warnings == 1)
  val one_warning = warnings <= 1
  val nothing_left = not(active) implies (not(directory) and child != Alive)
  val kill_owned = not(bad_kill) and kills <= 1 and (kills == 1 implies failing != Nothing)
  val complete_success = result == Good implies (status_ok and not(cut) and failing == Nothing)
  val timeout_reported = ended implies (failing == Timeout iff result == Timed_Out)
  // Unclear exactly if a mutating child ran and neither a good answer nor a failing exit status is known.
  val ambiguity = not(active) implies
    (ambiguous iff (op != Read and child == Reaped and result != Good and (failing != Nothing or status_ok)))
  val refused_early = result == Refused implies child == Absent
  val safe = and {
    consent, one_warning, nothing_left, kill_owned, complete_success,
    timeout_reported, ambiguity, refused_early,
  }

  // Witnesses: each must be violated by a run.
  val never_exposed = not(exposed)
  val never_ambiguous = not(ambiguous)
  val never_held_pipe = not(result == Timed_Out and status_ok and kills == 0)
  val never_lost_answer = not(op == Write and ended and failing == Too_Large and ambiguous)
  val never_second_write = not(exposed and calls == 3 and warnings == 1 and op == Write and child == Reaped)
}
```
