# Odin CLI, Test Harness and Delivery

Design of the command line, runtime contract, differential tests, CI and release packaging of the Odin port.

## Overview

Shared names, owners, signatures, errors and test paths are fixed by the [migration contract](design-odin-migration.md). It wins where this document differs. The [platform decision](#decisions-and-deviations) supersedes the historical Windows design and probes below.

This document covers matrix rows C01-C06, C53-C57, E01, E03-E04, D01-D10, G01-G02, G12-G16 and suites T01, T10-T12, T31 and T48 (37 tests) of the [parity matrix](../../impl-plans/active/odin-migration-parity.md). The behaviour is that of Go `main` at `0e4fdef`, version 0.1.11. Go files named below are read with `git show main:PATH`.

Commands are slap structs. slap parses one command level and has its own error texts, so a kinko-side compatibility layer sits in front of it:

```text
argv -> find walk -> traverse -> flag parser -> help/arity -> canonical argv -> slap.parse -> Command union -> dispatch
```

The layer decides what the arguments mean and produces every user-visible parse message. slap fills the typed struct from an argv that is already valid. An error from slap after that point is an internal defect, not a user error.

Behaviour is byte compatible, including help and completion output. The one planned extension is the choice of a [sync provider](#sync-providers). Deviations are listed in [Decisions and deviations](#decisions-and-deviations).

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
| `src/cli/` | Command types, compatibility layer, help, completion, dispatch, global options | all above and the domain packages |
| `src/main.odin` | Builds the production services, runs, prints the error, exits | `src/cli`, domain packages |

The `cli-parser` package writes everything that needs no domain package, with all slap structs. The `cli` package writes the rest. The last column names the writer.

Domain packages may import `src/fault`, `src/gostd` and `src/app`, never `src/cli`. `src/app` holds no domain type.

`src/cli` files, each below 1000 lines:

| File | Go source | Content | Package |
|---|---|---|---|
| `names.odin` | `constants.go` | Command, hook, copy/move and shell names, `KINKO_HOOK_KEYS` | cli-parser |
| `commands.odin`, `hook_commands.odin`, `sync_commands.odin` | `cobra_runtime.go`, `cobra_runtime_sync.go`, `cobra_hook.go` | slap structs, `Command` union, static `Node` tree | cli-parser |
| `compat.odin`, `walk.odin`, `canonical.odin`, `number.odin` | Cobra, pflag, `strconv` | Walks, flag parser, canonical argv, `parse_int` over the kernel | cli-parser |
| `help.odin`, `complete.odin` | Cobra | Help renderer and `__complete` | cli-parser |
| `defaults.odin`, `getwd*.odin` | `cobra_runtime.go`, `os.Getwd` | Environment snapshot, defaults, working directory | cli-parser |
| `options.odin` | `cobra_runtime.go` | Finalize, preflight | cli |
| `dispatch.odin` | `cobra_runtime.go`, `main.go` | `run` and the exhaustive command switch | cli |
| `hook.odin` | `cobra_hook.go` | Hook dispatch | cli |
| `doctor.odin`, `sync.odin` | `cobra_runtime_sync.go` | Doctor and sync validation, dispatch | cli |
| `providers.odin`, `services.odin` | none | The provider table, `Services` | cli |
| `version.odin` | `internal/build/build.go` | `KINKO_VERSION` | cli-parser |
| `errors.odin` | `cli_error.go` | Constructors for CLI-only messages. The error type is in `src/fault` | cli-parser |
| `platform_posix.odin`, `platform_windows.odin` | runtime behaviour | SIGPIPE, Explorer check | cli-parser |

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
	console: Console_Input, // used on a Windows console only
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
- `main` sets the names `/dev/stdin`, `/dev/stdout` and `/dev/stderr` on all platforms, as Go does. Code that opens another file for `app.read` or `app.write` sets the name that Go passes to `os.OpenFile` or `os.NewFile`, for example `/dev/tty` or `CONIN$`.
- An `Input` is passed by pointer and never copied after its first read, because `console` can hold input that is already read.
- Standard input is unbuffered here. A reader that needs a buffer owns it for the whole command, so no bytes meant for a child or a second prompt are lost.
- Output is unbuffered, one write per message. All reads and writes go through `app.read` and `app.write`, see [Reading and writing](#reading-and-writing).
- `env_lookup(env, name) -> (string, bool)` returns the first match of a name (case-insensitive on Windows). Nothing below `main` reads the process environment, so tests never call `setenv` and can run in parallel.
- `home_dir(env) -> (string, fault.Error)` reads `HOME`, on Windows `USERPROFILE`, from `vars`. There is no separate home field, so a test that sets or removes the variable changes the result, as `os.UserHomeDir` does. Missing and empty both give `$HOME is not defined`, on Windows `%userprofile% is not defined`.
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

`Kind` is listed in the [contract](design-odin-migration.md#errors-and-exit-codes). One point is a requirement: `code` must be an `int`. A `u8` enum cannot hold the 32-bit child status of `exec` on Windows. The codes are integer constants.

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
| POSIX file | `posix.read` | 0 bytes | Any other errno |
| Windows console | `ReadConsoleW`, see below | 0 units, or Ctrl-Z | `GetLastError` |
| Windows pipe | `ReadFile` | 0 bytes, `ERROR_HANDLE_EOF`, or `ERROR_BROKEN_PIPE`, which is how a closed pipe ends | Any other number |
| Windows, other | `ReadFile` | 0 bytes or `ERROR_HANDLE_EOF` | Any other number, also `ERROR_BROKEN_PIPE`, as in Go |
| `stream` | `io.read` | `io.Error.EOF`; with `n > 0` the data is returned now and the end on the next call | Any other `io.Error` |

A test stream must report its end as `.EOF`. `(0, .None)` from a stream is an error with the text `multiple Read calls return no data or error`, so that a faulty test stream is noticed.

**Rules for system calls.**

- **POSIX.** Loop over `posix.write(os.fd(file), ...)` or `posix.read`, repeat after `EINTR`, continue after a short write. After `EAGAIN` wait with `posix.poll` without a time limit and repeat: a parent can pass a non-blocking pipe, and Go waits for it. `os.write` would also report the broken pipe, but it merges `EPERM` with `EACCES`. The raw number goes to `gostd.errno_text`.
- **`EPIPE` on descriptor 1 or 2, POSIX only.** Set `SIGPIPE` to its default action, unblock it, raise it, and call `_exit(141)` if the process still runs. `defer` blocks do not run, as in Go; a mutation lock left behind is taken over later. On any other descriptor `EPIPE` is an ordinary error. On Windows a broken pipe is always an ordinary error. There `os.fd` is a handle, not 0, 1 or 2, so nothing may compare it with a descriptor number.
- **Windows, kind of a handle.** Console if `GetConsoleMode` succeeds. Otherwise pipe if `GetFileType` gives `FILE_TYPE_PIPE`. Otherwise file, which includes `NUL`.
- **Windows, writing.** On a console convert to UTF-16 and call `WriteConsoleW` in pieces of at most 16,000 units until all units are written, never splitting a character, because Go does so and `WriteFile` depends on the code page. An incomplete character at the end of a message is written as U+FFFD; Go would hold it back for the next write. Otherwise loop over `WriteFile`.
- One call transfers at most 1 GiB, as in Go. macOS rejects counts above the 32-bit range, and on Windows the count is a `DWORD`.
- **`stream`, writing.** `io.write_full`.

**Errors** have code 1 and Go's text `write <name>: <errno text>` or `read <name>: <errno text>`, for example `write /dev/stdout: no space left on device`. The name is the field `name`, never `os.name(file)`: that is `/proc/self/fd/1` on Linux and `<stdout>` on Windows. Without a name the text is `write: <text>` or `read: <text>`. An `Input` or `Output` with neither `file` nor `stream` gives `invalid argument`, as a nil file does in Go. Handlers add a prefix or a code with `wrap` and `recode`.

**Windows console input.** `ReadFile` would return bytes in the code page of the console. The port follows Go's `readConsole` and keeps the state that Go keeps in its file object. The algorithm is in `src/app/console.odin`, compiled and tested on all platforms; only the source that calls `ReadConsoleW` is Windows code.

```odin
CONSOLE_UNITS :: 1024
Console_Input :: struct {
	high:       u16,                         // surrogate that waits for its partner, 0 if none
	start, end: int,                         // decoded bytes not yet handed out
	bytes:      [3*(CONSOLE_UNITS+1)]byte,   // a unit gives at most 3 bytes
}
Console_Source :: struct {data: rawptr, read: proc(data: rawptr, units: []u16) -> (n: int, code: u32)}
console_read :: proc(c: ^Console_Input, source: Console_Source, buffer: []byte) -> (n: int, code: u32)
```

1. While `start == end`: read `min(len(buffer), CONSOLE_UNITS)` units behind the waiting surrogate. An error number returns at once and changes nothing.
2. Decode all units to UTF-8. A surrogate in the last position waits in `high` for the next read. If this read gave 0 units, it becomes U+FFFD instead. A surrogate without a partner elsewhere becomes U+FFFD, and the next unit is decoded on its own. If the read gave 0 units, leave the loop.
3. Copy bytes until the buffer is full, the data ends, or the byte is Ctrl-Z (0x1A). Ctrl-Z as the first byte is consumed and gives 0, the end. Later in the data it stops the copy and stays for the next call. Bytes after it are not lost.

Input can be a password. `console_read` clears its array of units before it returns and every byte in `bytes` when it hands it out or consumes it as Ctrl-Z. `app.destroy_input(in_)` clears the rest; whoever made the `Input` calls it.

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

`exit_status` returns 0 only for kind `.None`. A failure whose code is 0 becomes 1. A child killed by a signal has status -1 in Go and exits 255; Odin does the same on POSIX. On Windows the full 32-bit status is passed on. An empty message prints the cause text, or `command failed` if there is none.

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

`src/cli/getwd.odin` implements `os.Getwd`. The platforms differ:

- **macOS and Linux.** If `$PWD` starts with `/`, stat `.`; a failure gives `cwd_err` = `stat .: <errno text>`. If `$PWD` has the same device and inode, use it verbatim. Otherwise use the physical path: on macOS `getattrlist(".", ATTR_CMN_FULLPATH)` as in Go, then `getcwd` if that fails; on Linux `getcwd`.
- **Windows.** Call `GetCurrentDirectoryW` and nothing else. `$PWD` is never read and nothing is compared, as in Go. Git Bash and the bash of the CI runners set `$PWD` to a path such as `/d/a/kinko`, which is not a Windows path.

A failure of the last call gives `getwd: <errno text>`. A test on Windows sets `PWD=/d/a/kinko` and expects the directory of the process.

`os.get_working_directory` ignores `$PWD`, which would change path scopes below a symlink on POSIX. `os.are_paths_identical` compares only strings there. `getcwd` alone is not enough on macOS: in a removed directory it fails with ENOENT, while Go still returns the path and kinko runs.

#### Absolute paths

```odin
package gostd
Abs_Error :: enum u8 {None, Out_Of_Memory, Invalid}
abs_path  :: proc(cwd, path: string, allocator: mem.Allocator) -> (string, Abs_Error) // filepath.Abs
```

The result is lexical. It never requires the path to exist and never resolves a symlink. `gostd` stays free of `core:os`; the Windows version uses `core:sys/windows`, as `gostd.errno_text` does. `Invalid` occurs only on Windows, for a NUL byte or a failed call, and prints `invalid argument`.

- **POSIX.** A path that starts with `/` is cleaned. Any other path, including an empty one, is `clean_path(cwd + "/" + path)`. Only allocation can fail.
- **Windows.** Go calls `GetFullPathNameW`, then `Clean`. The port does the same, with `.` for an empty path and a buffer that grows. The call does not look at the file system. It handles drive-relative paths (`C:x`), rooted paths (`\x`) and device names, which a hand-written join would get wrong. It uses the directory of the process. The rest matters only if `cwd` differs from that, which happens only in tests. Then the path is changed first, by the length of its volume name (`gostd.volume_name_len`):

| Path | Change before the call |
|---|---|
| Volume name not empty: `C:\x`, `C:x`, UNC `\\server\share\x`, device `\\?\C:\x`, `\\.\x`, `\??\C:\x` | None |
| No volume name, leading `/` or `\` (rooted): `\x` | The volume name of `cwd` goes in front |
| No volume name, no leading separator: `x`, `..\x`, empty | Joined to `cwd` |

A leading separator alone does not make a path rooted: UNC and device paths start with one and keep their own volume.

Do not use `filepath.abs` or `os.get_absolute_path`. They call `realpath` on macOS and open the path on Linux. They fail for a path that does not exist yet, as in `init` and `restore`, and turn `/var/folders/...` into `/private/var/folders/...`. That would change scope keys and keychain accounts. Every area that ports a `filepath.Abs` call uses `gostd.abs_path` with `rt.env.cwd`.

Tests: a table from Go with missing paths, `..` above the root, repeated separators, empty and relative input; `--path`, `--kinko-dir` and `--config` relative, missing and below a symlinked `$PWD`; an injected `cwd` that differs from the process directory; on Windows each row of the table above with an injected `cwd`.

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

`explicitLongFlag` for `path prune-missing` scans the raw arguments for `--profile` or `--profile=` up to `--`. It also matches a value, as in `--path --profile`. That is Go's behaviour and is kept.

Groups print their own help when no operand is given and accept no operands. Groups are `kinko`, `config`, `copy`, `direnv`, `folder`, `hook`, `move`, `password`, `path`, `profile`, `sync`.

The union is flat (`Unlock`, `Folder_Unlock`, `Copy_Local_To_Local`, ...). Dispatch uses an exhaustive `switch`, so a new command without a handler does not compile.

### Sync and doctor (C53-C57, G15)

`Sync_Common` holds the selection, policy, provider and execution flags from `syncCommonFlags.bind`. slap reports `using fields are not supported`, so the struct is not embedded. The leaf nodes name it as `common`, its flags are shown and parsed as local flags, and its values go to a separate canonical list that slap parses into `Parsed.sync`. Global flags work the same way. One definition thus serves all seven leaves.

Defaults: `--shared include`, `--delete auto`, `--bws-transport auto`, `--max-retries 5`, `--retry-max-delay 30s`, `--resume auto`, `--progress auto`. Repeatable flags append in argv order and keep commas and empty values.

Order for `push` and `pull`, all exit 11:

1. Flag parse error: `Invalid sync push flag: <pflag text>`.
2. Operands: `sync push does not accept positional arguments.`
3. `common_options` error: `Invalid sync options.`
4. `--force` with a nonempty `--on-conflict` or any `--resolve`: `--force cannot be combined with --on-conflict or --resolve.`
5. An empty conflict policy becomes `fail`. `--force` sets the authoritative direction.
6. Full preflight, then `services.sync_direction`. As in Go, the handler rejects a nonempty provider that it does not support before authentication: `Completion sync requires --provider=bws.`

The other leaves have arity none. Their flag errors and operands exit 1 with the plain pflag or arity text. Then, before preflight and in this order, all exit 11:

| Leaf | 1. `common_options` error | 2. Rejected when, for a nonempty `--provider` | Text |
|---|---|---|---|
| `bootstrap` | `Invalid bootstrap options.` | the leaf does not support the provider; also, with or without `--provider`, if `--from-machine-id` is not 16 characters of `0-9a-f` | `Bootstrap requires --provider=bws and a valid --from-machine-id.` |
| `status` | `Invalid status options.` | the leaf does not support the provider, also when offline | `Online status requires --provider=bws.` |
| `reset` | `Invalid reset options.` | the leaf does not support the provider | `Reset supports only --provider=bws.` |
| `reconcile` | `Invalid reconcile options.` | the leaf does not support the provider | `Reconcile requires --provider=bws.` |
| `prune` | `Invalid prune options.` | the leaf does not support the provider | `Prune requires --provider=bws.` |

With only `bws` in the table these are Go's rules for every nonempty value. `sync status --provider=other` therefore fails even offline. An empty value, which Go rejects for `bootstrap`, `reconcile`, `prune` and `status --online`, now leads to the [selection](#sync-providers). `--provider=` counts as empty.

Each leaf accepts all common flags and validates them, but forwards only these. The rest is dropped, as in Go:

| Leaf | Own flags forwarded | From `Sync_Common` | Provider arguments that `bws` uses |
|---|---|---|---|
| `push`, `pull` | provider, `--dry-run`, `--json`, `--yes`, global `--force` | selector, path maps, policy (default `fail`), resolutions, delete mode, retry, resume, progress | all |
| `bootstrap` | provider, `--from-machine-id`, `--merge`, `--yes`, `--json` | selector, path maps, policy (default `fail`), resolutions | `--project-id` only |
| `status` | provider, `--online`, `--json` | selector | all, with `--online` only; the leaf has no `--project-id` |
| `reset` | provider, `--baseline`, `--checkpoint`, `--yes`, `--json` | selector | none |
| `reconcile` | provider, `--upgrade-metadata`, `--yes`, `--json` | selector | all |
| `prune` | provider, `--machine-id`, `--ack-retired-machine`, `--secret-id`, `--ack-malformed`, `--prune-empty-scopes`, `--yes`, `--json` | selector | all |

The provider arguments of `bws` are `--project-id`, `--bws-config-file`, `--bws-profile`, `--bws-server-url`, `--bws-transport` and `--allow-secret-argv`. They carry what Go's `syncCommonFlags.runtime` passes on.

The CLI forwards provider arguments in the same way for all seven leaves: every flag of the leaf that some row lists in `flags`, with its value and `changed`, in the order of the flag definitions. This is needed to reject [arguments of another provider](#sync-providers). The last column says what `bws` then reads. It validates but ignores the others for `bootstrap` and `reset`, as Go does. The retry policy takes `--max-retries` and `--retry-max-delay`; initial delay and total budget are sync-run's defaults.

`common_options` runs in Go's order: selector, each path map, path map set, conflict policy, resolutions, delete mode, retry policy, resume, progress, then `check_args` of every row of the provider table. For `bws` that is the transport selection, which Go also checks whatever `--provider` says. The first error wins. Its text is hidden from the user, because it can contain selectors, but its kind and cause are kept. A legacy transport without `--allow-secret-argv` therefore still has bws's kind `Secure_Mutation_Unavailable`. `parse_sync_resolutions` stays in `cli` with `invalid resolution "..."` and `duplicate resolution for "..."`.

#### Sync providers

The user decided on 2026-12-27 that sync supports several providers, see the [constraints](../../.riela/workflows/kinko-odin-migration/CONSTRAINTS.md). This iteration has one, `bws`. The next adds `iroh`. The CLI knows providers only through one table, so that adding one changes no validation or dispatch code:

```odin
package cli // providers.odin; provider.Descriptor is in the contract
PROVIDERS := [?]provider.Descriptor{bws.DESCRIPTOR}
```

`Services.providers` holds the table. Production uses `PROVIDERS`; tests add a synthetic second row. The packages of planning and execution get rows through this slice and import no provider.

**What the CLI does.** For the five maintenance leaves it checks a nonempty `--provider` against `leaves` before the preflight. For `push` and `pull` it does not: their handler checks the name after the preflight and before authentication, as Go does. It forwards the name unchanged, and the provider arguments of the leaf as `[]provider.Option`. It does not choose a provider: the default is in the encrypted configuration, which is open only after authentication.

**Selection.** The handler calls this pure procedure after it has opened the configuration. For a nonempty `--provider` it calls it before authentication, with nothing stored or configured, so that a wrong name fails as early as in Go:

`provider.choose_provider`, `choose`, `leaf_error` and `check_foreign_args` are in the [bws design](design-odin-bws.md#provider-choice). The rules and texts are here.

`configured` holds the name of every row whose `configured` returns true, in table order, also of rows that do not support `leaf`. `stored` is `sync.provider` after `gostd.trim_space`.

| Situation, first match | Result |
|---|---|
| `--provider` is not empty | That provider. An unknown name or an unsupported leaf gives the leaf's text above, code 11 |
| Configuration key `sync.provider` is not empty | That provider. Unknown: 11 `Unsupported sync provider "x" in sync.provider; choices: bws.` |
| Exactly one provider is configured, and it supports the leaf | That provider, and the stderr line `Using sync provider bws, the only one configured.` |
| Exactly one provider is configured, and it does not support the leaf | The leaf's text, code 11. No notice, because nothing is used |
| None or several are configured | 11 `No sync provider selected. Use --provider or set sync.provider; choices: bws.` |

- Several configured providers fail even if only one of them supports the leaf. The user has more than one, so kinko does not guess.
- `choices:` lists the rows that support the leaf, in table order, joined with `, `. It does not depend on `configured`.
- A provider from the configuration that does not support the leaf gives the leaf's text.
- The leaf's text names the supporting rows, see Texts. It is the same text as before preflight.
- `sync.provider` is an ordinary configuration key, set with `kinko config set sync.provider bws`. Go keeps and ignores it.
- `status` without `--online` and `reset` do not select if `--provider` is empty. They work on the local BWS state, as in Go. Once state of a second provider can exist, `reset` without a provider must refuse if more than one has state.
- Directly after each successful choice the handler calls `check_foreign_args`. The first argument with `changed` that is not in the `flags` of the chosen row gives 11 `--project-id does not apply to --provider=NAME.`, and the notice is not printed. With `--provider` this happens before authentication. Without a choice, for `reset` and offline `status` without `--provider`, there is no check.
- `doctor` never selects. Without `--provider` it is the local diagnosis. `doctor --provider=NAME` calls the row's `doctor`.

**Texts.** Where a Go text or usage string names `bws`, the port writes `{providers}` in the source and fills in the rows that support the leaf, for `doctor` those with a `doctor`, joined with ` or --provider=` in errors and `|` in usage strings. With one row the result is Go's text. One usage string changes, because the flag is no longer required: for `push`, `pull`, `bootstrap`, `reconcile` and `prune` it is `sync provider ({providers}; default: sync.provider or the only configured one)` instead of `sync provider (required; bws)`. The differential runner expects exactly this difference in help and completion.

**Tests.** In `tests/parity/cli/sync_provider_choice_test.odin`:

- Each row of the selection table. `sync push` without a provider lists `bws` and exits 11; with one configured provider it runs and names it on stderr. `--provider=bws` never prints the notice.
- `sync status --online` without `--provider` on an initialized vault, with the password on stdin. Nothing configured: 11 and `No sync provider selected.`, and the fake `bws` was not started. One provider configured: the notice, then the result with drift.
- A synthetic row that supports only `push` and `pull`: help, completion and rejected leaves. As the only configured provider it gives the leaf's text for `prune` without a notice. With `bws` also configured, `prune` without `--provider` fails with `choices: bws.`
- Foreign arguments for every leaf, also `bootstrap` and `reset` with an explicit provider.
- Every name in `flags` is a flag of some sync leaf and belongs to one row.

Two Go tests assert that a missing provider fails without a password. The choice now comes after authentication, so they change:

| Test | Change |
|---|---|
| T48:49 `TestCobraSyncCompletionValidationPrecedesVaultAccess` | The first case `sync status --online` becomes `sync status --online --provider=other`. It must still exit 11 with empty stdin and no vault, and its text must contain neither `metadata` nor `password`. The other three cases stay. The original arguments move to the test with a vault above |
| T55:161 `TestSyncCLIValidation/provider required` (written by `cli`) | Supplies the password |

`iroh` later adds a row, its flags in `Sync_Common` and the group `peer` in the command tree. Nothing for it is built now.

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

### Platform behaviour (D02-D04, E03)

| Topic | Rule |
|---|---|
| Child status on Darwin | `os.process_wait` can report extra high bits. Every wait goes through `process.decode_status`, so `exit_status` gets the plain status |
| SIGPIPE | Go dies with SIGPIPE (shell status 141) on a broken stdout or stderr and gets an error on other descriptors. At start, `main` installs an empty handler, not `SIG_IGN`, so children get the default after `exec`. It does so even if `SIGPIPE` was ignored on entry, as the Go runtime does. `app.write` then handles `EPIPE`, see [Reading and writing](#reading-and-writing) |
| Closed stdout or stderr | The write error is ignored for `version` and for the error line, as in Go |
| Windows Explorer | Cobra's mousetrap: if the parent process is `explorer.exe`, print its two-line notice, wait 5 s, exit 1. Uses `core:sys/windows` Toolhelp in `platform_windows.odin` |
| macOS minimum version | Link with `-minimum-os-version:13.0`. The Go binary has 13.0. Without the option Odin wrote 27.0, the version of the build machine |
| Folder vaults | macOS only. Other platforms return folder-archive's unsupported error |

### Version (D01, G02)

`VERSION` moves from `internal/build/VERSION` to the repository root and keeps `0.1.11`. Builds pass `-define:KINKO_VERSION=<trimmed content>` without inner quotes. `version :: proc() -> string` trims `#config(KINKO_VERSION, "dev")` and returns `dev` if the result is empty.

### Release packaging (D08, D09)

`scripts/build-release.sh` and `scripts/build-homebrew-release.sh` share one target build script, `scripts/build-target.sh OS ARCH OUT [PACKAGE]`; `PACKAGE` defaults to `src`.

| Script | Default `RELEASE_DIR` |
|---|---|
| `build-release.sh` | `.raven/release` |
| `build-homebrew-release.sh`, `render-homebrew-formula.sh` | `.raven/homebrew`, the same in both, so build and render work together without a setting |

A relative `RELEASE_DIR` is below the repository root in all three; Go's render script took it relative to the caller. The two build scripts resolve symlinks and refuse any directory equal to or below `dist/`, which holds published archives. The usage texts, `packaging/homebrew/README.md` and the release skills name the new defaults. The contents of `.raven` expire, so publish or copy the archives soon after the build. Only these scripts, benchmarks and `ODIN_CHECK_RELEASE=1` use `-o:speed`.

| Target | Method |
|---|---|
| darwin arm64, amd64 | `odin build -target:darwin_*` on macOS, with a 13.0 minimum and `-Wl,-dead_strip_dylibs` to omit unused framework loads |
| linux amd64, arm64 | `odin build -build-mode:obj -use-single-module`, then `zig build-exe *.o -target <arch>-linux-musl -static -fstrip -lc -lm`. Stripping removes path-bearing link metadata from the static musl binary. See [error texts](#error-texts-on-linux) |

#### Error texts on Linux

`strerror` is not usable in this build. musl's texts differ from Go's for 32 of the 92 names that both define, for example `symbolic link loop` instead of `too many levels of symbolic links`, `I/O error` instead of `input/output error` and `resource busy` instead of `device or resource busy`. On Linux the errno text must come from a static table with the 130 entries of Go's `zerrors_linux_amd64.go`. The arm64 file has the same entries and adds 133, `memory page has hardware error`. A number without an entry prints `errno N`. The table belongs to `gostd.errno_text`.

`tests/errno_vectors` is a normal program, not a test package, because `-build-mode` accepts either `test` or `obj`. It compares `gostd.errno_text` with the Go vectors, provokes ENOENT, ENOTDIR, EEXIST and ELOOP through `storage`, and exits 1 on a difference. CI builds it with `build-target.sh linux amd64 OUT tests/errno_vectors`, thus with the release linker and musl, and runs it.

#### Archives

- Release archives use `kinko_<V>_<os>_<arch>.tar.gz` and contain one file named `kinko_<V>_<os>_<arch>`. `SHA256SUMS` has `shasum -a 256` format, sorted by name.
- Homebrew archives: `kinko-<V>-<darwin-arm64|darwin-x64|linux-arm64|linux-x64>.tar.gz` with `bin/kinko` and `README.md`, plus `.sha256`. `render-homebrew-formula.sh` keeps names and URLs. `GO_CMD_PATH` and `GO_LDFLAGS` disappear; `RELEASE_VERSION` and `RELEASE_DIR` stay.
- `scripts/pack-archive.py OUT (NAME FILE MODE)...` writes every archive on every platform, run as `python -IB` with the Python that `mise.toml` pins. No script calls `tar` or `zip`: macOS has bsdtar, which rejects `--mtime`. Members are sorted by name and regular files only.
  - `.tar.gz`: `tarfile` in USTAR format with user and group 0, empty owner names, time 0 and the given mode, inside `gzip.GzipFile` with an empty file name, `mtime=0` and level 9.
  - Two runs on the same binaries give equal archives, whatever the times, modes or umask of the input files. The compressed bytes can depend on the zlib of the Python build, so an archive is not compared between platforms, only its members.
- Smoke check per archive: names, checksums, architecture (`file`), macOS minimum version, and `version` on each target that can run natively.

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
| `test:differential` | Runner below, needs the oracle; not part of CI |
| `bench` | Startup and domain benchmarks |

The hosted macOS `mise run test` step alone sets `KINKO_CI_ORACLE_MODE=vectors`. The runner needs only the checked-in Go vectors. It runs the regular Odin, Lean, Quint, replay, mutant and harness checks. Oracle-dependent scripts compare against recorded Go outcomes where the fixtures support it and print the name and number of live comparisons omitted. Reference-only scenario definitions are validated, while live cross-binary scenarios and measurements run locally. Local oracle-dependent checks require the immutable Go oracle and fail if it is unavailable. The first hosted run is recorded separately from local verification of this mode.

Each area adds its checks in `tests/checks/<package>.json`, see the [contract](design-odin-migration.md#checks); no area edits `mise.toml`. `mise run test` runs `lint`, `test:slap` and the checks of all work packages through `scripts/package_checks.py`, so T31's `repository_policy.py` runs in every full test. It then runs `tests/build_paths.py` and `tests/test_harness_timeout.py`. Test packages get `-vet` from `odin test`. `shellcheck` is pinned to 0.12.0 in `mise.toml`. Odin tests use `-vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.

The tasks `verify`, `test`, `model` and `verify:lean` use kinko's registered checks. `veil:prepare` prepares the pinned model-verification workspace before the exhaustive model gate. The retained gate-controller example checks extraction to Quint and Lean.

`scripts/dev-e2e.sh` keeps its 15 scenarios, builds once and runs that binary by path. It passes `--kinko-dir` and `--config` to every call and also exports `KINKO_DATA_DIR` and `KINKO_CONFIG` with the same values. The `dev-*` tasks do the same. The script does not change `HOME`, because the macOS keychain would then show a dialog. Its exit trap runs `lock` before it deletes the directory, so a failed scenario leaves no keychain item. `grep -E` replaces `rg`, which `mise.toml` no longer pins.

`verify.yml`:

- Triggers, concurrency and `contents: read` from Go's `ci.yml`; `persist-credentials: false`; a timeout per job.
- Actions pinned by commit include checkout, mise-action, cache and upload-artifact. The macOS job keys the Veil cache by runner OS and architecture, the pinned tools, the models, the check definitions and the definedness reviews.
- Jobs:

| Job | Steps |
|---|---|
| macOS arm64 | `mise run test`, then `ODIN_CHECK_RELEASE=1 mise run verify:safety`, smoke |
| Linux amd64 | `mise run vet`, `test:slap`, `test:parity`, smoke. Then the musl build of `src` and `tests/errno_vectors` with `build-target.sh`; run both, `src` with `version` |
| Archives | Stage and check the four macOS and Linux release and Homebrew archives |
| Secrets | gitleaks |

- The `mise.toml` enter and leave hooks call an installed `kinko`. CI has none, so they do nothing there. Checks and tasks never call it.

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
| T31:15, 53 | `tests/repository_policy.py` | Odin files up to 1000 lines outside `vendor`, `.raven`, `.git`, `.riela`, `tmp`; no BWS SDK in imports or foreign imports, no Go files or `go.mod` |
| T48:11, 49, 67, 78, 107, 133 | `tests/parity/cli/sync_dispatch_test.odin` | Injected `sync_direction` captures the options. T48:49 has one changed case, see [Sync providers](#sync-providers) |
| T21:772, T37:55, T42:502, 519, T44:183, 211, T55:157 and the other cases that the matrix gives to `cli` | `tests/parity/cli/<suite>_test.odin` | Suites of other areas whose cases need the parser. They run `cli.run` with an unlocked temporary vault, and T21:772 with the fake folder backend |

Further tests: `slap.check` is empty for every struct; tables for the Go text rules and `abs_path`; canonical argv with empty, `=`-leading and NUL values for `string`, `[dynamic]string`, `[dynamic]Csv_Item` and `overflow`; the flag error table; every row of the sync provider table; golden help and completion for every command; a failing allocator over parse and error paths; SIGPIPE and closed descriptors.

- **`fault`:** literal text with a dynamic cause, `wrap` of a literal error, `wrap` twice, `clone` out of a destroyed arena, double `destroy`, and every allocation failing in turn. All run with `ODIN_TEST_FAIL_ON_BAD_MEMORY`.
- **`app.write`:** a program run with a broken pipe on descriptor 1 and on descriptor 2 dies from `SIGPIPE`, on another descriptor it gets the error; each with `SIGPIPE` ignored and not ignored on entry.
- **`app.read`, all platforms:** `strings.Reader` with data and at its end; a stream that returns `(0, .None)`; a stream that returns data together with `.EOF`; a file without a name and an `Input` without a source.
- **`app.read`, POSIX:** a program with a non-blocking pipe on descriptors 0 and 1, data that arrives late, and a reader that starts late.
- **`console_read`, all platforms:** a scripted source with one-byte buffers, split surrogate pairs, single surrogates, empty reads, Ctrl-Z first, in the middle and twice, a line longer than `CONSOLE_UNITS`, and an error. The expected bytes come from Go's `readConsole`. After the last byte `bytes` is all zero.
- **`app.read`, Windows runner:** a small program that reads all of stdin, with a pipe that is closed after some data, an empty closed pipe, a file, and `NUL`. `ERROR_BROKEN_PIPE` must be the end, not an error.
- **Completion:** the table above, and random words in command mode of the differential runner.
- **Providers:** the list under [Sync providers](#sync-providers).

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
| `platforms` | `darwin`, `linux`, `windows`. Default: all |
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

- `platforms` is `["darwin", "linux"]`. On Windows neither program can detect a dead process, see the [vault design](design-odin-vault.md#mutation-lock).
- The process ID 2147483647 is above the maximum of macOS and Linux and still fits `i32`, so it is always dead.
- The backup ends with 0 and leaves neither the lock nor `.mutation.lock.takeover`.
- The counterpart has `{hostname}x` as the host. The backup ends with 12 and the lock file stays as it was. Without it a runner with a wrong host name, or a program that takes over every lock, would not be noticed.

Both were confirmed by hand with the oracle.

The self-test `tests/test_differential.py` runs small fake programs in place of kinko. It has a failing case for each comparison (output, exit code, mode, link, byte, archive entry, archive order, time outside the run) and for each rule of `differs`, `save` and `masks`.

#### Keychain cleanup

The account name follows from the directory and the public key in `vault/meta.v1.json`, see the [session-admin design](design-odin-session-admin.md#key-stores). After every step, also a failed one, the runner computes it for `data` and each directory below `at`, and appends each new account to `accounts.txt` in the temporary root. In a `finally` block, also reached from SIGINT and SIGTERM, it deletes each listed item with `/usr/bin/security delete-generic-password -s kinko-session-wrap -a ACCOUNT` and the real `HOME`. `could not be found` counts as deleted. Any other failure makes the run fail and keeps the root. After a crash, `--recover ROOT` repeats the cleanup from the file. The runner deletes nothing that is not in that list. On Linux and Windows, keychain scenarios need the private services named in the session-admin design and are otherwise reported as not run.

`accounts.txt` is not part of the compared tree.

### Formal checks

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
| `program`, `go_ns` | Instead of `setup` and `run`: a program of a check file for work inside one process. It prints `CASE<TAB>NANOSECONDS` per line. `go_ns` holds the times that the design recorded for Go |
| `startup` | With value `fake_bws`, measures the release fixture's `--version` in a private directory and checks its response. Reports wall-clock startup independently of Go, including in reference-only mode |

The binaries alternate. The report has median, 95th percentile, minimum, peak memory, the size of both binaries, and the ratio to Go. A slower case is marked, but only errors change the exit code. `--reference-only` measures only Go, so a case can be tested before kinko exists. `--quick` runs each case once.

The cases of this area are `version` and `get --help`, 60 runs after 5 discarded ones. Goal: the median of each command is not above Go's.

### Confirmed by probes

Small programs outside the repository, Odin `dev-2026-12`, macOS arm64. They were deleted afterwards.

| Question | Result |
|---|---|
| Can slap carry this command line? | Prototype of the layer with seven commands against the oracle: 1617 random command lines compared, 0 differences; 183 valid ones not run on the oracle. A changed message gave 923 differences |
| Is the find walk needed? | Yes. 873 command lines around `--` and `sync push`: 105 differences without the visited rule. With it, 4 differ only because the prototype has no handler; both sides had chosen `sync push` |
| Positional by name, required, `indistinct` duration and CSV item, default true overridden by false | Work in slap and `core:flags` |
| `=` prefix and `restore_text` | 20000 random lists through slap, with empty, NUL, `=`, `-`, comma and invalid UTF-8 values in `string`, defaulted positional, `[dynamic]string`, `[dynamic]Csv_Item` and `overflow`: 0 differences. `slap.check` is empty |
| `abs_path` on macOS | 60000 cases against Go's `filepath.Abs`, a third of them below a symlinked `$PWD`: 0 differences |
| `os.get_absolute_path` on macOS | `Not_Exist` for a missing path, `/tmp` becomes `/private/tmp` |
| Removed working directory on macOS | Oracle runs and shows the path. `getcwd` fails with ENOENT, `getattrlist` returns the path |
| `GetFullPathNameW`, `GetCurrentDirectoryW` | Type-check for `windows_amd64`. Not run |
| Completion steps | A model of the nine steps against the oracle over all 56 nodes: 6000 random word lists, exit code, stdout and stderr equal in all, 2466 of them with an error line. With nested groups counted as visited, 3 of 1500 differ |
| `fault.Error` rules | Tests with literal and dynamic parts, an arena that is destroyed, and each allocation failing: no leak and no bad free |
| Flag errors, provider checks, completion rows, `copy --help`, `unlock --help` | Taken from oracle output |
| `vet` flags | slap passes all of them. A file with spaces and semicolons fails. The scaffold's sample `src/main.odin` fails `-vet-tabs` and is replaced |
| musl errno texts | Zig 0.17.0's musl source compared with Go 1.27.3: 32 of 92 differ. A static program linked for both architectures contains `Symbolic link loop`. Not run |
| `console_read` | 20000 scripted inputs with buffers of 1 to 4096 bytes against a copy of Go 1.27.3's `readConsole` with a scripted `ReadConsole`: 0 differences. 15972 had an end mark, 15024 a U+FFFD |
| Windows reading | `ReadFile`, `ReadConsoleW`, `GetFileType` and the two error numbers type-check for `windows_amd64`. Not run |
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
| Targets | darwin amd64 and arm64 link. Linux amd64, arm64 and Windows amd64 link through zig. The cross-built binaries were not run. `windows_arm64` does not exist |
| `-minimum-os-version:13.0` | Sets `minos 13.0` |
| Kernel proofs | All four theorems hold with standard axioms only. Two mutants fail. `digit_fits` with the guard was extracted again with `raven-ir` and proved for all inputs; without the guard the same proof fails at base 0 |
| Model | Invariants hold in 100000 random samples of six steps. Both mutants fail. 2777 replayed prefixes, 0 differences. No exhaustive check with TLC or Apalache was run |
| Startup, `version` | Median 3.55 ms Go, 2.28 ms prototype at `-o:none` |

Not probed: the provider selection, the scenario mode of the runner and its cleanup command, input and output on a real Windows console, `BASH_COMP_DEBUG_FILE`, execution on Linux and Windows, the Explorer check.

### Decisions and deviations

| Topic | Decision |
|---|---|
| Windows amd64 and arm64 | The user dropped both targets on 2026-12-28. Release staging and CI support Darwin and Linux on amd64 and arm64. The first Odin release notes state the change. Removal of the retained Windows implementation follows the migration audit. See the [closed decision](../user-qa/pending-windows-arm64.md). |
| Help layout | Kept byte identical, except for the `--provider` usage, although the constraints allow a change; it makes the comparison simple |
| slap messages | Never shown. Go's texts are kept |
| Sync without `--provider` | Extension by user decision: `sync.provider`, then the only configured provider, else an error with the choices. Go always fails with `... requires --provider=bws.` The check now follows preflight and authentication, so a locked vault or a wrong password is reported first. This also holds for `sync status --online`, and it changes one case each in T48:49 and T55:161, see [Sync providers](#sync-providers). `--provider=bws` behaves as in Go |
| Overlapped standard handles on Windows | Go 1.27 supports them. The port calls `ReadFile` and `WriteFile` without `OVERLAPPED`, as `core:os` does. Not tested; it matters only for a parent that passes such a handle |
| `--provider` usage text | Changed for five leaves, see [Sync providers](#sync-providers) |
| Completing `__complete` itself | `kinko __complete __complete -` lists the flags in another order than Go. Nobody types it, and it needs an extra node |
| Failure of `GetFullPathNameW` | Always prints `invalid argument`. Go prints the system text. No path from a command line is known to cause it |
| `test-coverage`, `tidy`, `fmt` | Removed, see tasks |
| Homebrew output | `.raven/homebrew` instead of `dist/homebrew`, for build and render, because `dist/` stays untouched |
| Working directory | Go's `$PWD` rule is kept, because path scopes depend on it |

### Documentation (D10)

| File | Change |
|---|---|
| `README.md` | Install, build, test and version sections; replace "Go TLS security baseline" with bws's statement |
| `design-docs/specs/command.md` | Source of truth is `src/cli/commands.odin`; exit codes; `--provider` and `sync.provider`. The `exec` example `-- go test ./...` becomes `-- ./run-tests.sh` |
| `design-docs/specs/architecture.md`, `notes.md`, `design-bws-sync.md` | Go package names and commands |
| `AGENTS.md`, `CLAUDE.md`, `impl-plans/README.md` | Active Go instructions |
| `.agents/skills/release-workflow`, `.agents/skills/impl-plan`, `.agents/agents/*`, `packaging/homebrew/README.md` | Odin build and release commands, new output directories |

Dated review documents and completed plans stay as history. `tests/repository_policy.py` rejects `go build`, `go test`, `go run`, `go install` and `cmd/kinko` in the active files listed above. There are no exceptions: the one legitimate use, an example of a user command, is changed as above.

## Shared interfaces

### Offers

| To | Interface |
|---|---|
| All | `src/app`, `src/fault`; handler convention; `flag_changed`; `tests/fixture`; differential runner with scenario format; build tasks |
| secrets-shell | Changed markers for `--value` and `--path`, raw `exec` words, the snapshot for child environments |
| sync-run | Parsed values in its own option structs, per leaf as in the [forwarding table](#sync-and-doctor-c53-c57-g15) |
| bws, sync-plan, sync-run | `Services.providers`, provider arguments with changed markers, and the rules for `choose_provider` |

### Needs

| From | Interface |
|---|---|
| vault | `storage.load_bootstrap_data_dir`, `storage.validate_bootstrap`, `storage` for `tests/errno_vectors` |
| All handler areas | Scenario files under `tests/scenarios/<work-package>/` |
| session-admin | Handlers for `init`, `unlock`, `lock`, `status`, `explosion`, `config`, `password change`, `migration`, `doctor`; in-memory secret store |
| secrets-shell | Handlers for `set`, `set-key`, `get`, `show`, `delete`, `copy`, `move`, `profile list`, `export`, `import`, `exec`, `path prune-missing`, `direnv export`, `hook`; hook shell normalisation; child status in `Error.code` with Go's text |
| folder-archive | Folder handlers with codes 11, 12 and 13, keeping existing codes; `backup`, `restore`; fake backend |
| bws | `bws.DESCRIPTOR` with all seven leaves: `check_args` is the transport selection with kind `Secure_Mutation_Unavailable`, `doctor` the BWS doctor. For `bootstrap` only `--project-id` is read, for `reset` nothing. `src/provider` with `Descriptor`, `Leaf`, `Option` and the choice procedures. Fake `bws` |
| sync-run | Calls `choose` and `check_foreign_args`, before authentication if `--provider` is given and after it otherwise, and prints the notice. Changes T55:161 |
| sync-plan | Selector normalisation, path map parsing and validation, conflict policy and resolution types |
| sync-run | Seven handlers and option structs, retry policy, delete, resume and progress parsers |

## Usage Examples

```bash
work=$(mktemp -d)
bin/kinko --kinko-dir "$work/data" --config "$work/bootstrap.toml" version
bin/kinko __complete sync pu
mise run test:parity
python3 -B tests/cli_differential.py --seed 7 --cases 1800
python3 -B tests/differential.py --scenarios tests/scenarios/admin
```

## References

See `design-docs/references/README.md` for external references.

- [Workflow constraints](../../.riela/workflows/kinko-odin-migration/CONSTRAINTS.md)
- [Migration plan](../../impl-plans/active/odin-migration.md)
- [CLI specification](command.md)
