# Odin CLI, Test Harness and Delivery

Design of the command line, runtime contract, differential tests, CI and release packaging of the Odin port.

## Overview

Shared names, owners, signatures, errors and test paths are fixed by the [migration contract](design-odin-migration.md). Supported targets are macOS arm64 and Linux amd64 and arm64. See [Evidence per platform](#evidence-per-platform-d02-d03) for macOS runtime and Linux compiler and artifact checks.

This document covers matrix rows C01-C06, C53-C57, E01, E03-E04, E09, F25, D01-D11, G01-G02, G06-G11, G12-G16, X06, suites T01, T05-T12, T31 and T48, and the audit findings A6, A7, A11 and A13 of the [parity matrix](../../impl-plans/completed/odin-migration-parity.md). The behaviour is that of Go `main` at `0e4fdef`, version 0.1.11. Go files named below are read with `git show main:PATH`.

Commands are slap structs. slap parses one command level and has its own error texts, so a kinko-side compatibility layer sits in front of it:

```text
argv -> find walk -> traverse -> flag parser -> help/arity -> canonical argv -> slap.parse -> Command union -> dispatch
```

The layer decides what the arguments mean and produces every user-visible parse message. slap fills the typed struct from an argv that is already valid. An error from slap after that point is an internal defect, not a user error.

Iteration 2 delivered all parts: the provider `iroh` and the group `peer` (`registration`, package `peer-cli`) and the helper program `kinko-iroh` (`delivery`, packages `iroh-helper`, `helper-delivery` and `release-evidence`).

Iteration 3 changes no command, message, file format or archive. It adds a [check of status statements](#status-statements-a11) (D10), a [repeatable rehearsal](#rehearsal-of-the-hosted-run-d06) of the hosted test run (D06) and an [evidence checklist](#evidence-checklist). `src/main.odin` (G01) and `src/cli` (G14) stay as they are. T11, T12 and T41 are their regression tests, and one test of T12's file is [split](#split-of-a-wiring-test).

Iteration 4 works on A13 (D08, D09). The release build gives source and toolchain paths [stable names](#reproducible-archives-a13), so that equal sources give equal archives in every checkout. No command, message, member name or interface of kinko changes. G01, G02 and T01 keep their Odin counterparts, and `KINKO_VERSION` is passed as before.

Behaviour is byte compatible, including help and completion output. The extensions are the choice of a [sync provider](#sync-providers), the group [`peer`](#peer) and three flags of `sync push` and `sync pull`. Deviations are listed in [Decisions and deviations](#decisions-and-deviations).

## Technical Details

### Packages and dependencies

Imports point downward only. `mise run verify:packages` compares every import with one table, see the [contract](design-odin-migration.md#import-check).

| Path | Content | May import |
|---|---|---|
| `slap/`, `slap/kernel/` | Unmodified copy of slap revision `eda607e` with `LICENSE` and `UPSTREAM` | `core:` |
| `src/gostd/` | Byte-exact Go library rules without I/O. Rules in the [vault design](design-odin-vault.md); this area adds durations, CSV and `abs_path` | `core:` |
| `src/fault/` | The one error type and the exit codes | `core:` |
| `src/app/` | Runtime, streams, environment snapshot, terminal check | `core:`, `src/fault`, `src/gostd` |
| `src/cli/kernel/` | Integer-only argument classification and digit bounds, extracted to Lean | nothing |
| `src/cli/` | Command types, compatibility layer, help, completion, dispatch, global options | all above and the domain packages, now also `src/peer`. Only `providers.odin` may import `src/bws` and `src/iroh` |
| `src/main.odin` | Builds the production services, runs, prints the error, exits | `src/cli`, domain packages |

The `cli-parser` package writes everything that needs no domain package, with all slap structs. The `cli` package writes the rest. The last column names the writer.

Domain packages may import `src/fault`, `src/gostd` and `src/app`, never `src/cli`. `src/app` holds no domain type.

`src/cli` files, each below 1000 lines:

| File | Go source | Content | Package |
|---|---|---|---|
| `names.odin` | `constants.go` | Command, hook, copy/move and shell names, `KINKO_HOOK_KEYS` | cli-parser |
| `commands.odin`, `hook_commands.odin`, `sync_commands.odin`, `peer_commands.odin` | `cobra_runtime.go`, `cobra_runtime_sync.go`, `cobra_hook.go` | slap structs, `Command` union, static `Node` tree | cli-parser |
| `compat.odin`, `walk.odin`, `canonical.odin`, `number.odin` | Cobra, pflag, `strconv` | Walks, flag parser, canonical argv, `parse_int` over the kernel | cli-parser |
| `help.odin`, `complete.odin` | Cobra | Help renderer and `__complete` | cli-parser |
| `defaults.odin`, `getwd.odin`, `getwd_posix.odin` | `cobra_runtime.go`, `os.Getwd` | Environment snapshot, defaults, working directory | cli-parser |
| `options.odin` | `cobra_runtime.go` | Finalize, preflight | cli |
| `dispatch.odin` | `cobra_runtime.go`, `main.go` | `run` and the exhaustive command switch | cli |
| `hook.odin` | `cobra_hook.go` | Hook dispatch | cli |
| `doctor.odin`, `sync.odin` | `cobra_runtime_sync.go` | Doctor and sync validation, dispatch | cli |
| `providers.odin`, `services.odin` | none | The provider table, `Services` | cli |
| `version.odin` | `internal/build/build.go` | `KINKO_VERSION` | cli-parser |
| `errors.odin` | `cli_error.go` | Constructors for CLI-only messages. The error type is in `src/fault` | cli-parser |
| `platform_posix.odin` | runtime behaviour | SIGPIPE | cli-parser |

`/vendor/` is git-ignored except for the Raven submodule, so slap lives at the top level. `slap/UPSTREAM` records the revision and one SHA-256 per file; `tests/repository_policy.py` compares them. slap needs no patch.

### Runtime contract (`src/app`, `src/fault`)

```odin
Global_Options :: struct {
	profile, path, data_dir, config_path: string,
	data_dir_explicit, force, confirm:     bool,
	keychain_preflight:                    string, // required | best-effort | off
}
Input :: struct {
	file:    ^os.File, stream: io.Stream, // exactly one of the two is set
	name:    string,        // Go's file name for error texts, "" for a test stream
}
Output :: struct {
	file: ^os.File, stream: io.Stream, // exactly one of the two is set
	name: string,
}
Environment :: struct {
	vars:    []string, // K=V
	cwd:     string,   // as Go's os.Getwd, see below
	cwd_err: string,   // nonempty if the working directory is unknown; cwd is then empty
}
Runtime :: struct {
	stdin: Input, stdout, stderr: Output,
	env:   Environment,
	opts:  Global_Options,
	raw_args: []string,
}
```

- The process streams have only `file`, test streams only `stream`. TTY checks and child inheritance use `file`; without one the stream is not a terminal, as in Go for a non-`*os.File`.
- `main` sets the names `/dev/stdin`, `/dev/stdout` and `/dev/stderr` on all platforms, as Go does. Code that opens another file for `app.read` or `app.write` sets the name that Go passes to `os.OpenFile` or `os.NewFile`, for example `/dev/tty`.
- An `Input` is passed by pointer.
- Standard input is unbuffered here. A reader that needs a buffer owns it for the whole command, so no bytes meant for a child or a second prompt are lost.
- Output is unbuffered, one write per message. All reads and writes go through `app.read` and `app.write`, see [Reading and writing](#reading-and-writing).
- `env_lookup(env, name) -> (string, bool)` returns the first match of a name. Nothing below `main` reads the process environment, so tests never call `setenv` and can run in parallel.
- `home_dir(env) -> (string, fault.Error)` reads `HOME` from `vars`. There is no separate home field, so a test that sets or removes the variable changes the result, as `os.UserHomeDir` does. Missing and empty both give `$HOME is not defined`.
- `src/main.odin` fills the snapshot once with `cli.capture_environment`. A test that needs an unknown working directory (T02:125) sets `cwd_err`.
- Strings in `Runtime` and in command options borrow argv, the environment snapshot or the run arena. They are valid until `cli.run` returns. Secrets must not be put in the run arena; their owners wipe them.

```odin
package fault
Error :: struct {
	kind:      Kind,          // .None is success; replaces errors.Is and errors.As
	code:      int,           // process status, see below
	text:      string,        // what main prints
	cause:     string,        // wrapped error, never printed, read by tests
	allocator: mem.Allocator, // owns text and cause; without a procedure both are literals
}
fixed   :: proc(code: int, $text: string, kind: Kind = .Other) -> Error // literal, no cause, no allocation
fail    :: proc(code: int, text: string, cause := "", kind: Kind = .Other, allocator := context.allocator) -> Error
wrap    :: proc(err: Error, prefix: string, allocator := context.allocator) -> Error // "prefix: text"; consumes err
recode  :: proc(err: Error, code: int) -> Error // moves err
clone   :: proc(err: Error, allocator: mem.Allocator) -> Error // err stays with the caller
destroy :: proc(err: ^Error) // clears err; a second call does nothing
exit_status :: proc(err: Error) -> int
```

An error owns both strings or none. There is no mixed state and no borrowed text:

- `fail` clones `text` and `cause` into `allocator`, also when one of them is a literal. The caller keeps its arguments, which may be temporary.
- `fixed` takes a compile-time constant, so a temporary string does not compile. Use it for messages without a cause.
- `wrap` allocates new strings, keeps kind, cause and code, and destroys the strings of `err` with the allocator of `err`. The two allocators may differ. An error of kind `.None` or `.Out_Of_Memory` is returned unchanged.
- If an allocation fails, all partial results are freed. The result has kind `.Out_Of_Memory`, the code that was asked for, and the literal text `out of memory`.
- `clone` of a literal error copies the struct only.

`cli.run` makes the arena the `context.allocator` for parsing and handlers, so every error inside it lives there. The last step before the arena is destroyed is `fault.clone(err, caller)`, where `caller` is the `context.allocator` at entry. This is the only place where an error leaves the arena. Each test destroys the returned error.

`Kind` is listed in the [contract](design-odin-migration.md#errors-and-exit-codes). One point is a requirement: `code` is an `int`, because it also carries child codes and sums. The codes are integer constants.

The caller owns a returned error. `main` prints it, computes the exit status and destroys it. An error text must never contain a secret; a hidden cause can contain option text such as selectors and is not printed.

#### Reading and writing

```odin
package app
read  :: proc(in_: ^Input, buffer: []byte) -> (n: int, err: fault.Error) // n is 0 at the end
write :: proc(out: ^Output, bytes: []byte) -> fault.Error                 // all bytes or an error
```

`os.to_stream` and its aliases `os.to_writer` and `os.to_reader` must not be used for a process stream: they turn every platform error, also a broken pipe, into `io.Error.Unknown`. That is why the process streams have no `stream`. Code that uses it by mistake gets `.Unsupported`. `fmt.print*`, `fmt.eprint*` and `fmt.fprint*` call `os.to_stream` themselves.

`tests/repository_policy.py` therefore rejects these names in `src/`, with or without a call: `os.to_stream`, `os.to_writer`, `os.to_reader`, `fmt.print*`, `fmt.eprint*` and `fmt.fprint*`. It also rejects an import of `core:os` or `core:fmt` under another name, which would hide them. `strings.to_writer`, `strings.to_reader` and `fmt.sbprint*` stay allowed. The policy test has one bad file per name.

**Rules for `read`.** The buffer must not be empty (assertion), so `n == 0` without an error always means the end. A call returns as soon as it has some data; it does not fill the buffer. The end is not remembered: a terminal can go on after Ctrl-D.

| Source | Data | End, `(0, {})` | Error |
|---|---|---|---|
| File | `posix.read` | 0 bytes | Any other errno |
| `stream` | `io.read` | `io.Error.EOF`; with `n > 0` the data is returned now and the end on the next call | Any other `io.Error` |

A test stream must report its end as `.EOF`. `(0, .None)` from a stream is an error with the text `multiple Read calls return no data or error`, so that a faulty test stream is noticed.

**Rules for system calls.**

- **Files.** Loop over `posix.write(os.fd(file), ...)` or `posix.read`, repeat after `EINTR`, continue after a short write. After `EAGAIN` wait with `posix.poll` without a time limit and repeat: a parent can pass a non-blocking pipe, and Go waits for it. `os.write` would also report the broken pipe, but it merges `EPERM` with `EACCES`. The raw number goes to `gostd.errno_text`.
- **`EPIPE` on descriptor 1 or 2.** Set `SIGPIPE` to its default action, unblock it, raise it, and call `_exit(141)` if the process still runs. `defer` blocks do not run, as in Go; a mutation lock left behind is taken over later. On any other descriptor `EPIPE` is an ordinary error.
- One call transfers at most 1 GiB, as in Go. macOS rejects counts above the 32-bit range.
- **`stream`, writing.** `io.write_full`.

**Errors** have code 1 and Go's text `write <name>: <errno text>` or `read <name>: <errno text>`, for example `write /dev/stdout: no space left on device`. The name is the field `name`, never `os.name(file)`: that is `/proc/self/fd/1` on Linux. Without a name the text is `write: <text>` or `read: <text>`. An `Input` or `Output` with neither `file` nor `stream` gives `invalid argument`, as a nil file does in Go. Handlers add a prefix or a code with `wrap` and `recode`.

#### Exit codes

| Code | Constant | Meaning |
|---:|---|---|
| 0 | | Success |
| 1 | `EXIT_FAILURE` | Any other error, all parse and global option errors |
| 10 | `EXIT_AUTH` | Locked, wrong password, no session |
| 11 | `EXIT_POLICY` | Refused by policy or invalid option combination |
| 12 | `EXIT_LOCK` | Lock contention |
| 13 | `EXIT_IO` | I/O |
| 14 | `EXIT_METADATA` | Corrupt or unsupported metadata |
| 15 | `EXIT_CONFLICT` | Sync conflict |
| 16 | `EXIT_PROVIDER` | Provider failure |
| child | | `exec` propagates the child status |

`exit_status` returns 0 only for kind `.None`. A failure whose code is 0 becomes 1. A child killed by a signal has status -1 in Go and exits 255; Odin does the same. An empty message prints the cause text, or `command failed` if there is none.

`main` writes the text and one LF to stderr, then exits. Usage is never printed after an error. A failing child also prints Go's text, for example `exit status 7`. Only `main` calls `os.exit`, after all cleanup, because it skips `defer`.

#### Handler convention

```odin
handler :: proc(h: ^Host, options: Options) -> fault.Error // Host and Options belong to the domain
run     :: proc(args: []string, services: ^Services, rt: ^app.Runtime) -> fault.Error
```

Each domain declares a `Host` with what its handlers need, see the [contract](design-odin-migration.md#handlers). `src/cli` builds it from the runtime, the finalized options and the services.

`cli.Services` holds the injectable parts (`^session.Env`, `folder.Deps`, the process runner), the [provider table](#sync-providers) and `sync_direction`, a procedure value with the signature of sync-run's push/pull handler. It replaces Go's `runCompletionSyncCommand` hook for T48. `cli.run` creates a growing arena for parsing and options and frees it before returning. The returned error belongs to the caller's allocator, see above.

### Global options and preflight (C01, E01)

`Global_Flags` has the seven fields `profile`, `path`, `kinko_dir`, `config`, `keychain_preflight`, `force`, `confirm`. slap maps `_` to `-`. Usage texts are copied from `newRuntimeRootCommand`.

Order for every invocation, including `version`:

1. **Defaults** (`defaultGlobalOptions`): working directory, then home, then `KINKO_PROFILE`, `KINKO_PATH`, `KINKO_DATA_DIR`, `KINKO_CONFIG`, `KINKO_KEYCHAIN_PREFLIGHT`. A nonempty variable replaces the default. A nonempty `cwd_err` fails first with `resolve cwd: <cwd_err>`, then `app.home_dir` with `resolve home dir: <text>`. Both apply even when flags or variables would replace the default, so also to `version`.
2. **Parse**, help and arity.
3. **Command checks that precede preflight** (see the command table).
4. **Finalize**: `data_dir_explicit` is true if `--kinko-dir` was set or `KINKO_DATA_DIR` is nonempty. If false, `storage.load_bootstrap_data_dir` may replace the data directory. This happens before `config_path` is made absolute. Then follow `finalizeGlobalOptions` in order: blank profile, path, data directory, config, preflight mode. The three paths go through `gostd.abs_path(rt.env.cwd, ...)`; only `--path` goes through `app.normalize_path_input` first.
5. **Validate** the bootstrap file with `storage.validate_bootstrap`, for commands with full preflight only.

| Failure | Message, exit 1 |
|---|---|
| Blank profile | `--profile must not be empty` |
| Path resolution | `resolve --path: ...`, `resolve --kinko-dir: ...`, `resolve --config: ...` |
| Preflight mode | `--keychain-preflight must be one of: required, best-effort, off` |

The mode is checked only in step 4, so `version` accepts a bad value, as Go does.

#### Working directory

`src/cli/getwd.odin` implements `os.Getwd`. If `$PWD` starts with `/`, stat `.`; a failure gives `cwd_err` = `stat .: <errno text>`. If `$PWD` has the same device and inode, use it verbatim. Otherwise use the physical path: on macOS `getattrlist(".", ATTR_CMN_FULLPATH)` as in Go, then `getcwd` if that fails; on Linux `getcwd`.
A failure of the last call gives `getwd: <errno text>`.

`os.get_working_directory` ignores `$PWD`, which would change path scopes below a symlink. `os.are_paths_identical` compares only strings. `getcwd` alone is not enough on macOS: in a removed directory it fails with ENOENT, while Go still returns the path and kinko runs.

#### Absolute paths

```odin
package gostd
abs_path :: proc(cwd, path: string, allocator: mem.Allocator) -> (string, mem.Allocator_Error) // filepath.Abs
```

The result is lexical. It never requires the path to exist and never resolves a symlink. `gostd` stays free of `core:os`. A path that starts with `/` is cleaned. Any other path, including an empty one, is `clean_path(cwd + "/" + path)`. Only allocation can fail.

Do not use `filepath.abs` or `os.get_absolute_path`. They call `realpath` on macOS and open the path on Linux. They fail for a path that does not exist yet, as in `init` and `restore`, and turn `/var/folders/...` into `/private/var/folders/...`. That would change scope keys and keychain accounts. Every area that ports a `filepath.Abs` call uses `gostd.abs_path` with `rt.env.cwd`.

Tests: a table from Go with missing paths, `..` above the root, repeated separators, empty and relative input; `--path`, `--kinko-dir` and `--config` relative, missing and below a symlinked `$PWD`; an injected `cwd` that differs from the process directory.

`app.normalize_path_input` trims with `gostd.trim_space` and turns `-/abs` into `/abs`. The blank profile check uses the same trim.

### Commands (C02, C06, G14)

Each command is a slap struct whose first field is `_: slap.Cmd` with the name and Go's `Short` text. Flags are fields with `usage` and `default` tags copied from the Go constructor. The table lists what the tags cannot express. "Full" is steps 4 and 5; "finalize" is step 4 only.

| Command, `Use` operands | Arity | Preflight | Extra rules in order |
|---|---|---|---|
| `version` | any | none | Prints the version and LF |
| `init`, `lock`, `status`, `explosion` | any | full | Operands are ignored |
| `unlock` | any | full | Before preflight: `--permanent` with a changed `--timeout` gives 11 `--permanent and --timeout are mutually exclusive`. Default 9h |
| `backup [directory]` | max 1 | finalize | Before preflight: operand with changed `--dest-path` gives 1 `backup destination must be provided either as positional argument or --dest-path, not both` |
| `restore <archive>` | exactly 1 | finalize | |
| `set` | any | full | Operands are assignments |
| `set-key KEY` | any | full | After preflight: operand count other than 1 gives `set-key requires a key`. Passes `changed("value")` |
| `delete` | any | full | After preflight: `delete --all cannot be combined with a key`, `delete requires a key or --all` |
| `get KEY` | exactly 1 | full | |
| `show` | any | full | |
| `copy local-to-local --from-path DIR KEY\|*`, `copy local-to-shared KEY\|*`, `copy shared-to-local KEY\|*` | exactly 1 | full | `copy` is a group |
| `move local-to-shared KEY`, `move shared-to-local KEY` | exactly 1 | full | `move` is a group |
| `config show`; `config set KEY VALUE` | any; exactly 2 | full | |
| `profile list` | none | full | |
| `export [shell]` | max 1 | full | Default `posix` |
| `import [shell]` | max 1 | full | Default `posix` |
| `exec (--all\|--env KEY[,KEY...]) -- command [args...]` | any | full | Options stop at the first operand |
| `folder add\|lock\|path NAME`, `folder unlock NAME`, `folder remove NAME`, `folder status [NAME]` | exactly 1; `status` max 1 | full | `--hold` on `unlock` is hidden. Errors go through folder-archive's code mapping |
| `path prune-missing` | none | full | After preflight: `--all-profiles` with an explicit profile gives 1 `path prune-missing cannot combine --all-profiles with explicit --profile` |
| `direnv export [shell]` | max 1 | full | Default `bash`. Passes `changed("path")` |
| `hook enter [shell]` | max 1 | full | Shell name is normalised before preflight, code 11 |
| `hook leave [shell]` | max 1 | none | Never opens the vault or bootstrap file |
| `password change` | any | full | FD defaults -1 |
| `doctor` | none | finalize | Before preflight: `--online`, `--check-write`, `--yes` or `--json` with a provider that has no `doctor` row, or none, gives 11 `Doctor provider flags require --provider=bws.` With a nonempty `--provider` the row's doctor runs; an unknown name, or a row whose `doctor` is nil, gives 11 `Doctor provider mode requires --provider=bws.` after preflight |
| `migration` | none, custom | finalize | A flag error at this node gives 11 `Invalid migration arguments.`, with the pflag text as hidden cause. Operands give 11 `migration does not accept positional arguments` |
| `sync ...` | see below | full | |
| `peer allow NAME ID`, `peer id`, `peer list`, `peer revoke NAME` | exactly 2; none; none; exactly 1 | full | See [peer](#peer) |

`explicitLongFlag` for `path prune-missing` scans the raw arguments for `--profile` or `--profile=` up to `--`. It also matches a value, as in `--path --profile`. That is Go's behaviour and is kept.

Groups print their own help when no operand is given and accept no operands. Groups are `kinko`, `config`, `copy`, `direnv`, `folder`, `hook`, `move`, `password`, `path`, `peer`, `profile`, `sync`.

The union is flat (`Unlock`, `Folder_Unlock`, `Copy_Local_To_Local`, ...). Dispatch uses an exhaustive `switch`, so a new command without a handler does not compile.

#### Peer

`src/cli/peer_commands.odin` holds the five structs `Peer`, `Peer_Allow`, `Peer_Id`, `Peer_List` and `Peer_Revoke` with the names, usage texts and operands of the [iroh design](design-odin-sync-iroh.md). The type rules are those of every command: `_: slap.Cmd` first, operands as `args:"pos=N"`, the node checks their number. The four leaves become members of `Command`, and `ROOT_NODE` gets the group between `path` and `profile`:

```odin
{type = Peer, arity = {.None, 0, ""}, kids = {
	{type = Peer_Allow, operands = " NAME ID", arity = {.Exact, 2, ""}, parse = parse_leaf(Peer_Allow)},
	{type = Peer_Id, arity = {.None, 0, ""}, parse = parse_leaf(Peer_Id)},
	{type = Peer_List, arity = {.None, 0, ""}, parse = parse_leaf(Peer_List)},
	{type = Peer_Revoke, operands = " NAME", arity = {.Exact, 1, ""}, parse = parse_leaf(Peer_Revoke)},
}},
```

Dispatch builds `peer.Host{rt, services.env, services.backing}` and calls:

| Command | Handler |
|---|---|
| `Peer_Allow` | `peer.allow(&host, cmd.name, cmd.id)` |
| `Peer_Id` | `peer.show_id(&host)` |
| `Peer_List` | `peer.list(&host)` |
| `Peer_Revoke` | `peer.revoke(&host, cmd.name)` |

The handler checks the values, prints and returns the final text and code. The CLI adds nothing. Arity errors have Go's text and exit 1, for example `accepts 2 arg(s), received 1`. An ID or name that starts with `-` is read as a flag, as everywhere; valid names and IDs never do.

### Sync and doctor (C53-C57, G15)

`Sync_Common` holds the selection, policy, provider and execution flags from `syncCommonFlags.bind`. slap reports `using fields are not supported`, so the struct is not embedded. The leaf nodes name it as `common`, its flags are shown and parsed as local flags, and its values go to a separate canonical list that slap parses into `Parsed.sync`. Global flags work the same way. One definition thus serves all seven leaves.

Defaults: `--shared include`, `--delete auto`, `--bws-transport auto`, `--max-retries 5`, `--retry-max-delay 30s`, `--resume auto`, `--progress auto`. Repeatable flags append in argv order and keep commas and empty values.

Order for `push` and `pull`, all exit 11:

1. Flag parse error: `Invalid sync push flag: <pflag text>`.
2. Operands: `sync push does not accept positional arguments.`
3. `common_options` error: `Invalid sync options.`
4. `--force` with a nonempty `--on-conflict` or any `--resolve`: `--force cannot be combined with --on-conflict or --resolve.`
5. An empty conflict policy becomes `fail`. `--force` sets the authoritative direction.
6. Full preflight, then `services.sync_direction`. As in Go, the handler rejects a nonempty provider that it does not support before authentication: `Completion sync requires --provider=bws or --provider=iroh.`

`prepare_sync` also fills `Direction_Options.given`, the set of policy options that the user wrote. sync-run needs it to refuse options that a one-shot provider cannot honour:

| `Given` | `flag_changed(p, ...)` |
|---|---|
| `Force`, `On_Conflict`, `Resolve`, `Delete`, `Yes` | `force`, `on-conflict`, `resolve`, `delete`, `yes` |
| `Resume`, `Max_Retries`, `Retry_Max_Delay` | `resume`, `max-retries`, `retry-max-delay` |

Only the branch for `push` and `pull` fills it, because `flag_changed` asserts that the leaf has the flag. An option counts as given also with its default value, for example `--resume=auto` or `--force=false`.

`Sync_Push` gets `to` and `timeout`, `Sync_Pull` gets `from` and `timeout`:

```odin
timeout: time.Duration `args:"indistinct" default:"600000000000" usage:"how long to wait for the device (iroh)"`,      // push, 10 min
to:      string        `usage:"allowed device that receives the send (iroh)"`,                                       // push
from:    string        `usage:"ticket printed by the sending device (iroh)"`,                                        // pull
timeout: time.Duration `args:"indistinct" default:"60000000000" usage:"how long to try to reach the sender (iroh)"`, // pull, 1 min
```

They are fields of the two leaves, not of `Sync_Common`, so `sync status --to x` stays `unknown flag: --to`. `provider_options` already forwards every flag of the leaf that some row lists. It needs no change.

The other leaves have arity none. Their flag errors and operands exit 1 with the plain pflag or arity text. Then, before preflight and in this order, all exit 11:

| Leaf | 1. `common_options` error | 2. Rejected when, for a nonempty `--provider` | Text |
|---|---|---|---|
| `bootstrap` | `Invalid bootstrap options.` | the leaf does not support the provider; also, with or without `--provider`, if `--from-machine-id` is not 16 characters of `0-9a-f` | `Bootstrap requires --provider=bws and a valid --from-machine-id.` |
| `status` | `Invalid status options.` | the leaf does not support the provider, also when offline | `Online status requires --provider=bws.` |
| `reset` | `Invalid reset options.` | the leaf does not support the provider | `Reset supports only --provider=bws.` |
| `reconcile` | `Invalid reconcile options.` | the leaf does not support the provider | `Reconcile requires --provider=bws.` |
| `prune` | `Invalid prune options.` | the leaf does not support the provider | `Prune requires --provider=bws.` |

Only `bws` supports these five leaves, so these are Go's rules for every nonempty value, also for `iroh`. `sync status --provider=other` therefore fails even offline. An empty value, which Go rejects for `bootstrap`, `reconcile`, `prune` and `status --online`, now leads to the [selection](#sync-providers). `--provider=` counts as empty.

Each leaf accepts all common flags and validates them, but forwards only these. The rest is dropped, as in Go:

| Leaf | Own flags forwarded | From `Sync_Common` | Provider arguments that `bws` uses |
|---|---|---|---|
| `push`, `pull` | provider, `--dry-run`, `--json`, `--yes`, global `--force`, `given` | selector, path maps, policy (default `fail`), resolutions, delete mode, retry, resume, progress | all |
| `bootstrap` | provider, `--from-machine-id`, `--merge`, `--yes`, `--json` | selector, path maps, policy (default `fail`), resolutions | `--project-id` only |
| `status` | provider, `--online`, `--json` | selector | all, with `--online` only; the leaf has no `--project-id` |
| `reset` | provider, `--baseline`, `--checkpoint`, `--yes`, `--json` | selector | none |
| `reconcile` | provider, `--upgrade-metadata`, `--yes`, `--json` | selector | all |
| `prune` | provider, `--machine-id`, `--ack-retired-machine`, `--secret-id`, `--ack-malformed`, `--prune-empty-scopes`, `--yes`, `--json` | selector | all |

The provider arguments of `bws` are `--project-id`, `--bws-config-file`, `--bws-profile`, `--bws-server-url`, `--bws-transport` and `--allow-secret-argv`. They carry what Go's `syncCommonFlags.runtime` passes on. Those of `iroh` are `--to`, `--from` and `--timeout`.

The CLI forwards provider arguments in the same way for all seven leaves: every flag of the leaf that some row lists in `flags`, with its value and `changed`, in the order of the flag definitions. This is needed to reject [arguments of another provider](#sync-providers). The last column says what `bws` then reads. It validates but ignores the others for `bootstrap` and `reset`, as Go does. The retry policy takes `--max-retries` and `--retry-max-delay`; initial delay and total budget are sync-run's defaults.

`common_options` runs in Go's order: selector, each path map, path map set, conflict policy, resolutions, delete mode, retry policy, resume, progress, then `check_args` of every row of the provider table. For `bws` that is the transport selection, which Go also checks whatever `--provider` says. The first error wins. Its text is hidden from the user, because it can contain selectors, but its kind and cause are kept. A legacy transport without `--allow-secret-argv` therefore still has bws's kind `Secure_Mutation_Unavailable`. `parse_sync_resolutions` stays in `cli` with `invalid resolution "..."` and `duplicate resolution for "..."`.

#### Sync providers

The user decided on 2026-12-27 that sync supports several providers, see the [constraints](../../.riela/workflows/kinko-odin-migration/CONSTRAINTS.md). There are two. `bws` keeps copies on a server and supports all seven leaves. [`iroh`](design-odin-sync-iroh.md) hands a selection directly to another device and supports `push` and `pull`. The CLI knows providers only through one table, so that adding one changes no validation or dispatch code:

```odin
package cli // providers.odin; provider.Descriptor is in the contract
PROVIDERS := [?]provider.Descriptor{bws.DESCRIPTOR, iroh.DESCRIPTOR}
```

The order is fixed: it is the order of names in help, completion and errors. `provider_names`, which builds the names in usage strings, loses `@(private)`, so the parse-only program of the command gate shows the names of the same table. `Services.providers` holds the table. Production uses `PROVIDERS`; tests use their own tables with synthetic rows. The packages of planning and execution get rows through this slice and import no provider.

**What the CLI does.** For the five maintenance leaves it checks a nonempty `--provider` against `leaves` before the preflight. For `push` and `pull` it does not: their handler checks the name after the preflight and before authentication, as Go does. It forwards the name unchanged, and the provider arguments of the leaf as `[]provider.Option`. It does not choose a provider: the default is in the encrypted configuration, which is open only after authentication.

**Selection.** The handler calls this pure procedure after it has opened the configuration. For a nonempty `--provider` it calls it before authentication, with nothing stored or configured, so that a wrong name fails as early as in Go:

`provider.choose_provider`, `choose`, `leaf_error` and `check_foreign_args` are in the [bws design](design-odin-bws.md#provider-choice). The rules and texts are here.

`configured` holds the name of every row whose `configured` returns true, in table order, also of rows that do not support `leaf`. `stored` is `sync.provider` after `gostd.trim_space`.

| Situation, first match | Result |
|---|---|
| `--provider` is not empty | That provider. An unknown name or an unsupported leaf gives the leaf's text above, code 11 |
| Configuration key `sync.provider` is not empty | That provider. Unknown: 11 `Unsupported sync provider "x" in sync.provider; choices: bws, iroh.` |
| Exactly one provider is configured, and it supports the leaf | That provider, and the stderr line `Using sync provider bws, the only one configured.` |
| Exactly one provider is configured, and it does not support the leaf | The leaf's text, code 11. No notice, because nothing is used |
| None or several are configured | 11 `No sync provider selected. Use --provider or set sync.provider; choices: bws, iroh.` |

- Several configured providers fail even if only one of them supports the leaf. The user has more than one, so kinko does not guess.
- `choices:` lists the rows that support the leaf, in table order, joined with `, `. It does not depend on `configured`. The table shows the texts for `push` and `pull`; the other leaves list only `bws`.
- `iroh` counts as configured once `peer id` or `peer allow` has written its state. From then on a user of `bws` alone must name a provider for `push` and `pull`. kinko prefers neither and never switches silently.
- `choose` calls the row's `check_leaf`, if it has one, after `check_foreign_args`. This is code of sync-run and the row, not of the CLI.
- A provider from the configuration that does not support the leaf gives the leaf's text.
- The leaf's text names the supporting rows, see Texts. It is the same text as before preflight.
- `sync.provider` is an ordinary configuration key, set with `kinko config set sync.provider bws`. Go keeps and ignores it.
- `status` without `--online` and `reset` do not select if `--provider` is empty. They work on the local BWS state, as in Go. `iroh` keeps no such state, so there is nothing else to reset.
- Directly after each successful choice the handler calls `check_foreign_args`. The first argument with `changed` that is not in the `flags` of the chosen row gives 11 `--project-id does not apply to --provider=NAME.`, and the notice is not printed. With `--provider` this happens before authentication. Without a choice, for `reset` and offline `status` without `--provider`, there is no check.
- `doctor` never selects. Without `--provider` it is the local diagnosis. `doctor --provider=NAME` calls the row's `doctor`.

**Texts.** Where a Go text or usage string names `bws`, the port writes `{providers}` in the source and fills in the rows that support the leaf, for `doctor` those with a `doctor`, joined with ` or --provider=` in errors and `|` in usage strings. With one supporting row the result is Go's text. `push` and `pull` have two, so their error names both and their usage string starts with `sync provider (bws|iroh; default: `. The other leaves and `doctor` keep their texts. One usage string changes, because the flag is no longer required: for `push`, `pull`, `bootstrap`, `reconcile` and `prune` it is `sync provider ({providers}; default: sync.provider or the only configured one)` instead of `sync provider (required; bws)`. The [differential runner](#extensions-in-the-command-gate) expects exactly this difference in help and completion.

**Tests.** In `tests/parity/cli/sync_provider_choice_test.odin`:

- Each row of the selection table, with the production table. `sync push` without a provider lists `bws, iroh` and exits 11; with one configured provider it runs and names it on stderr. `--provider=bws` never prints the notice.
- `sync status --online` without `--provider` on an initialized vault, with the password on stdin. Nothing configured: 11 and `No sync provider selected.`, and the fake `bws` was not started. One provider configured: the notice, then the result with drift.
- A synthetic row that supports only `push` and `pull`: help, completion and rejected leaves. As the only configured provider it gives the leaf's text for `prune` without a notice. With `bws` also configured, `prune` without `--provider` fails with `choices: bws.`
- Foreign arguments for every leaf, also `bootstrap` and `reset` with an explicit provider.
- Every name in `flags` is a flag of some sync leaf and belongs to one row.
- Production table: `sync push --provider=bws --to x` gives `--to does not apply to --provider=bws.`, `sync pull --provider=iroh --project-id x` the counterpart. `sync prune --provider=iroh` and `doctor --provider=iroh` give Go's texts with `--provider=bws`.
- `given`: each of the eight options alone, all with their default value, and none.
- `sync push --timeout=5` fails with `Invalid sync push flag: invalid argument "5" for "--timeout" flag: time: missing unit in duration "5"`.

Three expectations of Go's tests change. Two assert that a missing provider fails without a password, but the choice now comes after authentication. One names the only provider:

| Test | Change |
|---|---|
| T48:49 `TestCobraSyncCompletionValidationPrecedesVaultAccess` | The first case `sync status --online` becomes `sync status --online --provider=other`. It must still exit 11 with empty stdin and no vault, and its text must contain neither `metadata` nor `password`. The other three cases stay. The original arguments move to the test with a vault above |
| T48:49, case `sync push --provider=other` | Expects `Completion sync requires --provider=bws or --provider=iroh.`, deviation 20 of [sync-run](design-odin-sync-run.md#decisions-and-deviations) |
| T55:161 `TestSyncCLIValidation/provider required` (written by `cli`) | Supplies the password |

The scenario `tests/scenarios/cli/provider-selection.json` expects `choices: bws, iroh.` in its `sync push --dry-run` step. The `sync status --online` step keeps `choices: bws.`

### Compatibility layer (C01-C03, G14)

```odin
Arity :: struct {style: enum {Any, None, Exact, Max, Custom}, count: int, message: string}
Node  :: struct {
	type, common: typeid, operands: string, arity: Arity, stop_at_operand, hidden: bool,
	parse: proc(args: []string, written: Written) -> (Command, slap.Error), // nil for a group
	flag_error: proc(text: string) -> fault.Error,        // nil: exit 1 with the pflag text
	kids:  []Node,                                        // sorted by name
}
Parsed :: struct {
	node: ^Node, path: []^Node, command: Command, globals: Global_Flags, sync: Sync_Common,
	changed: map[string]bool, help: bool,
}
```

Flag descriptions are derived from the structs through RTTI (`core:reflect`): name, kind from the field type, `usage`, `default`, `hidden`. Positional fields (`args:"pos=N"`) and `overflow` are not flags, so `--key=x` stays `unknown flag: --key`. The only shorthands are `y` for `yes` and `h` for `help`. `flag_changed(parsed, name)` panics for a name the command does not have.

| Go kind | Odin field | Type word in help |
|---|---|---|
| bool | `bool` | none |
| int | `int` | `int` |
| duration | `time.Duration` with `args:"indistinct"`, default in ns | `duration` |
| string | `string` | `string` |
| stringArray | `[dynamic]string` | `stringArray` |
| stringSlice | `[dynamic]Csv_Item`, `Csv_Item :: distinct string`, `args:"indistinct"` | `strings` |

#### Walks

Cobra runs two walks and both are needed.

- **Find walk** (`Command.Find`, `stripFlags`, `argsMinusFirstX`). Cobra runs it first to detect `__complete`. As a side effect it merges the global flags into every group it visits. The port records the visited nodes. The `help` command uses the same walk for its topic.
- **Traverse** (`Command.Traverse`). At each level, words before a child name are collected as flags of that level, then parsed with the flag parser when the child is found. While scanning, a level knows the global flags only if the find walk visited it.

The visited rule matters when `--` precedes the command. Go rejects `kinko -- x sync --force push y` with `unknown command "push" for "kinko sync"`, because `--force` is not yet known and swallows `push`. Without the rule the port would run push with force.

Three details of traverse: a `--name` without `=` is always read as a new flag, even when a value is pending; an unknown flag is assumed to take a value; if no child is found, all words of that level go to the flag parser of the current node.

#### Flag parser

Follows pflag 1.0.5 `parseArgs`. Global and local flags are merged. The first error stops the parse.

| Case | Text, exit 1 |
|---|---|
| Unknown | `unknown flag: --x`, `unknown shorthand flag: 'x' in -x` |
| Missing value | `flag needs an argument: --path` |
| Syntax | `bad flag syntax: --=x` |
| Value | `invalid argument "abc" for "--max-retries" flag: <cause>`; with a shorthand `for "-y, --yes" flag:` |
| `--help` or `-h` where help is not defined, before a child name | `pflag: help requested` |
| Arity | `accepts 1 arg(s), received 0`, `accepts at most 1 arg(s), received 2`, `unknown command "x" for "kinko sync"` |

Causes are `strconv.ParseBool: parsing "x": invalid syntax`, `strconv.ParseInt: parsing "x": invalid syntax` or `value out of range`, `time: invalid duration "x"`, `time: missing unit in duration "5"`, `time: unknown unit "x" in duration "5x"` and the CSV errors. A shorthand group starting with `test.` is ignored, as in pflag.

`Node.flag_error` replaces Cobra's `SetFlagErrorFunc`. Three nodes set it, all with exit 11 and the pflag text as cause: `sync push`, `sync pull` and `migration`. It applies only to the parse of the final node. An error in the words that traverse parses for a parent level stays plain with exit 1, and completion never uses the wrapper.

| Arguments | Exit | stderr (confirmed with the oracle) |
|---|---:|---|
| `migration --bad-flag`, also with `--help` after it, `migration --yes=zz`, `migration -x`, `migration --profile` | 11 | `Invalid migration arguments.` |
| `--bad-flag migration` | 1 | `unknown flag: --bad-flag` |
| `migration --help x` | 0 | none, help on stdout |
| `sync push --help --bad` | 11 | `Invalid sync push flag: unknown flag: --bad` |
| `sync --bad push`, `sync bootstrap --bad` | 1 | `unknown flag: --bad` |

These rows are parity tests.

Then: help requested, or a group without operands, prints help and returns nil. Otherwise arity is checked.

#### Canonical argv

Every accepted value is appended as `--name=value` to the leaf, common or global list, in argv order. Integers and durations are written in decimal, because Go reads `010` as 8 and slap as 10. Operand N becomes `--field=value` for the positional field N; the rest follow `--` into `overflow`. slap then parses each list.

`core:flags` rejects empty values. Every text value therefore carries one leading `=`, which is removed after parsing. An empty `--value` is `--value==`, the operand `x` is `--key==x`, and an overflow word `-n` is `=-n`. No value is a sentinel, so a NUL byte passed by an in-process test arrives unchanged, and an overflow word can never look like a flag.

```odin
Written :: map[string]bool // field names that occur in the canonical list
restore_text :: proc(model: any, written: Written)
```

`restore_text` walks the struct fields:

- A field is text if `runtime.type_info_base` of its type is a UTF-8 `string`. This unwraps named types.
- A scalar text field loses its first byte only if it is in `written`. An untouched field holds its `default` tag, which has no prefix.
- Every element of a dynamic array whose element type is text loses its first byte. This covers `[dynamic]string`, `[dynamic]Csv_Item` and `overflow`. Arrays have no defaults.
- A missing prefix is an assertion failure.

The strings are borrowed from the canonical list in the run arena, so moving the start of a string frees nothing.

`exec` child words are operands after the first operand or `--` and are never classified again.

### Go text rules

| Procedure, package | Rule |
|---|---|
| `gostd.quote`, `quote_rune` | `strconv.Quote`, `QuoteRune`. Odin `%q` differs, for example `\e` for ESC |
| `gostd.quote_time` | The `time` package's variant: bytes outside printable ASCII as `\xNN`, DEL raw |
| `cli.parse_int(s) -> (i64, Number_Error)` | Base 0 with prefixes, leading-zero octal and underscore placement; uses the kernel for digits |
| `gostd.parse_duration`, `gostd.format_duration` | `time.ParseDuration`, `Duration.String`. `%v` of `time.Duration` already equals Go's format |
| `gostd.csv_first_record` | `encoding/csv`, first record of each value. The flag parser calls it for each `--exclude` value and adds pflag's prefix |
| `cli.getwd`, `gostd.abs_path`, `gostd.clean_path` | Go path rules, see [Absolute paths](#absolute-paths) |

`strconv.parse_bool` accepts Go's words and is used directly. The table tests use values produced by Go. `--exclude` is split here, at parse time: Go reports a CSV error as a flag error, before help, arity and preflight. The CLI passes the split items on.

### Help (C02, C03)

A small renderer reproduces Cobra's layout. slap's `write_help` has no nested commands or inherited flags.

- Sections: `Short`; `Usage:` with `<path><operands> [flags]` and for groups `<path> [command]`; `Available Commands:` where each name is padded to max(11, longest child name) and followed by one space, so `copy --help` uses 15 and the root 11; `Flags:`; `Global Flags:`; for groups the line `Use "kinko ... [command] --help" for more information about a command.`
- At the root all flags are in `Flags:`. The implicit `-h, --help` flag has the usage `help for <name>`.
- Flags are sorted, aligned in one column per section with a gap of three spaces. `(default ...)` is omitted for false, zero and empty values, and quoted for strings. The `default` tag of a duration holds nanoseconds, so it is parsed and printed with `gostd.format_duration`: `(default 9h0m0s)` for `unlock --timeout`, `(default 30s)` for `--retry-max-delay`. The raw tag is never shown. Global defaults show the resolved environment values.
- `help` without a topic or with an unknown one prints root help and returns 0. `help sync bogus` prints sync help. `help help` prints Cobra's `Long` text for the help command.
- Hidden: `--hold`, `__complete`, `__completeNoDesc`. There is no `completion` command; it is an unknown command.

Help goes to stdout, exit 0.

### Completion (C04, C05)

`kinko __complete WORDS... PREFIX`. `__complete` itself does not parse flags, so every word after it is data: `__complete --help` completes the prefix `--help` and does not print help. The steps follow `getCompletions` of Cobra 1.8.1. The first step that gives a result ends the procedure.

1. **Target.** Run [traverse](#walks) over WORDS from the root. Only the root counts as visited, because the find walk stopped at `__complete`. So `sync --force push ""` reads `push` as the value of `--force` and stays at `sync`. The result is a node and its remaining words, `rest`. If a parent's flags fail to parse: no items, directive 0, error `unable to find a command for arguments: [WORDS]`.
2. **Pending flag.** Find a flag name whose value is being typed.
   - PREFIX starts with `-` and has no `=`: there is none.
   - PREFIX starts with `-` and has a `=`: the name is the text between `--` and `=`, or the one character before `=` after a single dash. PREFIX becomes the text after `=`.
   - PREFIX does not start with `-`, or the name found is empty: look at the last word of `rest`. If it is a flag without `=` (`--` is not a flag), its name is the text after `--`, or its last character after a single dash.
   - With a name, look it up in the global and local flags of the node. Unknown: remember the error `Subcommand 'get' does not support flag 'x'` for step 4 and restore PREFIX. A Boolean flag taken from the last word: not pending. Otherwise the flag is pending; if its name came from the last word, drop that word from `rest`.
3. **Parse.** Run the flag parser on `rest`. On an error: no items, directive 0, `Error while parsing flags from args [rest]: <pflag text>`. The brackets hold all of `rest`, separated by spaces, not only the bad flag. The parse also tells whether options are closed: after `--`, or after the first operand of `exec`. An operand of another command does not close them.
4. An error from step 2 is reported now, with directive 0, unless options are closed.
5. If `--help` or `-h` occurs in `rest`, with any value: no items, directive 4.
6. **Flag names.** If no flag is pending, options are open, and PREFIX starts with `-` and has no `=`: all matching flags, directive 4. At the root this is one sorted set. At other nodes, also `help`, the global flags come first, sorted, then the local flags, sorted; `--help` and `-h` are local.
7. **`help`.** At the `help` node, unless a flag is pending and options are open: take the operands as topic. Items are the children of the topic that match PREFIX, directive 4. No topic or an unknown one means the root, a leaf has none.
8. **Commands.** If no flag is pending, there are no operands and the node is a group: the visible children that match PREFIX, sorted, directive 4, also if none matches. The root adds `help`, other groups do not. Closed options do not matter here.
9. Otherwise: no items, directive 0.

Rows confirmed with the oracle. They become parity tests:

| Words after `__complete` | Items | Directive |
|---|---|---:|
| `sync -- ""` | The seven `sync` commands | 4 |
| `-- ""` | Root commands and `help` | 4 |
| `sync -- -`, `-- -` | none | 4 |
| `get -- -`, `get -- ""`, `exec foo -` | none | 0 |
| `get foo -` | All flags of `get` | 4 |
| `get foo ""`, `sync bogus ""`, `-- sync ""` | none | 0 |
| `--help`, `get --help` | `--help` | 4 |
| `get --help ""`, `get --help=false -` | none | 4 |
| `--profile ""`, `get --profile=x` | none | 0 |
| `--profile -`, `get --profile --f` | none; `[Debug] [Error] Error while parsing flags from args [--profile]: flag needs an argument: --profile` | 0 |
| `sync push --provider bws --bad ""` | none; `... from args [--provider bws --bad]: unknown flag: --bad` | 0 |
| `sync --bad push ""` | none; `... from args [--bad push]: unknown flag: --bad` | 0 |
| `--bad=x sync ""` | none; `[Debug] [Error] unable to find a command for arguments: [--bad=x sync]` | 0 |
| `get --bogus=` | none; `[Debug] [Error] Subcommand 'get' does not support flag 'bogus'` | 0 |
| `help sync pu`, `help -- sync ""` | `pull` and `push`; the seven commands | 4 |

- `--help` comes before `-h` and `--yes` before `-y`.
- Flags already given are left out unless repeatable, also global ones given before `__complete`: `kinko --force __complete -` does not offer `--force`. Hidden flags are left out.
- stdout has one `name<TAB>description` per line, then `:N`. stderr has the error line, if any, prefixed with `[Debug] [Error] `, then `Completion ended with directive: ShellCompDirectiveNoFileComp` or `...Default`. The exit status is 0. The `migration` and `sync` flag error wrappers are not used.
- `__complete` without words gives exit 1 `requires at least 1 arg(s), only received 0`.
- `__completeNoDesc` omits descriptions. So does a false `KINKO_COMPLETION_DESCRIPTIONS`, or if that is unset, `COBRA_COMPLETION_DESCRIPTIONS`.
- If `BASH_COMP_DEBUG_FILE` is set, Cobra appends its debug lines there. The port does the same. This was read in the Cobra source, not probed.

Completion never runs preflight and never opens the vault.

### Platform behaviour (D04, E03)

| Topic | Rule |
|---|---|
| Child status on Darwin | `os.process_wait` can report extra high bits. Every wait goes through `process.decode_status`, so `exit_status` gets the plain status |
| SIGPIPE | Go dies with SIGPIPE (shell status 141) on a broken stdout or stderr and gets an error on other descriptors. At start, `main` installs an empty handler, not `SIG_IGN`, so children get the default after `exec`. It does so even if `SIGPIPE` was ignored on entry, as the Go runtime does. `app.write` then handles `EPIPE`, see [Reading and writing](#reading-and-writing) |
| Closed stdout or stderr | The write error is ignored for `version` and for the error line, as in Go |
| macOS minimum version | Link with `-minimum-os-version:13.0`. The Go binary has 13.0. Without the option Odin wrote 27.0, the version of the build machine |
| Folder vaults | macOS only. Other platforms return folder-archive's unsupported error |

### Version (D01, G02)

`VERSION` moves from `internal/build/VERSION` to the repository root and keeps `0.1.11`. Builds pass `-define:KINKO_VERSION=<trimmed content>` without inner quotes. `version :: proc() -> string` trims `#config(KINKO_VERSION, "dev")` and returns `dev` if the result is empty.

### Helper program (D11)

The crate `helper/kinko-iroh` belongs to [sync-iroh](design-odin-sync-iroh.md#helper), its build and delivery to this area. kinko itself stays free of Rust.

#### Build script

`scripts/build-helper.py` is the only way to run `cargo` in this repository. It uses the Python standard library.

| Call | Does |
|---|---|
| `python -B scripts/build-helper.py` | Dev build for the host target, see below |
| `... --release` | Release build for the host target, with the checks below |
| `... --target OS ARCH OUT` | Independent release build for an archive, checked, then moved to OUT |
| `... --fetch` | Fills the crate cache. The only call that may use the network |
| `... --test [ARGS]` | `cargo test` for the host target. ARGS are appended to the command |
| `... --notices DIR` | Writes the two [licence files](#licences) to DIR |

The first two calls follow the [contract of the check runner](design-odin-verification.md#programs-that-odin-does-not-build) for the entry `kinko_iroh`: they print exactly one line `Program: PATH`. PATH is a copy at `ODIN_BUILD_ROOT/helper/HASH/kinko-iroh`, where HASH is the first 16 hex digits of its SHA-256, so a later build never replaces a program that a test is running. An unknown argument gives exit 2. Without `ODIN_BUILD_ROOT`, as in a direct call, the root is the one of `scripts/odin_paths.py` (`_root().resolve()`, normally `~/.builds/odin`).

**Host target.** Every build and test names its target with `--target TRIPLE`, also for the host. The script takes the host from `platform.system()` and `platform.machine()`:

| Host | TRIPLE |
|---|---|
| Darwin, `arm64` | `aarch64-apple-darwin` |
| Linux, `aarch64` or `arm64` | `aarch64-unknown-linux-musl` |
| Linux, `x86_64` | `x86_64-unknown-linux-musl` |

Any other host gives exit 1 with `The helper program cannot be built on SYSTEM MACHINE.` `--target OS ARCH OUT` uses the three supported triples. Linux builds use the musl target, linker and C compiler for their architecture.

The option is also needed on macOS. Without it cargo passes the flags of `CARGO_ENCODED_RUSTFLAGS` to build scripts and procedural macros, which run on the host. With it they get none, even if both triples are equal. On Linux the host parts are therefore built for `*-unknown-linux-gnu` and linked with `/usr/bin/cc`, which must exist there. The runner image of the hosted job has it.

**Raven placement.** `.raven` must exist before the script runs. For every call it compares `.raven` with `vendor/raven/cli/build_paths.py --print-path` and `--print-home`, by the rules of `prepare_release_directory` in `scripts/build-target.sh`. If `.raven` is missing, is not a link, or leads elsewhere, it exits 1 with `Invalid Raven placement. Run "mise run builds:prepare".` It never creates `.raven`, because a plain directory there would stop all release scripts.

**Toolchain.** The version is `channel` in `helper/kinko-iroh/rust-toolchain.toml`, 1.99.1.

1. Prefer the pinned toolchain under the resolved `.raven/rust/rustup/toolchains`. Without a private toolchain, run `rustc --print sysroot` in the crate directory with the caller's environment and `RUSTUP_AUTO_INSTALL=0`. This is the only call that can reach a Rust shim.
2. Require `SYSROOT/bin/rustc` and `SYSROOT/bin/cargo`, the pinned version from `rustc --version`, and a nonempty `libstd-*.rlib` for the target. Fetch and license inventory require only the host standard library. Exit 1 with the required version and target if the toolchain is incomplete.
3. From then on call `SYSROOT/bin/cargo` directly, never a shim.

Cargo gets the private crate cache through `CARGO_HOME`. Hosted toolchain setup sets `RUSTUP_HOME` and `CARGO_HOME` below the Raven build volume for its explicit `rustup` invocation.

**Zig.** Linux targets and `--notices` need it. It is not in the `PATH` that cargo gets, and a mise shim fails there. So the script finds the real program first:

1. Run `zig env` in the repository root with the environment of the caller, but without variables whose names start with `ZIG_`. A mise shim may answer. This is the only call of a zig shim.
2. The output is ZON. Take `.zig_exe`, `.lib_dir` and `.version`, each from the one line of the form `    .NAME = "VALUE",`. Refuse a value with a backslash, so no escapes need decoding. zig prints other characters, also spaces, apostrophes and non-ASCII letters, as they are.
3. Require that both paths are absolute, `.zig_exe` is an executable file, `.lib_dir` is a directory, and the version equals `zig` in `mise.toml`. Otherwise exit 1 with `Zig 0.17.0 is not installed. Run "mise install".`

The wrappers call `.zig_exe` by its absolute path. `helper_notices.py` reads `LIB_DIR/libc/musl/COPYRIGHT`, which it gets as an argument.

**Environment.** cargo starts with a new environment, so no variable of the user reaches the build scripts of about 240 crates. Its working directory is `/`, and it gets the crate by `--manifest-path`. cargo looks for `.cargo/config.toml` in all directories above the working directory, so a checkout below the home directory would otherwise use the user's settings.

| Variable | Value |
|---|---|
| `HOME` | Unchanged; Xcode's tools need it |
| `PATH` | `SYSROOT/bin:/usr/bin:/bin` |
| `TMPDIR` | A new directory below the output, removed at the end |
| `CARGO_HOME` | `.raven/cargo/home`, with `.raven` resolved |
| `RUSTC` | `SYSROOT/bin/rustc`. Without it cargo found a shim in one of the checks |
| `CARGO_NET_OFFLINE` | `true`, except for `--fetch` |
| `CARGO_BUILD_BUILD_DIR` | Below the target directory |
| `CARGO_ENCODED_RUSTFLAGS` | See below, joined with the byte 0x1F, so paths may contain spaces |
| `MACOSX_DEPLOYMENT_TARGET` | `13.0`, Darwin only |
| `CC_TRIPLE`, `AR_TRIPLE`, `ZIG_LOCAL_CACHE_DIR`, `ZIG_GLOBAL_CACHE_DIR` | Linux only. `TRIPLE` with `_` for `-` |

Do not set `RUSTC_WRAPPER` or `RUSTC_WORKSPACE_WRAPPER`, not even to an empty text. An empty workspace wrapper changes the hash of the crate and thus the bytes of the program.

**Target directory.** Dev builds and tests use `.raven/cargo/dev`, `--release` uses `.raven/cargo/release`. `--target` uses a new directory beside OUT and removes it, so the programs of two archives come from independent builds. cargo writes nothing into the crate directory, because of `--locked` and `--target-dir`.

**Commands.** N is 4, or `KINKO_HELPER_JOBS`. The release profile is in `Cargo.toml`. cargo puts the program into `DIR/TRIPLE/debug` or `DIR/TRIPLE/release`.

| Calls | Command |
|---|---|
| Dev | `cargo build --locked --offline -j N --target TRIPLE --target-dir DIR --manifest-path FILE` |
| `--release`, `--target` | The same with `--release` |
| `--test` | `cargo test` with the options of the dev build, then ARGS |

**Flags.** The table is for the two release calls:

| Targets | Flags |
|---|---|
| All | `--remap-path-prefix` for `CARGO_HOME/registry/src=/cargo`, the crate `=/kinko-iroh` and the target directory `=/build` |
| `aarch64-apple-darwin` | `-Clink-arg=-Wl,-S,-x,-dead_strip_dylibs`. The linker strips before it signs. A later `strip` would break the signature |
| `aarch64-unknown-linux-musl`, `x86_64-unknown-linux-musl` | `-Clinker=rust-lld -Clink-self-contained=yes -Cstrip=symbols` |

For Linux the C and assembly parts of `ring` and `blake3` need a C compiler. The script writes two wrappers into its temporary directory and names them in `CC_TRIPLE` and `AR_TRIPLE`. ZIG is `.zig_exe` after `shlex.quote`:

```sh
#!/bin/sh
# cc: zig rejects --target=...
n=$#
while [ "$n" -gt 0 ]; do
  a=$1; shift; n=$((n - 1))
  case "$a" in --target=*) ;; *) set -- "$@" "$a" ;; esac
done
exec ZIG cc -target ARCH-linux-musl "$@"
```

```sh
#!/bin/sh
exec ZIG ar "$@"
```

No other cross tool is needed.

Dev builds and `--test` pass no flags on Darwin. On Linux they pass `-Clinker=rust-lld -Clink-self-contained=yes` and use the wrappers.

**Fetch.** `cargo fetch --locked` with one `--target` for each of the three supported triples, and one more for the `host:` line of `SYSROOT/bin/rustc -vV` if it is not among them. That is the case on Linux, where the host is `*-unknown-linux-gnu`. cargo does not fetch crates that only the host needs unless the host is named, and the build then fails offline. The script first adds `--offline`, which succeeds without network if the cache is complete. Only if that fails does it print `Downloading the locked crates of kinko-iroh from crates.io` and fetch online. Without `--target` options cargo also asks for Windows crates, and the offline check always fails. All other calls stop with `The crate cache is incomplete. Run "mise run helper:prepare".` if the offline fetch fails. The cache is below `.raven` and expires, so this is a normal situation.

#### Checks of a release build

`--release` and `--target` run them before they publish the file. `tests/release_scripts.py` repeats them on the program from each archive.

| Check | Rule |
|---|---|
| Architecture | `file` as for kinko. On Linux `statically linked` or `static-pie linked`, and `stripped`. kinko itself must stay `statically linked` |
| Darwin | `minos 13.0`. Only `SystemConfiguration`, `CoreFoundation` and `libSystem.B.dylib` |
| Signature | `codesign --verify --strict` on arm64, where macOS requires one. |
| Paths | None of the paths of this machine occurs in the bytes: home, checkout, output root, target directory, `CARGO_HOME`, with and without resolved links |
| Protocol, native target only | Started with an empty environment and stdin from `/dev/null`, stdout starts with the `hello` frame `01 02 00 00 00 01 00`. The two last bytes are the protocol number of `src/iroh` |

#### Discovery and failures

kinko finds the helper beside its own real file, or in `../libexec`, see [Finding the helper](design-odin-sync-iroh.md#finding-the-helper). Both archive layouts fit these two rules. There is no option, variable or `PATH` lookup, because the helper receives secrets.

| Situation | Result, code 16 |
|---|---|
| Not installed, for example only `kinko` was copied out of the archive | `The helper program kinko-iroh was not found.` |
| Another protocol number, or no valid `hello` | `The helper program kinko-iroh does not match this kinko.` |

Only `push` and `pull` with `iroh` start it. All other commands work without it, so an installation with only `kinko` stays valid for users of BWS. Both files always come from the same archive. The user documentation says: copy both files, or install the package again.

#### Licences

The helper links about 240 crates. `scripts/helper_notices.py`, called by `--notices`, writes:

- `THIRD_PARTY_LICENSES`: for each crate its name, version, licence expression and the texts of its files whose names start with `license`, `licence`, `copying`, `notice`, `copyright` or `unlicense`, in any case. Equal texts are printed once and named by number. At the end follows musl's `COPYRIGHT` from the [pinned zig](#build-script), which also covers kinko on Linux.
- `RUST_LIBRARY_LICENSES.html`: `SYSROOT/share/doc/rust/COPYRIGHT-library.html`, unchanged.

Crates come from `cargo metadata --locked --offline --filter-platform TRIPLE` for each of the three targets: everything that the root reaches through dependencies of kind normal. Build and test dependencies are not linked. The files hold the union of the three, so all archives have the same ones. The order is by name and version.

The script fails, so that a person must look, if

- an expression is not in its list. An `OR` needs one allowed side, an `AND` all. Allowed are MIT, MIT-0, Apache-2.0, `Apache-2.0 WITH LLVM-exception`, BSD-2-Clause, BSD-3-Clause, ISC, Zlib, BSL-1.0, Unicode-3.0, CC0-1.0, CDLA-Permissive-2.0 and Unlicense;
- a crate has no text and is not in the table `NO_TEXT` with exactly this version, or a row of `NO_TEXT` is not needed. The table names the licence to print and where the statement was read. With the versions of the trial it has 13 rows: `block2`, `dispatch2`, `enum-assoc`, `iroh-base`, `iroh-dns`, `iroh-metrics-derive`, `n0-error-macros`, `netwatch`, `objc2`, `objc2-core-foundation`, `objc2-encode`, `objc2-security` and `objc2-system-configuration`.

This list is an engineering check, not legal advice. The user should review it before the first public release.

### Release packaging (D08, D09)

`scripts/build-release.sh` and `scripts/build-homebrew-release.sh` share one target build script, `scripts/build-target.sh OS ARCH OUT [PACKAGE]`; `PACKAGE` defaults to `src`.

| Script | Default `RELEASE_DIR` |
|---|---|
| `build-release.sh` | `.raven/release` |
| `build-homebrew-release.sh`, `render-homebrew-formula.sh` | `.raven/homebrew`, the same in both, so build and render work together without a setting |

A relative `RELEASE_DIR` is below the repository root in all three; Go's render script took it relative to the caller. The two build scripts resolve symlinks and refuse any directory equal to or below `dist/`, which holds published archives. The usage texts, `packaging/homebrew/README.md` and the release skills name the new defaults. The contents of `.raven` expire, so publish or copy the archives soon after the build. Only these scripts, benchmarks and `ODIN_CHECK_RELEASE=1` use `-o:speed`.

For kinko itself:

| Target | Method |
|---|---|
| darwin arm64 | `odin build -target:darwin_*` on macOS, with a 13.0 minimum and `-Wl,-dead_strip_dylibs` to omit unused framework loads |
| linux amd64, arm64 | `odin build -build-mode:obj -use-single-module`, then `zig build-exe *.o -target <arch>-linux-musl -static -fstrip -lc -lm`. Stripping removes path-bearing link metadata from the static musl binary. See [error texts](#error-texts-on-linux) |

#### Error texts on Linux

`strerror` is not usable in this build. musl's texts differ from Go's for 32 of the 92 names that both define, for example `symbolic link loop` instead of `too many levels of symbolic links`, `I/O error` instead of `input/output error` and `resource busy` instead of `device or resource busy`. On Linux the errno text must come from a static table with the 130 entries of Go's `zerrors_linux_amd64.go`. The arm64 file has the same entries and adds 133, `memory page has hardware error`. A number without an entry prints `errno N`. The table belongs to `gostd.errno_text`.

`tests/errno_vectors` is a normal program, not a test package, because `-build-mode` accepts either `test` or `obj`. It compares `gostd.errno_text` with the Go vectors, provokes ENOENT, ENOTDIR, EEXIST and ELOOP through `storage`, and exits 1 on a difference. The Linux build and linkage are checked as artifacts. The project runs the errno fixture on Darwin arm64.

#### Archives

- Release archives use `kinko_<V>_<os>_<arch>.tar.gz` and contain `kinko_<V>_<os>_<arch>`, `kinko-iroh`, `THIRD_PARTY_LICENSES` and `RUST_LIBRARY_LICENSES.html`. The first name is unchanged. The helper is found under its own name also if the user renames the first file. `SHA256SUMS` has `shasum -a 256` format, sorted by name.
- Homebrew archives: `kinko-<V>-<darwin-arm64|linux-arm64|linux-x64>.tar.gz` with `bin/kinko`, `libexec/kinko-iroh`, `README.md` and the two licence files, plus `.sha256`. Programs have mode 0755, other files 0644. `render-homebrew-formula.sh` keeps names and URLs. `GO_CMD_PATH` and `GO_LDFLAGS` disappear; `RELEASE_VERSION` and `RELEASE_DIR` stay.
- `scripts/pack-archive.py OUT (NAME FILE MODE)...` writes every archive on every platform, run as `python -IB` with the Python that `mise.toml` pins. No script calls `tar` or `zip`: macOS has bsdtar, which rejects `--mtime`. Members are sorted by name and regular files only.
  - `.tar.gz`: `tarfile` in USTAR format with user and group 0, empty owner names, time 0 and the given mode, inside `gzip.GzipFile` with an empty file name, `mtime=0` and level 9.
  - Two runs on the same binaries give equal archives, whatever the times, modes or umask of the input files. The compressed bytes can depend on the zlib of the Python build, so an archive is not compared between platforms, only its members.
- Both scripts call `build_helper OS ARCH OUT` of `scripts/build-target.sh` after `build_target`. It runs `python -IB scripts/build-helper.py --target`. They call `--notices` once. An archive without a helper cannot be made.
- The tests of the scripts package `tests/errno_vectors` with `--package`. They add `--helper-dir DIR` and take `DIR/OS_ARCH/kinko-iroh`, a small program built for the test. `--helper-dir` without `--package` is an error, so a real release cannot contain a stale helper. `--package` without `--helper-dir` builds the real helper; `PACKAGE` may be an absolute path outside the checkout.
- Check per archive, `check_release` and `check_homebrew`: exact member names and modes, checksums, both programs with the rules above, equal licence files in all archives, and for the native target `version` and the `hello` frame.
- The native `version` check runs last for its archive. It starts the unpacked program in the temporary inspection directory TMP as `PROGRAM --kinko-dir TMP/data --config TMP/bootstrap.toml version`, with `KINKO_DATA_DIR` and `KINKO_CONFIG` set to the same two paths and `HOME` unchanged. stdout must be the version and one LF, and the exit status 0. Both functions use one helper procedure for this. The option `--native-output` and the separate version steps in the archive job of `verify.yml` then have no use and go. `tests/errno_vectors`, which the packaging tests put in the place of kinko, accepts these two options before `version`.
- `python -B tests/release_scripts.py --compare RELEASE_DIR HOMEBREW_DIR` compares both programs of each target between the two directories byte for byte. The directories come from separate runs, so this shows independent builds. Such a run takes several minutes and belongs to the local delivery check. Both runs need the same sources. Since iteration 4 a second source is a [complete second root](#two-source-roots), not a copy of `src` given with `--package`.

The formula installs all of it:

```ruby
def install
  bin.install "bin/kinko"
  libexec.install "libexec/kinko-iroh"
  prefix.install "THIRD_PARTY_LICENSES", "RUST_LIBRARY_LICENSES.html"
end
```

Its `test` block also asserts that `libexec/"kinko-iroh"` is executable. `libexec` keeps the helper out of the user's `PATH`.

**Offline proof.** After `mise run helper:prepare` and a filled zig cache, one run of each script on macOS inside `/usr/bin/sandbox-exec -p '(version 1)(allow default)(deny network*)'` must succeed. In the same sandbox `curl https://crates.io` must fail, or the proof is void.

**Packaged transfer (D11).** Unpack the Darwin arm64 archive of each kind into a new directory below `TMPDIR` and run `tests/iroh_loopback.py --install DIR`. The script [copies DIR](design-odin-sync-iroh.md#two-vaults) below `oracle.output_root()` as it is and uses `bin/kinko` or the one file `kinko_*` in it. This shows both layouts with the real programs, on loopback only.

#### Reproducible archives (A13)

The audit found 184 to 186 absolute source paths in kinko, and other bytes in all six archives when the same sources lay in another directory (I206). The helper has none, because its build [maps its paths](#build-script). Only two files change: `scripts/build-target.sh` and `tests/release_scripts.py`.

**Mapping.** Odin orders symbols by source paths before it applies the maps. For a package inside the checkout, `build_target` stages the source under `kinko` in its scratch directory and links the Odin root beside it as `odin`. This fixes their relative order across builds. It compiles from the staged source root with the linked root as `ODIN_ROOT`, using these common flags on Darwin and Linux:

```bash
flags+=("-path-prefix-map:$source_root=/kinko" "-path-prefix-map:$toolchain=/odin")
```

- The checkout, Odin root and output directory must be free of `=` because the compiler splits each map at its first `=`, and the output directory contains the scratch paths. The builder rejects these paths before compilation or creation of OUT.
- The toolchain map stays last. The last matching map wins.
- The compiler uses the spelling supplied by `ODIN_ROOT`. The builder takes the original path from `odin root`, including any symlink spelling, and points the staged link at it. It resolves an in-checkout package before passing its relative path to the compiler.
- A `PACKAGE` outside the checkout is not mapped, and the check below refuses its paths. A release always builds `src`.
- Runtime messages keep file, line and column, for example `/kinko/src/main.odin(7:16)`. Do not use `-source-code-locations`, which would shorten or remove them. Compiler errors keep the real path.
- `-vet`, optimization, linker flags, minimum macOS version, stripping, notices and `pack-archive.py` stay as they are.

**Private paths.** `inspect_archive` checks the bytes of both programs directly after `archive_payload`, before it writes or starts one. A new procedure `check_private_paths(name, data, paths)`, with NAME the program's name in the archive, raises `AssertionError` with `NAME contains the private path PATH` for

1. any match of this expression, which also finds paths of other machines and of the other source root:

   ```python
   PRIVATE_PATH = re.compile(rb"/(?:(?:Users|home|Volumes)/[^/\0]|root/|tmp/|var/(?:folders|tmp)/|private/(?:tmp|var)/)")
   ```

2. any of these paths, absolute and resolved: home, checkout, `.raven`, output root (`BUILD_HELPER._root()`), directory of the archive, `tempfile.gettempdir()` and `odin root`. Skip a path with only one component, such as `/tmp` or `/root`: kinko contains such names itself, and the expression covers what lies below them.

`/kinko/`, `/odin/`, `/cargo/`, `/kinko-iroh/`, `/build/` and `/rustc/` are the public names. For kinko, `inspect_archive` itself also requires `/kinko/` and `/odin/`, so that a build without source locations fails with `NAME lacks the source prefix PREFIX`. The checks of `build-helper.py` stay.

**Comparison of two roots.** `python -B tests/release_scripts.py --compare-roots FIRST SECOND` calls `compare_roots(first, second, version)`. Each directory holds `release` and `homebrew` as the scripts left them. It compares byte for byte the six pairs of archives, `release/SHA256SUMS`, the three `.sha256` files and `homebrew/Formula/kinko.rb`. It reads the files themselves and never trusts a checksum. The two files of a pair must not be the same file (`samefile`). A difference raises `AssertionError` with `NAME differs between the source roots` and, for an archive, the names of its different members or `container only`. It reads these members with `tarfile.open(path, "r:gz")` and not with `archive_members`, which accepts only the gzip header of `pack-archive.py` and would hide the message. Bytes, mode and presence of a member count as different. `--compare` keeps its meaning: two layouts of one root.

##### Two source roots

| Input | First | Second |
|---|---|---|
| Sources | The checkout | A new directory outside the checkout and `.raven`, with a path of another length. It gets every file of `git ls-files --cached --others --exclude-standard` of the checkout and of `vendor/raven`, with its mode |
| Raven output | As configured | `RAVEN_BUILD_ROOT` set to another new directory for every command, prepared with `vendor/raven/cli/build_paths.py --project SECOND` |
| Crate cache | `.raven/cargo/home` | A copy of it at the same place below its own `.raven` |
| Tools | `mise exec --` in the checkout, with the pinned Rust toolchain in `PATH` | The same call from the checkout with the scripts of the second root, `mise exec -- bash SECOND/scripts/build-release.sh`. This needs no `mise trust` |
| `RELEASE_DIR` | New, `EVIDENCE/first/release` and `EVIDENCE/first/homebrew` | New, `EVIDENCE/second/release` and `EVIDENCE/second/homebrew` |

1. Record a digest over names, modes and bytes of the build inputs in both roots: the listed files that are `VERSION`, `README.md` or `mise.toml` or lie below `src`, `slap`, `helper`, `scripts` or `vendor/raven`. Both are equal, before and after the builds. Other files, such as tests and plans, may change meanwhile.
2. In each root run both build scripts for all three targets and render the formula. These are four independent builds, at most two at a time. A copied archive or program is no evidence.
3. In each root run its own `--check-release` and `--check-homebrew`, `ruby -c` on the formula and `--compare`. On Darwin arm64 this starts both programs.
4. Run `--compare-roots` once, and delete the second root and its Raven output.

The evidence names version, tool versions, source digest, the SHA-256 of the six archives, exit codes and logs, with paths relative to the repository. The work package does this for Darwin arm64 only. `--check-release`, `--check-homebrew` and `--compare-roots` need all three targets, so it calls `inspect_archive` on its four archives and `cmp` on the two pairs. The Linux builds belong to the one delivery check of integration.

##### Tests in `tests/release_scripts.py`

| Test | Content |
|---|---|
| `test_release_build_ignores_the_source_root` | Copies `src`, `slap`, `tests/errno_vectors`, `VERSION` and `scripts/build-target.sh` into two roots, one with a space and a longer name, and builds the fixture natively in both. The bytes are equal, contain `/kinko/` and `/odin/`, and pass `check_private_paths`. Removing either flag must make it fail |
| `test_release_build_refuses_an_equals_sign` | A checkout, Odin root or output directory with `=` exits 1 and identifies the path restriction before creating the output file |
| `test_archives_reject_private_paths` | For each program of both layouts, append home, checkout, toolchain, temporary, output and Raven path and `/home/user/x`, each with a file name, to the good program and pack it. `inspect_archive` names the program each time, because the check runs before the program is unpacked. The accepted names are tested with `check_private_paths` alone, on the good bytes plus each public name with a file name and the bare names `/tmp`, `/home` and `/root`: appended bytes break the signature of a Darwin program, so `inspect_archive` would refuse it later for another reason. A kinko without `/kinko/` or `/odin/` fails |
| `test_compare_roots_rejects_changed_archives` | Small files in place of programs, as in the test of `--compare`. Equal directories pass. For each layout change one program, pack again and write `SHA256SUMS` or the sidecar anew: the checksum is right and the comparison still fails. The same with equal members and another gzip level, with a changed formula, and with a link to the first archive |

The present case `local path` of `test_release_builder_and_manifest` would now stop at the new check. It calls `BUILD_HELPER.check_release` directly instead, so the older check keeps its test.

Zig 0.17.0 is pinned in `mise.toml`. Publishing stays a manual step of the release-workflow skill.

### Tasks and CI (D05, D06, D07)

All Go task names stay with Odin commands: `default`, `build`, `run`, `run-args`, `init`, the `dev-*` tasks, `smoke`, `test`, `lint`, `vet`, `clean`, `install-git-hooks`, `build:homebrew`, `homebrew:formula`, `homebrew:tap-formula`. `tidy` goes with Go modules. `test-coverage` goes because Odin has no coverage tool. `fmt` goes because Odin `dev-2026-12` has no formatter command; `vet` checks tabs, semicolons and trailing commas instead. Every `dev-*` task builds the checkout and passes explicit `--kinko-dir` and `--config` below `${KINKO_DEV_ROOT:-${TMPDIR:-/tmp}/kinko-dev}`.

| Task | Runs |
|---|---|
| `vet` | `package_checks.py run --all --only check`: `odin check` with `-vet -vet-nil-deref -vet-uninitialized -vet-atomic-access -vet-style -vet-semicolon -vet-tabs` for each package that a check file lists, so it works before `src/main.odin` exists. `slap` is listed by `foundation` |
| `verify:safety` | Safety checker, `check` for all packages, safety examples. With `ODIN_CHECK_RELEASE=1` it is the [release check](design-odin-migration.md#checks): the examples, all programs and all test packages with `-o:speed` |
| `lint` | Depends on `verify:safety`, `verify:packages` and `vet`. Then `python -B tests/repository_policy.py` and `shellcheck scripts/*.sh` |
| `test:slap` | slap's own check and tests with its upstream flags |
| `prove`, `model`, `replay` | Kernel extraction, Lean proofs and mutants, Quint checks, replay, for all packages |
| `test:parity` | `odin test` for each package below `tests/parity` |
| `helper:prepare` | `python -B scripts/build-helper.py --fetch`. Has `depends = ["builds:prepare"]`, like `veil:prepare`, so `.raven` is in place on a fresh checkout. A dependency of `test`, `verify`, `verify:safety` and `test:parity`, because their programs include the helper. Not of `bench`: `scripts/bench.py` starts only kinko, the oracle and in-process programs, and transfers are measured by `tests/iroh_loopback.py --bench`. With a full cache it needs no network |
| `test:differential` | Runner below, needs the oracle; not part of CI |
| `bench` | Startup and domain benchmarks |

The helper pins Rust 1.99.1 in `helper/kinko-iroh/rust-toolchain.toml`.
Mise does not resolve or install Rust for general tasks. The hosted macOS job
prepares the native toolchain under the Raven build volume. Cross-builds need
the requested Linux musl standard library in the pinned toolchain.

The hosted macOS `mise run test` step alone sets `KINKO_CI_ORACLE_MODE=vectors`. The runner needs only the checked-in Go vectors. It runs the regular Odin, Lean, Quint, replay and harness checks. The mutants run with `mise run test:controls`, which is not part of the hosted run. Oracle-dependent scripts compare against recorded Go outcomes where the fixtures support it and print the name and number of live comparisons omitted. Reference-only scenario definitions are validated, while live cross-binary scenarios and measurements run locally. Every script that uses the oracle and is registered in `tests/checks` has this mode, also `tests/parity/peer-cli/test_oracle.py` for the [state of the peers](design-odin-sync-iroh.md#with-go). Local oracle-dependent checks require the immutable Go oracle and fail if it is unavailable. The first hosted run is recorded separately from local verification of this mode.

Each area adds its checks in `tests/checks/<package>.json`, see the [contract](design-odin-migration.md#checks); no area edits `mise.toml`. `mise run test` runs `lint`, `test:slap`, all proofs, models and replays through [`verify:formal`](design-odin-verification.md#one-formal-run), and the other checks of all work packages through `scripts/package_checks.py`, so T31's `repository_policy.py` runs in every full test. It then runs `tests/build_paths.py` and `tests/test_harness_timeout.py`. Test packages get `-vet` from `odin test`. `shellcheck` is pinned to 0.12.0 in `mise.toml`. Odin tests use `-vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.

The tasks `verify`, `test`, `model`, `prove` and `replay` use `raven verify`. `veil:prepare` prepares the separate Veil installation that only `test:controls` needs. The retained gate-controller example checks extraction to Quint and Lean.

`scripts/dev-e2e.sh` keeps its 15 scenarios, builds once and runs that binary by path. It passes `--kinko-dir` and `--config` to every call and also exports `KINKO_DATA_DIR` and `KINKO_CONFIG` with the same values. The `dev-*` tasks do the same. The script does not change `HOME`, because the macOS keychain would then show a dialog. Its exit trap runs `lock` before it deletes the directory, so a failed scenario leaves no keychain item. `grep -E` replaces `rg`, which `mise.toml` no longer pins.

`verify.yml`:

- Triggers, concurrency and `contents: read` from Go's `ci.yml`; `persist-credentials: false`; a timeout per job.
- Actions pinned by commit include checkout, mise-action, cache and upload-artifact. The macOS job keys the Veil cache by `scripts/package_checks.py`, `scripts/check_run.py`, runner OS and architecture, the pinned tools, the models, the check definitions and the definedness reviews.
- Jobs:

| Job | Steps |
|---|---|
| macOS arm64 | `mise run helper:prepare`, `mise run test`, then `ODIN_CHECK_RELEASE=1 mise run verify:safety`, smoke. 180 minutes |
| Linux amd64 | `mise run vet` for compiler checks. Linux artifacts are staged on macOS. |
| Archives, matrix `release` and `homebrew` | `mise run helper:prepare`, then stage and check the three archives of one kind. Needs `submodules: recursive`, because the cache is below `.raven`. Each uploads `archives-KIND`. 60 minutes each |
| Secrets | gitleaks |

- The jobs with helper builds run `helper:prepare` before building offline. Its dependency prepares `.raven` before archive staging. The secrets job installs only Gitleaks.
- `KINKO_CI_ORACLE_MODE` stays set in the macOS `mise run test` step only, and the test of `tests/release_scripts.py` for this stays.
- No hosted run has happened. D06 stays open until the first one, which the user starts by pushing.
- The limit of the macOS job rises from 90 to 180 minutes, also in `test_hosted_jobs_prepare_only_the_toolchains_they_need`. Its two long steps took 5,157 s with one worker (I166) and 1,323 s with two (I167), together 108 minutes on a loaded 12-core Mac. The runner uses half of the detected CPUs, and a hosted machine probably has fewer than 12. With 90 minutes the first run could end without a result. After the first hosted run the limit becomes twice its duration, rounded up to 30 minutes. The archive jobs keep 60 minutes; one helper build took 85 to 215 s.
- The `mise.toml` enter and leave hooks call an installed `kinko`. CI has none, so they do nothing there. Checks and tasks never call it.

#### Rehearsal of the hosted run (D06)

Until now each rehearsal was a set of shell lines written by hand, and its result was a number of output lines. `tests/rehearse_ci.py` replaces both. It uses only the Python standard library.

| Call | Work |
|---|---|
| `--out DIR` | The whole rehearsal below. `DIR` must not exist and lies below the physical path of `.raven/tmp` |
| `--out DIR --package ID ...` | Steps 1 to 3, then `package_checks.py run ID --only scripts` for each ID instead of the suite. Prints `partial rehearsal` and never counts as evidence for the final tree |
| `--log FILE` | Only step 5, on the saved log of a hosted run |
| `--self-test` | The tests below. Registered in `tests/checks/delivery.json`. Needs no oracle and no sandbox, and prints no omission line |

The script creates `DIR` and `DIR/tmp` with mode 0700 and sets `TMPDIR`, `TMP` and `TEMP` to the physical path of `DIR/tmp` for every child, whatever the caller has set. So the temporary files stay on the build volume, also when the shell has no `TMPDIR`. After a run with exit 0 it removes `DIR/tmp`.

Steps. The first one that fails ends the run with 1, and each writes a complete log with the command, load and exit code to `DIR`:

1. **Isolation.** Write a Seatbelt profile that allows everything except `file*` below the configured and the physical directory of the oracle. Under `sandbox-exec -f PROFILE`, reading `VERSION` must succeed, and reading `kinko-go` and `kinko-go.bin` must each fail with `Operation not permitted`. The first read shows that the sandbox itself started. The profile names a home directory, so it stays in `DIR`.
2. **Live control.** `tests/test_oracle.py` without sandbox and without `KINKO_CI_ORACLE_MODE` ends with 0 and skips nothing.
3. **Failure control.** The same command in the sandbox ends with 1. Exactly `test_reference_version` and `test_completion_can_receive_a_config_flag_as_a_word` end with an error, both a `PermissionError` whose path is the directory of the oracle or lies below it, in the configured or the physical spelling. `Path.resolve(strict=True)` stops at the first denied component, so today the message names the physical directory `.../kinko-oracle` and not `kinko-go`. The script reads the quoted path of the line `PermissionError: [Errno 1] Operation not permitted: '...'` with `ast.literal_eval` and compares with `is_relative_to`, not as text. With `KINKO_CI_ORACLE_MODE=vectors` it ends with 0 and skips exactly these two. The [contract](design-odin-migration.md#checks) fixes these names; new tests of `check-runner-3` in that file work without the oracle.
4. **Suite.** `mise run -j 1 test` in the sandbox with `KINKO_CI_ORACLE_MODE=vectors` and `KINKO_CHECK_REPORT=DIR/report.json`. `KINKO_CHECK_JOBS` and `KINKO_CHECK_HEAVY_LIMIT` pass through; `ODIN_CHECK_RELEASE` is removed. `HOME` stays real, because the peer test and the disk image test use temporary keychain accounts. Every report has exit 0 and `tree_changed: false`.
5. **Omissions.** The inventory of the log equals `tests/vectors/ci-omissions.json`.

A denied oracle gives `PermissionError`, a missing one `FileNotFoundError`. `test_missing_live_oracle_is_an_error_by_default` in `tests/release_scripts.py` covers the second and stays.

**Inventory.** A comparison is left out by name and number. The count of lines says little: today 20 of the 96 lines repeat a label, and the [covered reference runs](design-odin-verification.md#covered-reference-runs) and archive shards of iteration 3 change it again. Therefore:

- An entry is `LABEL: COUNT`. It comes from one of two forms. Text before them, such as the time stamp of a hosted log, and white space at the end are ignored:

  ```python
  PRINTED = re.compile(r"CI vector mode omitted (\d+) live Go (\S.*?)\s*$")
  SKIPPED = re.compile(r"""skipped (['"])CI vector mode omits (\d+) live Go (\S.*)\1\s*$""")
  ```

  `unittest` prints a skip reason with `repr`, as in `... skipped 'CI vector mode omits 1 live Go version check'`. The label ends before the closing quote, here `version check`.
- A line with `CI vector mode omit` that fits neither form is an error, so a comparison without a number cannot hide.
- A label may repeat only with the same count. A missing, unknown or changed label fails and is printed. With `--package`, missing labels are allowed.
- Two labels are not exact today and change. `tests/cli_differential.py` prints `CLI parser launches for seed SEED`, because the seeds 7 and 11 leave out 2,898 and 2,889 launches under one label. `tests/parity/cli/differential_gate.py` loses its line `all four-role comparisons for N scenario definitions` and prints one line for each scenario:

  ```python
  def scenarios(path):
      vectors = oracle.vector_mode()
      args = ["--scenarios", str(path)]
      if vectors:
          args.append("--reference-only")
      code = differential.main(args, vectors=vectors)
      if vectors and code == 0:
          for file in differential.discover([path], recursive=True):
              case = differential.load_json(file)
              if not differential.skip_reason(case):
                  redact = differential.Redactor(case.get("secrets", []))
                  oracle.omitted_live(len(differential.ROLE_PAIRS),
                                      redact(f"role combinations for scenario {case['name']}"))
      return code
  ```

  The name is the field `name` of the scenario, as in the line `commands for scenario NAME` of `differential.main`, not the shard ID, which has the directory in front, and not the file name, which differs in 10 of 25 files. One file (a shard) and the whole directory give the same entries. `differential.main` runs first, because it validates the files. After its error nothing is reported as left out. A scenario that `skip_reason` excludes has no entry, as in `differential.main`.
- `ci-omissions.json` is a sorted object. With these two changes the 51 labels of today become 77: one more for the parser and 25 for the scenarios. The file starts with 78: verification adds `fresh archive base comparisons` with 1 when it shards the exchange. Until that change is in place, only a `--package` run is possible, which allows a missing label. Whoever adds or removes a live comparison edits it.

The self-test keeps the file right without a rehearsal. It computes these entries from their sources and requires equality: commands and role combinations per file in `tests/scenarios`, whose names must be unique, output audits of `secrets-shell`, parser launches (`compared` of both vectors plus 1) and malformed archives (`distinct` of `go-corpus.json`). Bad examples for the inventory: a label missing, one unknown, one with another count, one with two counts, the old four-role line, an empty log. Good examples: a repeated equal line, a line with a time stamp, a skip line in single and in double quotes, whose label has no quote at its end. `differential_gate.scenarios` gets three small files: one with a file name other than its `name`, one for another platform, which gives no entry, and a broken one, which ends with 1 and gives none.

Steps 1 to 4 run in the self-test with fakes only, see [below](#self-test-inside-the-rehearsal). They show that an oracle that can still be read, a sandbox that does not start, a failure control that passes, a `PermissionError` for a path outside the oracle, and a suite with exit 1 each end the rehearsal with 1. The errors with the configured and the physical directory and with the program itself are accepted. A fake suite prints its `TMPDIR`: it is `DIR/tmp`, with and without `TMPDIR` in the environment of the caller.

##### Self-test inside the rehearsal

`delivery.json` registers `--self-test`, so step 4, `--package delivery` and the hosted run also start it, the first two inside the sandbox and all of them with `KINKO_CI_ORACLE_MODE=vectors`. There macOS refuses a second sandbox with another profile: `sandbox_apply: Operation not permitted`, exit 71. And each omission line that the self-test prints would become part of the inventory of the real log. So the steps take their programs as a value:

```python
class Commands(NamedTuple):
    sandbox: tuple = ("/usr/bin/sandbox-exec",)      # called with -f PROFILE PROGRAM ARGS
    control: tuple = (sys.executable, "-B", "tests/test_oracle.py")
    suite: tuple = ("mise", "run", "-j", "1", "test")
    package: tuple = (sys.executable, "-B", "scripts/package_checks.py", "run")  # then ID --only scripts
    oracle: Path = oracle.ORACLE.parent              # configured spelling

def rehearse(out, expected, commands=Commands(), environ=None, packages=()) -> int: ...
```

- `main` calls `rehearse` with the defaults. No option and no variable changes them, so a rehearsal cannot run with fakes. `main` also checks that `DIR` is below `.raven/tmp`. `rehearse` does not, because the self-test uses a temporary directory.
- The self-test always passes all five fields and never starts `/usr/bin/sandbox-exec`, `mise`, `tests/test_oracle.py` or the oracle. Its oracle is a temporary directory with two small files, reached through a symbolic link, so that the two spellings differ. The fake sandbox ends with 71 unless the `subpath` entries of its profile are exactly the two spellings, and refuses `/bin/cat` below them. It tells the fake control by a variable that it is inside.
- `rehearse` copies the environment, `os.environ` by default, and removes `KINKO_CI_ORACLE_MODE`, `KINKO_CHECK_REPORT` and `ODIN_CHECK_RELEASE` from the copy. The vector control and step 4 get the mode again. Step 4 is the suite or, with `--package`, each `package_checks.py run ID --only scripts`. Only the suite gets the report path; a partial run sets none and checks only exit codes and labels. The self-test runs every case twice, with a caller environment without the mode and with `vectors`. Otherwise its steps 2 and 3 would pass alone and fail inside step 4.
- The output of every child goes only to its log in `DIR`. `rehearse` itself prints the step, the exit code, the name of the log and, for a wrong inventory, `LABEL: COUNT`. For a line that fits neither form it prints the line number, not the line.
- `--self-test` runs all cases under `contextlib.redirect_stdout` and `redirect_stderr`, those of `rehearse` and `differential_gate.scenarios` included, and prints only its own result afterwards. For `scenarios`, which reads the mode from `os.environ`, it sets `vectors` with `mock.patch.dict`, because in the other mode it would start the oracle. This also keeps the synthetic `[effective]` record of `differential.main` out of the check report. A failed case prints its name and the values, with `CI vector mode omit` replaced by `CI vector mode (omit)`.
- The last case searches the captured text of the `scenarios` cases for the omission line, which must be there, and the text that `--self-test` is about to print, where it must not be.

### Evidence per platform (D02, D03)

An archive check says nothing about running the program. Reports, `notes.md` and the parity matrix name both separately:

| Target | Compiler and artifact evidence | Native execution |
|---|---|---|
| darwin arm64 | Strict vet passed. Release and Homebrew archives passed checksum, Mach-O architecture, linkage, minimum macOS version and signature checks. Both executables matched across layouts. | The native suite, packaged `version` and helper greeting passed. Each layout passed 16 loopback cases and 100 revoke race rounds. |
| linux amd64 | Strict vet passed. Both executables passed ELF architecture, static musl linkage and archive checksum checks and matched across layouts. | Excluded by the 2026-12-29 decision |
| linux arm64 | Strict vet passed. Both executables passed ELF architecture, static musl linkage and archive checksum checks and matched across layouts. | Excluded by the 2026-12-29 decision |

The [parity matrix](../../impl-plans/completed/odin-migration-parity.md#evidence-register) records the final three-target compiler checks (I164), native suite (I166) and archive and packaged execution checks (I169). The isolated home, environment filter and file modes of the [bws adapter](design-odin-bws.md) (E09, F25 and X06) are exercised on macOS.

### Evidence checklist

For the release evidence of iteration 3. Local evidence and the hosted run are separate rows, and no local result fills the last one.

| Item | Evidence required | By | State after iteration 3 integration |
|---|---|---|---|
| Status statements (A11, D10) | The corrections [below](#corrections-in-other-documents), `documentation.py` without findings, its failing examples | cli-delivery, serial contract | Passed in I182 and I194 |
| CLI regression (G01, G14, T11, T12, T41) | `run cli-parser`, `run cli` and `run secrets-shell` on the final tree | cli-delivery | Passed in the full live suite in I194 |
| Rehearsal (local part of D06) | `rehearse_ci.py --out DIR` on the final tree: controls, suite and inventory | `final-evidence`, again by integration if it changes more than documents | Passed with 78 named omissions in I197 and I202 |
| Release artifacts (D02, D03, D11) | Both layouts staged again from the final tree, `--check-release`, `--check-homebrew`, `--compare`, packaged transfer from both on Darwin arm64 | `final-evidence`, again by integration if `src`, `helper` or `scripts` change | Both layouts passed in I198 |
| Platform claims | Darwin arm64 is run. Linux amd64 and arm64 are compiled and their files checked, not run. Intel Mac and Windows are dropped. `README.md`, `notes.md` and the table above say the same | cli-delivery | Agree |
| CLI benchmark | `version` and `get --help`, median not above Go's | `final-evidence` | `get --help` met the target in both runs. `version` measured 1.026× Go, then 0.710× in independent review (I199). |
| Archive, sync, one-shot and peer measurements | As their designs require: [archive](design-odin-folder-archive.md), [sync](design-odin-sync-run.md), [peer memory](design-odin-sync-iroh.md#vault-snapshot-memory-x24) | `final-evidence`, with the tools of their areas | X19, X23, X24 and X25 passed in I199–I201 |
| Suite time (X16) | [Acceptance measurement](design-odin-verification.md#acceptance-measurement) | Final integration, with `check-runner-3` | Both matched six-worker runs met 900 s and matched the serial inventory (I194, I195). |
| **Hosted run (D06)** | After a push by the user: commit, run URL, result of all five jobs, `rehearse_ci.py --log` on the macOS log, the helper build, one run with an empty and one with a restored Veil cache | User | Not started. The only item that needs something outside this machine |

- All local results name the same tree digest. If a file below `src`, `helper` or `scripts` changes later, repeat archives and the affected measurements.
- The old archive for the peer measurement is `kinko_0.1.11_darwin_arm64.tar.gz` of I169, `.raven/tmp/integrate-final.JS22LBsX/release`. Its checksum was verified again, and no file below `src`, `helper` or `scripts` is newer than it. That directory can expire. Then build it again with `scripts/build-release.sh` in a worktree of `ae1971b` outside `.raven`.
- Matrix, release notes and README call D06 passed only with the hosted evidence.

### BWS adapter and its tests (E09, F25, X06, G06-G11, T05-T09)

The rules are in the [bws design](design-odin-bws.md) and stay. This area checks that the second provider does not weaken them:

- The child of `bws` gets only the allowed names of E09 in a new environment and its own `HOME` with a new `.bws/config` of F25. The helper gets an empty environment, no arguments and no files. The two never share a code path that builds an environment.
- T05 to T09 run only with the fake `bws`. T08, Go's test with a real account, stays replaced by `fake_bws_ownership_test.odin`. No task, scenario or CI job reads `KINKO_BWS_ACCESS_TOKEN` or needs an account.
- New test in `tests/parity/cli`: `sync push --provider=iroh` with `KINKO_BWS_BIN` set to the fake `bws` leaves the call log of the fake empty, and `sync push --provider=bws` does not look for the helper.

### Scaffold replacement

The `acceptance` package removes a sample only when its replacement passes.

| Removed | Replaced by |
|---|---|
| `src/main.odin` sample | kinko entry point |
| `counter`, `lean-odin/lean.odin` (its tools stay, `raven-lean` runs them), `proofs/Verified.lean` | `src/cli/kernel` and the domain kernels with their proofs |
| `specs/counter.qnt`, `kv_lease.qnt`, `itf_showcase.qnt`, `replay/main.odin` | `specs/cli_dispatch.qnt`, the domain models, `replay/cli_dispatch` |
| `examples/*` except `examples/gate_controller` | kinko's packages with their models and proofs |
| `tests/negative.py`, `stage2_itf.py`, `stage3_quint_connect.py`, `tamper_kv.py`, `codegen_negative`, `itf`, `parity_native` | Extraction, replay and negative tests on kinko's kernels |
| The eight traces of the scaffold in `tests/regression`: `counter_cap_mutant`, `gate_arming_overflow`, `gate_no_fault_latch`, `gate_open_above_threshold`, `kv_keep_expired_mutant`, `rate_limiter_{lean,odin,quint}_mutant` | kinko's own traces in the same directory, which stay |

`examples/gate_controller` stays, because `ir/ir_test.odin` of Raven imports it through the `ir` link: without it `raven-ir` cannot be built and no kernel can be checked (confirmed). `vendor/raven`, the `ir` and `quint-odin` links, `scripts/odin-build.py`, `tests/build_paths.py` and `tests/test_harness_timeout.py` stay. `tests/_port_base_common.py` stays too, because `test_harness_timeout.py` imports and tests its `Harness` (confirmed: without it the test ends with `ModuleNotFoundError`).

The skills `raven-ir`, `raven-lean`, `raven-quint` and `odin-package-design` name removed samples as examples. `acceptance` replaces these references by files of kinko, in `.agents/skills` and `.codex/skills`.

### Tests

| Suite | Target | Notes |
|---|---|---|
| T01:5 | `tests/parity/cli/build_test.odin` | Version equals trimmed `VERSION` |
| T10:10, 18 | `tests/parity/cli/cli_error_test.odin` | Wrapped code, real child status |
| T11:14, 69 (22 subtests), 522, 543, 581, 599, 619, 657, 693, 725, 767 | `tests/parity/cli/dispatch_test.odin` | Full `cli.run` with an in-memory secret store and fixed clock |
| T12:16, 46, 85, 98, 109, 132, 142, 152, 162, 176, 199, 206, 213, 220, 247 | `tests/parity/cli/wiring_test.odin` | |
| T31:15, 53 | `tests/repository_policy.py` | Odin files up to 1000 lines outside `vendor`, `.raven`, `.git`, `.riela`, `tmp`; no BWS SDK in imports or foreign imports, no Go files or `go.mod`. Rust rules of the [verification design](design-odin-verification.md#repository-policy-t31). Further rules under [Documentation](#documentation-d10) |
| T48:11, 49, 67, 78, 107, 133 | `tests/parity/cli/sync_dispatch_test.odin` | Injected `sync_direction` captures the options. T48:49 has two changed cases, see [Sync providers](#sync-providers) |
| T05-T09 | `tests/parity/bws` | Unchanged, see [BWS adapter](#bws-adapter-and-its-tests-e09-f25-x06-g06-g11-t05-t09) |
| T21:772, T37:55, T42:502, 519, T44:183, 211, T55:157 and the other cases that the matrix gives to `cli` | `tests/parity/cli/<suite>_test.odin` | Suites of other areas whose cases need the parser. They run `cli.run` with an unlocked temporary vault, and T21:772 with the fake folder backend |

#### Split of a wiring test

[Verification](design-odin-verification.md#requests-to-the-owners) asks for this in `tests/parity/cli/wiring_test.odin`. `admin_password_migration_and_doctor` keeps the name and everything up to `doctor`. It then removes the machine ID and applies the migration once with the new password. The new test `migration_and_damaged_metadata` starts from its own `setup(t, &f, true)` and contains the preview, the wrong password, the lock conflict, the four damaged files and the applied migration, with `PASSWORD_LINE`. T25:70, T25:97 and T25:110 then name the new test in the matrix, T15:266 and the subtests of T11 the old one.

Further tests: `slap.check` is empty for every struct; tables for the Go text rules and `abs_path`; canonical argv with empty, `=`-leading and NUL values for `string`, `[dynamic]string`, `[dynamic]Csv_Item` and `overflow`; the flag error table; every row of the sync provider table; golden help and completion for every command; a failing allocator over parse and error paths; SIGPIPE and closed descriptors.

- **`fault`:** literal text with a dynamic cause, `wrap` of a literal error, `wrap` twice, `clone` out of a destroyed arena, double `destroy`, and every allocation failing in turn. All run with `ODIN_TEST_FAIL_ON_BAD_MEMORY`.
- **`app.write`:** a program run with a broken pipe on descriptor 1 and on descriptor 2 dies from `SIGPIPE`, on another descriptor it gets the error; each with `SIGPIPE` ignored and not ignored on entry.
- **`app.read`, streams:** `strings.Reader` with data and at its end; a stream that returns `(0, .None)`; a stream that returns data together with `.EOF`; a file without a name and an `Input` without a source.
- **`app.read`, files:** a program with a non-blocking pipe on descriptors 0 and 1, data that arrives late, and a reader that starts late.
- **Completion:** the table above, and random words in command mode of the differential runner.
- **Providers:** the list under [Sync providers](#sync-providers).
- **`peer`:** golden help and completion of the group and its leaves and of `sync push` and `sync pull` in `tests/parity/cli-parser/parser_test.odin`, arity errors, and one call of each leaf through `cli.run` with the in-memory secret store. The effects are tested by sync-iroh.
- **`scripts/build-helper.py`**, in `tests/test_build_helper.py` with small fake `rustc`, `cargo` and `zig` programs in a temporary checkout with its own `RAVEN_BUILD_ROOT`: wrong version, missing target, empty cache for each call that must not use the network, the exact environment (no `RUSTC_WRAPPER`, no variable of the caller), the working directory `/`, paths with spaces, a failed check that leaves an old OUT in place. Also:
  - The supported host spellings in the table and an unknown one. Check `--target TRIPLE` in the dev, `--release` and `--test` command, the Linux flags and wrappers, and ARGS at the end.
  - `--fetch` names three targets on a Darwin host and four on a `linux-gnu` host.
  - zig in a directory whose name has a space and an apostrophe, outside `/usr/bin:/bin`: the wrappers run in the environment of cargo, drop `--target=...` and keep arguments with spaces. A caller with `ZIG_LIB_DIR` set, a wrong zig version and a missing zig. A Darwin build never asks for zig.
  - `.raven` missing, a plain directory, or a link to another place: exit 1, nothing created. `ODIN_BUILD_ROOT` unset.
- **`scripts/helper_notices.py`**, in `tests/test_helper_notices.py` with a small invented metadata file: an unknown expression, a missing text, a needless row, equal texts, and two runs with equal bytes.
- **`tests/release_scripts.py`:** an archive without the helper, with a helper for another architecture, with wrong mode, and with a path of this machine in it. Each must fail. `--helper-dir` without `--package` must fail. A fake native program records its arguments and environment and shows the isolated `version` call. In `verify.yml`, `mise run helper:prepare` comes before `mise run test`, `mise run test:parity` and the release scripts in the jobs that have them.

`tests/checks/iroh-helper.json` registers the two new Python tests and `scripts/build-helper.py --test`. `helper-delivery` adds the program `kinko_iroh` to it once the runner knows the field `build`.

**Harness.** `tests/fixture` offers `make_runtime`: a fresh temporary directory, an environment snapshot whose data and config paths point into it, and memory streams. The secret store, clock, folder backend and fake `bws` are in the fixture packages of their areas, see the [contract](design-odin-migration.md#tests). Cleanup runs on every exit. No test can fall back to the default directories because the snapshot does not contain the real `HOME`.

**Differential runner.** There is a program for single commands and one for scenarios. Common rules, in `tests/oracle.py`:

- The process `HOME` stays real. Every process gets `--kinko-dir`, `--config`, `KINKO_DATA_DIR` and `KINKO_CONFIG` inside the temporary root. The runner refuses to start otherwise, and refuses a binary outside the build output and the oracle directory. The Python interface is in the [contract](design-odin-migration.md#checks).
- The child environment is built from fixed names, never copied. `bws` is always the fake.
- One deliberate message change and one changed byte in a written file must make the runner fail.
- Logs hold scenario name, step, and the masked difference. Values declared as secret in a scenario are replaced.
- It reports how many cases were compared and how many were skipped, with the reason. A skipped scenario is not a pass.

*Command mode* is `tests/cli_differential.py` of `cli-parser`. It runs both binaries with the same argv, environment and stdin in separate fresh directories, and compares exit code, stdout and stderr after replacing the directory names.

- Random argv are generated from the command tree with a fixed, printed seed. The Odin binary runs first in a parse-only test build. Only commands that stop before a handler go to the oracle. This includes every `__complete` line.
- Commands that reach a handler come from a fixed list with isolated directories.
- It uses six workers.

##### Extensions in the command gate

Go does not know `peer`, `--to`, `--from` and `--timeout`. The gate must neither compare them with Go nor hide a mistake behind them. `tests/cli_differential.py` gets one table `EXTENSIONS`: the group `peer` with its four leaves and usage text, and for `sync push` and `sync pull` the names, type words, usage texts and default texts of their new flags.

1. **Generation.** The command tree from the Odin binary loses these nodes and flags before cases are generated. A listed one that is missing is an error. The random cases are therefore the same as before, and the recorded digests stay valid.
2. **Comparison.** From stdout of the Odin binary, the gate removes a line only if it equals one of the exact lines that follow from the table: the padded help line, the completion line with description, and the bare completion name. Lines of `push` and `pull` flags count only if the case names that command (`sync` directly followed by `push` or `pull`), because `unlock` has a `--timeout` as well. Then `(bws|iroh; default` becomes `(bws; default`.
3. **Counting.** Each kind of line, and the usage string, must have been changed at least once in a run of the full size. The gate prints the numbers.

The gate runs `tests/cli_parse`, not kinko. That program now has a constant `NAMES` with `bws` for all eight leaves, so it would never print `(bws|iroh; default` and step 3 would fail. The constant goes. Before `capture_environment` the program calls

```odin
names, names_err := cli.provider_names(cli.PROVIDERS[:], context.allocator)
if names_err != nil do os.exit(1)
```

and passes `names` to `cli.Invocation`. The names live in the arena of the program. `peer` and the new flags need no change there, because the inventory walks `cli.ROOT_NODE`.

The same function serves the live comparison and the vector mode. Both digests, `tests/vectors/cli-parser/darwin-oracle.json` (seed 7) and `tests/vectors/cli/darwin-oracle.json` (seed 11), must not change. Regenerating them would remove the evidence. A self-test changes one letter of a usage text and expects a failure. The content of the new lines is checked by the golden tests of `peer`, `push` and `pull`.

*Scenario mode* is `tests/differential.py` of `harness`. It gets the kinko binary and all other programs with `scripts/package_checks.py program NAME`. It reads `tests/scenarios/<work-package>/*.json`. Each work package writes its own files in the format below.

`by` in a step names a role, not a program. With `--reference-only` the runner makes only run 1, which checks the scenario itself before an Odin binary exists. Otherwise it executes the whole scenario four times, one after the other, with these programs in roles a and b:

| Run | a | b | Shows |
|---|---|---|---|
| 1 | Go | Go | Reference |
| 2 | Odin | Odin | Same behaviour alone |
| 3 | Go | Odin | Odin reads and continues what Go wrote |
| 4 | Odin | Go | Go reads and continues what Odin wrote |

- All four runs use the same absolute path. After a run its directory is renamed into the result area and recreated. Scope keys, keychain accounts and explosion tokens depend on the path, so they need no replacement.
- After every step the runner records exit code, stdout, stderr and the file tree: relative path, type, mode, link target and bytes. Runs 2 to 4 must equal run 1 at every step, except for [documented deviations](#documented-deviations).
- Encrypted content is compared by a last step in each role, such as `show --all-scopes --reveal`, `config show` or `sync status --json`.
- Scenarios with the keychain run one at a time. Steps have a time limit. An empty `stdin` is `/dev/null`.

#### Scenario format

`harness` implements all of it. Later packages only write files, so an unknown field is an error.

```json
{"name": "backup-with-stray-file", "platforms": ["darwin", "linux"], "secrets": ["old-pw"],
 "steps": [
  {"by": "a", "args": ["init", "--keychain-preflight=off"], "stdin": "old-pw\nold-pw\n", "exit": 0},
  {"write": {"data/notes.txt": "x\n"}},
  {"by": "a", "args": ["backup", "--current-stdin", "{root}/backups"], "stdin": "old-pw\n", "exit": 0,
   "save": {"archive": {"path": "backups/kinko-backup-*.zip"}},
   "archives": {"backups/{archive}": "old-pw"},
   "differs": [{"reason": "folder-archive V7",
                "stderr": "warning: this backup cannot be restored until these files are removed from the data directory: notes.txt\n"}]},
  {"by": "b", "at": "copy", "args": ["restore", "--current-stdin", "{root}/backups/{archive}"], "stdin": "old-pw\n", "exit": 11}]}
```

| Scenario field | Meaning |
|---|---|
| `name`, `steps` | Required |
| `platforms` | `darwin`, `linux`. Default: both |
| `keychain` | True if a step can reach the key store |
| `secrets` | Values that logs replace |
| `files` | Path below the root to text. Mode 0600. Made before the first step |
| `links` | Path below the root to the name of a program, for example `{"bin/stub-success": "fake_bws"}`. A symbolic link to the built program |
| `env` | Variables for each step, for example `{"KINKO_BWS_BIN": "{root}/bin/stub-success"}`. The names that `tests/oracle.py` refuses are errors |
| `masks` | File pattern below the root to a list of [masks](#masks), for files that are not kinko's |

A step does one of four things:

| Fields | Action |
|---|---|
| `by`, `args`, `exit` | Runs kinko in role `a` or `b`. `exit` is Go's exit code |
| `write` | Writes files: path below the root to text. Directories get mode 0700, files 0600 |
| `remove` | Removes the listed files or trees below the root, never through a link |
| `machine_id` | Replaces the member `machine_id` in `vault/meta.v1.json` by this text, 16 characters of `0-9a-f` |

A step that runs kinko can also have `stdin`, `env` (added to that of the scenario, for example to change from `stub-partial` to `stub-stateful` between an interrupted run and its repetition), `at`, `masks`, `save`, `archives` and `differs`. `at` is allowed with `machine_id` too.

- **Directories.** The root has `data`, `bootstrap.toml`, `work` (the working directory of every step) and `tmp`. With `"at": "copy"` a step uses `at/copy/data` and `at/copy/bootstrap.toml`, for example as the target of a restore. So `write` reaches the data directory with `data/...`.
- **Machine ID.** `init` picks a random one. Entry IDs, their order and all plan digests depend on it. Every scenario with `sync` therefore has a `machine_id` step right after `init`. These values are then equal in all runs and are compared as they are. Go's own tests set the member in the same way.
- **Placeholders.** `{root}`, `{hostname}` and `{NAME}` of a saved value are replaced in `args`, `stdin`, `env`, paths and texts. Every other brace stays as it is. `{hostname}` is `socket.gethostname()` of Python, the name that Go's `os.Hostname` and `storage` write into a lock file (confirmed on macOS). A saved value cannot be called `root` or `hostname`.
- **Saved values.** `save` maps a name to one source: `{"path": PATTERN}` must match exactly one file or directory below the root, and the value is its last name. `{"stdout": REGEX}` and `{"stderr": REGEX}` must match exactly once and have one group, which is the value. From then on the value is written as `<NAME>` wherever it occurs in output, paths and file texts, before anything is compared. This serves names that hold a time or random digits: `kinko-backup-20261227T085338Z.zip` and the directory `folders/<folder_id>`. A value with less than 8 characters is an error, because it could hide a difference elsewhere.

##### Masks

Files are compared as bytes after random and time fields were replaced in place. Key order, white space and escaping therefore still count. A mask checks the value before it replaces it.

| Mask | Value |
|---|---|
| `"time"` | Every RFC 3339 time in UTC in the text. It must lie between the start of the run and the end of the step. Becomes `<time>` |
| `"local-time"` | Every `YYYY-MM-DD HH:MM:SS ZONE`, as `unlock` and `status` print it. It must be a date |
| `{"find": REGEX, "as": KIND}` | The one group of the expression, at each match. `KIND` is `time`, `base64`, `hex` or `number`. Base64 and hex keep the decoded length: `<base64:32>`. An expression that never matches is an error |

`masks` of a step apply to stdout and stderr. For kinko's files the runner knows the fields: salts, wrapped keys, public key, nonces, ciphertexts, signatures, times, the process ID in a lock file, and the machine ID unless a step has set it. For a ciphertext the length still counts. A file whose bytes are still those of a `files` or `write` entry gets no masks and is compared as it is. A lock file written by a scenario with an old `created_at` is therefore not an error when a refused command leaves it in place. The configuration is the exception once a `sync` or `folder` step ran, because its plaintext then holds times with a variable fraction.

Fresh encrypted sparse-bundle members created by a successful `folder add` use the [folder comparison rules](design-odin-folder-archive.md#differential-scenarios). The harness validates the token header, compares file lengths across runs and checks the bytes for changes within each run.

##### Backup archives

`archives` of a step maps the path of an archive to its password. The runner reads it with `zipfile` of Python, which decrypts ZipCrypto and checks the CRC (confirmed with an archive of the oracle). For every entry in archive order it compares the name, the flags, method, versions and attributes, the plain and the encrypted size, and the decrypted content. An entry that is a file of kinko gets the masks of that file, also for its sizes. In `manifest.json` `created_at_utc` is masked. The DOS times are masked after the check that they lie in the run, with their two-second steps.

In the file tree the archive is then represented by this result, in this and all later steps. An archive `kinko-backup-*.zip` that no step names is an error, so none is skipped silently. A wrong password or a broken archive is a failure.

##### Documented deviations

`differs` states what Odin does instead of Go. It is a list of:

| Field | Meaning |
|---|---|
| `reason` | Required: design and number of the decision, for example `folder-archive V7`, `sync-plan D1` or `sync-run 5` |
| `runs` | The runs it holds for, from 2 to 4. Default: those in which Odin executes this step. A later step of Go can see the effect too, and then needs the list |
| `exit`, `stdout`, `stderr` | The complete expected value after masks and placeholders, in place of that of run 1 |
| `files` | Path to `"absent"`, `{"text": TEXT}`, `"other"` or `"same"`. `"other"` means there, but not equal to run 1. It says nothing about the content, so a later step must show it. An entry holds for the later steps of these runs too, until another one names the path. `"same"` ends it |

- Everything that is not named must still equal run 1.
- A named value that equals run 1 is an error, also with `--reference-only`. So a deviation that is gone or was never real is noticed.
- At the end the runner lists the reasons and how often each was used. A mask is never a substitute for `differs`.

A scenario whose reference run shows a defect of Go, such as D1 to D5 of the [sync-plan design](design-odin-sync-plan.md#go-defects-not-ported), describes every following step for the runs in which it differs. If the runs go too far apart, use two short scenarios.

#### Required scenarios

Each lists steps for both roles, so runs 3 and 4 cover both writer orders:

| Work package | Scenario |
|---|---|
| admin | `init` by a, `unlock` by a, `status` and `get` by b with a's token; the reverse; `lock` by b, `status` by a; expiry; permanent unlock |
| admin | `password change` by b on a's vault, old token rejected by both, `unlock` by a with the new password |
| admin | `config set` alternating; legacy metadata migrated by one and opened by the other; `explosion` by b |
| secrets-shell | `set`, `copy`, `move`, `delete`, `import` alternating; `export` and `show` by the other |
| archive, folder | `backup` by a, `restore` by b, then use of the restored vault by both; folder records without mounting |
| sync-run | Push by a, pull and `status` by b; interrupted by a, resumed by b; reset and reconcile, all on the fake `bws` |
| bws | The doctor cases on the fake `bws` |
| harness | [Stale lock](#stale-lock); one `backup` with its archive; every field of the format at least once, except `links` |

No scenario of `harness` uses `links`, because `harness` has no Odin program to link to. Its self-test covers the field with a small fake program, and `bws` and `sync-run` use it with `fake_bws`.

##### Stale lock

`init` by a, a `write` step for `data/vault/.mutation.lock`, then `backup` by b. The scenario needs no keychain. Its text is Go's format:

```json
{"write": {"data/vault/.mutation.lock":
  "{\n  \"pid\": 2147483647,\n  \"hostname\": \"{hostname}\",\n  \"created_at\": \"2026-01-02T03:04:05Z\"\n}\n"}}
```

- The process ID 2147483647 is above the maximum of macOS and Linux and still fits `i32`, so it is always dead.
- The backup ends with 0 and leaves neither the lock nor `.mutation.lock.takeover`.
- The counterpart has `{hostname}x` as the host. The backup ends with 12 and the lock file stays as it was. Without it a runner with a wrong host name, or a program that takes over every lock, would not be noticed.

Both were confirmed by hand with the oracle.

The self-test `tests/test_differential.py` runs small fake programs in place of kinko. It has a failing case for each comparison (output, exit code, mode, link, byte, archive entry, archive order, time outside the run) and for each rule of `differs`, `save` and `masks`.

#### Keychain cleanup

The account name follows from the directory and the public key in `vault/meta.v1.json`, see the [session-admin design](design-odin-session-admin.md#key-stores). After every step, also a failed one, the runner computes it for `data` and each directory below `at`, and appends each new account to `accounts.txt` in the temporary root. In a `finally` block, also reached from SIGINT and SIGTERM, it deletes each listed item with `/usr/bin/security delete-generic-password -s kinko-session-wrap -a ACCOUNT` and the real `HOME`. `could not be found` counts as deleted. Any other failure makes the run fail and keeps the root. After a crash, `--recover ROOT` repeats the cleanup from the file. The runner deletes nothing that is not in that list. On Linux, keychain scenarios need the private services named in the session-admin design and are otherwise reported as not run.

`accounts.txt` is not part of the compared tree.

### Formal checks

The registration of `peer` and the new flags is static data. It changes no parse rule, so this iteration adds no invariant, theorem or adapter here. The kernel, its proofs and the model below stay as they are and run again. The protocol and the engine have their own models in [sync-iroh](design-odin-sync-iroh.md) and [sync-run](design-odin-sync-run.md).

**Kernel** (`src/cli/kernel`, declared as `package cli_kernel`), extracted with `raven-ir`:

```odin
digit_fits :: proc(n, digit, base, limit: u64) -> bool // base > 0 && digit <= limit && n <= (limit-digit)/base
push_digit :: proc(n, digit, base: u64) -> u64
classify   :: proc(open, dash, second_dash: bool, length: i64) -> u8 // operand 0, terminator 1, long 2, short 3
stays_open :: proc(open: bool, class: u8, stop_at_operand: bool) -> bool
```

| Lean theorem (`proofs/CliProofs.lean`) | Statement |
|---|---|
| `digit_fits_exact` | For all inputs the procedure does not fault, and it returns true exactly when `base > 0` and `n*base+digit <= limit` over the naturals |
| `push_exact` | After a fitting digit the result is exact and within the limit, so there is no wraparound |
| `closed_scan` | Once options are closed, every later word is an operand |
| `child_words_untouched` | With stop-at-operand, everything after the first operand or terminator is an operand |

The guard `base > 0` comes first because Odin traps on a division by zero. `raven-ir` models that as a fault (`Div_Nonzero`), so the theorem covers it.

Mutants that must fail: an operand that does not close options; the bound off by one; `digit_fits` without the guard.

**Model** (`specs/cli_dispatch.qnt`): one state is a scan (node, pending value, bad, help, closed, force, reveal, path, env, words) over up to six tokens from `get exec sync push w --force --path --path=p --reveal --env --bad --help --`. A step appends one token. The outcome is run, help or error.

| Invariant | Meaning |
|---|---|
| `quiet` | Help and errors carry no command payload and no force |
| `verbatim` | `exec` child words are exactly the end of argv |
| `noChildForce` | `exec` has force only from a `--force` before the child words |

Mutants: `exec` that keeps parsing options after its first operand; force that leaks into a non-run outcome. `replay/cli_dispatch` replays traces against the real `cli.parse`, one comparison per prefix.

Not covered by the model: help and unknown options at group level, dash words while a value is pending at group level, the find walk, value conversion and completion. The differential runner covers these. Lean covers the kernel, not the string code around it.

### Benchmarks

`scripts/bench.py` of `harness` compares a kinko built with `-o:speed` with `~/.builds/kinko-oracle/kinko-go.bin`. It reads `tests/bench/<work-package>.json`, a list of cases. As for scenarios, `harness` implements the whole format and an unknown field is an error.

```json
[{"name": "show-10000", "keychain": true, "secrets": ["pw"], "warmup": 10, "runs": 50,
  "files": {"work/in.env": [{"count": 10000, "as": "i", "parts": ["KEY_{i}='value {i}'\n"]}]},
  "setup": [{"args": ["init"], "stdin": "pw\npw\n", "exit": 0},
            {"args": ["unlock"], "stdin": "pw\n", "exit": 0},
            {"args": ["import", "--yes", "--file", "{root}/work/in.env"], "exit": 0}],
  "run": {"args": ["show"], "exit": 0}},
 {"name": "planner", "program": "bench_sync_plan", "go_ns": {"plan-1000": 20000000}}]
```

| Field | Meaning |
|---|---|
| `keychain`, `platforms`, `secrets`, `files`, `links`, `env` | As in a scenario. A text in `files` may be a list of parts. A part is a text, or `count`, `as` and `parts`: the parts repeated with `{NAME}` counting from 0. Parts can be nested |
| `setup` | Steps of a scenario without `by`. Each program makes its own root with them |
| `run` | The measured step |
| `reset` | Paths below the root that are saved after `setup` and put back before each run, outside the measured time |
| `lines` | Text files below the root. The report shows how many lines one run adds, for example the calls in `bin/calls.log` of the fake `bws` |
| `warmup`, `runs` | Default 1 and 20 |
| `timeout` | Positive integer seconds per setup command and measured command. The default is 60 seconds. Scenario timeouts stay at 60 seconds |
| `program`, `labels`, `no_reference` | As the next row, for work [without a Go value](design-odin-verification.md#cases-without-a-go-value) |
| `program`, `go_ns` | Instead of `setup` and `run`: a program of a check file for work inside one process. It prints `CASE<TAB>NANOSECONDS` per line. `go_ns` holds the times that the design recorded for Go |
| `members`, `compare`, `peak_limit`, `limit`, setup steps `program` and `move` | Paired groups and verdicts, see the [case format](design-odin-folder-archive.md#case-format) of folder-archive |
| `startup` | With value `fake_bws`, measures the release fixture's `--version` in a private directory and checks its response. Reports wall-clock startup independently of Go, including in reference-only mode |

The binaries alternate. The report has median, 95th percentile, minimum, peak memory, the size of both binaries, and the ratio to Go. A slower case is marked, but only errors change the exit code, unless `--require-limits` is given. The [options](design-odin-folder-archive.md#report-and-samples) for repetitions and samples are in folder-archive. `--reference-only` measures only Go, so a case can be tested before kinko exists. `--quick` runs each case once.

The cases of this area are `version` and `get --help`, 60 runs after 5 discarded ones. Goal: the median of each command is not above Go's. Run them before and after `registration`; the extra commands must not change that. The helper has its own cases in sync-iroh. The delivery check reports the sizes of both programs and of each archive. There is no size limit; the trial gave 3.6 to 5.2 MB for the helper and about 2 to 2.5 MB more per archive.

Iteration 4 adds one item. The rows above keep their evidence.

| Item | Evidence required | By |
|---|---|---|
| Reproducible archives (A13, D08, D09) | [Two source roots](#two-source-roots): six equal pairs of archives, equal manifests, sidecars and formulas, and all checks in each root | Work package for Darwin arm64, integration for all three targets |

D06 needs the user's push and nothing new here. The hosted archive jobs run `--check-release` and `--check-homebrew`, so they get the check for private paths without a change of the workflow.

### Confirmed by probes

Of iteration 4, on 2026-12-30 at a load of 3 to 12, with the sources of `44f2ab2`. All copies and programs were deleted.

| Question | Result |
|---|---|
| Does the map make kinko independent of its directory? | Yes. `src` for Darwin arm64 from two roots, one with a space in its path: equal bytes. 185 places name `/kinko/`, 97 `/odin/`, none a private path |
| Does the whole release procedure work in a second root? | Yes. `build-release.sh darwin_arm64` with a draft of the flags in two complete copies, each with its own Raven output, crate cache and helper build: equal archives and equal `SHA256SUMS`, 104 s each side by side. The unchanged `inspect_archive` passed for both, including `version` and `hello` |
| Linux | `tests/errno_vectors` for amd64 and arm64 from two roots: equal static programs without private paths. `src` for Linux was not built with the map |
| Another toolchain directory | A copy of the toolchain in a directory with a space gave the same fixture. Without the flags the bytes differ |
| Rules of the map | It compares whole directory names, and the last match wins. A root reached by a link keeps the link's spelling, so a map of the physical path misses it. After changing into a linked directory a relative package has the physical path. With `=` in the old path the map is ignored without a message |
| Diagnostics | A failed bounds check prints `/kinko/p/main.odin(7:16) Bounds check failed: ...`. Compiler errors print the real path |
| Draft of the check | No finding in both real Darwin programs. Each of nine planted paths was found in each program. kinko contains `/tmp`, `/home`, `/root`, `/var` and `/opt` as bare names. The earlier Linux programs contain nothing else that the expression would refuse wrongly |
| Cost of the native test | 1.4 s for one build of the fixture |

Of iteration 3, on 2026-12-30 at a load of 37 to 52, on `ae1971b` with changes in documents only. Drafts and private copies were deleted. The rehearsal logs are in `.raven/tmp/design-cli-delivery.Sen32G`.

| Question | Result |
|---|---|
| Isolation and failure control | Reading the oracle in the sandbox failed with `Operation not permitted`. `tests/test_oracle.py`: 0 live, 1 denied in default mode with two errors, 0 denied in vector mode with two skips |
| Vector mode without the oracle | **Partial rehearsal.** The registered scripts of the 14 packages `harness`, `process`, `session`, `shell-codec`, `vault`, `bws`, `cli-parser`, `archive`, `cli`, `secrets-shell`, `delivery`, `admin`, `peer-cli` and `folder`, and the scenario script of `sync-run`: exit 0 each, with one heavy command at a time |
| Omissions | 96 lines, 51 labels and 25 four-role lines, the same labels and counts as in the full rehearsal I168. The two expressions read these logs: they refuse the four-role line and the two counts of the parser label. With both changes they find 77 labels, none with a quote. A draft of `scenarios` gives 25 role entries with 4 each, the same for all shards as for the whole directory, none for a skipped scenario and none with exit 1 for a broken file |
| Path of the denied oracle | `resolve(strict=True)` on the configured path names the physical directory, whether the profile denies both spellings or only the physical one |
| Sandbox in a sandbox | With the profile of the rehearsal outside and another inside, `sandbox-exec` ends with 71 and `sandbox_apply: Operation not permitted`. With the same profile twice it starts, so a try with one profile proves nothing |
| Draft of the self-test | Seven cases for steps 1 to 4, each with and without `KINKO_CI_ORACLE_MODE=vectors` of the caller, and one scenario file: exit 0, both alone and inside the sandbox that denies the real oracle, and no omission line in the output. Without the capture `scenarios` leaves two such lines and an `[effective]` record there |
| `TMPDIR` in `DIR/tmp` | `tests/build_paths.py`, which binds a Unix socket, passes its 43 tests with it |
| Draft of `documentation.py` | It reports all four passages of the audit, `design-odin-session-admin.md:765` and `design-odin-sync-run.md:18`. With the corrections it reports nothing, also not for this document, whose table of rules it reports if code spans are kept. 13 bad and 15 good examples are decided correctly. With evidence IDs `[PI][0-9]+` it would report P0 to P4 in `notes.md`. Each of the twelve expressions and the removal of code spans is needed: without it at least one example is decided wrongly. The whole tree takes less than 1 s |
| Draft of `read_facts` | With the plan of 2026-12-30 it finds A3, A4 and A8 to A11 open and the other five done. After ticking only the boxes of iteration 3 all eleven are done, although the log of the audit and the entries of iteration 2 keep empty boxes. An empty box below the heading of A1 opens it. It reads both delimiters, refuses the two other spellings, and finds 179 evidence IDs in the register |
| Split of the wiring test | Both tests pass with memory tracking. Expecting exit 0 for the damaged files makes the new one fail. CPU time of the test program in three alternating runs: 8.9 to 9.6 s before, 6.9 to 7.2 s after |

Not run in this step: the full suite in vector mode, Odin tests, models, proofs and replays, new archives, benchmarks and anything hosted. `tests/rehearse_ci.py` does not exist yet; its steps were run by hand.

Of iterations 1 and 2: small programs outside the repository, Odin `dev-2026-12`, macOS arm64. They were deleted afterwards.

Of iteration 2, on 2026-12-29 at a load of 30 to 37. The helper was a stand-in: iroh 1.7.0, tokio and zeroize as in the iroh design, with the `hello` frame and an endpoint on loopback. The real crate did not exist then.

| Question | Result |
|---|---|
| Registration | A copy of `src/cli` with `peer`, the three flags and both provider names compiles. Help and completion print the lines given above |
| Extension rule | With the exact lines of the table: both recorded digests are reached unchanged, 2897 and 2888 compared cases, 215 and 224 that need a handler, 23 s each. A rule by prefix that ignored the command failed at four completions of `--timeout` |
| Four release targets from macOS | All built with the flags above in 85 to 151 s. Sizes 3,603,480 (darwin arm64), 4,190,824 (darwin amd64), 5,246,536 (linux amd64) and 4,431,744 bytes (linux arm64) |
| Linkage | Darwin, both: the three allowed libraries, `minos 13.0`. arm64 has a valid ad-hoc signature, amd64 none. `file` says `static-pie linked, stripped` for linux amd64 and `statically linked, stripped` for linux arm64 |
| Paths of this machine | None in the four programs |
| Equal bytes | darwin arm64 and linux amd64 built again with another toolchain copy, cache, crate copy and a path with a space, and once more with the new environment and `/` as directory: identical each time. The other two targets were built once |
| `RUSTC_WORKSPACE_WRAPPER` set to an empty text | Another program of the same size. The metadata hash of the crate changes, confirmed with a crate without dependencies. An empty `RUSTC_WRAPPER` changes nothing |
| Native run | darwin arm64 prints exactly the seven bytes of `hello` with an empty environment and closed stdin, and binds an endpoint on loopback |
| Dev build without network | In `sandbox-exec` with the network denied: exit 0 after 28 s, 47 MB. `curl` failed in the same sandbox |
| Fetch | 357 locked packages, 10 s. `cargo fetch --locked --offline` with the four targets: 0 with a full cache, 101 with an empty one, and 101 without `--target` even with a full cache |
| zig outside `PATH` | A copy of zig in a directory with a space, an apostrophe and a non-ASCII letter, called through a link: `zig env` prints the real path, unescaped, and `LIB_DIR/libc/musl/COPYRIGHT` exists. The two wrappers above built an object and a library for both Linux architectures with `PATH=/usr/bin:/bin`. In that environment a plain `zig` gives 127 and the mise shim 1. With `ZIG_LIB_DIR` set to a wrong path `zig env` fails |
| `--target` for the host | A crate with a build script on macOS: without `--target` the build script gets the flags of `CARGO_ENCODED_RUSTFLAGS`, with `--target aarch64-apple-darwin` only the program and its tests do |
| Crates that only the host needs | With a small registry on loopback: `cargo fetch --target x86_64-unknown-linux-musl` leaves out a build dependency for the host, and the offline build ends with 101. With the host as a further `--target` it is fetched |
| Names in `tests/cli_parse` | A copy with the public `provider_names` and a second row for `push` and `pull` compiles. Help shows `(bws\|iroh; default: ...)` for these two and only `bws` for `prune`, `status` and `doctor` |
| Licences | 226 to 240 crates per target, 248 in the union, all with allowed expressions. 193 different texts, 582 KB. 13 crates have no text. `COPYRIGHT-library.html` has 1.5 MB, 42 KB compressed |

Not run by these probes of iteration 2: the build script itself, `[tools.rust]` in `mise.toml` and `RUSTUP_AUTO_INSTALL` (check both against the documentation of mise and rustup before use), any helper on Linux or Darwin amd64, a build on a Linux host at all, hosted CI, the installation with Homebrew, the behaviour of a downloaded archive under Gatekeeper, and the real `peer` handlers.

Of the earlier iterations:

| Question | Result |
|---|---|
| Can slap carry this command line? | Prototype of the layer with seven commands against the oracle: 1617 random command lines compared, 0 differences; 183 valid ones not run on the oracle. A changed message gave 923 differences |
| Is the find walk needed? | Yes. 873 command lines around `--` and `sync push`: 105 differences without the visited rule. With it, 4 differ only because the prototype has no handler; both sides had chosen `sync push` |
| Positional by name, required, `indistinct` duration and CSV item, default true overridden by false | Work in slap and `core:flags` |
| `=` prefix and `restore_text` | 20000 random lists through slap, with empty, NUL, `=`, `-`, comma and invalid UTF-8 values in `string`, defaulted positional, `[dynamic]string`, `[dynamic]Csv_Item` and `overflow`: 0 differences. `slap.check` is empty |
| `abs_path` on macOS | 60000 cases against Go's `filepath.Abs`, a third of them below a symlinked `$PWD`: 0 differences |
| `os.get_absolute_path` on macOS | `Not_Exist` for a missing path, `/tmp` becomes `/private/tmp` |
| Removed working directory on macOS | Oracle runs and shows the path. `getcwd` fails with ENOENT, `getattrlist` returns the path |
| Completion steps | A model of the nine steps against the oracle over all 56 nodes: 6000 random word lists, exit code, stdout and stderr equal in all, 2466 of them with an error line. With nested groups counted as visited, 3 of 1500 differ |
| `fault.Error` rules | Tests with literal and dynamic parts, an arena that is destroyed, and each allocation failing: no leak and no bad free |
| Flag errors, provider checks, completion rows, `copy --help`, `unlock --help` | Taken from oracle output |
| `vet` flags | slap passes all of them. A file with spaces and semicolons fails. The scaffold's sample `src/main.odin` fails `-vet-tabs` and is replaced |
| musl errno texts | Zig 0.17.0's musl source compared with Go 1.27.3: 32 of 92 differ. A static program linked for both architectures contains `Symbolic link loop`. Not run |
| Non-blocking standard streams on macOS | Go reads late data and writes 300000 bytes to a slow reader. The `EAGAIN` rule gives the same. Without it the program stops at the first read |
| End of a test stream | `strings.Reader` gives `(2, None)`, then `(0, EOF)`. An empty `io.Stream` gives `Unsupported` |
| T48:49 on the oracle | `sync status --online` and `sync status --online --provider=other`, without a vault: both 11 with `Online status requires --provider=bws.` |
| `using` fields | Rejected by `slap.check`. A separate struct with its own argv list works, as for the global flags |
| Help bytes | `get`, `exec`, `unlock`, `export` equal to Go |
| `-define:KINKO_VERSION=0.1.11` | Is a string without quotes. Quotes would become part of the value |
| SIGPIPE | Go is killed by the signal, also if it was ignored on entry. The `app.write` rules give the same for descriptors 1 and 2 and errno 32 for descriptor 9. A write through `os.to_stream` returns `Unknown` |
| `os.new_file` on macOS | Panics with `invalid file` for a pipe, because it asks for the path of the descriptor |
| Reading an encrypted backup in the runner | An archive of the oracle with seven entries: `zipfile` of Python decrypts each one with the password, in archive order, and gives flags, versions, both sizes and DOS times |
| Archives | Two runs with other file times, modes and umask give equal `.tar.gz` and `.zip`. bsdtar 3.5.3 extracts them and rejects `--mtime` |
| Targets | darwin amd64 and arm64 link. Linux amd64 and arm64 link through zig. The cross-built binaries were not run |
| `-minimum-os-version:13.0` | Sets `minos 13.0` |
| Kernel proofs | All four theorems hold with standard axioms only. Two mutants fail. `digit_fits` with the guard was extracted again with `raven-ir` and proved for all inputs; without the guard the same proof fails at base 0 |
| Model | Invariants hold in 100000 random samples of six steps. Both mutants fail. 2777 replayed prefixes, 0 differences. This was the draft. Today `tests/checks/cli-parser.json` registers `cli_dispatch` with the invariant `safe`, and the check runner verifies it over the whole state space with Veil |
| Startup, `version` | Median 3.55 ms Go, 2.28 ms prototype at `-o:none` |

Not probed: `BASH_COMP_DEBUG_FILE` and execution on Linux.

### Decisions and deviations

| Topic | Decision |
|---|---|
| Windows amd64 and arm64 | The user dropped both targets on 2026-12-28. Release staging and CI support Darwin arm64 and Linux on amd64 and arm64. The first Odin release notes state the change. The code goes with [platform-cleanup](design-odin-platform-cleanup.md), and its rules are gone from this document. See the [closed decision](../user-qa/pending-windows-arm64.md). |
| Help layout | Kept byte identical, except for the `--provider` usage, although the constraints allow a change; it makes the comparison simple |
| slap messages | Never shown. Go's texts are kept |
| Sync without `--provider` | Extension by user decision: `sync.provider`, then the only configured provider, else an error with the choices. Go always fails with `... requires --provider=bws.` The check now follows preflight and authentication, so a locked vault or a wrong password is reported first. This also holds for `sync status --online`, and it changes one case each in T48:49 and T55:161, see [Sync providers](#sync-providers). `--provider=bws` behaves as in Go |
| `--provider` usage text | Changed for five leaves, see [Sync providers](#sync-providers) |
| `peer`, `--to`, `--from`, `--timeout` | Extensions without a Go counterpart. The command gate names them exactly instead of getting new recorded digests |
| Unknown provider for `push` and `pull` | The text names both providers, as in deviation 20 of sync-run |
| Archive members | Go's archives held one program. Now each holds the helper and two licence files as well. The name of the archive and of the kinko program stay, so existing download links and scripts that take only that file still work |
| Helper in every archive | Not a separate download. A second file of another version could not work, and an extra download step would need a trust decision by the user |
| Zig as C compiler and `rust-lld` as linker for Linux | Both are pinned already. No other cross toolchain is needed |
| Licence files are generated, not checked in | They follow `Cargo.lock`. A copy in the repository would have about 2 MB and could be outdated |
| Completing `__complete` itself | `kinko __complete __complete -` lists the flags in another order than Go. Nobody types it, and it needs an extra node |
| `test-coverage`, `tidy`, `fmt` | Removed, see tasks |
| Source paths in release programs | `/kinko` and `/odin` instead of Go's module paths. A failed assertion still names file and line |
| Homebrew output | `.raven/homebrew` instead of `dist/homebrew`, for build and render, because `dist/` stays untouched |
| Working directory | Go's `$PWD` rule is kept, because path scopes depend on it |

### Documentation (D10)

#### Active documents

Done for Go, and still the rule:

| File | Change |
|---|---|
| `README.md` | Install, build, test and version sections; replace "Go TLS security baseline" with bws's statement |
| `design-docs/specs/command.md` | Source of truth is `src/cli/commands.odin`; exit codes; `--provider` and `sync.provider`. The `exec` example `-- go test ./...` becomes `-- ./run-tests.sh` |
| `design-docs/specs/architecture.md`, `notes.md`, `design-bws-sync.md` | Go package names and commands |
| `AGENTS.md`, `CLAUDE.md`, `impl-plans/README.md` | Active Go instructions |
| `.agents/skills/release-workflow`, `.agents/skills/impl-plan`, `.agents/agents/*`, `packaging/homebrew/README.md` | Odin build and release commands, new output directories |

#### Several providers

`delivery` edits `README.md`, `command.md` and `packaging/homebrew/README.md`; the serial contract edits `architecture.md`. The user must be able to learn these facts without reading a design:

| Topic | Statement |
|---|---|
| Which provider is used | `--provider`, then `sync.provider`, then the only configured one, which is named on stderr. Otherwise an error lists the choices. kinko never prefers one silently |
| Recommendation | `iroh` for moving secrets between your own devices: no account, no copy on a server, end-to-end encryption. `bws` if devices are not online together, if you need a stored copy or deletions, or if a team already uses it. This is advice in the text, never a default in the program |
| Effect on users of BWS | After `kinko peer id`, `sync push` and `sync pull` need `--provider`, or once `kinko config set sync.provider bws` |
| Online | Both devices must be online, with both commands running, until the send ends. A ticket is valid for one send |
| Limits of `iroh` | Only `push` and `pull`. No status, baseline, resume, retry or deletion. It is not a backup. A value that differs on both sides is a conflict, as in a first `pull` |
| Relay | By default a public relay of iroh may help to connect. It sees device IDs, network addresses, time and amount, but no content. `kinko config set sync.iroh.relay` takes `none`, `default` or an `https://` address. With `none` a send may fail between different networks |
| Ticket | Not a secret, because only the allowed device can use it. It shows the device ID and addresses, so do not post it publicly |
| Restored vaults | A backup contains the device identity and the list of allowed devices. A restore can bring back a revoked device, and a second machine gets the same identity. `kinko config set sync.iroh.v1 ""` discards it |
| Network statement | `README.md` says that kinko opens no network connections. It becomes: `kinko itself opens no network connections. For sync it starts bws or its helper kinko-iroh, which do.` The rest about `bws` stays |
| Installation | From a release archive copy `kinko_...` and `kinko-iroh` into the same directory. The second file is needed only for `--provider=iroh` |

`command.md` also gets the group `peer`, the three flags, `KINKO_BWS_*` as variables of `bws` only, and code 16 for the helper. The [iroh design](design-odin-sync-iroh.md) wins for wording about its behaviour.

#### `notes.md` (A6)

[Platform verification in the release notes](notes.md#odin-platform-verification)
records the independent release and Homebrew builds. The final `--compare`
covered both executables for all three targets. Packing the same inputs again
reproduced each archive format byte for byte. The Darwin arm64 archives also
passed packaged transfers. Linux verification covers compilation and artifacts
under the 2026-12-29 decision.

#### Review of cleanup and model instructions (A7)

Read against the code and the check files on 2026-12-29. The serial contract step made all corrections of the two tables on the same day. The line numbers are those before them.

**Folder cleanup.** [The command reference](command.md), [architecture](architecture.md)
and [folder vault design](design-folder-vault.md) describe the behavior checked by
the [folder regressions](design-odin-folder-archive.md#regression-evidence).
After a failed registration save, kinko leaves the added `.gitignore` line and
names the file for manual cleanup (V12). After detach or a failed attach, it
removes a mountpoint only if this invocation created it, it is empty, and its
recorded identity can still be verified (V19). Failed detach preserves the mount
and mountpoint.

**Model commands.** No check file names the backend TLC. The runner checks each `safe` with Veil, and witnesses and mutants with the Rust simulator. Use `python -B scripts/package_checks.py run PACKAGE --only quint`.

| Place | Correction |
|---|---|
| `design-odin-bws.md:810` | The command becomes `... run bws --only quint` |
| `design-odin-sync-plan.md:802` | The command becomes `... run sync-plan --only quint` |
| `design-odin-session-admin.md:819` | Remove the last sentence, about port 8822 and `raven-quint verify`. The results before it stay, see the last row |
| `design-odin-session-admin.md:821` | The registered check is `session_ok` with the step `short_step`, run with `... run admin --only quint`. Remove "for TLC only" |
| `design-odin-vault.md:606` | Remove the note about port 8822. The runner separates the runs |
| `design-odin-bws.md:732`, `design-odin-sync-plan.md:878`, `design-odin-session-admin.md:819`, `design-odin-vault.md:599` | Results of drafts with TLC. Keep them, and add "with TLC, which the project no longer uses", as `design-odin-sync-run.md:1288` does |

The optional `backend: tlc` with a reason in the [contract](design-odin-migration.md#checks) is a feature of the runner and stays.

**Guard.** `tests/repository_policy.py` gets the expression `raven-quint verify|--backend[ =](tlc|apalache)` for the active documents and all of `design-docs/specs/design-odin-*.md`, except this document, which quotes the expression. Cases: a line with each command is bad; `TLC, which the project no longer uses`, `backend: tlc` and `--backend veil` are good.

#### Guard against Go instructions

Dated review documents and completed plans stay as history. `tests/repository_policy.py` rejects `go build`, `go test`, `go run`, `go install` and `cmd/kinko` in the active files listed above. There are no exceptions: the one legitimate use, an example of a user command, is changed as above.

#### Status statements (A11)

The audit found four statements that no longer fit the evidence, and nothing noticed them. `tests/documentation.py` compares such statements with their sources. `tests/repository_policy.py` calls `documentation.findings(root)` in `findings` and the examples in `self_test`, so lint, `foundation` and `acceptance` run it without a new registration.

```python
class Facts(NamedTuple):      # all fields have an empty default
    open: frozenset           # open findings of the plan, matrix rows P and I
    done: frozenset           # closed findings of the plan, matrix rows V and D
    linux: frozenset          # mise tasks of the job `linux`
    keychain: bool
    evidence: frozenset       # I-numbers of the evidence register

def plan_findings(text): ...  # {ID: closed}
def read_facts(root) -> Facts: ...
def claims(text, facts): ...  # yields (line, problem)
def findings(root): ...       # yields "path:line: problem"
```

**Findings of the plan.** The plan names a finding in two forms, and the same finding in several places:

| Form | Boxes of the entry |
|---|---|
| Item: `- [ ] **A3 ·` or `- [x] **A3 ·`, as in iteration 3, or with a comma, `- [ ] **A3,`, as in the dated audit | Its own and the indented ones below it |
| Heading: a line that starts with `**A1 ·` or `**A1,`, as in iteration 2 | All below it |

The ID is `A` and a number from 1 to 99. After it comes ` ·` or `,`. An item or line that starts with `**A` and a digit but has another form, such as `**A3:` or `**A3 and A4**`, is a `ValueError`, so a new spelling cannot hide a finding.

An entry ends at the next Markdown heading, the next line that starts with `**`, and the next item whose text starts with `**`. An item also ends at the next box that is not indented. So the boxes of `**Shared sync behavior` do not belong to A1, and that of `**X16 timing.**` not to A3.

An entry belongs to iteration N below `## Iteration N scope`, up to the next heading of the second level. Everywhere else, also in the dated audits of `## Progress log`, it has N = 0. For each ID only the entries with the highest N count. The finding is closed if all their boxes are checked, otherwise it is open. An entry without a box is a `ValueError`. This has three effects:

- A finding of iteration 3 closes with its box there. The audit log and the remaining box of iteration 2 stay as they were written.
- A finding that a new audit has only written to the log is open until an iteration takes it up.
- A finding that a later iteration opens again is open, whatever the earlier one says.

**Other facts.** The Linux tasks are the `run: mise run TASK` lines of that job in `verify.yml`. `keychain` is true if the gate is registered in `tests/checks/cli.json` and a scenario with `"keychain": true` has an `unlock` by one role and a later `get` by the other. `evidence` has the IDs `I[1-9][0-9]*` of the first column below `## Evidence register`, `I1` to `I179` at the time of the draft. The planning entries `P1` to `P14` in the same column are left out. If plan, matrix, job or register gives nothing, `ValueError` ends the check. An unreadable source must not look like a clean result.

**Text.** Checked are `README.md`, `packaging/homebrew/README.md`, `architecture.md`, `command.md`, `notes.md` and all `design-odin-*.md`. The unit is a sentence: wrapped lines are joined, a list item, heading or table row starts a new block, link targets are removed. A sentence ends at `.`, `!` or `?` before white space, but not inside a code span. Fenced blocks are skipped. Then every inline code span is replaced by an empty one, for all rules except that the Linux job rule reads the task names from the original sentence. So a document can quote an old statement in a fenced block or in a code span, and the table below does not report itself. Plans, the matrix and dated reviews are history and are not checked.

| Rule | A sentence is wrong if |
|---|---|
| Closed | A closing verb, at most five lower-case words other than `and`, then a list of IDs; or a list of IDs, then `is` or `are` and `closed`, `complete`, `completed` or `resolved`. One of the IDs is open. Skipped with `not`, `cannot`, `before`, `after`, `until`, `when`, `once`, `if`, `must` or `will` |
| Open | A list of IDs, then `stay`, `stays`, `remain`, `remains`, `is` or `are` and `open`. One of the IDs is done. Skipped with `if` |
| Linux run | A waiting word, `Linux` and one of `native`, `runtime`, `run`, `runs`, `execution`, `store`. Skipped with `close`, `closed`, `excluded` or `dropped` |
| Keychain | A waiting word and `keychain` or `cross-binary`, without `Linux`, and `keychain` is true |
| Linux job | `Linux job` and a code span with a mise task that the job does not run. A task is a span `mise run TASK` or a name with a colon such as `test:parity` |
| Hosted | `hosted` with `run`, `runs`, `job`, `jobs` or `CI`, later `passed`, `succeeded` or `verified`, and D06 among the open rows. Skipped with `local`, `rehears...`, `not` or `no` |
| Evidence | It has an evidence ID, a whole word `I[1-9][0-9]*` with a capital `I`, that is not in `evidence` |

Words match as whole words and without regard to case, except `Linux`, `Linux job`, the IDs and the five lower-case words. Only the listed forms count, so each inflected form is written out. Closing verbs are `close`, `closes`, `closed`, `resolve`, `resolves`, `resolved`, `complete`, `completes` and `completed`. A list of IDs is joined by commas, `and`, `to`, `through` or a dash, and a range names all its members. An ID is `A` with one or two digits or one of `C`, `D`, `E`, `F`, `G`, `T`, `X` with two. Waiting words are `still need`, `still needs`, `await`, `awaits`, `awaiting`, `until`, `unverified`, `pending`, `recorded under`, `remain open` and `remains open`.

Evidence IDs are the I-numbers only. `P` with a number is no evidence ID in the checked documents: `notes.md:193-201` and `command.md:1233` call the priorities of the repairs of July 2026 `P0` to `P4`. No checked document cites a planning entry.

**Examples** are files `tests/policy_cases/status/bad_*.txt` and `good_*.txt`. The first line is a JSON object with the `Facts` of the case, the rest is the document. The bad ones begin with the statements of the audit, in their old wording:

```text
closes the audit findings A1 to A7.                                       A3 and A4 open
The Linux Secret Service adapter still needs native runtime verification.
Native Linux runs are recorded under D03.
Live Odin keychain operations and cross-binary session reuse await the command scenarios.
| Cargo, also in the Linux job, which runs `test:parity` |                Linux job runs vet
A3 and A4 are closed.                                                     A3 and A4 open
D02, D03 and E09 stay open in the matrix until their native run.          all done
Until that runs on Linux, the store is unverified.
Unverified so far: execution on Linux.
The first hosted run passed.                                              D06 open
Passed (I999).                                                            I999 unknown
A1 and A2 remain open.                                                    A1 and A2 done
The first `mise run test` on a hosted run passed.                         D06 open
```

The good ones are the first, fourth, fifth and tenth statement with facts that make them true, the corrected wordings, and:

```text
completes D03 and rehearses D06 locally.
D06 closes after the first hosted run.
Local checks cannot close D06.
A3 and A4 remain open.
The decision closed the Linux run that was pending.
The local rehearsal of the hosted run passed.
If the measurement misses the target, A3 stays open.                      A3 done
The old text `closes the audit findings A1 to A7` was wrong.              A3 and A4 open
| Hosted | `hosted` with `run`, `job` or `CI`, later `passed` |           D06 open
```

Two more good examples have several lines. One is the sixth bad statement inside a fenced block. The other is the sentence of `notes.md:193` with priorities, and its register has `I1` and `I166` only:

```text
Completed remediation now covers P0 module/fish/backup CLI
contracts, P1 folder-vault backup, and P2 crypto hardening.
```

For each listed form of a verb or waiting word a test builds one short sentence and requires a finding, for example `X23 stays open.` with X23 done. A test turns off one rule, skip list or the removal of code spans at a time and requires that an example then fails. Tests of `read_facts` use a small tree: the job `linux` gets `test:parity` and the fifth statement becomes good; the job is renamed and `ValueError` follows; the only keychain scenario loses its field and the fourth statement becomes good. Tests of `plan_findings` use short plans:

| Plan | Result |
|---|---|
| `**A1 ·` in iteration 2 with only checked boxes | Closed, and `A1 and A2 remain open` is reported |
| The same with one empty box | Open |
| `- [x] **A3 ·` in iteration 3, an empty box for A3 below its heading in iteration 2 and another in a dated audit | Closed |
| `- [ ] **A3 ·` in iteration 3, checked in the two other places | Open |
| `- [x] **A3 ·`, then `- [ ] **X16 timing.**` | A3 closed |
| `**A1 ·` with checked boxes, then `**Shared` with an empty one | A1 closed |
| `- [ ] **A12,` only in a dated audit | Open |
| `**A1,` with only checked boxes | Closed |
| `- [ ] **A3:` or `**A3 and A4**` at the start of a line | `ValueError` |
| `**A1 ·` without a box | `ValueError` |

A register with `P1`, `I1` and `I166` gives the last two, and one with only `P1` is a `ValueError`.

`findings(ROOT)` in lint covers this document as well and must stay empty.

The check knows these forms only. It does not prove a document right. A new wrong statement of another form gets an example first and then a rule.

#### Corrections in other documents

Verification has corrected its own passage: the Linux job runs only `mise run vet`. The serial contract has made the others. Lines are those of `ae1971b`, for sync-run those of its draft for iteration 3.

| Place | New text |
|---|---|
| `design-odin-migration.md:7`, end of the sentence on iteration 2 | "... removes the code for Windows and closes A1, A2, A5, A6 and A7 of the first audit. Iteration 3 works on A3, the timing part of A4 and A8 to A11. The [plan](../../impl-plans/completed/odin-migration.md#iteration-3-acceptance-checks) has their state." |
| `design-odin-session-admin.md:765`, last sentence. Not in the audit's list | "The project does not run it: by the 2026-12-29 decision D03 covers compiler and artifact checks only." |
| `design-odin-session-admin.md:854`, end | "... passed compiler checks for its targets and is not run by the project (D03)." |
| `design-odin-session-admin.md:855`, second sentence | "The four-role scenarios in `tests/scenarios/admin` check live keychain operations and session reuse between Go and Odin on Darwin arm64 (I166)." |
| `design-odin-secrets-shell.md:684` | "Tests cover prompts on a pseudo-terminal. The oracle was run without a terminal, so prompts were not compared live. The project does not run kinko on Linux; D03 records the compiler and artifact checks." |
| `design-odin-sync-run.md:18`, second sentence. New in iteration 3, unless its designer has changed it | "The third iteration works on rows X23 and X25." It said that the iteration closes them, and both are open in the matrix |

When the contract or a later audit closes a finding, it changes the plan or the matrix first. The checker then names the sentences that must follow.

## Shared interfaces

### Offers

| To | Interface |
|---|---|
| All | `src/app`, `src/fault`; handler convention; `flag_changed`; `tests/fixture`; differential runner with scenario format; build tasks |
| secrets-shell | Changed markers for `--value` and `--path`, raw `exec` words, the snapshot for child environments |
| sync-run | Parsed values in its own option structs, per leaf as in the [forwarding table](#sync-and-doctor-c53-c57-g15), with `given` |
| bws, sync-plan, sync-run, sync-iroh | `Services.providers` with both rows, provider arguments with changed markers, and the rules for the choice |
| sync-iroh | The [`peer`](#peer) group and its dispatch. `scripts/build-helper.py` with all calls, `--test` for its check file and the program for `kinko_iroh`. Archives with the helper beside `kinko` or in `libexec`. No option or variable for its path |
| verification | `Program: PATH`, `--release` and the refusal of unknown arguments as in its contract. Rust in each hosted job that builds the programs. `scripts/check_run.py` in the cache key |
| All | `tests/documentation.py`: a wrong status statement in a design fails lint. `tests/vectors/ci-omissions.json`: add or change an entry together with a live comparison |
| verification | The [split test](#split-of-a-wiring-test). The inventory does not depend on the number of lines, shards or covered runs |
| sync-iroh | The old archive as OLD, see [Evidence checklist](#evidence-checklist). The final Darwin arm64 archive as NEW |
| Integration, audit | `--compare-roots FIRST SECOND` and the procedure for [two source roots](#two-source-roots). The builder, helper and archive interfaces keep their arguments and results |
| Audit | [Evidence checklist](#evidence-checklist), [Evidence per platform](#evidence-per-platform-d02-d03), `--compare` and the statements that [documentation](#documentation-d10) must contain |

### Needs

| From | Interface |
|---|---|
| vault | `storage.load_bootstrap_data_dir`, `storage.validate_bootstrap`, `storage` for `tests/errno_vectors` |
| All handler areas | Scenario files under `tests/scenarios/<work-package>/` |
| session-admin | Handlers for `init`, `unlock`, `lock`, `status`, `explosion`, `config`, `password change`, `migration`, `doctor`; in-memory secret store |
| secrets-shell | Handlers for `set`, `set-key`, `get`, `show`, `delete`, `copy`, `move`, `profile list`, `export`, `import`, `exec`, `path prune-missing`, `direnv export`, `hook`; hook shell normalisation; child status in `Error.code` with Go's text |
| folder-archive | Folder handlers with codes 11, 12 and 13, keeping existing codes; `backup`, `restore`; fake backend |
| bws | `bws.DESCRIPTOR` with all seven leaves: `check_args` is the transport selection with kind `Secure_Mutation_Unavailable`, `doctor` the BWS doctor. For `bootstrap` only `--project-id` is read, for `reset` nothing. `src/provider` with `Descriptor`, `Leaf`, `Option` and the choice procedures. Fake `bws` |
| sync-plan | Selector normalisation, path map parsing and validation, conflict policy and resolution types |
| sync-run | Seven handlers and option structs, retry policy, delete, resume and progress parsers. `Given`, `Descriptor.exchange` and `Descriptor.check_leaf`. The order of the choice, before authentication if `--provider` is given and after it otherwise, and the notice |
| sync-iroh | `iroh.DESCRIPTOR`, `peer.Host` and the four handlers. The crate with `Cargo.lock`, `rust-toolchain.toml` and the release profile. `process.helper_path`. New: the option `--install DIR` of `tests/iroh_loopback.py`, see [Archives](#archives). The helper writes `hello` before it reads, also with closed stdin, so the native check needs no conversation |
| platform-cleanup | The removal lands before `registration`, because both edit `src/cli` |
| `iroh-helper`, writer of `mise.toml` | The task `helper:prepare` with `depends = ["builds:prepare"]` and its dependents, see [Tasks and CI](#tasks-and-ci-d05-d06-d07); `src.exe` leaves `clean` |
| verification | Shards of the archive exchange that report `malformed archive comparisons` once with 3,159, as its `--corpus all` does, the locked-vault directions as today and the one new label `fresh archive base comparisons` with 1. `omitted_live` itself does not change. `KINKO_CHECK_REPORT` as today |
| folder-archive | The entries of `ci-omissions.json` for benchmark iterations, if its new case format changes their label or count |
| sync-run, sync-iroh, folder-archive, verification | Their final measurements with tree digest, load and log, for the [checklist](#evidence-checklist) |
| `platform-cleanup`, writer of `tests/repository_policy.py` | The guard for model commands and the comparison of the two Rust versions, each with a bad and a good case |

### Order and requests to the serial contract

The [contract](design-odin-migration.md#work-packages-of-iteration-2) has the order. The crate and its build scripts need nothing else, so they start at once, beside the platform cleanup. `registration` is one change with the second row of `PROVIDERS`, because help, texts, the gate and T48 change together.

The requests of iteration 2 to the serial contract are settled there.

Iteration 3 needs one package, `delivery-evidence`, on the first level. It writes `tests/documentation.py`, `tests/repository_policy.py`, `tests/policy_cases/status`, `tests/rehearse_ci.py`, `tests/vectors/ci-omissions.json`, `tests/cli_differential.py`, `tests/parity/cli/differential_gate.py`, `tests/parity/cli/wiring_test.odin`, `tests/release_scripts.py`, `tests/checks/delivery.json` and `.github/workflows/verify.yml`. From the contract it needs:

1. The six [corrections](#corrections-in-other-documents), because the checker fails without them. Done.
2. The new test name for T25:70, T25:97 and T25:110 in the matrix. Integration enters it when the test exists.
3. An evidence row for the [rehearsal of today](#confirmed-by-probes), marked as partial: I180.
4. D10 belongs to this package. For D06 it delivers the tools. `final-evidence` runs the full rehearsal, the archives and the checklist on the final tree, and D06 stays partial until the hosted run.

The iteration 4 package `reproducible-archives` writes `scripts/build-target.sh` and `tests/release_scripts.py`. Its review covered ShellCheck, the archive script tests and the Darwin arm64 part of [two source roots](#two-source-roots). The [integration run](../../impl-plans/completed/odin-migration-parity.md#evidence-register) verified D08 and D09 on all three targets (I212). Repeat the comparison if the build inputs change.

## Usage Examples

```bash
work=$(mktemp -d)
bin/kinko --kinko-dir "$work/data" --config "$work/bootstrap.toml" version
bin/kinko __complete sync pu
mise run test:parity
python3 -B tests/cli_differential.py --seed 7 --cases 1800
python3 -B tests/differential.py --scenarios tests/scenarios/admin

# Helper and archives
mise run helper:prepare
mise exec -- python -B scripts/build-helper.py
mise exec -- scripts/build-release.sh
mise run build:homebrew -- darwin-arm64 linux-arm64 linux-x64
mise run homebrew:formula -- "$(cat VERSION)"
mise exec -- python -B tests/release_scripts.py --compare .raven/release .raven/homebrew
mise exec -- python -B tests/release_scripts.py --compare-roots "$evidence/first" "$evidence/second"
```

## References

See `design-docs/references/README.md` for external references.

- [Workflow constraints](../../.riela/workflows/kinko-odin-migration/CONSTRAINTS.md)
- [Migration plan](../../impl-plans/completed/odin-migration.md)
- [CLI specification](command.md)
- [Transfer between devices](design-odin-sync-iroh.md), [execution](design-odin-sync-run.md), [platform cleanup](design-odin-platform-cleanup.md), [check runner](design-odin-verification.md)
