# Odin Secrets and Shell Commands

Design of scope resolution, secret mutations, display, pruning, shell import and export, direnv, hooks and `exec` for the Go to Odin migration.

## Overview

Shared names, owners, signatures, errors and test paths are fixed by the [migration contract](design-odin-migration.md). It wins where this document differs.

| Item | Value |
|------|-------|
| Area | `secrets-shell` |
| Go sources (`git show main:internal/kinko/FILE`) | `copy.go`, `direnv.go`, `hook.go`, `move.go`, `path_prune_missing.go`, `runtime_display.go`, `runtime_io_commands.go`, `runtime_mutation.go`, and the scope helpers of `runtime_admin.go` (G39) |
| Matrix rows | C20 to C43, E05, E06, F14, G17, G18, G28, G31, G35, G40, G41, G42 |
| Suites | T13, T14, T22, T26, T29, T37, T38, T39, T40, T41, T42, T44 (158 tests) |

The Go source stays the specification. This document fixes what the Go source does not say: the Odin shape, the library behaviour that differs, and the order of checks that decides which error wins. Where a rule is not repeated here, follow the named Go function.

Statements marked **confirmed** were checked with small programs with the oracle `kinko-go`, or with the Go package of `main` in a temporary copy with an in-memory keyring, always on a temporary vault. The programs were deleted. The platform was darwin arm64. Linux was only type-checked. Of Windows, the pure path and command-line rules were compared with Go's Windows source compiled on macOS, and the start call was type-checked. No Windows program was run.

## Technical Details

### Packages

| Package | Files | Imports |
|---------|-------|---------|
| `src/secrets/envkey` | `envkey.odin` | nothing (extracted to Lean) |
| `src/secrets/keys` | `keys.odin`: `validate_env_key` with its texts | `envkey`, `fault`, `gostd` |
| `src/secrets` | `scope`, `validate`, `mutation`, `copy`, `move`, `display`, `profile`, `prune` (`.odin`) | `keys`, `vault`, `storage`, `session`, `input`, `app`, `fault`, `gostd`, `secret` |
| `src/shell` | `codec`, `import_scan`, `import_export`, `exclude`, `direnv`, `hook`, `exec` (`.odin`) | `secrets`, `process`, and the imports of `secrets` |
| `src/process` | `lookup`, `env`, `windows_rules`, `start_posix`, `start_windows`, `signal_darwin`, `signal_linux` (`.odin`), and the files of the [bws design](design-odin-bws.md#packages) | `fault`, `gostd`, `secret` |

- `shell` imports `secrets`, never the reverse. Neither imports the command-line package or slap. The CLI fills the option structs below and calls one handler per leaf.
- The codec and the import scanner (`codec`, `import_scan`, `exclude`) need no vault. They are written first, by the package `shell-codec`.
- [exec](#exec-c43-e06) describes lookup, environment, start and wait. This code is `src/process`, because the key store, folders and BWS use it too. `src/shell/exec.odin` holds only the selection and the handler.
- Helpers that reproduce the Go library belong to `src/gostd` of the [vault design](design-odin-vault.md).
- Each file stays below 1000 lines. Platform files use build tags. `windows_rules.odin` has none: its rules are pure and tested on every platform. Odin takes only a `_windows` at the end of the name as a tag (**confirmed**).

### Data model and ownership

`vault.Vault_Data` belongs to the vault area. This area relies on this shape:

```odin
Vault_Data :: struct {
    profiles: map[string]map[string]map[string]string, // profile, path, key
    shared:   map[string]string,
}
```

Scopes are named by `vault.Scope_Ref` and changed only with `vault.find_scope`, `ensure_scope`, `put_secret`, `remove_secret` and `remove_scope`. Views, in `src/secrets/scope.odin`:

```odin
Entry :: struct { key, value: string } // both borrowed from vault.Vault_Data

scope_view      :: proc(scope: ^vault.Scope, allocator: mem.Allocator) -> ([]Entry, mem.Allocator_Error) // nil: empty
merged_view     :: proc(data: ^vault.Vault_Data, profile, path: string, allocator: mem.Allocator) -> ([]Entry, mem.Allocator_Error)
lookup          :: proc(data: ^vault.Vault_Data, profile, path, key: string) -> (value: string, found: bool)
stored_profiles :: proc(data: ^vault.Vault_Data, allocator: mem.Allocator) -> ([]string, mem.Allocator_Error)
```

Rules:

1. **One owner.** `vault.Vault_Data` owns every key, value, profile and path string. Handlers load it with the allocator of a `secret.Arena`. `vault.put_secret` clones, so callers may pass borrowed text. `vault.destroy_vault` and then `secret.arena_destroy` wipe and free everything. Nothing in this area frees a single secret string.
2. **Views borrow.** The caller owns only the `[]Entry` slice. A view is invalid after the next mutation or `destroy`.
3. **Rendered plaintext** (`show --reveal`, `export`, `hook enter`, the import summary with values, child environment) is built in a second `secret.Arena` of the handler. Both arenas use `Host.backing`. The arena is wiped before the handler returns, on every path.
4. Import text, `set` lines and password bytes live in a secret arena as well. Error messages never point into it: they are cloned into the command arena and must not contain a value.
5. Handlers return a `fault.Error`. `cli.run` clones it out of the command arena.
6. Cleanup is deferred directly after each successful acquisition, in the order lock, DEK, vault data. Odin runs `defer` in reverse, so data and DEK are wiped first and the lock is released last.

Sorting is `slice.sort` on strings. This is byte order, as in Go (**confirmed**).

Scope semantics:

- `merged_view`: shared first, local overrides. `lookup`: local first, then shared.
- `ensure_scope` creates the profile and path maps. `set` and `copy` with a local target create them. `set --shared` and imports without repository keys must not.
- Removing the last key with `delete KEY` or `move` leaves the empty map in place. `delete --all` removes the path entry but keeps the profile, so `profile list` still shows it. `delete --all --shared` empties `shared`, and the vault encoder omits it.

### Go-compatible helpers

Several areas need these rules, so they have one owner, `src/gostd`. The table lists what this area relies on and why the obvious core call does not do. `getwd` belongs to the CLI, which also fills `rt.env.cwd`.

| Helper | Go rule | Core call (confirmed) |
|--------|---------|-----------------------|
| `gostd.quote`, here `go_quote(s)` | `strconv.Quote`, used for every `%q` and for scope titles | `%q` in `core:fmt` writes ESC as `\e` and escapes combining marks, which occur in macOS NFD paths |
| `gostd.clean_path(p, allocator)` | `filepath.Clean` | `os.clean_path` equals Go on POSIX only (400,000 cases). Its Windows branch is wrong, see [Path rules](#path-rules) |
| `gostd.is_abs_path(p)` | `filepath.IsAbs` | `os.is_absolute_path` equals Go on POSIX only |
| `gostd.dir_path(p, allocator)` | `filepath.Dir`, used for `DIRENV_DIR` | `os.dir` is wrong on POSIX too: it returns an empty string where Go has `.` |
| `gostd.abs_path(rt.env.cwd, p, allocator)` | `filepath.Abs`, see [Absolute paths](design-odin-cli-delivery.md#absolute-paths) | `os.get_absolute_path` resolves symlinks and fails for missing paths |
| `getwd` | `os.Getwd` with `$PWD` on POSIX | `os.get_working_directory` ignores `$PWD`: scope keys of existing vaults under symlinked directories would no longer match |
| `fields(s)` | `strings.Fields`, as `strings.fields_proc(s, strings.is_space)` | `strings.fields` also splits at U+200B, U+200E, U+200F and U+FEFF |
| `gostd.trim_space` | `strings.TrimSpace` | `strings.trim_space` gives the same result for all runes, including the four above. The areas use the `gostd` name so that there is one rule |
| `to_lower` | `strings.ToLower` | `strings.to_lower` is equal for all runes |
| `gostd.errno_text(code, buffer)` | `syscall.Errno.Error` | libc texts are not those of Go |

`errno_text` on macOS and Linux reads static tables copied from Go's `syscall/zerrors_*` files and never calls `strerror` or `strerror_r`. A number without a text gives `errno N`. The last entry depends on the processor as well as the system:

| Target | Last entry |
|--------|------------|
| darwin amd64 | 105 `previous owner died`; 106 is `errno 106` |
| darwin arm64 | 106 `interface output queue is full` |
| linux amd64 | 132 `operation not possible due to RF-kill`; 133 is `errno 133` |
| linux arm64 | 133 `memory page has hardware error` |

On Windows the text is that of `FormatMessageW` with the flags `FROM_SYSTEM`, `ARGUMENT_ARRAY` and `IGNORE_INSERTS` into 300 UTF-16 units, language 0x0409, then language 0, else `winapi error #N`. Trailing CR and LF are removed, the case is kept. The result is cloned into the command arena when it becomes part of a message.

#### Path rules

`os.clean_path` and `os.is_absolute_path` must not be used in this area. On Windows they decide differently from Go (read in `core/os/path_windows.odin`, Go results **confirmed**):

| Input | Go | Core on Windows |
|-------|----|-----------------|
| clean `C:` | `C:.` | `C:` |
| clean `C:a\..\..\b` | `C:..\b` | `C:b` |
| clean `a\..\c:` | `.\c:` | `c:` |
| clean `\a\..\??\c:\x` | `\.\??\c:\x` | `\??\c:\x` |
| absolute `\foo`, `\\i\..\c$`, `CON` | no | yes |
| absolute `\\server\share` | yes | yes, because of the first separator alone |

```odin
package gostd
volume_name_len :: proc(p: string) -> int // 0 on POSIX
is_abs_path     :: proc(p: string) -> bool
dir_path        :: proc(p: string, allocator: mem.Allocator) -> (string, mem.Allocator_Error)
```

Each has a `_posix` and a `_windows` version, like `clean_path`. All versions are pure, have no build tag and are tested on every platform; the plain name selects one with `when`.

- **`is_abs_path_posix`**: the first byte is `/`.
- **`is_abs_path_windows`**: `n = volume_name_len_windows(p)`. No if `n` is 0. Yes if the first two bytes are separators. Otherwise yes exactly if a separator follows at `n`. Both `\` and `/` are separators. Reserved device names have no special rule.
- **`volume_name_len_windows`**: port `volumeNameLen` with `validVolumeNameLen`, `pathHasPrefixFold`, `uncLen` and `cutPath` from Go's `internal/filepathlite/path_windows.go`. A volume with a `..` element has length 0, so `\\i\..\c$` is not absolute.
- **`dir_path`**: port `Dir` from `path.go`. The volume part of the result has its `/` changed to `\` on Windows.
- **`clean_path_windows`**: port the lazy buffer of Go literally, including when it is allocated and that `postClean` reads the whole buffer, not only the used part. Two shorter versions failed: `:c:/x/..` gives `.\:c:`, and `/??host\..` gives `\.\` because Go still sees the overwritten bytes.

An Odin prototype of the four Windows rules and of the POSIX versions of `is_abs_path` and `dir_path` gave Go's result for 400,000 generated paths, with no difference.

`go_quote` rules:

- `"` and `\` get a backslash. `\a \b \f \n \r \t \v` use their short form.
- Bytes below 0x20, 0x7f and every byte of invalid UTF-8 become `\xNN` in lower case.
- A printable rune is copied. Others become `\uNNNN` or `\UNNNNNNNN`.
- Printable means U+0020, or `unicode.is_graphic(r)` without U+00A0, U+1680, U+2000 to U+200A, U+202F, U+205F and U+3000.

This version matched Go for all 1,112,064 runes and 20,000 random byte strings.

### Environment key validation

`src/secrets/envkey` holds the proven kernel. `keys.is_env_key` folds `key_step` over the bytes and accepts exactly when the result is `.Valid`. The import scanner uses this allocation-free check to return a fixed diagnostic. `validate_env_key` uses the same check when returning a quoted key is appropriate.

```odin
Key_State :: enum u8 { Empty, Valid, Invalid }
is_start :: proc(b: u8) -> bool { return (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || b == 95 }
is_part  :: proc(b: u8) -> bool { return is_start(b) || (b >= 48 && b <= 57) }
key_step :: proc(state: Key_State, b: u8) -> Key_State
// Empty + start -> Valid, Valid + part -> Valid, everything else -> Invalid
```

`keys.validate_env_key(key, allocator) -> fault.Error`, with the alias `secrets.validate_env_key`, has these texts: `environment key must not be empty`, `invalid environment key %q`. Every other place that names a key in an error uses this procedure. Assignments are the exception: they must not echo input (see `set`).

### Errors and exit codes

Errors are `fault.Error`. The CLI prints the text and a newline on stderr.

| Code | Used here for |
|------|---------------|
| 1 | all errors without another code |
| 10 | failed password check of `show --all-scopes` and `delete --all` |
| 11 | policy: shell name, exclusion, disclosure and import input, hook tracking |
| 12 | mutation lock not available |
| 13 | load, save, read or write failure in `delete`, `export`, `import`, `direnv`, `hook` |
| 14 | invalid password metadata in `show --all-scopes` |
| child | `exec` returns the code of the child, 255 after a signal |

Error text by command when the lock or the vault fails. "Original" is the text of the lower layer.

| Command | Lock fails | Load of session or vault fails | Save fails |
|---------|-----------|----------------------|------------|
| `set`, `set-key`, `copy` | 12 `Vault mutation in progress.` | 1, original | 1, original |
| `move` | 12 `Vault mutation in progress.` | 1, original | 1, original |
| `delete` | 12 `Vault mutation in progress.` | 13 `Failed to load vault.` | 13 `Failed to save vault.` |
| `import` | 12 `vault mutation in progress: ` + original | 13, original | 13, original |
| `path prune-missing` | 1 `vault mutation in progress: ` + original | 1, original | 1, original |
| `get`, `show`, `profile list`, `exec` | not used | 1, original | not used |
| `export`, `direnv export`, `hook enter` | not used | 13, original | not used |

Every failure to acquire the lock counts as "lock fails", not only contention.

Password checks print `Re-enter password: ` on stderr. Their errors differ by command:

| Cause | `show --all-scopes` | `delete --all` | `path prune-missing` |
|-------|---------------------|----------------|----------------------|
| empty input | 1 `empty secret not allowed` | 10, same text | 1, same text |
| metadata not readable | 1 `cannot verify password: ` + original | 10, same text | 1, same text |
| wrong password | 10 `password verification failed` | 10, same text | 1, same text |
| invalid metadata | 14 `vault password metadata is invalid` | 10, same text | 1 `password verification failed` |

### Slap command types and compatibility layer

The CLI area owns the typed tree. The leaves of this area need these fields. `--yes` has the short form `-y`.

| Leaf | Positionals | Flags | Handler |
|------|-------------|-------|---------|
| `set` | any | `shared` | `secrets.set` |
| `set-key` | any, checked by the handler | `shared`, `value` with presence | `secrets.set_key` |
| `get` | exactly 1 | `reveal` | `secrets.get` |
| `show` | any, ignored | `reveal`, `all-scopes` | `secrets.show` |
| `delete` | any, checked by the handler | `shared`, `all`, `yes` | `secrets.delete_secret` |
| `copy local-to-local` | exactly 1 | `from-path`, `overwrite` | `secrets.copy` |
| `copy local-to-shared`, `copy shared-to-local` | exactly 1 | `overwrite` | `secrets.copy` |
| `move local-to-shared`, `move shared-to-local` | exactly 1 | `overwrite`, `yes` | `secrets.move` |
| `profile list` | 0 | none | `secrets.profile_list` |
| `path prune-missing` | 0 | `all-profiles`, `yes`, `json` | `secrets.prune_missing` |
| `export` | at most 1 | `with-scope-comments` (default true), `shared-only`, `exclude` repeatable | `shell.export_scopes` |
| `import` | at most 1 | `file`, `yes`, `confirm-with-values`, `allow-shared` (default true) | `shell.import_scopes` |
| `direnv export` | at most 1 | as `export` | `shell.direnv_export` |
| `hook enter`, `hook leave` | at most 1 | none | `shell.hook_enter`, `shell.hook_leave` |
| `exec` | raw words, not a slap field | `all`, `env` | `shell.exec` |

The groups `copy`, `move`, `profile`, `path`, `direnv` and `hook` print help with code 0 when called alone. An unknown child fails with `unknown command "x" for "kinko copy"`, code 1. The no-positional leaves use the same text, for example `unknown command "x" for "kinko profile list"`.

The user's argv never goes to `slap.parse` directly. The layer parses it with pflag's rules and gives slap a canonical list. What slap does, and what the layer has to supply (**confirmed** by running slap):

| Slap behaviour | Needed |
|----------------|--------|
| Every empty flag value is rejected, both `--flag=` and `--flag ""`, and also an empty word after `--` | see [Empty values](#empty-values) |
| `--` without a following word is an error | `exec --all --` must reach the handler |
| No presence information | markers for `--value`, `--path` and `--profile` |
| `-y` is an unknown flag | map `-y` to `--yes`, with Go's rules for combined and valued short flags |
| `exec --env A node --env B` takes the flag of `node` | see [Words of exec](#words-of-exec) |
| `--exclude A,B --exclude C` gives `["A,B", "C"]` | the flag parser reads each occurrence as one CSV record and appends the items |
| `--with-scope-comments=false` works with `default:"true"` | nothing |
| Flat commands only | groups and their help |

#### Empty values

An empty string is a legal value in Go, in both spellings, and it is not the same as an absent flag. The CLI layer covers all string and list flags and all positionals, not only `--value`. Results of the Go program (**confirmed**):

| Input | Result |
|-------|--------|
| `set-key K --value ""`, `--value=` | stores an empty value |
| `export --exclude ""`, `--exclude=`, also next to other `--exclude` flags | adds no item |
| `copy local-to-local K --from-path ""`, `--from-path=` | `copy local-to-local requires --from-path` |
| `exec --env "" -- cmd`, `--env=` | `exec requires secret selection: use --all or --env KEY[,KEY...]`. With `--all` it is accepted |
| `import --file ""`, `--file=` | reads stdin, as without the flag |
| `export ""`, `import ""` | 11 `unsupported shell ""` |
| `direnv export ""` | 1 `shell name must not be empty` |
| `hook enter ""` | same as `bash` |
| `get ""`, `delete ""`, `set-key "" --value x` | `environment key must not be empty` |
| `copy local-to-shared ""` | `copy requires a key or *` |
| `set ""` | `invalid assignment (expected KEY=VALUE)` |

`core:flags` rejects empty values. The CLI layer therefore gives slap every text value with one leading `=` and removes it after parsing, see [canonical argv](design-odin-cli-delivery.md#canonical-argv). Handlers only ever see the empty string.

#### Words of exec

`exec` reads flags as pflag does with interspersed parsing off:

1. Read flags from the left. A flag that needs a value takes the next word, whatever it is. `exec --env -- tool` therefore selects the key `--` and fails with `invalid environment key "--"`. A search for the first `--` alone would be wrong.
2. Stop at the first `--` in flag position and drop this one word, or stop at the first word that is empty, is `-`, or does not start with `-`, and keep it.
3. Everything after that point is the child command. It is not read again, not even for `--` or `--help`.

The rest is handed to the handler as `Exec_Options.cmd_args: []string`, a subslice of argv. It does not pass through slap: the slap type of `exec` has only `all` and `env`, and slap gets only the canonical flags. An empty rest is an empty slice.

| Input after `exec --all` | `cmd_args` | Go result (confirmed) |
|--------------------------|------------|-----------------------|
| nothing, or `--` | empty | `exec requires command after flags` |
| `-- ""`, or `""` | `[""]` | `exec: no command` |
| `-- sh -c S _ ""` | `["sh", "-c", S, "_", ""]` | the child gets the empty word |
| `-- --tool` | `["--tool"]` | `exec: "--tool": executable file not found in $PATH` |
| `-- -- sh` | `["--", "sh"]` | `exec: "--": executable file not found in $PATH` |
| `sh -- --all ""` | `["sh", "--", "--all", ""]` | the child gets all three words |

#### Order of checks

The order is fixed: flag syntax, positional count (`accepts 1 arg(s), received N`, `accepts at most 1 arg(s), received N`), preflight of the global options, then the handler. Exceptions:

- `set-key` and `delete` check their own arguments after preflight.
- `hook enter` checks the shell name before preflight.
- `hook leave` has no preflight. It must work with a locked or missing vault and an invalid bootstrap file.
- `path prune-missing` rejects `--all-profiles` with an explicit `--profile` after preflight: `path prune-missing cannot combine --all-profiles with explicit --profile`. `KINKO_PROFILE` does not count as explicit.

### Secret commands (`src/secrets`)

All handlers have the form `proc(h: ^Host, o: X_Options) -> fault.Error`. `Host` and the option structs are in the [contract](design-odin-migration.md#handlers). Data directory, scope, `force`, `confirm` and streams come from `h.rt`.

#### set and set-key (C20, C21)

1. Parse all assignments before the lock is taken. Go: `parseSetAssignment`, `parseSetAssignmentsFromReader`.
2. Lock, DEK, load, `vault.put_secret`, save, print.

- Split at the first `=`. The key is trimmed. Of the value only trailing `\r` bytes are removed. This also applies to `set-key --value`.
- Errors never contain the input: `invalid assignment (expected KEY=VALUE)`, `invalid environment key in assignment`. From stdin they get the prefix `invalid assignment at line N: `.
- The result line lists keys in first-seen order, joined with `,` and followed by ` set`. A repeated key keeps its place and the last value wins.
- Without arguments stdin is read line by line. Lines are trimmed, blank lines skipped, and the first bad line fails without waiting for EOF. A terminal gives `set requires at least one KEY=VALUE argument when stdin is interactive`, no assignment gives `set requires KEY=VALUE input`.
- A line may have 4,194,303 bytes, counted without `\n` but with `\r`. A longer one fails with `set: input line exceeds maximum size of 4194304 bytes (line N): bufio.Scanner: token too long`. The reader stops at the limit and does not buffer more.
- `set-key`: any number of arguments other than one gives `set-key requires a key`; a key with `=` gives `set-key expects key only (without '=')`; then the key is validated. Without `--value` one line of stdin is trimmed and used, and an empty one fails with `set-key requires --value or stdin value`. An explicit empty value is valid.

#### get and show (C22, C23)

- `get`: validate, load, `lookup`. A missing key is `secret not found`, code 1, with empty stdout. The disclosure guard runs after the lookup and only with `--reveal`. Without it the output is `********`.
- `show`: load, then guard if `--reveal`, then print. Format as in `runShowWithOptions`. Two empty scopes print nothing. The path in `# path=` is raw.
- `show --all-scopes`: password first, then guard, load, path normalisation and output. The DEK comes from the password, so it works with a locked session. The order means that a wrong password is reported even when the redirect guard would fail too.
- Stored paths are normalised with `normalize_stored_path`: `normalize_path_input`, the empty check, `gostd.is_abs_path`, then `gostd.abs_path`. On Windows `\foo`, `C:foo` and `CON` are therefore relative, and `\\server\share` is accepted. Bad data fails before any output: `cannot render all scopes: stored path %q is invalid`, `cannot render all scopes: stored path %q is relative; only normalized absolute paths are supported`, and `cannot render all scopes: stored paths %q and %q normalize to the same path %q`, with the two raw paths in the order Go sorts them. Case variants are different scopes.
- The profile and `# shared` headers are always printed. Empty path scopes are omitted.

`guard_sensitive_output(h, answers, action)` is `guardSensitiveOutput`:

| stdout | `force` | `confirm` | Result |
|--------|---------|-----------|--------|
| not a terminal | false | any | `sensitive output blocked for non-tty/redirection (use --force)` |
| not a terminal | true | any | allowed, no prompt |
| terminal | any | true | prompt `Confirm <action>? [y/N]: `; declined gives `aborted` |
| terminal | any | false | allowed |

The actions are `reveal secret`, `reveal all secrets`, `reveal all scopes`, `export secrets` and `export hook secrets`. Callers in `shell` turn a guard error into code 11.

#### delete (C24)

`delete` follows the two-phase pattern, which `move` shares:

1. Load without the lock and compute the preview.
2. Prompt. The lock is not held while kinko waits for a person.
3. Take the lock, load again and check again.
4. Change, save, print, release.

Order of checks:

| Form | Order |
|------|-------|
| `delete KEY` | load, validate key, key exists, prompt, lock, reload, recheck |
| `delete --all` | load, scope not empty, list and prompt, password, lock, reload, recheck |
| `delete --all --yes` | password, load, scope not empty, lock, reload, recheck |

- Arguments: `--all` with any key gives `delete --all cannot be combined with a key`. Without `--all`, anything but one argument gives `delete requires a key or --all`.
- A decline prints `aborted` on stdout and returns 0. No password is asked after a decline.
- Every password error gets code 10 with its own text.
- Prompts, list format and texts are in `runDeleteWithOptions`. The hint `secret not found in current profile/path scope; key %q exists in shared scope (use --shared)` stays.
- Recheck failures: `key no longer exists (deleted concurrently), delete aborted: ...` and `delete aborted: scope was emptied concurrently since confirmation, please retry`.
- `delete --all` deletes the scope as it is after the reload. A key added during the prompt is deleted too, as in Go.

#### copy (C25 to C28)

`copy` has no prompt. Order: validate options and resolve `--from-path`, lock, DEK, load, compare paths, read the source, collect all conflicts, copy, save.

- An empty key gives `copy requires a key or *`, for `move` it is `move requires a key`.
- `--from-path` goes through `normalize_path_input`, `gostd.abs_path` and `gostd.clean_path`. A blank or missing one gives `copy local-to-local requires --from-path`. The same path as the target fails with `copy local-to-local source and destination paths must differ`.
- `*` selects all keys. An empty source gives `no secrets found in source scope`; a missing key gives `secret not found in source scope`.
- Conflicts are found before the first write: `destination secret already exists (use --overwrite)` for one, `destination secrets already exist: A,B (use --overwrite)` for more.
- `vault.put_secret` clones each value. Source and destination strings may be in the same arena, so the source view is built first.
- Output: `A,B copied from <source> to <destination>`, where a scope is `profile=%q path=%q` or `shared scope`. No value is ever printed.

#### move (C29 to C31)

Two-phase as above, one key, `*` is not special and fails validation as a key. `--yes` skips the prompt only, never the conflict check. A decline prints `aborted`, code 0. A failed recheck is `move aborted: source/destination state changed since confirmation, please retry: ` plus the reason. The destination scope is created only after all checks. Source removal and destination write are saved in one vault replacement.

#### profile list (C32, C33)

Prints the sorted stored profile names, one per line. Names are raw. A vault with shared keys only prints nothing.

#### path prune-missing (C34, C35)

The password is always required, before any output. With `--yes` the lock is taken before the load, and the vault is saved even when nothing is stale.

`classify_scope_path(raw) -> (state, normalized, reason)`:

| Condition, first match wins | Result |
|-----------------------------|--------|
| another raw path of the profile has the same normalised path | all of them skipped, `normalized path collision` |
| empty after `normalize_path_input` | skipped, `stored path %q is invalid` with the raw path |
| not `gostd.is_abs_path` | skipped, `stored path is relative` |
| contains NUL | skipped, `ambiguous filesystem error: stat <path>: invalid argument` |

Then `stat` decides, and `lstat` only after `ENOENT`:

| `stat` | `lstat` | Result |
|--------|---------|--------|
| directory | not called | kept, not reported |
| something else | not called | skipped, `path exists but is not a directory` |
| `EACCES`, `EPERM` | not called | skipped, `permission denied` |
| other error | not called | skipped, `ambiguous filesystem error: stat <path>: <errno text>` |
| `ENOENT` | symlink | skipped, `broken symlink` |
| `ENOENT` | `ENOENT` | candidate |
| `ENOENT` | something else | kept, not reported |
| `ENOENT` | `EACCES`, `EPERM` | skipped, `permission denied` |
| `ENOENT` | other error | skipped, `ambiguous filesystem error: lstat <path>: <errno text>` |

This table is a pure procedure over the two results, `classify_stat(path, stat, lstat: Stat_Result)`, because most `lstat` rows only occur in a race. The tests call it for every row.

- The NUL check must come before `stat`. A C `stat` stops at the NUL and would answer for another path (**confirmed**), which could delete a valid scope.
- The normalised path is that of `normalize_stored_path`. `<path>` in the reasons is the normalised path. Invalid and relative paths take no part in the collision check.
- Only `ENOENT` from both calls allows deletion. Go also deletes when `lstat` fails in another way or finds a directory that was created in between; both `lstat` error rows are therefore new (see [Deviations](#deviations)). Deletion uses the raw path, so exactly the listed entry is removed. The shared scope is never touched.
- On Windows `ENOENT` means `ERROR_FILE_NOT_FOUND`, `ERROR_PATH_NOT_FOUND` or code 53, and no permission means `ERROR_ACCESS_DENIED`. The call name in the text is that of Go's `stat_windows.go`, `GetFileAttributesEx` or `CreateFile`.
- Candidates are sorted by profile, normalised path and raw path, skipped entries by profile, raw path and reason.
- Text output is that of `renderPathPruneMissingText`. JSON has one line plus newline, uses Go's HTML escaping, and has these keys in order: `mode` (`preview` or `prune`), `pruned` or `candidates` (`profile`, `path`, `keyCount`), `skipped` (`profile`, `path`, `reason`), `totalScopes`, `totalKeys`. Empty lists are omitted. The string encoder comes from the vault area.

### Shell codecs (`src/shell/codec.odin`, F14)

`normalize_shell` trims and lowers: `posix`, `sh`, `bash`, `zsh` map to `Posix`; `fish` to `Fish`; `nu`, `nushell` to `Nu`. Otherwise `unsupported shell %q`.

| Shell | Line | Replacements in the value |
|-------|------|---------------------------|
| Posix | `export K='V'` | `'` to `'"'"'` |
| Fish | `set -gx K 'V';` | `\` to `\\`, then `'` to `\'` |
| Nu | `$env.K = "V"` | `\`, `"`, newline, CR, tab to `\\`, `\"`, `\n`, `\r`, `\t` |

`render_assignment(b: ^strings.Builder, shell: Shell, key, value: string, allocator := context.allocator) -> fault.Error` validates the key again, because the output is evaluated by a shell and the vault may hold keys written by another program. The builder holds the rendered line in secret memory. Its error uses the caller's allocator so the message survives cleanup of the builder and secret arena.

A scope title contains the profile and the path. It is written through `go_quote` without the outer quotes. Otherwise a newline in a directory name could end the comment and run as a command. T41 covers this.

#### export (C36)

Order: guard (11), shell (11), load (13), exclusions (11), filter, `--shared-only`, output. A scope without keys prints no comments either. Comment lines are `# kinko:scope=shared` with `# shared keys`, and `# kinko:scope=repo` with `# repository-specific keys (profile=P path=P)`. `--with-scope-comments=false` removes both lines.

All output is built first and written at once. An invalid stored key therefore gives an error with empty stdout, where Go had already printed some lines (see [Deviations](#deviations)).

`--exclude` is a pflag `stringSlice`. Each raw value is one CSV record:

- `core:encoding/csv` gives the same values as Go but other error positions (16,080 differences in 40,000 cases). Port Go's `readRecord` for the first record. The errors are `parse error on line L, column C: bare " in non-quoted-field`, the same with `extraneous or missing " in quoted-field`, and `EOF` for a value of blank lines only. The prefix is `invalid argument %q for "--exclude" flag: `. An empty value means no keys.
- These flag errors belong to the parsing phase, so the flag parser in `src/cli` calls `gostd.csv_first_record(raw, &items)` for each occurrence, before arity and preflight, and makes these texts. The strings belong to the allocator of `items`. The options of `export` and `direnv export` hold these items, not the raw values.
- As in `parseExcludedKeys`, each item is then split at `,` (no CSV) and trimmed; empty parts are ignored. Bad names fail with `invalid --exclude key %q: ...`. Unknown keys are not an error.

#### import (C37)

Order:

1. Shell name (11).
2. Input. With `--file` and a stdin that is not a terminal, exactly one read of at most 4096 bytes checks stdin. A byte other than ASCII whitespace fails with 11 `import accepts either --file or stdin pipe input, not both`. The read blocks on an open idle pipe, as in Go; do not replace it with a poll.
3. Parse (11, `import parse error (shell=S, line=N): reason`), then `import input contains no assignments` (11).
4. `--confirm-with-values` without a terminal on stderr, `--yes` or `--force` fails with 11.
5. Without `--yes`: the value question, the summary on stderr and the final question. Prompts use the controlling terminal when stdin is a pipe. A decline is an error here: 11 `aborted`.
6. Lock, load, `vault.put_secret` for shared then repository keys, save, `imported N keys`.

Both questions, the summary and their texts are in `runImportWithOptions` and `renderImportSummary`. A key in both scopes counts twice. Repository maps are created only when there are repository keys.

`src/shell/import_scan.odin` scans the document in linear time:

```odin
Import_Scopes :: struct { shared, repo: map[string]string } // strings in the secret arena
parse_import :: proc(shell: Shell, content: string, allow_shared: bool, secret, allocator: mem.Allocator) -> (Import_Scopes, fault.Error)
```

Go parses the joined text again for every line of a multiline value, which takes quadratic time. The Odin scanner advances through the document and scans each quoted value twice, first to validate it and size the destination, then to decode into the exact allocation. The linear scanner gave the same values and errors in 300,000 random documents for all shells. Its rules:

- A document line is trimmed. Blank lines and `#` lines are skipped. A comment that starts with `kinko:scope=` in any case, with or without a space after `#`, sets the scope to `shared` or `repo`. Other values give `invalid scope marker`; `shared` with `--allow-shared=false` gives `shared scope markers require --allow-shared`.
- Without a marker, assignments go to the repository scope.
- The logical input of a value is the trimmed first line followed by the raw text from its `\n`. Trailing blanks of the first line of a multiline value are therefore lost. Go does the same; keep it.
- Errors name the line where the assignment starts.

The line formats are those of `parseImportPosixLine`, `parseImportFishLine` and `parseImportNuLine`. The value rules are:

| Form | Rules |
|------|-------|
| Posix prefix | `export` counts only when followed by ASCII whitespace or the end. The key is trimmed and validated |
| Posix unquoted | no space or tab in the value |
| Posix `'...'` | see the next table |
| Posix `"..."` | escapes `\\`, `\"`, `\$` and backslash-backtick. Another backslash stays. The rest of the line must be blank, else format error |
| Fish | value starts with `'`. Only `\\` and `\'` are escapes, else `unsupported escape sequence`. The rest without space, tab, CR and LF must be exactly `;` |
| Nu | one line. Escapes `\\ \" \n \r \t`, else `invalid escape sequence` |

After the closing quote of a Posix `'...'` segment the scanner looks at the text up to the end of the document, first match wins (**confirmed** with Go):

| Rest after the closing quote | Result |
|------------------------------|--------|
| blank up to the end of the line | the value is complete |
| `"'"` and then `'` as the very next byte | a literal quote, then a new segment, which may span lines |
| `"'"` and then anything else: another byte, a blank, the end of the line or of the document | the assignment format error at once. No further line is read, even if the next one starts with `'` |
| `"` or `"'`, and only blanks and blank lines up to the end of the document | `unterminated quoted value` |
| anything else | `invalid single-quote sequence` |

The reasons are fixed texts and never contain input. "Format error" is `posixImportAssignmentFormatError`.

#### direnv export (C38, C39, E05)

`resolve_direnv_scope(path, direnv_dir, path_explicit)`:

1. An explicit `--path` wins.
2. Trim `DIRENV_DIR`, remove one leading `-`, trim again. Empty: use `path`.
3. Normalise it like `--path`, then `stat`. Missing: use `path`. A file: use `gostd.dir_path` of it.
4. Make it absolute with `gostd.abs_path`. Symlinks are not resolved.

Order in the handler:

1. Shell name. Without a positional it is `bash`. A positional that is empty after `trim_space` fails with code 1 and `shell name must not be empty`, before the scope is resolved and before the exclusions are checked (**confirmed** for `""`, blanks and U+3000). It must not reach `normalize_shell`, which would give code 11 and `unsupported shell ""`.
2. `resolve_direnv_scope`.
3. `export` with `force = true` and `confirm = false`. An unknown name such as `tcsh` fails here with code 11.

The options therefore keep "no positional" and "empty positional" apart: the CLI sets `shell = "bash"` only if there is no positional.

#### hook enter and hook leave (C40 to C42, E05)

- Only `bash` is accepted; an empty name means `bash`. Otherwise 11 `unsupported hook shell %q; supported shell: bash`, with the raw value.
- `enter` runs the export with `force = true` and `confirm = false`, like `direnv export` and like Go (`hook.go`), so redirected output needs no flag. The first line is `export KINKO_HOOK_KEYS='A B'`, the sorted union of both scopes. Shared and repository exports follow without comments. A secret called `KINKO_HOOK_KEYS` is always excluded.
- `leave`: split `KINKO_HOOK_KEYS` with `fields`, then validate all entries before the first byte of output, because the variable may have been changed. Errors have code 11: `invalid KINKO_HOOK_KEYS entry %q: ` plus the validation text, or plus `reserved tracking key` for the tracking name itself. Then print `unset K` sorted and without duplicates, and last `unset KINKO_HOOK_KEYS`.

### exec (C43, E06)

Order, all errors code 1:

1. Command present, else `exec requires command after flags`.
2. Load the merged view.
3. `select_exec(entries, all, env_list)`, which follows `selectExecSecrets`. A missing selection fails with `secret not found for --env key %q` even when the parent environment has that name.
4. `secrets.validate_env_key` for the key of every selected entry, in sorted order. The first bad one gives `invalid environment key %q`.
5. `look_path`, then `child_env`, then `start_child`, which checks path and arguments for NUL, then `wait_child`.

No child runs if anything before the wait fails. Step 4 is required for `--all` too: `selectExecSecrets` checks keys only for `--env`, and Go checks the rest in `runExecWithOptions`. Without it a vault written by another tool could hold the key `LD_PRELOAD=/evil.so` and move the boundary of the entry. **Confirmed** with such a key: `exec --all` fails and starts nothing, also when the command does not exist, while `exec --env A` ignores the unselected bad key. The check gives `assignment_splits` (see [Lean](#lean)) its precondition.

**`core:os.process_start` must not be used.** It runs `./name` from the current directory when the `PATH` lookup fails. This was **confirmed** with a planted file: a repository could then receive all secrets by containing a file named like a missing tool. It also loses `argv[0]`, the errno and the core-dump flag.

The replacement:

```odin
package process // exact signatures: contract, Child processes
Env_Pair     :: struct { key, value: string }
Child_Status :: struct { code: int, text: string } // text is empty for code 0
Child        :: struct { handle: uintptr }         // process ID, or the process handle on Windows
look_path   :: proc(name: string, inherited: []string, allocator: mem.Allocator) -> (path: string, err: fault.Error)
child_env   :: proc(inherited: []string, selected: []Env_Pair, secret: mem.Allocator) -> ([]string, fault.Error)
start_child :: proc(path: string, argv, env: []string, secret, allocator: mem.Allocator) -> (Child, fault.Error)
wait_child  :: proc(child: Child, allocator: mem.Allocator) -> (Child_Status, fault.Error)
```

- `src/process` does not know `secrets.Entry`; the handler turns the selected entries into `[]process.Env_Pair`, which borrow.
- `inherited` is the environment snapshot of kinko. `look_path` takes `PATH` from it, and on Windows also `PATHEXT` and `NoDefaultCurrentDirectoryInExePath`, with names compared without regard to case.
- `path` is the result of `look_path`; `argv[0]` is the name as typed. They differ for every command found through `PATH`.
- `child_env` gives `KEY=VALUE` strings on every platform. Only `start_child` converts to the native form: `[]cstring` on POSIX, one UTF-16 block on Windows. No platform type appears in a shared signature.
- `secret` is the secret arena of the handler; `start_child` builds the native strings and the block in it. `allocator` is the command arena and holds messages.
- Steps 1 to 5 up to the start run in an inner procedure that returns the `Child`. Its deferred cleanup wipes the arena, the vault data and the DEK. kinko therefore holds no plaintext while it waits for a child that may run for hours.
- `wait_child` consumes the `Child`; it is called exactly once after a successful start, and nothing that can fail stands between the two calls.

Lookup and errors, all code 1 (**confirmed** with the oracle):

| Case | Text |
|------|------|
| name is empty | `exec: no command` |
| no `/` in the name, not found, also `.` and `..` | `exec: "x": executable file not found in $PATH` |
| name is exactly `/` | `exec: "/": is a directory` |
| found through an empty or relative `PATH` entry | `exec: "x": cannot run executable found relative to current directory` |
| start failed | `fork/exec <path>: <errno text>` |
| wait failed (read in the Go source, not run) | `wait: <errno text>`; on Windows `WaitForSingleObject: ` or `GetExitCodeProcess: ` and the text |

- Go searches when `filepath.Base(name) == name`. On POSIX these are the names without `/`, and the name `/` itself, which `look_path` answers with the fixed text above. `//` and `/tmp/` go to the start call and give `permission denied` (**confirmed**).
- The search uses the `PATH` of kinko, not an injected `PATH`. An empty `PATH` has no entries; `:` has two empty ones. A candidate is `gostd.clean_path` of entry, `/` and name, with `.` for an empty entry; the relative-result error follows from `gostd.is_abs_path`. Other names with `/` go to the start call unchanged. A name with a NUL byte is never a candidate.
- A candidate is accepted as in Go's `findExecutable` (`os/exec/lp_unix.go`):
  1. `stat` works and it is not a directory.
  2. `faccessat(AT_FDCWD, path, {.X_OK}, {.EACCESS})` succeeds: accept. An error other than `ENOSYS` and `EPERM`: reject.
  3. After `ENOSYS` or `EPERM` on Linux, if real and effective user and group are equal: repeat with empty flags. This uses the older system call, which a container filter for `faccessat2` lets through, and the same rules apply. It stands for the emulation in Go's `syscall.Faccessat`.
  4. Still `ENOSYS` or `EPERM`: accept if `st_mode & 0o111` is not 0.
- The mode bits are not checked after a success of `faccessat`, because Go does not either. If root on macOS gets a success for a file of mode 0644, both programs choose it and fail with `fork/exec <path>: permission denied`. Another check would continue the search and could run a different file than Go.
- The decision is a pure procedure over `is_dir`, mode and the errno values, so that the filter cases are testable.
- An `ENOEXEC` file is an error. There is no fallback to `sh`.

Start and wait on macOS and Linux:

- Before any `cstring` conversion, `path` and every element of `argv` are searched for NUL. One found gives `fork/exec <path>: invalid argument` with the raw path (**confirmed** with Go). Without the check C would cut the text: in a probe `/bin/ec<NUL>ho` started a search for `/bin/ec`.
- The native `argv` and `envp` are `[]cstring` with a final `nil`; an empty environment is the single element `nil`. Neither may be a nil pointer.
- `pid: posix.pid_t; err := posix.posix_spawn(&pid, path, nil, nil, raw_data(argv), raw_data(envp))`. The error is the returned `Errno`; `posix.errno()` is not set (**confirmed**). It goes to `errno_text`. `pid` is valid only if `err` is 0. `posix_spawnp` must not be used.
- No file actions: the child inherits 0, 1, 2 and any other descriptor without close-on-exec, as with Go. Files opened by kinko (vault, lock) must therefore be close-on-exec.
- `start_child` has no stream parameters and ignores the streams of the runtime. In the released program these are the same descriptors, as in Go. Tests that need the output of a child use a file, see [Tests](#tests).
- Flush kinko's own output before the start.
- `waitpid` is repeated on `EINTR`. Its status goes through `process.decode_status`. A normal exit N gives code N and `exit status N` on stderr. A signal gives code 255 and `signal: <name>`, with ` (core dumped)` if the 0x80 bit is set.
- Signal names come from Go's tables for darwin and linux (`syscall/zerrors_*`), for example `killed`, `terminated`, and `signal N` for unknown numbers. The tables are given below. The linux table is the same for amd64 and arm64.
- kinko does not change signal handling. Ctrl-C reaches both processes, as in Go.

| Signals | darwin | linux |
|---------|--------|-------|
| 1 to 4 | hangup, interrupt, quit, illegal instruction | same |
| 5 to 8 | trace/BPT trap, abort trap, EMT trap, floating point exception | trace/breakpoint trap, aborted, bus error, floating point exception |
| 9 to 12 | killed, bus error, segmentation fault, bad system call | killed, user defined signal 1, segmentation fault, user defined signal 2 |
| 13 to 15 | broken pipe, alarm clock, terminated | same |
| 16 to 19 | urgent I/O condition, suspended (signal), suspended, continued | stack fault, child exited, continued, stopped (signal) |
| 20 to 23 | child exited, stopped (tty input), stopped (tty output), I/O possible | stopped, stopped (tty input), stopped (tty output), urgent I/O condition |
| 24 to 27 | cputime limit exceeded, filesize limit exceeded, virtual timer expired, profiling timer expired | CPU time limit exceeded, file size limit exceeded, virtual timer expired, profiling timer expired |
| 28 to 31 | window size changes, information request, user defined signal 1, user defined signal 2 | window changed, I/O possible, power failure, bad system call |

Environment:

1. Take the inherited entries. For a repeated name the first one counts, as in Go's `os.Environ`.
2. Append the selected entries sorted by key.
3. For equal names keep the last one, at its position. The name ends at the first `=`; if that is the first byte, at the second `=`, and it is empty if there is none. Entries without `=` stay, empty entries are dropped. On Windows names are compared after `to_lower`.
4. A NUL byte in an entry fails with `exec: environment variable contains NUL`.
5. On Windows append `SYSTEMROOT=` if no name equals it without regard to case.

Steps 2 to 5 are the pure procedure `merge_env(inherited, selected, windows: bool, secret)`, so the Windows rules are tested on every platform. `child_env` calls it with `ODIN_OS == .Windows`.

Windows. Pure rules in `src/process/windows_rules.odin`:

- `append_escape_arg`: port of Go's `appendEscapeArg`. The command line is the escaped `argv`, joined with spaces. A prototype equalled Go for 100,000 argument lists.
- `windows_env_block(entries, secret) -> []u16`: sort by name with ASCII letters in upper case, entries without `=` first; each entry ends with a zero unit and the block with one more. Without entries the block is two zero units, as in Go.
- Convert with `core:unicode/utf16.encode_string`, which replaces invalid UTF-8 by U+FFFD like Go (**confirmed**). It cuts the text silently if the buffer is short, so give it `len(s)` units. `utf8_to_utf16` of `core:sys/windows` returns `nil` for invalid UTF-8 and must not be used: a secret could disappear.
- The lookup is a port of `lp_windows.go`: `PATHEXT`, quoted `PATH` entries, `NoDefaultCurrentDirectoryInExePath`, and the relative-result error. `stat` and "same file" are injected. The not-found text says `%PATH%`. A name with a separator or a drive goes through `lookExtensions`.

System calls in `src/process/start_windows.odin`:

- `CreateProcessW` gets the resolved `path` as `lpApplicationName` and the command line as `lpCommandLine`. Never pass the command line alone: that would search the current directory.
- As in Go, the child gets the three standard handles and no other. Duplicate each valid handle of `GetStdHandle` as inheritable, put the copies in `STARTUPINFOEXW` with `STARTF_USESTDHANDLES`, and list them with `PROC_THREAD_ATTRIBUTE_HANDLE_LIST`. Core lacks this constant; declare it as `0x0002_0002`. Leave out null handles.
- After a successful `InitializeProcThreadAttributeList`, register `DeleteProcThreadAttributeList` with `defer` before anything else can fail.
- Without any handle to pass, use `bInheritHandles = false`, no attribute list, a plain `STARTUPINFOW` with `cb = size_of(STARTUPINFOW)`, and leave out `EXTENDED_STARTUPINFO_PRESENT`. The flag with a nil list makes the call fail.
- Flags otherwise: `CREATE_UNICODE_ENVIRONMENT | EXTENDED_STARTUPINFO_PRESENT`. Close the copies and the thread handle after the call. This sequence passes `odin check -vet -target:windows_amd64`.
- NUL in path or arguments gives the same text as on POSIX.
- `wait_child` uses `WaitForSingleObject` and `GetExitCodeProcess`, then closes the handle. Exit codes from 65536 on print as `exit status 0x...`.
- `core:sys/posix` has no process types for Windows (**confirmed**), so this file must not import it.

### Quint

This area has no model of its own. Its state is one vault transaction, and the vault area models lock, atomic replacement and crash; the session area models unlock and expiry. A model of the two-phase prompt would only repeat the vault model with one more read.

The tie to the real code is a set of deterministic interleaving tests instead. A scripted input runs a callback when the prompt is read. The callback takes the real lock, changes the vault and releases it. This proves that the lock is free during the prompt and that the recheck sees the change. It is done for `delete KEY`, `delete --all` and `move`, with source removed, destination created and scope emptied.

Not covered: two kinko processes in arbitrary interleavings (vault model) and fairness of the lock.

### Lean

This proof is part of the `foundation` package. Files: `proofs/extracted/EnvKey.lean` (generated by `raven-ir extract-lean src/secrets/envkey`), `proofs/EnvKeyProofs.lean`. The specification is written on numbers and does not call the implementation:

- `Start b`: 65 to 90, 97 to 122, or 95. `Part b`: `Start b`, or 48 to 57.
- `accepts key`: folding `key_step` from `.Empty` gives `.Valid`.

| Theorem | Meaning |
|---------|---------|
| `is_start_spec`, `is_part_spec` | the byte tests equal `Start` and `Part` for all bytes |
| `invalid_absorbs` | `.Invalid` is never left |
| `valid_run` | from `.Valid`, the result is `.Valid` exactly if all bytes are `Part` |
| `accepts_iff` | accepted keys are exactly a `Start` byte followed by `Part` bytes |
| `accepts_no_delimiter` | an accepted key has none of the bytes 0, 9, 10, 13, 32, 34, 35, 36, 38 to 42, 44, 59 to 62, 92, 96, 124: NUL, blanks, quotes, `#`, `$`, `&`, brackets, `*`, `,`, `;`, `<`, `=`, `>`, backslash, backtick, pipe |
| `assignment_splits` | for every value, `key ++ "=" ++ value` splits at its first `=` into this key and this value |

The last two are the reason for the proof: a stored key cannot inject shell code into `export` or `hook`, cannot break the `KINKO_HOOK_KEYS` list, and cannot move the boundary in a child environment entry.

The proof was built once with Lean 4.36.0, exit code 0. Its axioms are `propext`, `Classical.choice` and `Quot.sound`. Useful steps: `simp` with `Id.run`, `pure`, `UInt8.le_iff_toNat_le` and `UInt8.toNat_inj` for the byte tests; induction on the key for the two run lemmas; `omega` for the delimiters; `List.takeWhile_append_of_pos` and `List.dropWhile_append_of_pos` for the split.

Mutants, each of which made the proof fail (exit code 1):

| Mutant | First failing theorem |
|--------|-----------------------|
| `is_start` accepts `=` | `is_start_spec` |
| `is_part` accepts LF | `is_part_spec` |
| a leading digit is accepted | `accepts_iff` |
| `.Invalid` keeps the previous state | `invalid_absorbs` |

At least the first and the last stay in the repository as a negative check: it extracts the mutated copy and expects the proof to fail.

The loop in `keys.is_env_key`, allocation and error texts remain outside the proof. A native test compares all keys of one and two bytes with an independent table. `raven-ir check-lean` keeps the extracted file fresh.

### Tests

The Go tests keep their names and subtests in `tests/parity/secrets-shell`, `tests/parity/shell-codec` (T38 and T39 cases of the scanner) and `tests/parity/cli` (cases that call `cli.run` or test the order and number of the arguments). The matrix names the package of each case. The full list is `git show main:internal/kinko/<suite>_test.go | grep '^func Test'`.

| Suite | Go file | Tests |
|-------|---------|-------|
| T13 | `copy_test.go` | 9 |
| T14 | `direnv_test.go` | 5 |
| T22 | `hook_test.go` | 10 |
| T26 | `move_test.go` | 13 |
| T29 | `path_prune_missing_test.go` | 7 |
| T37 | `runtime_get_exec_profile_test.go` | 13 |
| T38 | `runtime_import_export_test.go` | 31 |
| T39 | `runtime_import_multiline_test.go` | 9 |
| T40 | `runtime_missing_secret_test.go` | 4 |
| T41 | `runtime_security_test.go` | 3 |
| T42 | `runtime_show_test.go` | 22 |
| T44 | `set_test.go` | 32 |
| | Sum | 158 |

Adaptations:

- Some tests call Go's old argument parsers, which the public command no longer reaches: `CopyRejectsInvalidArguments`, `MoveRejectsInvalidArguments`, `ParseGetArgs_AllowsFlagsAfterKey`, `RunProfile_RejectsExtraArgs`, `RunProfile_RejectsUnknownSubcommand`, `RunSet_RejectsValueFlagAndSuggestsSetKey`. They run through public dispatch, in the `cli` package, and expect the text the released program prints, for example `unknown flag: --value`. No second parser is written for them.
- Tests of the cobra wiring (`Run_HookCobraWiring`, `NewHookCommand_PreflightBoundary`, `Run_DirenvExportCobra_ExplicitPathFlagWinsOverDirenvDir`) test the Odin dispatch, in the `cli` package. So do T40:11, T40:40, T40:79 and T22:256.
- T37:55, T44:183 and T44:211 put a flag after an operand, and T42:502 and T42:519 pass an operand that `show` ignores. The option structs cannot express this, so these five run through public dispatch in the `cli` package, with the same assertions. The oracle also accepts and ignores the operand of `show`.
- `MissingSecretChild` is the child process of T40. It becomes a small helper program, `tests/child_helper`. As in Go it writes its result to a file whose path is an argument, not to stdout.

The child inherits the descriptors of the test process, so an in-process test cannot read its output from the runtime. A run of the kinko binary would need a session in the keychain. The helper therefore has these forms, and the test reads `OUT` after the handler returns:

| Call | Effect |
|------|--------|
| `env OUT NAME` | writes `set:<value>` or `unset` |
| `args OUT WORD...` | writes `argv[0]` and all words, each followed by a zero byte |
| `environ OUT` | writes all entries, each followed by a zero byte |
| `fd OUT N` | writes whether descriptor N is open |
| `exit N`, `signal N` | ends with that code or signal |

A missing `OUT` file also proves that no child ran. That 0, 1 and 2 reach the child is checked by the differential runner, which starts the real binary with redirected streams.
- Terminals, clocks and input are injected. The session store is in memory. No test reaches the keychain.

Additional tests:

| Subject | Check |
|---------|-------|
| `go_quote`, `fields`, CSV errors, import scanner | tables with results produced by Go, stored as data with a note on their origin |
| empty values | every row of [Empty values](#empty-values) in both spellings, through public dispatch |
| exec words | every row of [Words of exec](#words-of-exec), and `--env --`; the child is `child_helper args` |
| exec keys | a stored key with `=`, one with a leading digit: `--all` fails with code 1 and a marker file is not created; `--env` with another key works |
| direnv shell | no positional, `""`, blanks, `tcsh`: text and code; the check comes before the exclusion error |
| exec lookup | the names `/`, `//` and `/tmp/`; `argv[0]` differs from the path found; a file in the current directory with the name of a missing tool does not run; empty and relative `PATH` entries; table of the accept rule with `ENOSYS` and `EPERM` |
| exec NUL | NUL in a name with and without `/` and in an argument (call of `start_child` and `look_path`, argv cannot carry it) |
| `errno_text` | macOS and Linux, amd64 and arm64: all numbers of Go's table and the first one after it |
| POSIX path rules | Go's `cleantests`, `nonwincleantests`, `isabstests`, `dirtests` and `nonwindirtests`, and generated paths with Go's results |
| Windows path rules, on every platform | Go's `wincleantests`, `winisabstests`, `windirtests` and `volumenametests`; every row of [Path rules](#path-rules), the two `postClean` cases, `C:x`, `NUL`, `//host/share`, `\\?\UNC\h\s`. `normalize_stored_path` and the path checks of `classify_scope_path` take the rule set as a parameter and run with both |
| Windows start rules, on every platform | escape cases (empty, blanks, quotes, backslashes before a quote and at the end); `merge_env` with `Path` and `PATH`, `=C:=C:\`, missing `SYSTEMROOT`; block order and end; invalid UTF-8 |
| exec child | `argv[0]`, descriptor 3, exit codes 0, 1, 127 and 255, each signal text, non-executable and `ENOEXEC` files |
| exec environment | repeated inherited names, override, entry without `=`, entries that start with `=`, NUL in a value |
| prune | every row of the `stat` and `lstat` table through `classify_stat`; with real files: NUL path, broken symlink, `ENOTDIR`, `ELOOP`, no permission, collision |
| paths | scope of a symlinked directory with `$PWD` set equals the scope Go used |
| import quotes | every row of the single-quote table, with the escape at the end of a line, before a blank and at the end of the document |
| `set` | lines of 4,194,303 and 4,194,304 bytes, with and without `\r` |
| import speed | a value of 100,000 lines finishes in linear time (compare 10,000 and 100,000 lines) |
| allocation | each handler with an allocator that fails at step N: no leak, no partial save |
| secrets in errors | malformed `set` and `import` input with a marker string; the marker is in neither stream |
| differential | every leaf against the oracle: stdout, stderr, exit code, then the vault written by one program read by the other |

Differential runs close stdin (`</dev/null`) unless the case tests it: `import --file` waits on an inherited open pipe. Tests use `-o:none -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, and one run uses the address sanitizer.

### Benchmarks

Compare a `-o:speed` build with `kinko-go.bin`, both on the same temporary vault with an unlocked session and the real `HOME`. Ten warm-up runs, then at least 50 measured runs in alternating order; report median, 95th percentile and peak memory.

| Case | Input |
|------|-------|
| `get`, `show`, `export` | 10 keys; 10,000 keys in 100 paths |
| `set` | one key into each vault |
| `import --yes` | 10,000 lines; one value with 20,000 lines |
| `exec --all -- true` | 10 keys and 1,000 keys |

Commands that check the password are measured apart, because Argon2 dominates them.

### Deviations

| Deviation | Reason |
|-----------|--------|
| `exec --all` passes and checks selected keys in sorted order | Go uses random map order, so no caller can depend on it. With several bad keys the error names the first one |
| `export` and `hook enter` print nothing if a stored key is invalid | a partial script followed by an error could be evaluated |
| A failed write of `show`, `get` or `export` output is an error (1, 1, 13; `write output: write /dev/stdout: ` plus the errno text) | Go ignores it and returns 0 after truncated output. A closed pipe still ends the process with `SIGPIPE` |
| `prune-missing` deletes only if `stat` and `lstat` both report `ENOENT`; any other `lstat` error is reported as skipped | a directory created between the two calls, or one that can no longer be examined, must not lose its scope |
| Import scanning is linear | same results, no quadratic time |
| Old parser texts of six Go tests are replaced by the public ones | the released program never prints the old texts |

Unverified so far: execution on Linux and Windows, and prompts on a real terminal (the oracle was run without one). The implementer tests Linux in the release check. On Windows the pure rules are tested on every platform. The system calls stay type-checked only until a Windows host is available, and the matrix must say so.

### Shared interfaces

The [contract](design-odin-migration.md) has the exact signatures.

**Needed**

| From | Interface |
|------|-----------|
| foundation | `fault`, `app` with `is_terminal` and `normalize_path_input`, `gostd` with the path rules, CSV and `errno_text`, `secret`, `keys` |
| cli | Parsed options as in the leaf table; markers for explicit flags; empty values preserved in both spellings; the default shell only without a positional; `Exec_Options.cmd_args` as a subslice of argv |
| vault | `load_vault`, `save_vault`, `destroy_vault`, scope procedures, `acquire_mutation_lock`; close-on-exec for all files |
| session | `load_dek`, `verify_password` with `Password_Result` |
| input | `Answers`: one reader per command for confirmation and password; `confirm_answer`, `confirm_tty`, `read_answer_secret` |
| process | Lookup, environment, start and wait; the program `child_helper`, listed under `uses` in the check file |

**Offered**

| To | Interface |
|----|-----------|
| cli | One handler per leaf, `shell.hook_shell` |
| sync-plan | `keys.validate_env_key`, written by `foundation` |
| process | The rules of [exec](#exec-c43-e06) |

## Usage Examples

```bash
# Every run uses a temporary vault and the real HOME.
tmp=$(mktemp -d)
export KINKO_DATA_DIR="$tmp/vault" KINKO_CONFIG="$tmp/bootstrap.toml"
kinko_dev() { ./kinko --kinko-dir "$tmp/vault" --config "$tmp/bootstrap.toml" "$@"; }

kinko_dev set API_URL=https://example.test DEBUG=1
kinko_dev copy local-to-shared API_URL
kinko_dev export fish --exclude DEBUG --force
kinko_dev exec --env API_URL -- sh -c 'exit 7'   # exit code 7
kinko_dev path prune-missing --json
```

## References

- [Command interface](command.md), [architecture](architecture.md)
- [Import](design-import.md), [shared keys](design-shared-keys.md), [show all scopes](design-show-all-scopes.md), [export exclusions](design-export-exclude-keys.md), [security review](design-security-review-2026-11.md)
- [Migration plan](../../impl-plans/active/odin-migration.md), [parity matrix](../../impl-plans/active/odin-migration-parity.md)
- See `design-docs/references/README.md` for external references.
