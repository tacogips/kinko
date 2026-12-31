# Odin Migration Contract

One package layout, one owner per type and exact signatures for everything that more than one package of the Odin port uses.

## Overview

The port replaces Go `main@0e4fdef`, version 0.1.11. The 2026-12-29 platform decision keeps macOS arm64 and Linux amd64 and arm64, with native verification on macOS arm64. The [2026-12-28 Windows decision](../user-qa/pending-windows-arm64.md) still applies. Iteration 1 delivered the port. Iteration 2 adds the sync provider `iroh`, removes the code for Windows and closes A1, A2, A5, A6 and A7 of the first audit. Iteration 3 worked on A3, the timing part of A4 and A8 to A11. Iteration 4 is a small closing round for A12 to A15 and changes no Odin code, model or proof. The [plan](../../impl-plans/completed/odin-migration.md#iteration-4-acceptance-checks) has their state. Eleven area designs describe behaviour, formats, tests, models and proofs:

| Area | Design |
|---|---|
| Command line, tests, delivery | [cli-delivery](design-odin-cli-delivery.md) |
| Files, locks, vault | [vault](design-odin-vault.md) |
| Sessions, password input, administration | [session-admin](design-odin-session-admin.md) |
| Secrets and shells | [secrets-shell](design-odin-secrets-shell.md) |
| Folders, backup, restore | [folder-archive](design-odin-folder-archive.md) |
| BWS provider and child processes | [bws](design-odin-bws.md) |
| Sync planning and state | [sync-plan](design-odin-sync-plan.md) |
| Sync execution, one-shot transfers | [sync-run](design-odin-sync-run.md) |
| Provider `iroh`, peer commands, helper program | [sync-iroh](design-odin-sync-iroh.md) |
| Removal of Windows code, retained system contracts | [platform-cleanup](design-odin-platform-cleanup.md) |
| Check scheduling, repository policy | [verification](design-odin-verification.md) |

This document decides where areas meet: names, owners, signatures, errors, memory and test layout. **If an area design disagrees with it on one of these, this document wins.** On everything else the area design is the source. A signature in a code block is exact; a line with several names declares each of them with this signature. Types that only one package uses are not repeated here.

The packages for parallel work are in [`odin-migration-packages.json`](../../impl-plans/completed/odin-migration-packages.json) and the [plan](../../impl-plans/completed/odin-migration.md#implementation-packages). An implementer who needs another shared signature reports it as an integration request and does not change a file of another package.

There are two providers. `bws` is a store. `iroh` hands one batch to another device and lacks a realm, record IDs, state, `Reread`, `Write` and `Delete`. The engine knows both only through `src/provider`.

The sections up to [Shared files](#shared-files) describe the finished tree, with the additions of iterations 3 and 4. [Work packages of iteration 4](#work-packages-of-iteration-4) says who writes now and which checks run. [Iteration 2](#work-packages-of-iteration-2) and [iteration 3](#work-packages-of-iteration-3) are delivered, and their rules stay as the record.

## Technical Details

### Packages

An Odin package is a directory. "Package" below means this; a unit of work in the manifest is called a **work package**. The last column names the one that created a directory. Who may write it now stands in the manifest.

| Directory | Content | Work package |
|---|---|---|
| `slap`, `slap/kernel` | Unmodified copy of slap `eda607e` with `LICENSE` and `UPSTREAM` | foundation |
| `src/fault` | Error type, kinds, exit codes | foundation |
| `src/gostd` | Go library rules without I/O | foundation |
| `src/app` | Runtime, streams, environment, terminal check | foundation |
| `src/secret` | Wiping buffer and arena, password rules | foundation |
| `src/secrets/envkey`, `src/secrets/keys` | Key rule for Lean; the same rule with Go's error texts | foundation |
| `src/storage` | Files, locks, layout, bootstrap file | vault |
| `src/vault`, `src/vault/kernel` | Metadata, blobs, vault data, configuration | vault |
| `src/process`, `src/process/kernel` | Program lookup, child environment, start, wait, capture | process |
| `src/input` | Password, line and confirmation input | input |
| `src/session`, `src/session/kernel`, `src/session/dbus` | Token, key stores, password check | session |
| `src/admin` | `init`, `unlock`, `lock`, `status`, `doctor`, `migration`, `password change`, `explosion`, `config` | admin |
| `src/secrets` | Secret commands and scope views | secrets-shell |
| `src/shell` | Codecs and import scanner; then import, export, direnv, hook, exec | shell-codec, then secrets-shell |
| `src/folder` | Folder records, backend, lifecycle | folder |
| `src/archive`, `src/archive/kernel` | Backup and restore | archive |
| `src/sync/kernel`, `src/sync/model`, `src/sync` | Neutral planning | sync-plan |
| `src/bws/format` | BWS names, notes and state | sync-plan |
| `src/provider` | Provider interface, table type, provider choice | bws |
| `src/bws`, `src/bws/kernel` | BWS client, transport, doctor | bws |
| `src/sync/run`, `src/sync/run/durable` | Sync execution and maintenance | sync-run |
| `src/sync/run/one_shot` | Decisions of one-shot transfers | one-shot-sync |
| `src/iroh`, `src/iroh/kernel`, `src/iroh/peers` | Provider `iroh`: formats, then link, controllers and descriptor; proved decisions; device key and allow list | iroh-formats, then iroh-transfer |
| `src/peer` | Handlers of `kinko peer` | iroh-formats |
| `src/cli`, `src/cli/kernel` | Command types and parser; then options, dispatch, provider table | cli-parser, then cli |
| `src` | `main.odin` | cli |

`helper/kinko-iroh` is a Rust crate, the only one, and no Odin package. Files that end in `.rs` and Cargo files exist only there. `iroh-helper` creates it.

### Package names

Odin compares the name in the `package` line of all packages of a program, those of `core:` included, and refuses a name that occurs twice (`Duplicate declaration of 'package sync'`, confirmed). `odin check` of the package alone does not show it. So a package is declared with the last part of its directory, except here:

| Directory | Declared name |
|---|---|
| `src` | `main` |
| `src/sync` | `kinko_sync`, because `core:sync` is in every program |
| `src/archive` | `kinko_archive`, because of `core:archive` |
| `src/vault/kernel` | `vault_kernel` |
| `src/process/kernel` | `capture` |
| `src/session/kernel` | `session_kernel` |
| `src/archive/kernel` | `archive_kernel` |
| `src/sync/kernel` | `sync_kernel` |
| `src/bws/kernel` | `transport` |
| `src/cli/kernel` | `cli_kernel` |
| `src/iroh/kernel` | `iroh_kernel` |
| `src/iroh/peers` | `iroh_peers` |

- `kernel` belongs to `slap/kernel`, whose copy stays unmodified.
- Callers do not notice: the name of an import comes from its path. After `import "../sync"` one writes `sync.build_plan`, and after `import "kernel"` one writes `kernel.fits`, as in the designs (confirmed). A file that also needs `core:sync` gives one of the two another name.
- The declared name is the namespace in Lean (`SyncKernel`) and the module in Quint (`sync_kernel`) of an extracted kernel.
- A test package `tests/parity/<id>` is called `parity_<id>`, with `_` for `-`. It must not have the name of the package that it tests. Fixtures have the name of their directory, and programs and replay adapters are `main`.

### Import rules

Imports point downward. `core:` packages are allowed everywhere unless the area design forbids one.

| Package | May import from this repository |
|---|---|
| Every `*/kernel`, `sync/run/durable`, `sync/run/one_shot`, `secrets/envkey` | nothing |
| `fault`, `gostd` | nothing |
| `app` | `fault`, `gostd` |
| `secret` | `fault`, `gostd` |
| `secrets/keys` | `secrets/envkey`, `fault`, `gostd` |
| `storage` | `fault`, `gostd` |
| `vault` | `vault/kernel`, `storage`, `secret`, `fault`, `gostd` |
| `process` | `process/kernel`, `secret`, `fault`, `gostd` |
| `input` | `app`, `secret`, `fault`, `gostd` |
| `session/dbus` | `fault`, `gostd`, `secret` |
| `session` | `session/kernel`, `session/dbus` (Linux), `vault`, `storage`, `process`, `app`, `secret`, `fault`, `gostd` |
| `admin` | `session`, `input`, `vault`, `storage`, `app`, `secret`, `fault`, `gostd` |
| `secrets` | `secrets/keys`, `session`, `input`, `vault`, `storage`, `app`, `secret`, `fault`, `gostd` |
| `shell` | `secrets`, `process`, and what `secrets` may import |
| `folder` | `session`, `input`, `process`, `vault`, `storage`, `app`, `secret`, `fault`, `gostd` |
| `archive` | `archive/kernel`, `input`, `vault`, `storage`, `app`, `secret`, `fault`, `gostd` |
| `sync/model` | `sync/kernel`, `secrets/keys`, `fault`, `gostd` |
| `sync` | `sync/model`, `sync/kernel`, `fault`, `gostd` |
| `bws/format` | `sync/model`, `sync/kernel`, `secrets/keys`, `fault`, `gostd` |
| `provider` | `sync/model`, `process`, `app`, `secret`, `fault`, `gostd` |
| `bws` | `bws/kernel`, `bws/format`, `provider`, `process`, `storage`, `app`, `secret`, `fault`, `gostd` |
| `iroh/peers` | `secret`, `fault`, `gostd` |
| `iroh` | `iroh/kernel`, `iroh/peers`, `provider`, `process`, `sync/model`, `app`, `secret`, `fault`, `gostd` |
| `peer` | `iroh/peers`, `session`, `vault`, `storage`, `app`, `secret`, `fault`, `gostd` |
| `sync/run` | `sync/run/durable`, `sync/run/one_shot`, `sync`, `sync/model`, `sync/kernel`, `provider`, `process`, `session`, `input`, `vault`, `storage`, `app`, `secret`, `fault`, `gostd` |
| `cli` | `slap`, `cli/kernel` and all packages above, but `bws` and `iroh` only in `src/cli/providers.odin`. Of the iroh packages it gets only `peer` as a row |
| `src` | `cli` and all packages above except `bws`, `iroh`, `peer` and `slap` |

- The table is about direct imports. What a package reaches through others follows from the rows. `bws` for example reaches `sync/model` through `provider` and `bws/format`, but has no row for it and must not import it itself.
- Only `cli` imports slap. In `src`, only `src/cli/providers.odin` imports `bws` and `iroh`. Tests may do so too.
- `iroh` does not import `cli`, `peer`, `vault` or `sync/run`. It gets its sealed state through `Settings.private` and the vault through `Offer`.
- `admin` does not import `folder`. It gets the mount check as a procedure value, see [Handlers](#handlers).
- `src/sync` does not see the vault. `collect_local`, which reads `vault.Vault_Data`, is in `src/sync/run/collect.odin`. `Local` and `local_scope_of` stay in `src/sync`.
- `gostd` never imports `core:os` or `core:sys`.
- A row describes the finished package. Two work packages write `src/shell` and `src/cli` one after the other. The row holds for both, so the first one never has to forbid what the second one needs.
- `slap` imports only `slap/kernel`, and `slap/kernel` nothing. Both have a row, because the compiler reports them for every package that reaches `cli`.
- The table is stored once, in `tests/import_rules.json`, together with the [package names](#package-names), see [Import check](#import-check). No check file repeats it.

### Errors and exit codes

There is one error type. It replaces `storage.Error`, `app.Error` with its sentinels, and `base.Fault` of earlier drafts.

```odin
package fault

Kind :: enum u8 {
	None, Other, Out_Of_Memory,
	Not_Exist, Exist, Path_Failed,                          // file system
	Lock_Conflict, Syntax, Metadata_Invalid, Decrypt_Failed, Invalid,
	Not_Found, Credential, Locked, End_Of_Input,            // key store, session, input
	Secure_Mutation_Unavailable, Empty_Selection, Sync_State_Invalid,
}
Error :: struct {
	kind: Kind, code: int, text, cause: string, allocator: mem.Allocator,
}

EXIT_FAILURE :: 1; EXIT_AUTH :: 10; EXIT_POLICY :: 11; EXIT_LOCK :: 12
EXIT_IO :: 13; EXIT_METADATA :: 14; EXIT_CONFLICT :: 15; EXIT_PROVIDER :: 16
```

```odin
fixed   :: proc(code: int, $text: string, kind: Kind = .Other) -> Error
fail    :: proc(code: int, text: string, cause := "", kind: Kind = .Other, allocator := context.allocator) -> Error
wrap    :: proc(err: Error, prefix: string, allocator := context.allocator) -> Error // consumes err
recode  :: proc(err: Error, code: int) -> Error                                      // consumes err
clone   :: proc(err: Error, allocator: mem.Allocator) -> Error
destroy :: proc(err: ^Error)
out_of_memory :: proc(code := EXIT_FAILURE) -> Error // static text
is_path_error :: proc(err: Error) -> bool            // Not_Exist, Exist, Path_Failed
exit_status   :: proc(err: Error) -> int
```

- The ownership rules are those of the [CLI design](design-odin-cli-delivery.md#runtime-contract-srcapp-srcfault): an error owns both strings or none, and the caller owns a returned error.
- Success is the zero value. Test `err.kind != .None`.
- `storage`, `vault`, `session`, `input`, `process` and `gostd` callers return code 1. The handler chooses another code with `recode`, or replaces the message with `fail(code, "Fixed message.", err.text)` and destroys the old error.
- `fault.fail(status.code, status.text)` carries the status of an `exec` child. Codes are `int`, like the statuses of `core:os`.
- A provider returns `provider.Fault`, which wraps a `fault.Error` and adds a class. The engine decides by class, never by text.

### Memory and secrets

1. Every procedure that allocates takes an explicit `allocator`. A returned value has one owner. Its `destroy` takes a pointer, clears the value and accepts a zero value.
2. `cli.run` makes one arena and sets it as `context.allocator` for parsing and handlers. Plans, records, messages and options live there and are not freed one by one. The error is cloned out as the last step. Nothing else leaves the arena.
3. No secret enters that arena, `context.temp_allocator`, an error text or a `fmt` buffer. Secrets live in `vault.Dek`, `secret.Secret` or a `secret.Arena` on a backing allocator that is not the run arena.
4. `Vault_Data` and `Config` use the allocator they were loaded with and are wiped by `vault.destroy_vault` and `vault.destroy_config`.
5. Write the `defer` for cleanup right after each acquisition, in the order lock, DEK, data. It then runs in reverse, so the lock is released last.
6. A release in the run arena has no effect. Memory that is large or repeated per entry and ends inside a procedure therefore goes to a parameter `scratch: mem.Allocator`, never to `context.allocator`. The callee frees every block itself, also after an error, and wipes what it had to wipe before. Nothing returned points into `scratch`: a surviving string or error is cloned into the result allocator first.
7. The caller of a `scratch` parameter chooses where it lives. For many small blocks it is `runtime.heap_allocator()`, as in `src/bws/format`. For the one key derivation of 64 MiB it is a growing `virtual.Arena` that `session.verify_password` makes and destroys in the same call, because macOS keeps a freed heap block of this size resident. No arena that outlives the call is allowed as `scratch`.

```odin
package secret

Secret  :: struct { data: []byte, used: int, allocator: mem.Allocator } // data[:used] is the value
init    :: proc(s: ^Secret, backing: mem.Allocator) // empty value; allocates nothing
view    :: proc(s: ^Secret) -> string // borrowed until the next add or destroy
add     :: proc(s: ^Secret, bytes: []byte) -> mem.Allocator_Error // copies, wipes and frees the old block
destroy :: proc(s: ^Secret)

Arena           :: struct { backing: mem.Allocator, last: ^Block }
arena_init      :: proc(a: ^Arena, backing := context.allocator)
arena_allocator :: proc(a: ^Arena) -> mem.Allocator
arena_destroy   :: proc(a: ^Arena) // wipes every block, then frees it; a second call does nothing

sanitize_password :: proc(raw: string, out: ^Secret) -> fault.Error // sanitizePasswordValue, texts of the vault design
```

- Whoever declares a `Secret` calls `secret.init(&s, backing)` before the first use and writes `defer secret.destroy(&s)` on the next line. `src/input` and `sanitize_password` only fill a value that is already set up. `add` on a value without an allocator is an assertion failure; it never falls back to `context.allocator`, which is the run arena.
- Every `Host` whose handlers touch a secret has `backing: mem.Allocator`. It holds the blocks of `Secret` and `secret.Arena`, `Vault_Data`, `Config` and decrypted archives. `src/cli` fills it from `Services.backing`: the heap in the program, a tracking allocator in tests. Handlers never take the backing from the context.
- A procedure with a parameter `secret: mem.Allocator` gets an arena made on this backing.

An allocator made by `arena_allocator` points to the `Arena`. After the value is moved, for example inside a returned `provider.Batch`, only `arena_destroy` may be called on it. A resize inside the arena copies and leaves the old bytes for the final wipe. `Block` is private.

`bws.Secret_Arena`, `input.Secret`, the secret arena of secrets-shell and `vault.sanitize_password` of earlier drafts are these types and this procedure.

### Go library rules

All of `src/gostd` is written once, by `foundation`. There is no `gotext` package. The rules and vectors are in the area designs:

| Procedures | Rules |
|---|---|
| JSON, base64, `trim_space`, `is_*`, `clean_path`, `dir_path`, `errno_text`, `format_rfc3339` | [vault](design-odin-vault.md#go-library-behaviour), [error texts](design-odin-vault.md#file-system-error-text) |
| JSON writer with a `sink`, `prefix` mode of the parser | [sync-plan](design-odin-sync-plan.md#bytes), needs of that design |
| Type errors with Go type names | [vault](design-odin-vault.md#json-parser). The reader adds the names, for example those of [bws](design-odin-bws.md#needed) |
| `csv_first_record`, durations, `abs_path` | [cli-delivery](design-odin-cli-delivery.md#go-text-rules), [absolute paths](design-odin-cli-delivery.md#absolute-paths), more duration vectors in [session-admin](design-odin-session-admin.md#go-library-behaviour-to-reproduce) |
| `quote`, `quote_rune`, `quote_time` | [secrets-shell](design-odin-secrets-shell.md#go-compatible-helpers) |
| `normalize_rfc3339` | The table under "Times" in [folder-archive](design-odin-folder-archive.md#folder-records-f15). It is not strict RFC 3339 |
| `clean_slash_path` | Go's `path.Clean`, used by [folder-archive](design-odin-folder-archive.md#reading-an-archive) |

`normalize_rfc3339` follows Go's `time.Time` decoding and not the standard: it accepts a one-digit hour, `,` before the fraction, an offset hour up to 24 and an offset minute up to 60, which it carries (`+09:60` becomes `+10:00`). It cuts the fraction to 9 digits, drops trailing zeros and turns `+00:00` and `-00:00` into `Z`. It refuses `+0900`, second 60, a lower-case `t`, a space, an empty fraction, a one-digit month and an impossible day. 35 bytes of buffer suffice.

```odin
package gostd

Json_Out :: struct { buffer: []byte, used: int, sink: proc(data: rawptr, bytes: []byte), sink_data: rawptr }
json_append_raw      :: proc(out: ^Json_Out, raw: string)
json_append_string   :: proc(out: ^Json_Out, s: string, escape_html := true)
json_append_compact  :: proc(out: ^Json_Out, raw: string, escape_html := true)
json_append_indented :: proc(out: ^Json_Out, compact: string, indent := "  ")

Json_Kind   :: enum u8 { Null, Bool, Number, String, Array, Object }
Json_Member :: struct { name: string, value: Json_Value }
Json_Value  :: struct { kind: Json_Kind, raw, text: string, items: []Json_Value, members: []Json_Member }
Json_Document   :: struct { root: Json_Value, used: int, allocator: mem.Allocator, /* private nodes */ }
Json_Error_Kind :: enum u8 { None, Syntax, Type, Out_Of_Memory }
Json_Error      :: struct { kind: Json_Error_Kind, text: string, allocator: mem.Allocator }
json_parse   :: proc(doc: ^Json_Document, input: []byte, allocator: mem.Allocator, prefix := false) -> Json_Error
json_parse_borrowed :: proc(doc: ^Json_Document, input: []byte, allocator: mem.Allocator, prefix := false) -> Json_Error
json_outline :: proc(doc: ^Json_Document, input: []byte, allocator: mem.Allocator, levels: int, prefix := false) -> Json_Error
json_destroy :: proc(doc: ^Json_Document)
json_error_destroy :: proc(e: ^Json_Error)
```

`json_parse` owns decoded text. `json_parse_borrowed` may return unescaped ASCII names and values that alias the input. Both entry points own their nodes and borrow raw slices. A caller of the borrowing entry point keeps the input alive and unchanged throughout document and decoded-value use. The input owner wipes the buffer when finished, and `json_destroy` wipes the document blocks.

`json_outline` (iteration 3) borrows in the same way. It checks the whole text like the other two and reports the same errors, but only containers on the outer `levels` keep their children. The root is level 1. A deeper container has `kind` and `raw` and allocates nothing for its content. The [rules](design-odin-sync-run.md#outline-of-a-json-text) are in sync-run.

`Json_Out` has three modes: with `sink` it passes every piece on, for example to SHA-256; with `buffer` it writes there; with neither it only counts `used`. A buffer that is too short is an assertion failure, because the caller counted first.

```odin
Base64_Error  :: enum u8 { None, Corrupt, Out_Of_Memory }
base64_decode :: proc(s: string, allocator: mem.Allocator) -> (data: []byte, bad_at: int, err: Base64_Error)
base64_encode :: proc(data: []byte, allocator: mem.Allocator) -> (string, mem.Allocator_Error)

quote, quote_time :: proc(s: string, allocator: mem.Allocator) -> (string, mem.Allocator_Error)
quote_rune :: proc(r: rune, allocator: mem.Allocator) -> (string, mem.Allocator_Error)
trim_space :: proc(s: string) -> string // borrows
is_space, is_control, is_print :: proc(r: rune) -> bool
Csv_Error  :: enum u8 { None, Bare_Quote, Quote, Out_Of_Memory }
csv_first_record :: proc(raw: string, items: ^[dynamic]string) -> (line, column: int, err: Csv_Error)

errno_text :: proc(code: i32, buffer: []byte) -> string // buffer of at least ERRNO_TEXT_MIN bytes
ERRNO_TEXT_MIN :: 20
```

- `errno_text` returns a static text or writes to `buffer`: `errno N` needs up to 17 bytes.
- `csv_first_record` is Go's `encoding/csv` for one record. The flag parser in `src/cli` adds pflag's prefix to its error and calls it for each `--exclude`. The options of `export` and `direnv export` hold the items of these records, and no other code parses CSV. `src/shell/exclude.odin` then does what Go's `parseExcludedKeys` does: it splits each item at `,`, trims the parts and skips empty ones. So `--exclude '"A,B"'` excludes `A` and `B`, and an item `A, MISSING ` works too (T38:482).

```odin
is_abs_path      :: proc(path: string) -> bool
clean_path       :: proc(path: string, allocator: mem.Allocator) -> (string, mem.Allocator_Error) // filepath.Clean
clean_slash_path :: clean_path // for names that are not local files, such as archive entries
dir_path         :: proc(path: string, allocator: mem.Allocator) -> (string, mem.Allocator_Error)
abs_path         :: proc(cwd, path: string, allocator: mem.Allocator) -> (string, mem.Allocator_Error) // lexical

format_rfc3339    :: proc(unix_ns: i64, nanos: bool, buffer: []byte) -> string // UTC, borrows buffer
normalize_rfc3339 :: proc(s: string, buffer: []byte) -> (text: string, ok: bool) // borrows buffer
Duration_Error  :: enum u8 { None, Invalid, Missing_Unit, Unknown_Unit }
parse_duration  :: proc(s: string) -> (ns: i64, unit: string, err: Duration_Error) // unit borrows, for the text
duration_error_text :: proc(s, unit: string, e: Duration_Error, allocator: mem.Allocator) -> (string, mem.Allocator_Error)
format_duration :: proc(ns: i64, buffer: []byte) -> string
```

The caller owns every returned path. There is one version of each procedure, without a suffix, a volume name or `Abs_Error`.

The key rule has one place too:

```odin
package keys // src/secrets/keys
is_env_key       :: proc(key: string) -> bool
validate_env_key :: proc(key: string, allocator := context.allocator) -> fault.Error
```

`is_env_key` folds the verified kernel without allocating. The shell import
scanner uses it for fixed diagnostics that omit input. `secrets.validate_env_key`
and `model.check_key` are aliases of `validate_env_key`.

### Runtime and streams

`Global_Options`, `Input` (`file`, `stream`, `name`, `stream_eof`), `Output`, `Environment`, `Runtime` and the reading and writing rules are those of the [CLI design](design-odin-cli-delivery.md#runtime-contract-srcapp-srcfault). The procedures:

```odin
package app

env_lookup    :: proc(env: ^Environment, name: string) -> (value: string, found: bool)
home_dir      :: proc(env: ^Environment) -> (string, fault.Error) // borrows
read          :: proc(in_: ^Input, buffer: []byte) -> (n: int, err: fault.Error) // n is 0 at the end
write         :: proc(out: ^Output, bytes: []byte) -> fault.Error
write_quiet   :: proc(out: ^Output, bytes: []byte) // ignores every error, never raises SIGPIPE
destroy_input :: proc(in_: ^Input)
is_terminal   :: proc(file: ^os.File) -> bool // tcgetattr; false for nil
normalize_path_input :: proc(path: string) -> string // normalizePathInput: trim, "-/abs" becomes "/abs"; borrows
```

- `normalize_path_input` does not clean. It serves `--path`, `--from-path`, `DIRENV_DIR`, stored paths and `collect_local`. The caller continues with `gostd.abs_path` or `gostd.clean_path` as the area design says.
- A failed write of command output is `fault.wrap(err, "write output")` where a design asks for the prefix. The text is then `write output: write /dev/stdout: <errno text>`.
- Password input from `/dev/tty` or a descriptor builds an `app.Input` with a `name`. `os.new_file` is not used for such a descriptor.

### Child processes

```odin
package process

Env_Pair     :: struct { key, value: string }
Child        :: struct { handle: uintptr }
Child_Status :: struct { code: int, text: string } // code 255 after a signal; text is empty for code 0
Exit         :: struct { code, signal: int, core: bool }

look_path     :: proc(name: string, inherited: []string, allocator: mem.Allocator) -> (path: string, err: fault.Error)
find_program  :: proc(name: string, inherited: []string, allocator: mem.Allocator) -> (path: string, err: fault.Error)
merge_env, child_env :: proc(inherited: []string, selected: []Env_Pair, secret: mem.Allocator) -> ([]string, fault.Error)
helper_path   :: proc(name: string, allocator: mem.Allocator) -> (string, fault.Error) // Not_Found
start_child   :: proc(path: string, argv, env: []string, secret, allocator: mem.Allocator) -> (Child, fault.Error)
wait_child    :: proc(child: Child, allocator: mem.Allocator) -> (Child_Status, fault.Error)
decode_status :: proc "contextless" (status: i32) -> Exit
```

```odin
Request :: struct {
	path: string, argv, env: []string,
	stdin:        []byte, // nil: the null device
	timeout_ns:   i64,    // 0: no deadline
	stdout_limit: int,
}
Failure :: enum u8 { None, Start, Timeout, Too_Large, Io }
Result  :: struct {
	stdout, stderr: []byte, stderr_truncated: bool, // in the secret allocator
	failure: Failure, code: int, text: string,
}
Runner  :: struct { data: rawptr, run: proc(data: rawptr, r: Request, secret, allocator: mem.Allocator) -> Result }
run_captured :: proc(data: rawptr, r: Request, secret, allocator: mem.Allocator) -> Result // ignores data
RUNNER       :: Runner { nil, run_captured }
```

`capture_unix.odin` (macOS and Linux) takes its system calls from a table. The replay of `bws` fills it with scripted answers:

```odin
Unix_Child :: struct { pid: posix.pid_t, stdin, stdout, stderr: posix.FD } // kinko's ends of the pipes; stdin is -1 without Request.stdin
Unix_Ops :: struct {
	ctx:     rawptr,
	spawn:   proc(ctx: rawptr, r: ^Request, child: ^Unix_Child, secret: mem.Allocator) -> posix.Errno,
	poll:    proc(ctx: rawptr, fds: []posix.pollfd, timeout_ms: i32) -> (ready: int, err: posix.Errno), // -1: no limit
	read:    proc(ctx: rawptr, fd: posix.FD, buffer: []byte) -> (n: int, err: posix.Errno),
	write:   proc(ctx: rawptr, fd: posix.FD, bytes: []byte) -> (n: int, err: posix.Errno),
	close:   proc(ctx: rawptr, fd: posix.FD),
	waitpid: proc(ctx: rawptr, pid: posix.pid_t, no_hang: bool) -> (reaped: posix.pid_t, status: i32, err: posix.Errno),
	kill:    proc(ctx: rawptr, pid: posix.pid_t) -> posix.Errno, // SIGKILL
	now:     proc(ctx: rawptr) -> i64,                           // monotonic, nanoseconds
	sleep:   proc(ctx: rawptr, ns: i64),
}
os_ops            :: proc() -> Unix_Ops // the real system calls
run_captured_unix :: proc(ops: ^Unix_Ops, r: Request, secret, allocator: mem.Allocator) -> Result
unix_runner       :: proc(ops: ^Unix_Ops) -> Runner // borrows ops, which must outlive the runner
```

- On macOS and Linux `run_captured` is `run_captured_unix` with `os_ops()`. Everything that decides something is in `run_captured_unix`: the search for NUL bytes, the loop, the kernel, the repetition after `EINTR`, the texts. The table procedures make one attempt each and return the plain error number and the plain status of `waitpid`; `reaped` is 0 if `no_hang` is set and the child still runs.
- `spawn` is one step of the table: it makes the pipes, starts the child and closes the child's ends. After an error it has closed everything, and the result is `Start` with `fork/exec PATH: TEXT`. `r` is borrowed for the call, so a replay can look at `argv` and `env` there. The native copies of both are made in `secret`.
- Descriptors in `Unix_Child` are only passed back to the table. A scripted table can use any numbers, because no real call sees them.

A conversation with a child, for the helper of `iroh`, uses the same table (`piped_unix.odin`, rules in [platform-cleanup](design-odin-platform-cleanup.md#conversation-with-a-child)):

```odin
Piped_End :: enum u8 { None, Closed, Timeout, Io }
Piped :: struct { ops: Unix_Ops, child: Unix_Child } // the zero value is a stopped conversation
piped_ops        :: proc() -> Unix_Ops // os_ops() with spawn = spawn_piped
start_piped      :: proc(path: string, argv, env: []string, secret, allocator: mem.Allocator) -> (Piped, fault.Error)
start_piped_with :: proc(ops: Unix_Ops, path: string, argv, env: []string, secret, allocator: mem.Allocator) -> (Piped, fault.Error)
piped_now        :: proc(p: ^Piped) -> i64
piped_read       :: proc(p: ^Piped, out: []byte, deadline: i64) -> Piped_End  // fills out
piped_write      :: proc(p: ^Piped, bytes: []byte, deadline: i64) -> Piped_End // sends all
stop_piped       :: proc(p: ^Piped, grace_ns: i64) -> Exit // reaps on every path; a second call does nothing
```

- A deadline is a point on the clock of `piped_now` and belongs to one call. A result other than `None` does not end the child. The caller does, with `stop_piped`, usually by `defer` right after the start.
- `helper_path` looks beside the real file of the running program, then in `../libexec`. It has no override, because the helper receives a private key.
- Lookup, environment and status texts are those of [secrets-shell](design-odin-secrets-shell.md#exec-c43-e06). Capture and deadline rules are those of [bws](design-odin-bws.md#child-processes). The writing of `stdin` is described in [folder-archive](design-odin-folder-archive.md#needed).
- `exec`, `/usr/bin/security`, `hdiutil`, `bws` and `kinko-iroh` all use this package. Nobody calls `os.process_start`, `os.process_wait` or `posix.WEXITSTATUS`. `decode_status` is the one mask for Darwin.
- `poll`, `read`, `write` and `waitpid` are repeated after `EINTR`. kinko closes the child's ends of the pipes after the start, and `run_captured` returns only after the child was reaped. EPIPE on the child's input is no failure.
- The combined output of `security` that go-keyring reads is `stdout` followed by `stderr`.

### Storage and vault

Types and procedures are those of the [vault design](design-odin-vault.md), with `fault.Error` in every signature. Additions and decisions:

- `src/storage/tree.odin` has `list_dir`, `remove_tree`, `Stat`, `lstat`, `stat`, `make_dir`, `make_dirs`, `contains`, `File` and the `file_*` procedures with the signatures of [folder-archive](design-odin-folder-archive.md#needed). `lstat_kind` is gone; use `lstat(...).kind`. The kinds are `File_Kind :: enum u8 { Other, Regular, Directory, Symlink }`. The zero value is `Other`, so an unset `Stat` never passes as a file or directory; devices, FIFOs and sockets are `Other` too. `stat` never returns `Symlink`. `Step` also has `Stat`, `List_Dir` and `Truncate`.
- `backup` reads each source once into a buffer of its exact size, with the [sized read](design-odin-folder-archive.md#sized-read). No other procedure of `tree.odin` changes for it.
- `vault.v1.bin` and `config.v1.bin` are read with `read_envelope`: the bytes and errors of `read_file` with one buffer of the file size. It follows a link, as Go does, and a changed size leads to a second read and not to an error. `vault.load_encrypted` is its only caller. Every other caller keeps `read_file`. See [reading the envelope](design-odin-sync-iroh.md#reading-the-envelope).
- `storage.FOLDER_ROOT :: "folders"` is the directory that the purge accepts and `folder` uses.
- `storage.remove_empty_dir(sys, path, expected, a)` is the directory-only cleanup operation. It checks the identity recorded in `expected: storage.Stat`.
- `System.now_unix_ns` is the only wall clock and `System.pause` the only wait outside `process`.
- `vault` alone changes vault data: `Scope_Ref`, `find_scope`, `ensure_scope`, `put_secret`, `remove_secret`, `remove_scope`, `remove_profile`, `put_config`, `remove_config`.
- `vault.is_valid_machine_id` is used by `cli`, `admin` and `sync/run`. Password rules moved to `secret.sanitize_password`.
- `save_config` and `save_vault` only read their value. A `Config` whose strings are borrowed may be saved and must not be destroyed.
- `Replaced_Unsynced` always comes with an error. A caller that can undo the change does so; every other caller reports the error.

```odin
package storage // tree.odin, sys_posix.odin
READ_CHUNK :: 1024 * 1024
Read_End   :: enum u8 { Exact, Short, Grown }
open_regular    :: proc(sys: ^System, path: string, file: ^File, allocator: mem.Allocator) -> fault.Error // no link, no wait for a FIFO
file_read_sized :: proc(sys: ^System, file: ^File, size: int, allocator: mem.Allocator) -> (data: []byte, end: Read_End, err: fault.Error)
read_envelope   :: proc(sys: ^System, path: string, allocator: mem.Allocator) -> ([]byte, fault.Error) // iteration 3

package vault // sealed.odin
seal_value :: proc(sys: ^storage.System, dek: ^Dek, key: string, plain: []byte, allocator: mem.Allocator) -> (string, fault.Error)
open_value :: proc(dek: ^Dek, key, sealed: string, out: ^secret.Secret) -> fault.Error // out is initialized and empty

@(private) // crypto.odin: the body of open_blob, which passes need_aad = false
open_bound :: proc(key: []byte, blob, aad: string, need_aad: bool, allocator: mem.Allocator) -> ([]byte, fault.Error)
```

- `open_bound` borrows plain ASCII text of the envelope from `blob` with `json_parse_borrowed` instead of copying it. The caller keeps `blob` unchanged during the call. The plaintext and every error text are copies, so nothing that borrows `blob` is returned. The signatures of `load_vault`, `load_config`, `open_blob`, `open_value` and `unwrap_dek` do not change.
- `data` of `file_read_sized` belongs to the caller only after `Exact`. Every other result has wiped and released the buffer.
- A [sealed config value](design-odin-sync-iroh.md#sealed-config-value) is encrypted with the DEK inside the encrypted configuration and bound to its key name. `open_value` refuses a blob without additional data. `open_blob` keeps its behaviour for old vaults.

### Session and input

```odin
package session

Env :: struct { store: Store, sys: ^storage.System }
load_dek        :: proc(env: ^Env, dir: string, dek: ^vault.Dek) -> (state: State, err: fault.Error)
status          :: proc(env: ^Env, dir: string) -> (unlocked: bool, state: State, err: fault.Error)
lock            :: proc(env: ^Env, dir: string, warnings: ^app.Output) -> fault.Error
acquire_session_lock :: proc(env: ^Env, dir: string, held: ^storage.Lock, a: mem.Allocator) -> fault.Error
Password_Result :: enum u8 { Ok, Unreadable, Wrong, Invalid_Metadata }
verify_password    :: proc(env: ^Env, dir, password: string, dek: ^vault.Dek) -> (result: Password_Result, err: fault.Error)
verify_password_in :: proc(env: ^Env, dir, password: string, dek: ^vault.Dek, scratch: mem.Allocator) -> (result: Password_Result, err: fault.Error)
```

`verify_password` is the only form for production. It follows memory rule 7. Its metadata and its error are in `context.allocator`. Tests call `verify_password_in` with an allocator that tracks and fails. Lack of memory, also while the arena is made, gives `Unreadable` with `fault.out_of_memory()` and a zero `dek`; the callers in `src/secrets` and `src/sync/run` are not edited for it.

`Store`, `OS_Store` and the other procedures are those of [session-admin](design-odin-session-admin.md#session), with `fault.Error`. Its sentinels are the kinds `Not_Found`, `Credential` and `Locked`. `src/main.odin` owns the one `OS_Store`.

The session lock guards token publication, expiry cleanup and explicit revocation. Explosion takes it after the vault mutation lock and releases both through `storage.release_lock`.

```odin
package input

Line_Reader    :: struct { input: ^app.Input, data: [4096]byte, start, end: int }
Answers        :: struct { input: ^app.Input, reader: ^Line_Reader } // reader is nil on a terminal
Change_Options :: struct { current_stdin, new_stdin, force_tty: bool, current_fd, new_fd: int }

line_reader_destroy  :: proc(r: ^Line_Reader)
read_line            :: proc(r: ^Line_Reader, out: ^secret.Secret) -> fault.Error // End_Of_Input with the partial line
read_secret          :: proc(src: ^app.Input, stderr: ^app.Output, prompt: string, out: ^secret.Secret) -> fault.Error
read_secret_buffered :: proc(r: ^Line_Reader, stderr: ^app.Output, prompt: string, out: ^secret.Secret) -> fault.Error
read_with_confirm    :: proc(src: ^app.Input, shared: ^Line_Reader, stderr: ^app.Output, out: ^secret.Secret) -> fault.Error
read_no_trim         :: proc(src: ^app.Input, stderr: ^app.Output, prompt: string, out: ^secret.Secret) -> fault.Error
read_password_line   :: proc(r: ^Line_Reader, out: ^secret.Secret) -> fault.Error
read_change :: proc(src: ^app.Input, stderr: ^app.Output, env: ^app.Environment, o: Change_Options, current, new: ^secret.Secret) -> fault.Error
read_fd     :: proc(env: ^app.Environment, fd: int, out: ^secret.Secret) -> fault.Error
normalize           :: proc(value: ^secret.Secret) -> fault.Error
normalize_confirmed :: proc(first, second: ^secret.Secret) -> fault.Error
answers     :: proc(src: ^app.Input, reader: ^Line_Reader) -> Answers
read_answer_secret :: proc(a: ^Answers, stderr: ^app.Output, prompt: string, out: ^secret.Secret) -> fault.Error
confirm            :: proc(r: ^Line_Reader, stderr: ^app.Output, prompt: string) -> (yes: bool, err: fault.Error)
confirm_answer     :: proc(a: ^Answers, stderr: ^app.Output, prompt: string) -> (yes: bool, err: fault.Error)
confirm_tty        :: proc(src: ^app.Input, stderr: ^app.Output, prompt: string) -> (yes: bool, err: fault.Error)
```

`answers` with a terminal ignores `reader`. Otherwise it returns the given reader, which the handler owns for the whole command, so a password and a confirmation from one pipe lose no byte.

### Handlers

Every handler is `proc(h: ^Host, options) -> fault.Error`. It borrows both. `Host` belongs to the domain, `src/cli` fills it from the runtime and the services. Data directory, configuration path, scope, `force`, `confirm` and preflight mode are in `rt.opts`, already finalized.

```odin
package admin
Mount_Guard :: struct {
	data:  rawptr,
	check: proc(data: rawptr, sys: ^storage.System, data_dir: string, config: ^vault.Config, allocator: mem.Allocator) -> fault.Error,
}
Host :: struct { rt: ^app.Runtime, env: ^session.Env, mounts: Mount_Guard, backing: mem.Allocator }
```

`check` is `folder.load_records` followed by `folder.ensure_none_mounted`; `src/cli` connects them. `Mount_Guard.data` points to its `Services`, which has the backend and the backing allocator. `init` and `explosion` refuse to continue if `check` is nil. The handlers keep their names: `init(h)`, `unlock(h, Unlock_Options)`, `lock(h)`, `status(h)`, `doctor(h)`, `migration(h, Migration_Options)`, `password_change(h, input.Change_Options)`, `explosion(h)`, `config_show(h)`, `config_set(h, key, value)`.

```odin
package secrets
Host  :: struct {
	rt: ^app.Runtime, env: ^session.Env,
	path_explicit, profile_explicit: bool, // set by a flag, not by a variable
	backing: mem.Allocator,                // blocks of secret arenas
}
Entry :: struct { key, value: string }     // borrowed from vault.Vault_Data
scope_view      :: proc(scope: ^vault.Scope, allocator: mem.Allocator) -> ([]Entry, mem.Allocator_Error) // nil: empty
merged_view     :: proc(data: ^vault.Vault_Data, profile, path: string, allocator: mem.Allocator) -> ([]Entry, mem.Allocator_Error)
lookup          :: proc(data: ^vault.Vault_Data, profile, path, key: string) -> (value: string, found: bool)
stored_profiles :: proc(data: ^vault.Vault_Data, allocator: mem.Allocator) -> ([]string, mem.Allocator_Error)
guard_sensitive_output :: proc(h: ^Host, a: ^input.Answers, action: string) -> fault.Error
```

| Handler | Options |
|---|---|
| `secrets.set` | `Set_Options {assignments: []string, shared: bool}` |
| `secrets.set_key` | `Set_Key_Options {operands: []string, value: string, value_given, shared: bool}` |
| `secrets.get` | `Get_Options {key: string, reveal: bool}` |
| `secrets.show` | `Show_Options {reveal, all_scopes: bool}` |
| `secrets.delete_secret` | `Delete_Options {operands: []string, shared, all, yes: bool}` |
| `secrets.copy` | `Copy_Options {direction: Direction, key, from_path: string, overwrite: bool}` |
| `secrets.move` | `Move_Options {direction: Direction, key: string, overwrite, yes: bool}` |
| `secrets.profile_list` | none |
| `secrets.prune_missing` | `Prune_Options {all_profiles, yes, json: bool}` |
| `shell.export_scopes`, `shell.direnv_export` | `Export_Options {shell: string, scope_comments, shared_only: bool, exclude: []string}` |
| `shell.import_scopes` | `Import_Options {shell, file: string, yes, confirm_with_values, allow_shared: bool}` |
| `shell.hook_enter`, `shell.hook_leave` | `Hook_Options {shell: string}` |
| `shell.exec` | `Exec_Options {all: bool, env: string, cmd_args: []string}` |

- `Direction :: enum u8 { Local_To_Local, Local_To_Shared, Shared_To_Local }`. `shell` uses `^secrets.Host`.
- `shell.hook_shell :: proc(name: string, allocator: mem.Allocator) -> (string, fault.Error)` normalises the shell name. `src/cli` calls it before the preflight.
- `cmd_args` is a plain subslice of argv from the parser. It does not pass through slap, and slap's `exec` struct has only `all` and `env`.

```odin
package folder
Host   :: struct { rt: ^app.Runtime, env: ^session.Env, deps: Deps, backing: mem.Allocator }
Deps   :: struct { backend: Backend, exit: Owner_Exit }
Target :: struct { sys: ^storage.System, data_dir: string, record: ^Record, mountpoint: string, backing: mem.Allocator }
os_deps :: proc() -> Deps
load_records        :: proc(config: ^vault.Config, allocator: mem.Allocator) -> (Records, fault.Error)
ensure_none_mounted :: proc(deps: ^Deps, sys: ^storage.System, data_dir: string, records: ^Records, backing, allocator: mem.Allocator) -> fault.Error

package kinko_archive
Host   :: struct { rt: ^app.Runtime, sys: ^storage.System, backing: mem.Allocator }

package run
Host   :: struct {
	rt: ^app.Runtime, env: ^session.Env, providers: []provider.Descriptor,
	runner: process.Runner, backing: mem.Allocator, hook: Hook,
}
```

```odin
package peer
Host    :: struct { rt: ^app.Runtime, env: ^session.Env, backing: mem.Allocator }
show_id :: proc(h: ^Host) -> fault.Error
allow   :: proc(h: ^Host, name, id: string) -> fault.Error
list    :: proc(h: ^Host) -> fault.Error
revoke  :: proc(h: ^Host, name: string) -> fault.Error
```

Handlers and options of `folder`, `archive` and `sync/run` are those of their designs. `os_deps` returns the production backend and signal handling; `folder.run_command` calls `process.run_captured` with a `secret.Arena` on `Target.backing`.

### Command line

`cli-parser` delivers everything that needs no handler:

```odin
package cli
Usage_Names :: struct { push, pull, bootstrap, status, reset, reconcile, prune, doctor: string } // provider names joined with "|"
Invocation  :: struct { args: []string, defaults: app.Global_Options, names: Usage_Names, env: ^app.Environment }
Next        :: enum u8 { Run, Done } // Done: help or completion was written
parse       :: proc(in_: ^Invocation, parsed: ^Parsed, stdout, stderr: ^app.Output) -> (Next, fault.Error)
flag_changed       :: proc(p: ^Parsed, name: string) -> bool
capture_environment :: proc(allocator: mem.Allocator) -> (app.Environment, fault.Error)
default_options    :: proc(env: ^app.Environment, allocator: mem.Allocator) -> (app.Global_Options, fault.Error)
```

`cli` adds the rest:

```odin
Services :: struct {
	env:            ^session.Env,
	folders:        folder.Deps,
	providers:      []provider.Descriptor,
	runner:         process.Runner,
	backing:        mem.Allocator, // not the run arena; copied into every Host
	sync_direction: proc(h: ^run.Host, o: run.Direction_Options) -> fault.Error,
}
run :: proc(args: []string, services: ^Services, rt: ^app.Runtime) -> fault.Error
```

- `src/cli/providers.odin` has `PROVIDERS := [?]provider.Descriptor{bws.DESCRIPTOR, iroh.DESCRIPTOR}`. The order is that of names in help, completion and errors. `provider_names` is public, because `tests/cli_parse` prints the names of the same table.
- `src/cli/peer_commands.odin` has the slap structs of the group `peer`. Dispatch builds `peer.Host{rt, services.env, services.backing}`.
- `run.Direction_Options.given` is filled with `flag_changed`, so a one-shot provider can refuse an option that was typed with its default value.
- A row with `doctor == nil` is treated like an unknown name in doctor mode: 11 after the preflight.
- The leaf checks before the preflight apply to the five maintenance leaves. `push` and `pull` check `--provider` in the handler, after the preflight and before the password.
- An empty value reaches slap with a leading `=` that is removed afterwards, see [canonical argv](design-odin-cli-delivery.md#canonical-argv). The default shell applies only without an operand.

### Providers

`src/provider` owns the one provider table type, the choice of a provider and the interface. The signatures are those of the [bws design](design-odin-bws.md#the-provider-boundary); the rules and texts of the choice are those of the [CLI design](design-odin-cli-delivery.md#sync-providers).

```odin
package provider
Capability :: model.Capability // also Boundary, Attribute, Record
Mutation   :: struct { identity: model.Identity, id, name, metadata, value: string } // the engine always sets identity
Batch      :: struct { records: []Record, arena: secret.Arena }
Class      :: enum u8 { None, Rejected, Transient, Timeout, Bad_Response, Not_Found, Refused }
Fault      :: struct { err: fault.Error, class: Class, retry_after_s: i64 }
```

`bws` ignores `Mutation.identity` and copies nothing of it into argv, environment or messages.

`Provider.transfer_policy` is a separate set of permitted deletion targets. The executor checks it before preview and at preflight. BWS enables both targets. Remote deletion also requires the provider's `Delete` capability.

```odin
Descriptor :: struct {
	name, label, config_prefix: string,
	state_key:  string, // empty: taken from the opened provider; empty in both: no state
	leaves:     Leaves,
	flags:      []string,
	check_args: proc(args: []Option, allocator: mem.Allocator) -> fault.Error,
	configured: proc(s: ^Settings) -> bool,
	open:       proc(s: ^Settings, purpose: Purpose, allocator: mem.Allocator) -> (Provider, Fault),
	doctor:     proc(h: ^Doctor_Host, options: Doctor_Options, allocator: mem.Allocator) -> fault.Error, // nil: none
	format:     ^model.Format,
	exchange:   bool, // a one-shot provider
	check_leaf: proc(leaf: Leaf, args: []Option, a: mem.Allocator) -> fault.Error, // nil: no check
}
```

A **one-shot provider** has these types of `exchange.odin`. The [rules for the row and for each call](design-odin-sync-run.md#neutral-interface) are in sync-run:

```odin
Private :: struct { data: rawptr, read: proc(data: rawptr, key: string, out: ^secret.Secret) -> fault.Error }
Approve :: struct { data: rawptr, run: proc(data: rawptr, config: Private) -> (allowed: bool, err: fault.Error) }
Vault_Check :: enum u8 { Same, Revoked, Changed, Failed }
Offer :: struct {
	data:   rawptr,
	invite: proc(data: rawptr, ticket: string) -> fault.Error,
	commit: proc(data: rawptr, approve: Approve, items: ^[]Mutation) -> (Vault_Check, fault.Error),
	done:   proc(data: rawptr),
}
Exchange :: struct {
	check:   proc(data: rawptr, items: []Mutation) -> fault.Error,
	send:    proc(data: rawptr, o: ^Offer, a: mem.Allocator) -> Fault,
	receive: proc(data: rawptr, a: mem.Allocator) -> (Batch, Fault),
}
```

- `Provider` gets `exchange: Exchange`: all three procedures for a row with `exchange`, all nil for a store. `Settings` gets `leaf: Leaf` and `private: Private`, which is valid only during `open`. `bws` needs no edit.
- After `commit` returned `Same`, the engine holds the mutation lock until `done`, and the send is used up. `items` borrows from the engine until `done`.
- The nine [differences](design-odin-sync-run.md#differences-from-the-proposal-of-sync-iroh) between sync-run and the first draft of sync-iroh are settled as sync-run has them.
- `iroh.DESCRIPTOR`: name and label `iroh`, prefix `sync.iroh.`, no state key, leaves `{.Push, .Pull}`, flags `to`, `from` and `timeout`, `exchange` true, `check_leaf` set, `check_args` and `doctor` nil.
- **The engine's `Offer` is private.** `src/sync/run` exports `sync_direction` and no constructor or part of a push. `replay/iroh_send` therefore calls `sync_direction` with a provider table of one row: a copy of `iroh.DESCRIPTOR` whose `open` calls `iroh.open_with` with a scripted `Starter` and a known send ID. It finds its trace in `Settings.runner.data`, which the engine copies from `Host.runner`. The outcome is compared by exit code, text and stdout. See [the replay](design-odin-sync-iroh.md#replay).

```odin
package iroh // open.odin; DESCRIPTOR.open calls it with the real starter and random bytes
open_with :: proc(s: ^provider.Settings, starter: Starter, send_id: [32]byte, allocator: mem.Allocator) -> (provider.Provider, provider.Fault)
```

`Doctor_Host` has `random: proc(data: rawptr, out: []byte) -> bool` and `random_data: rawptr`. `run.doctor_host` copies both from `storage.System`, so a test controls the bytes without a global.

`Provider_Info`, `Provider_Arg` and `Sync_Leaf` of earlier drafts are `Descriptor`, `Option` and `Leaf`. `Codec` is `model.Format`.

### Sync planning and execution

Types are those of [sync-plan](design-odin-sync-plan.md) and [sync-run](design-odin-sync-run.md). The final `Format`:

```odin
package model
Survey_Kind :: enum u8 { Good, Malformed, Duplicate }
Surveyed    :: struct { record: ^Record, what: Survey_Kind, id: Digest, identity: Identity, pin: Pin }

Format :: struct {
	has_metadata:    bool,
	check_context:   proc(c: ^Context, a: mem.Allocator) -> fault.Error,
	infer_context:   proc(c: ^Context, records: []Record, s: ^Stored, a: mem.Allocator) -> (Context, fault.Error),
	state_context:   proc(s: ^State, a: mem.Allocator) -> (Context, fault.Error),
	check_scopes:    proc(scopes: []Scope, a: mem.Allocator) -> fault.Error,
	in_boundary:     proc(c: ^Context, r: ^Record) -> bool,
	observe:         proc(c: ^Context, records: []Record, a: mem.Allocator) -> ([]Observed, fault.Error),
	survey:          proc(c: ^Context, records: []Record, a: mem.Allocator) -> ([]Surveyed, fault.Error),
	intended:        proc(id: Identity, a: mem.Allocator) -> (name, metadata: string, err: fault.Error),
	check_pin:       proc(pin: ^Pin, record: ^Record, a: mem.Allocator) -> fault.Error,
	check_prune_pin: proc(pin: ^Pin, malformed: bool, record: ^Record, a: mem.Allocator) -> fault.Error,
	open_state:      proc(text: string, a: mem.Allocator) -> (Stored, fault.Error),
	read_state:      proc(s: ^Stored, c: ^Context, a: mem.Allocator) -> (State, fault.Error),
	write_state:     proc(s: ^Stored, e: ^Edit, a: mem.Allocator) -> (string, fault.Error),
	forget:          proc(s: ^Stored, entries: Maybe([]string), checkpoint: bool, a: mem.Allocator) -> (string, fault.Error),
	put_identity:    proc(out: ^gostd.Json_Out, id: ^Identity),
	put_pin:         proc(out: ^gostd.Json_Out, pin: ^Pin),
}
```

| Procedures | May be nil for |
|---|---|
| `infer_context`, `state_context`, `survey`, `check_prune_pin` | a provider without the maintenance commands |
| `open_state`, `read_state`, `write_state`, `forget` | a provider without a state key |
| `intended` | a format without `has_metadata` |
| `check_scopes` | a format without scope hashes |

- `Stored` borrows from the config text of the open `Snapshot`, and `State` borrows from `Stored`. Neither outlives `close_snapshot`. In the BWS format `Stored.doc` is an outline of two levels: whoever needs a member inside an entry parses the raw text of the entry. The signatures of `Format` do not change. See [memory of the state decoder](design-odin-sync-run.md#memory-of-the-state-decoder-x23).
- `State.notice: string` is a line for the user. `read_state` sets it and returns no baselines if format 1 state names another machine or realm than the context. With a nil context nothing is foreign. `write_state` drops the foreign entries.
- `Edit.disown: []Digest` names owners to remove, and nothing else changes.
- `observe` accepts a slice of one record. `"confirmed":null` decodes as an empty list.
- In `write_state` an owner without a record ID leaves the ownership as it is, and a missing `local_path` keeps the old one if the logical path is equal.
- `intended_*` is set for every action whose effect is `Write_Remote`, also in a pull with a `local` rule.

```odin
package run // src/sync/run/collect.odin
collect_local :: proc(data: ^vault.Vault_Data, f: ^model.Format, a: mem.Allocator) -> ([]sync.Local, fault.Error)

// direction.odin: new field of Direction_Options
Given :: enum u8 { Force, On_Conflict, Resolve, Delete, Yes, Resume, Max_Retries, Retry_Max_Delay }
given: bit_set[Given; u8]
```

`choose` of `src/sync/run/host.odin` works in this order, and the first error ends it: `provider.choose`, `check_foreign_args`, `Descriptor.check_args`, `Descriptor.check_leaf`, the options that a one-shot provider refuses, then the notice for the only configured provider. Nothing is printed for a command that is refused.

### Tests

| Path | Content |
|---|---|
| `tests/parity/<package>/<suite>_test.odin` | Ported Go tests and further tests of one work package. The Go name stays |
| `tests/fixture` | `make_runtime`, `Script`, temporary directory, memory streams, wiping check (foundation) |
| `tests/fixture/vaults` | Fake `System`, cheap vault (vault) |
| `tests/fixture/stores` | `Fake_Store` (session) |
| `tests/fixture/folders` | `Fake_Folders`, `fake_backend`, `scripted_exit` (folder) |
| `tests/fixture/pty` | Pseudo-terminal (input) |
| `tests/fixture/sync_plan` | Peer format, plan vectors (sync-plan) |
| `tests/fixture/fake_bws` | Paths and cleanup for the fake `bws` (bws) |
| `tests/fixture/sync_engine` | In-memory provider with scripted answers (sync-run), fake one-shot provider in `exchange.odin` (one-shot-sync) |
| `tests/fixture/iroh_link` | Scripted `iroh.Link` (iroh-transfer) |
| `tests/child_helper`, `tests/folder_owner`, `tests/fake_bws`, `tests/errno_vectors`, `tests/cli_parse` | Programs (process, folder, bws, delivery, cli-parser) |
| `tests/vectors/<work-package>` | Known answers from Go. `tests/vectors/zoneinfo` belongs to admin |
| `tests/scenarios/<work-package>`, `tests/bench/<work-package>.json` | Differential [scenarios](design-odin-cli-delivery.md#scenario-format) and [benchmark cases](design-odin-cli-delivery.md#benchmarks) |
| `tests/bench/<work-package>/` | Program `bench_<work-package>` for benchmarks inside one process (vault, session, archive, bws, sync-plan, sync-run). Its name has `_` in place of `-` |
| `tests/import_rules.json` | The tables under [Import rules](#import-rules) and [Package names](#package-names) (foundation) |
| `replay/<model>/main.odin`, `specs/<model>.qnt` | Replay adapter and model |
| `tests/iroh_loopback.py` | Two vaults with the real kinko and the real helper, on loopback (peer-cli). `--memory` compares two release archives (peer-memory) |
| `tests/fixture/counted_kinko` | Program `counted_kinko`: `src/main.odin` with an observer that counts config publications (sync-evidence-3) |
| `tests/test_bench.py`, `tests/test_iroh_memory.py` | Self-tests of the benchmark driver (archive-timing) and of the memory verdict (peer-memory), without kinko |
| `tests/documentation.py`, `tests/policy_cases/status` | Status statements of the documents against plan, matrix and CI (delivery-evidence). Place of the migration records and the links to them (record-closure) |
| `tests/release_scripts.py` | Tests of the release scripts, checks of finished archives, comparison of layouts (delivery) and of source roots (reproducible-archives) |
| `tests/rehearse_ci.py`, `tests/vectors/ci-omissions.json` | Rehearsal of the hosted run and the comparisons it leaves out, by name and count (delivery-evidence) |
| `tests/checks/<work-package>.json` | What to check, see below. A work package that only extends an earlier area adds to the file of that area |

```odin
package fixture // tests/fixture
Script :: struct { bytes: string, chunk: int, hook: proc(ctx: rawptr), hook_ctx: rawptr, used: int, fired: bool }
script_input :: proc(s: ^Script, in_: ^app.Input)              // ends with .EOF; hook runs once, before the first read
Bench  :: struct { rt: app.Runtime, root: string, stdout, stderr: strings.Builder, /* private */ }
make_runtime    :: proc(t: ^testing.T, b: ^Bench, vars: ..string) // registers cleanup with testing.cleanup
wiping_allocator :: proc(w: ^Wiping, needles: [][]byte) -> mem.Allocator // fails if a freed block holds a needle

package vaults // tests/fixture/vaults
Fake_System :: struct { now: i64, pid: i64, gone: map[i64]bool, random: []byte, fault: proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code, fault_data: rawptr, pauses: int, on_pause: proc(data: rawptr) }
fake_system :: proc(f: ^Fake_System) -> storage.System
make_vault  :: proc(t: ^testing.T, sys: ^storage.System, data_dir, password: string) // cheap KDF

package pty // tests/fixture/pty
Pair  :: struct { master, slave: ^os.File }
open  :: proc(t: ^testing.T, p: ^Pair) // closes both with testing.cleanup

package stores // tests/fixture/stores
fake_store :: proc(f: ^Fake_Store) -> session.Store
```

- `make_runtime` puts data and configuration paths below a fresh directory. The snapshot never holds the real `HOME`, so no test can reach the default directories.
- Tests run in parallel. No fixture has mutable globals.
- **Three levels.** A test calls a procedure, a handler with a `Host`, or `cli.run`. Only the work packages `cli` and `peer-cli` call `cli.run`. The rows of the matrix that need it are assigned to `cli`, also if their suite belongs to another area. That includes every test whose point is the parsing of a command line, for example a flag after an operand, an operand that is ignored or refused, or `--hold`: handlers get finished options and cannot show it. sync-run's level "Command" means the handler. Its tests may import `src/bws`, but only for `bws.DESCRIPTOR`.
- **No kinko binary exists before `cli`.** Until then an area writes its scenario files and checks them with Go in both roles (`tests/differential.py --reference-only`). `cli` runs them in all four role combinations, `acceptance` repeats this on the final tree.
- **The scenario format is complete.** `harness` implements every field of the [format](design-odin-cli-delivery.md#scenario-format), so no later package edits the runner. That includes encrypted backup archives, names that contain a time, a fixed machine ID, and expected differences between Odin and Go. A documented deviation is written into the scenario with its number. It is never hidden by a mask.
- **A test belongs to the package that has the code it calls.** T28:201, T28:558, T28:575 and T28:590 call only `src/input` and are written by `input`. T32:59 and T32:136 open the restored vault with `vault.unwrap_dek`, because `archive` does not depend on `session`.
- Model checks use the package runner so they share the pinned verifier environment, definedness reviews and checker cache.

### Checks

`mise.toml` has one writer, in iteration 2 `iroh-helper`. Later iterations do not change it. Its tasks call one runner, so a work package adds checks without touching a shared file:

```sh
python -B scripts/package_checks.py run vault            # all checks of one work package
python -B scripts/package_checks.py run --all --only tests
python -B scripts/package_checks.py run --all --release  # the release check, see below
python -B scripts/package_checks.py list
```

The runner reads `tests/checks/<id>.json` and runs in the foreground. `KINKO_CHECK_JOBS` sets the worker count, which defaults to half of the detected cores. One worker runs serially. The runner splits the work into small jobs. A job starts when its inputs exist and its slots, one of two places for heavy commands, and its named resources are free. Only `machine`, a quiet machine for measurements, runs after everything else. The rules are in the [verification design](design-odin-verification.md); `scripts/check_run.py` has the scheduler. The runner reuses identical deterministic compiler checks within a run, prints each command and exit code together, reports failures and timing by package and check kind, and terminates its children on interruption. An unknown field, missing path, empty file or unknown package is an error.

```json
{"id": "example",
 "check":    ["src/sync/kernel", "src/sync"],
 "programs": [{"package": "tests/example_helper", "name": "example_helper"},
              {"name": "kinko_iroh", "build": ["python", "-B", "scripts/build-helper.py"], "heavy": true}],
 "uses":     ["fake_bws"],
 "tests":    [{"package": "tests/parity/example", "sanitize": ["address", "thread"], "threads": 0}],
 "lean":     [{"kernel": "src/sync/kernel", "extracted": "proofs/extracted/SyncKernel.lean",
               "proof": "proofs/SyncKernelProofs.lean",
               "mutants": [{"find": "TEXT", "replace": "TEXT", "theorem": "exclusion_wins"}]}],
 "quint":    [{"spec": "specs/sync_plan.qnt", "main": "sync_plan", "invariant": "safe", "step": "step",
               "extracted": [{"kernel": "src/sync/kernel", "file": "specs/extracted/sync_kernel.qnt"}],
               "tests": ["sync_plan_regression"], "witnesses": ["never_conflict"],
               "mutants": [{"kernel": "src/sync/kernel", "find": "TEXT", "replace": "TEXT", "breaks": "lost_edit"},
                           {"find": "TEXT", "replace": "TEXT", "breaks": "fence"},
                           {"main": "mutant_module", "breaks": "stable"}]}],
 "replay":   [{"spec": "specs/sync_plan.qnt", "main": "sync_plan", "invariant": "safe", "step": "step",
               "adapter": "replay/sync_plan", "samples": 1000, "traces": 1000, "steps": 40, "seed": 42,
               "coverage": "sharded",
               "fixed": ["tests/regression/sync_plan.itf.json"],
               "mutants": [{"file": "src/sync/plan.odin", "find": "TEXT", "replace": "TEXT"}]}],
 "scripts":  [["python", "-B", "tests/example.py"],
              {"argv": ["python", "-B", "tests/mounts.py"], "needs": ["keychain", "disk-image"]},
              {"argv": ["python", "-B", "tests/many.py"], "shards": true}]}
```

| Field | Runs |
|---|---|
| `check` | `odin check` with the `vet` flags of the CLI design and `-no-entry-point` except for a program. Runs for Darwin arm64 and Linux amd64 and arm64, each named, on every host. It does not see files with `#+test`; only `tests` compiles these, for the native target. The vault replay checks normalize the generator's space indents in a private copy and scope style vet to the adapter package. |
| `programs` | Build through `scripts/odin-build.py` with `-define:KINKO_VERSION` from `VERSION`; `tests` get the same define. An entry with `build` in place of `package` runs that command, which prints one line `Program: PATH`, see [programs that Odin does not build](design-odin-verification.md#programs-that-odin-does-not-build) |
| `uses` | Build programs that other check files declare, see [Programs](#programs-of-other-work-packages) |
| `tests` | `odin test -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, then again for each sanitizer. Optional `needs`. From iteration 3 on the runner builds with `-build-mode:test` in a light phase and starts the program in a second one, see [test variants](design-odin-verification.md#test-variants) |
| `lean` | `raven-ir check-lean`, `raven-lean prove`, then each mutant of the kernel, which must fail in the named theorem |
| `quint` | `raven-ir check-quint` for each file in `extracted`, `quint test --backend rust --main M` for each test module, exhaustive verification of each holding invariant, then witnesses, mutants and the elements of `holds` |
| `replay` | See [Replay](#replay-entries) |
| `scripts` | The command as given: an array, or an object with `argv` and optional `needs`, `heavy`, `slots`, `shards` and `covered_by`. The [resources](design-odin-verification.md#resources) are `keychain`, `disk-image`, `veil` and `machine`. A check that uses one must name it |

`check` has a second kind, `imports`, for every listed package below `src`, see [Import check](#import-check). So `--only` knows `check`, `imports`, `programs`, `tests`, `lean`, `quint`, `replay` and `scripts`.

**Release check.** `run ID --release` and `run --all --release` cover the kinds `programs` and `tests` only. They build all programs, also those in `uses`, and all test packages with `-o:speed` in place of `-o:none`, call a `build` command with `--release` as its last argument, run each test package once, and leave out the sanitizers. `-vet` and `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` stay. The binaries have their own output directory, so they never replace a normal build, and `KINKO_TEST_<NAME>` points to them. `--release` together with another kind in `--only` is an error.

Optional are all top-level fields except `id`, and `sanitize`, `threads`, `mutants`, `extracted`, `tests`, `witnesses`, `main`, `step`, `samples`, `seed`, `fixed`, `coverage`, `holds` and `shards` inside them. The defaults are the spec file stem for `main`, `step` for `step`, the trace count for `samples` and 42 for `seed`.

**Witnesses and mutants of a model.** Each witness is an invariant that must be violated. Each mutant must violate the invariant that `breaks` names. The runner first uses the Rust simulator with seed 42 and printed limits. A clean search without a counterexample proceeds to exhaustive verification. Parse, type, execution and infrastructure errors fail the check. A mutant has one of three forms:

| Fields | Changes |
|---|---|
| `find`, `replace` | The text of the spec |
| `kernel`, `find`, `replace` | The Odin kernel, which must be listed in `extracted`. The runner extracts it again, and the unchanged spec imports the result |
| `main` | Nothing. It verifies another module of the spec. No current check uses it |

**Fields of iteration 3.** `check-runner-3` adds three, and files without them stay valid:

| Field | In | Meaning |
|---|---|---|
| `holds` | `quint` | [Changes of the model](design-odin-verification.md#properties-that-hold-after-a-change) after which a named property must hold. Shows that a witness depends on one transition |
| `shards` | `replay`, with `"coverage": "sharded"` | Number of shards, 1 to 64, default 6. Only `replay/session_admin` sets it, to 13 |
| `covered_by` | Object form of a script | The Go reference run of a scenario is left out if the run contains the [same comparison in the gate](design-odin-verification.md#covered-reference-runs) of the named package |

**Private tree.** A mutant never changes the checkout. The runner makes a directory below `.raven` with copies of `src`, `replay`, `specs`, `proofs` and `tests/fixture` and links to everything else that a build needs, changes the copy and runs there. A `find` text that does not occur exactly once in the file, or in all files of the kernel together, is an error. So is a mutant that no longer compiles or that cannot be extracted.

The exhaustive engine defaults to Veil. A check file may declare `backend: tlc`
with a model-specific `reason`. All current models use Veil. The runner checks
that a holding verdict explored at least one state and verifies a named
counterexample for each expected violation. It checks partial operators
against definedness reviews bound to the compiled syntax and property. Reviews
come from the model entry's optional `definedness` field or
`tests/vectors/foundation/quint-definedness.json`. The
installation task prepares Quint's pinned Rust evaluator and Veil's isolated
Lean 4.35.0 workspace on the Raven build volume. Kinko proofs still use Lean
4.36.0. The checker cache persists and is locked during verification.

#### Import check

`tests/import_rules.json` has two members. `imports` maps each package directory to the directories that it may import directly. A path that ends in `.odin` grants more to one file. `names` has the [names](#package-names) that differ from the last part of the directory. An excerpt:

```json
{"imports": {"slap": ["slap/kernel"], "slap/kernel": [],
             "src/fault": [], "src/gostd": [], "src/app": ["src/fault", "src/gostd"],
             "src/cli": ["slap", "src/cli/kernel", "src/app", "src/fault"],
             "src/cli/providers.odin": ["src/bws", "src/iroh"]},
 "names": {"src": "main", "src/sync": "kinko_sync", "src/cli/kernel": "cli_kernel"}}
```

One work package writes all rows of both tables at once, also for directories that do not exist yet: `foundation` in iteration 1, `platform-cleanup` for the new ones of iteration 2. For each package the kind `imports` checks:

1. Every `import` with a relative path in every `.odin` file of the directory, whatever its platform or build tag, resolves to a directory in the row of its package or in the grant of this very file. `*_test.odin` files are not allowed below `src`.
2. `deps.py PACKAGE --forbid-tests-under src` ends with 0, and every directory that it prints is in the closure of the package. The closure starts with the package itself. For each directory in it, it adds the row of the directory and the grants of all files directly in it. So `src/cli` and `src` reach `src/bws`, `src/iroh` and their kernels and formats through `providers.odin`, and `slap/kernel` through `slap`. This is the view of the compiler on this machine and finds an import that the text search misses.
3. A package below `src` with an empty row, such as a kernel, is imported by another package below `src`. So a proved kernel cannot lie unused beside the code. `slap/kernel` is outside this rule.
4. The `package` line of every file has the name of the table, else the last part of the directory. No two rows have the same name.

`src` or a directory below it with Odin files and without a row is an error, and so is a row or grant that names a directory without a row, or a cycle over rows and grants. A row for a missing directory is not.

`--require` and `--forbid` of `deps.py` are not used for these rules. Confirmed with the script on a small tree: `--forbid` with a missing directory ends with 2, so a rule against a package of a later wave would fail. `--forbid src/sync` matches every directory below `src/sync`, so `src/provider` and `src/bws/format` would fail because of `src/sync/model`. `--forbid src/sync/model` always fails for `src/bws`, because the script looks at the closure. It also sees only the files of the current platform.

The rules were tried with the script on a tree with the real `slap`, `src/cli/providers.odin` and `src/bws`: `deps.py src/cli` and `deps.py src` print exactly the closure above. Without the rows of `slap`, or without the grants, both checks would fail.

#### Repository policy

`tests/repository_policy.py` reads files only and passes as long as the directories it looks at do not exist. It has the rules of the CLI design ([T31](design-odin-cli-delivery.md#tests), [stream calls](design-odin-cli-delivery.md#reading-and-writing), slap checksums) and one more, the neutrality of the sync engine:

- In all `.odin` files below `src/sync`, comments included, it refuses `bws`, `iroh`, `bitwarden`, `organization` and `project_id`, in upper or lower case, also as a part of a word. `project` alone is allowed, because Go's texts contain it.
- Exempt are the exact text `KINKO_BWS_ACCESS_TOKEN`, the reserved key, which `src/sync/selector.odin` and `src/sync/run/collect.odin` need, and the file `src/sync/model/json.odin`, whose JSON names are fixed.
- A text that says `BWS` in Go takes it from `Descriptor.label`, or comes from `src/bws/format`.

Iteration 2 adds these rules, all written by `platform-cleanup`:

| Rule | Source |
|---|---|
| No Windows application code | [platform-cleanup](design-odin-platform-cleanup.md#guard-against-reintroduction) |
| Rust and Cargo files only below `helper/kinko-iroh`, at most 1,000 lines per `.rs` file, no Bitwarden SDK in Cargo files | [verification](design-odin-verification.md#repository-policy-t31) |
| No command for the engines TLC and Apalache in active documents; equal Rust versions in `mise.toml` and `rust-toolchain.toml`, once both exist | [cli-delivery](design-odin-cli-delivery.md#review-of-cleanup-and-model-instructions-a7) |

`tests/policy_cases` has a bad and a good file for each rule. For the neutrality of the engine it has a bad file for each term, one for a mixed-case term, and good files with the reserved key and with `project`.

Iteration 4 adds two interfaces of the test scripts that later steps use:

```python
# tests/documentation.py, called by tests/repository_policy.py
def record_directory(root) -> Path: ...  # impl-plans/active or impl-plans/completed, relative to root; else ValueError
def link_findings(root, records): ...    # yields "path:line: problem"

# tests/release_scripts.py
def check_private_paths(name, data, paths): ...    # AssertionError
def compare_roots(first, second, version): ...     # --compare-roots FIRST SECOND
```

- Plan, matrix and manifest are one set. All three lie in `active` or all three in `completed`. `check_uses` in `scripts/package_checks.py` finds the manifest in both and does not change. See [migration records](design-odin-verification.md#migration-records-a12).
- Release programs name their sources `/kinko/` and `/odin/`, and the helper `/kinko-iroh/`, `/cargo/` and `/build/`. No other absolute source or build path may be in them. See [reproducible archives](design-odin-cli-delivery.md#reproducible-archives-a13).

#### Replay entries

1. Build the adapter.
2. `quint run SPEC --main MAIN --step STEP --invariant INVARIANT --backend rust --max-samples SAMPLES --n-traces TRACES --max-steps STEPS --seed SEED --out-itf ...`. Never with `--mbt`: the decoder of Raven refuses such files. The number of files must equal `traces`.
3. If `main` is an instance of a module with constants, each variable has a prefix in the trace, for example `instance::module::name` (confirmed with Quint 0.35.0). The runner cuts each name in `vars` and in the states after its last `::`, and fails if two names become equal. So the generated decoder, whose `raven.model.json` names the inner module, reads the trace. Fixed traces are stored in this short form. `raven-quint test` can neither pass `--main` nor do this, therefore the runner does not use it.
4. Without the variable, as in `raven verify`, generated traces must cover every category except those that the adapter lists as `regression`, and checked-in traces must cover the listed ones. Without `coverage` the adapter receives all generated and fixed traces and requires complete coverage with `KINKO_REPLAY_COVERAGE=1`. With `coverage: "sharded"` there are `shards` shards (six without the field), or as many as traces, for every number of workers. The fixed traces come first. Each shard receives a disjoint slice and reports its named booleans with `KINKO_REPLAY_COVERAGE=report`. All shards must succeed, report the same categories and collectively cover every category.
5. For each mutant, change `file`, build the adapter in the private tree and partition the same traces with `KINKO_REPLAY_COVERAGE=0`. Shard 1 runs first, the others only if it finds nothing. The runner requires exit 1 with a divergence diagnostic and may stop sibling shards once one reports a divergence. Setup, decoding and coverage failures cannot satisfy the mutant check.

`raven-quint check-codegen` runs first if the adapter has a `raven.model.json`.

#### Programs of other work packages

A program has one name in the whole repository, and one check file declares it: `child_helper` that of `process`, `fake_bws` that of `bws`, `kinko` that of `cli`, `kinko_iroh` that of `iroh-helper`. A check file that needs a program of another work package lists it in `uses`. For `programs` and `uses` alike the runner builds it first and gives tests, replay adapters and scripts its absolute path in `KINKO_TEST_<NAME>`, in upper case.

```sh
python -B scripts/package_checks.py program fake_bws           # builds, prints the absolute path on stdout
python -B scripts/package_checks.py program kinko --release    # -o:speed, for benchmarks and scenarios
```

- `program` writes everything else to stderr and ends with 1 if the build failed or no file declares the name. `tests/differential.py` and `scripts/bench.py` find `kinko` and every program of a scenario through it. They read no check files themselves.
- `run ID` checks the format of its own file only. To find a program it looks at `programs` in the other files; one that is not valid JSON is skipped with a note, because a sibling may be writing it. A name that is declared twice or not at all is an error. `run --all` and `list` check every file.
- `uses` needs a dependency in the manifest, direct or through another package: `secrets-shell` and `cli` use `child_helper`, `sync-run` and `cli` use `fake_bws`, `cli` uses `cli_parse`, `peer-cli` uses `kinko` and `kinko_iroh`.
- Under the runner `oracle.build(name)` returns the program that the running suite has built, so no script builds it again.

The self-test `tests/test_package_checks.py` has one failing case for each field, each rule of the import check (a forbidden import, one in a file for another platform, a missing row, a cycle, an unused kernel, a test file below `src`, a wrong and a repeated package name, an import that is granted only to another file of the package), passing cases with rows for missing directories, with `src/sync/model` reached through another package, with a grant for one file seen from its package and from an importer of that package, and with `slap` and `slap/kernel`, the release check (it passes `-o:speed` and no sanitizer, and refuses other kinds), each form of a mutant, a tool that fails without `[violation]`, prefixed trace names, a broken sibling file and an unknown program.

| Task | Runs |
|---|---|
| `build`, `run` | `programs` of `cli`, thus `src`. Before `cli` exists they fail with a clear text |
| `vet`, `test:parity`, `prove`, `model`, `replay` | One kind for all work packages |
| `verify:packages` | `run --all --only imports`, then the calls of `deps.py` for the samples while they exist, and `darwin_imports.py` |
| `verify:safety` | The safety checker with its self-test, `check` for all packages, and the tests of `.agents/odin-safety/examples` with `-o:none`. With `ODIN_CHECK_RELEASE=1` the examples are built with `-o:speed` instead, and `run --all --release` follows. The task prints which of the two it ran |
| `lint` | `verify:safety`, `verify:packages`, `vet`, `tests/repository_policy.py`, `shellcheck` |
| `helper:prepare` | `scripts/build-helper.py --fetch`, the only task that may load crates. A dependency of `test`, `verify`, `verify:safety` and `test:parity`, but not of `bench` |
| `test` | `lint`, `test:slap`, all kinds, `tests/build_paths.py`, `tests/test_harness_timeout.py`, and the checks of the samples while they exist |
| `test:differential`, `bench` | `tests/differential.py`, `scripts/bench.py` |

**Samples of the scaffold.** `src/main.odin` of the scaffold tests the Lean bindings and would break `vet` and the policy test. `foundation` moves it to `examples/lean_exports/main.odin`, keeps it running with `raven-lean run proofs/Verified.lean examples/lean_exports`, and replaces `raven verify` in the tasks by the four commands it stands for. `acceptance` removes the samples at the end, after kinko's own kernels, models and negative tests cover the same ground. Three things stay: `examples/gate_controller`, which the build of `raven-ir` needs, `tests/_port_base_common.py`, which `tests/test_harness_timeout.py` imports, and all traces in `tests/regression` that kinko's packages added. The [full list](design-odin-cli-delivery.md#scaffold-replacement) is in the delivery design.

`tests/oracle.py`, also from `foundation`, is the only way in which Python runners start kinko or the oracle. `cli-parser`, `harness` and `delivery` use this interface:

```python
ORACLE: Path      # ~/.builds/kinko-oracle/kinko-go, the guard script
ORACLE_BIN: Path  # kinko-go.bin, for scripts/bench.py and unguarded_oracle

class Result(NamedTuple):
    code: int; stdout: bytes; stderr: bytes
    started: datetime; ended: datetime; seconds: float; peak_bytes: int
    cpu_seconds: float = 0.0   # iteration 3: user plus system time
    footprint_bytes: int = 0   # iteration 3: highest footprint on macOS, else 0

class Usage(NamedTuple):       # iteration 3
    peak_bytes: int; cpu_seconds: float; footprint_bytes: int

def unguarded_oracle() -> Path: ...  # iteration 3, only for the corpus of test_exchange.py
def _collect(process: subprocess.Popen, deadline: float, poll: float = 0.002) -> Usage: ...  # iteration 3
def _reap(process: subprocess.Popen, deadline: float) -> int: ...  # _collect(...).peak_bytes

def build(name: str, release: bool = False) -> Path: ...  # package_checks.py program NAME

class Root:  # with Root() as root: ...
    path: Path  # data, bootstrap.toml, work and tmp are below it
    def __init__(self, path: Path | None = None): ...  # None: a new directory. A given path must not exist
    def run(self, program: Path, args: list[str], *, at: str = "", stdin: bytes = b"",
            env: dict[str, str] | None = None, timeout: float = 60,
            poll: float = 0.002) -> Result: ...
    def close(self, keep: Path | None = None) -> None: ...  # deletes the keychain items, then deletes the tree or renames it to keep

def recover(path: Path) -> None: ...  # repeats the keychain cleanup of a crashed run
```

- `_collect` is the one place that waits for a child of these scripts. On macOS it sees the end with `waitid` and `WNOWAIT`, reads `ri_lifetime_max_phys_footprint` with `proc_pid_rusage`, and then collects the child with `wait4`. After the deadline it kills and collects the child, as `_reap` does today. `Root.run` and the memory mode of `tests/iroh_loopback.py` use it.
- `Trial.command(step, program, *, timeout=oracle.DEFAULT_TIMEOUT, poll: float = 0.002)` in `tests/differential.py` hands `poll` to `Root.run`. Only `scripts/bench.py` passes a shorter one. All defaults keep today's behaviour.
- `run` puts `--kinko-dir` and `--config` in front of `args`, always, and sets `KINKO_DATA_DIR` and `KINKO_CONFIG` to the same values: `data` and `bootstrap.toml` below the root, or below `at/NAME` if `at` is given. The working directory is `work`, `TMPDIR` is `tmp`. Go accepts the two options in front of `__complete` too (confirmed); they then count as words that were already typed.
- The environment has the real `HOME`, a fixed `PATH`, `TMPDIR`, `TZ=UTC`, `LC_ALL=C` and what the platform needs (`DBUS_SESSION_BUS_ADDRESS` on Linux). Nothing else is copied. `env` adds or replaces variables. It may not name `HOME`, `KINKO_DATA_DIR`, `KINKO_CONFIG`, `KINKO_ORACLE_NO_KEYCHAIN` or anything that starts with `DYLD_` or `LD_`.
- `program` must be the oracle or a file below the build output, `oracle.output_root()`. That is `ODIN_BUILD_ROOT` and not `TMPDIR`. A test that needs a program in a certain place, such as `tests/iroh_loopback.py`, copies or builds it into a new directory below `output_root()` and removes that at the end. Scripts that may run side by side share `ODIN_BUILD_ROOT` and each need a directory of their own. A tree of `private_tree` lies below `.raven` and not below `output_root()`, so a program in it is refused. After each `run` the keychain accounts of all data directories are recorded in `accounts.txt`, see [keychain cleanup](design-odin-cli-delivery.md#keychain-cleanup). `close` also runs after an exception, SIGINT and SIGTERM.
- The hosted macOS test step selects `KINKO_CI_ORACLE_MODE=vectors` for the package scripts. Compare candidates against the checked-in Go vectors, report omitted live oracle comparisons by name and count, and retain failure on a missing oracle in the default mode. This holds for every registered script that uses the oracle, new ones included: it asks `oracle.vector_mode()` before it touches the oracle and reports with `oracle.omitted_live(count, name)`. A label has one count in the whole suite and stands in `tests/vectors/ci-omissions.json`. A self-test that produces such lines captures them, so that they do not enter the inventory of a real run. It also sets or removes the variable itself where its result depends on it, because the rehearsal and hosted CI start it with `vectors`. See [Tasks and CI](design-odin-cli-delivery.md#tasks-and-ci-d05-d06-d07).
- `tests/test_oracle.py` has exactly two tests that need the live oracle and skip in vector mode: `test_reference_version` and `test_completion_can_receive_a_config_flag_as_a_word`. The [failure control](design-odin-cli-delivery.md#rehearsal-of-the-hosted-run-d06) of the rehearsal requires that just these two fail when the oracle is denied. All other tests, the new ones for `unguarded_oracle`, `_collect`, `cpu_seconds` and `footprint_bytes` included, use patched paths, fake programs or Python children and pass without the oracle. A third live test would need a change of the rehearsal and of `ci-omissions.json` in the same step.
- `differential_gate.py --scenario PATH` takes a path relative to `tests/scenarios`, for example `harness/stale-local-lock.json`, as `--list-shards` prints it. `covered_by` depends on both, so neither changes.
- For a mutant that a script builds itself, `package_checks` exports `build_program(entry, root=ROOT, release=False, env=None) -> Path`, beside `private_tree` and `change`. `env` with its own `ODIN_BUILD_ROOT` decides where the program goes.

### Shared files

One writer per file at a time. Everybody else reports an `integration_request`. Iteration 4:

| File | Writer |
|---|---|
| `tests/documentation.py`, `design-docs/user-qa/pending-optimized-live-gate.md`, the three test files of A15 | record-closure |
| `scripts/build-target.sh`, `tests/release_scripts.py` | reproducible-archives |
| Matrix, plan, manifest, `impl-plans/README.md`, this document, area designs | contract, integrate and audit steps |
| Everything else | nobody. A needed change is an integration request |

Iteration 3, as the record:

| File | Writer |
|---|---|
| `scripts/check_run.py`, `scripts/package_checks.py`, `tests/test_package_checks.py`, `tests/oracle.py`, `tests/test_oracle.py`, `tests/differential.py`, `tests/parity/archive/test_exchange.py` | check-runner-3 |
| `tests/checks/` `admin`, `archive`, `bws`, `folder`, `foundation`, `harness`, `sync-run` | check-runner-3. Afterwards `harness` archive-timing and `sync-run` sync-evidence-3 |
| `tests/checks/` `vault`, `sync-plan`, `delivery`, `peer-cli` | vault-memory, state-memory, delivery-evidence, peer-memory |
| `scripts/bench.py`, `tests/test_bench.py`, `tests/test_differential.py`, `tests/bench/archive.json`, `tests/bench/archive/` | archive-timing |
| `tests/bench/sync-run.json`, `tests/bench/sync-run/` | sync-evidence-3 |
| `tests/repository_policy.py`, `tests/policy_cases/status`, `tests/documentation.py`, `tests/rehearse_ci.py`, `tests/vectors/ci-omissions.json`, `tests/release_scripts.py`, `tests/cli_differential.py`, `tests/parity/cli/`, `.github/workflows/verify.yml` | delivery-evidence |
| `src/gostd/json_parse.odin`, `src/bws/format/` | state-memory |
| `src/storage/tree.odin`, `src/vault/`, `src/session/verify.odin` | vault-memory |
| `src/storage/replace.odin`, `src/archive/restore.odin` | archive-timing, only under the [condition of its design](design-odin-folder-archive.md#directory-syncs-of-a-restore) |
| `src/sync/run/remote.odin`, `src/sync/run/batch_send.odin` | sync-evidence-3 |
| `tests/iroh_loopback.py`, `tests/test_iroh_memory.py` | peer-memory |
| `README.md`, `command.md`, `notes.md`, `packaging/homebrew/README.md`, `.gitleaks.toml` | final-evidence |
| `mise.toml`, `helper/`, `tests/import_rules.json`, `scripts/build-*`, `src/cli/`, `src/main.odin`, `src/provider/`, `src/process/`, `AGENTS.md`, `CLAUDE.md`, skills | nobody. A needed change is an integration request |
| Matrix, plan, manifest, this document, area designs | contract, integrate and audit steps |

A new command or provider touches the command line in one work package only. The areas deliver handlers and a descriptor and test them without `cli.run`.

### Work packages of iteration 2

Delivered and reviewed. The table and the rules are the record of that iteration. The writers named here have no current rights.

The [manifest](../../impl-plans/completed/odin-migration-packages.json) has briefs, paths and checks.

| Level | Work package | Waits for | Delivers |
|---|---|---|---|
| 1 | `platform-cleanup` | – | Removal of the Windows code, path procedures, guard and policy rules, import rows for all new packages |
| 1 | `check-runner` | – | Scheduler, reuse, shards, report and comparison; new fields in all check files |
| 1 | `iroh-helper` | – | Rust crate, build and licence scripts, `mise.toml` |
| 1 | `sealed-value` | – | `vault.seal_value`, `vault.open_value` |
| 2 | `child-conversation` | platform-cleanup, check-runner | `Piped`, `helper_path`, D-Bus address parser, regressions N1 to N5 |
| 2 | `backup-read` | platform-cleanup, check-runner | Sized read, `backup` in one buffer |
| 2 | `folder-records` | platform-cleanup, check-runner | Go's exact errors for folder records, evidence for the folder deviations |
| 2 | `one-shot-sync` | platform-cleanup, check-runner, sealed-value | `exchange.odin`, one-shot path of the engine, its models and proofs |
| 2 | `iroh-formats` | platform-cleanup, check-runner, sealed-value | Peer state, `kinko peer` handlers, ticket, payload, frames, kernel, proofs, model |
| 2 | `helper-delivery` | platform-cleanup, check-runner, iroh-helper | Archives, formula and CI with the helper, offline proof with a frozen copy of the sources |
| 3 | `iroh-transfer` | child-conversation, one-shot-sync, iroh-formats | Controllers, descriptor, replay of the send model |
| 3 | `sync-evidence` | one-shot-sync | One regression for each deviation of planner and executor |
| 4 | `peer-cli` | iroh-transfer, helper-delivery, backup-read, folder-records, sync-evidence | Registration of `peer` and `iroh`, command gate, two vaults on loopback |
| 5 | `release-evidence` | peer-cli and all others | User documentation, final archives and packaged transfer, rehearsal of hosted CI, measurements, evidence per platform |

- **Start.** A package starts when those it waits for have passed their own review. `integrate` runs only after all of them, so a package delivers everything that a later one needs itself. An integration request comes too late for that.
- **One Odin package has one writer at a time.** A half-written file of a sibling in the same directory would break both. The one exception is `tests/parity/vault`: `sealed-value` adds `sealed_test.odin` while `platform-cleanup` edits other files there. Both prepare their files in a private copy and put them in place at once.
- `platform-cleanup` and `check-runner` also work in a private copy, because everybody uses what they change.
- **`peer-cli` runs alone.** It changes `src/cli`, which every differential run and benchmark builds, and its own check runs all scenarios and the import check of all packages. So it waits for everything on levels 1 to 3, directly or through another package. This adds no level.
- **No check of the whole tree on levels 2 and 3.** Up to six packages work at once and edit `src`, `tests` and `tests/checks`. There `mise run test`, `mise run verify`, `mise run verify:packages` and `run --all` would test half-written files and start many processes. `run PACKAGE` includes the import check of its own packages. `peer-cli`, `release-evidence` and `integrate` run alone and check the tree. `run cli` counts as such a check, because its tests cover nearly all of `src`: on levels 2 and 3 nobody runs it.
- **Each package has its own build output.** Every shell of package ID sets the two variables below. `run PACKAGE` already builds in a new directory of its own. But `tests/differential.py`, `mise run bench` and `scripts/odin-build.py` write their programs to a fixed path below `ODIN_BUILD_ROOT`, without a lock. With the common default `~/.builds/odin` one package could replace `kinko` while another one runs it. The debug and the release program both lie below the private root, and `tests/oracle.py` accepts them there (tried with the path of this checkout, which contains a space). Inside a package these commands run one after the other.

  ```sh
  mkdir -p .raven/tmp && export TMPDIR="$(cd .raven/tmp && pwd -P)"
  mkdir -p "$TMPDIR/odin-ID" && export ODIN_BUILD_ROOT="$TMPDIR/odin-ID"
  ```

- **Files of siblings.** A private build root does not freeze the sources. `tests/differential.py` and the benchmarks compile all of `src`, and many `run PACKAGE` compile packages of siblings. If a check fails because of a file outside the `write_paths`, the package waits until the writer has finished and repeats the whole command. Only a complete later run counts as evidence. A failure that stays is reported and not worked around.
- **A package checks the directories that it writes, also where another check file registers them.** `src/storage` is in `vault.json`, `src/provider` in `bws.json`, `src/secrets/keys` and `src/secrets/envkey` in `foundation.json`, and `tests/errno_vectors` in `delivery.json`. `backup-read`, `one-shot-sync`, `child-conversation` and `platform-cleanup` therefore run these check files with `--only check`, the first three also with `--only imports` and the first two with `--only tests`.
- **Frozen sources.** Two builds that must be equal need the same input. `helper-delivery` therefore copies `src`, `slap` and `tests/errno_vectors` once below `$TMPDIR` and gives the copy to the release scripts with `--package`. Tried with the present `build-target.sh`: two Darwin arm64 builds from such a copy are equal, and Linux amd64 builds too. `release-evidence` repeats staging and comparison with the final `src`.
- `sync-evidence` and `iroh-transfer` run at the same time. A replay mutant of `iroh-transfer` replaces the comparison of `Plan.digest` in `src/sync/run/batch_send.odin`, so `sync-evidence` leaves that statement as it is.
- **Rust and mise.** The helper pins Rust in `helper/kinko-iroh/rust-toolchain.toml`. Ordinary mise tasks do not resolve Rust. The helper first uses the private pinned toolchain under the resolved `.raven/rust/rustup`, then an already installed toolchain on `PATH` with rustup auto-install disabled. `helper:prepare` fetches locked crates using the host standard library. Add a Linux musl standard library to the private toolchain only for a build targeting it. The hosted native job prepares its private toolchain explicitly. If the local private cache expires, recreate it with `RUSTUP_HOME` and `CARGO_HOME` below the resolved `.raven/rust`.
- **Budget.** With six workers the full suite may take 900 seconds. A package reports the run time and resources of its new checks. `integrate` measures the final tree with one and with six workers and compares both reports, see the [acceptance measurement](design-odin-verification.md#acceptance-measurement).

### Work packages of iteration 3

Delivered and reviewed. The [rules of iteration 4](#work-packages-of-iteration-4) replace its rules for checks and measurements.

| Level | Work package | Waits for | Delivers |
|---|---|---|---|
| 1 | `check-runner-3` | – | Less repeated work and shorter heavy phases in the runner, `holds`, `covered_by`, replay `shards`, shards of the archive exchange, CPU time and footprint in the reports |
| 1 | `vault-memory` | – | `read_envelope`, borrowed envelope text, `verify_password_in` with a scratch arena of its own |
| 1 | `state-memory` | – | `json_outline`, BWS state decoded entry by entry |
| 1 | `delivery-evidence` | – | Check of status statements, rehearsal of the hosted run, omission inventory, split wiring test, time limit of the macOS job |
| 2 | `archive-timing` | check-runner-3, vault-memory | Groups, comparisons and verdicts in `scripts/bench.py`, archive cases, stricter commit sweep |
| 2 | `peer-memory` | check-runner-3, vault-memory | Order of the reads in a real push, memory by role of two archives |
| 3 | `sync-evidence-3` | archive-timing, state-memory | No second hash in a one-shot push, publication counts, bounds of the store and one-shot cases |
| 4 | `final-evidence` | all others | Archives, packaged transfer, rehearsal and all measurements on the finished tree |

**Order.** `archive-timing` needs `cpu_seconds` and `poll`, and its decision about the directory syncs of `restore` must see the faster reading of the vault. `peer-memory` needs `footprint_bytes` and the code it measures. `sync-evidence-3` writes cases in the format of `archive-timing` and tries their memory limits, which only the decoder of `state-memory` can meet. `state-memory`, `delivery-evidence` and `peer-memory` wait for nothing that they do not use. `final-evidence` runs alone.

**Rules.** Those of iteration 2 for a private `ODIN_BUILD_ROOT`, for files of siblings and for registered directories stay in force. In addition:

- **Private copy.** Whoever changes a file below `src`, `scripts` or a shared Python module prepares and tests it in a private copy below `$TMPDIR` and puts all files that belong together in place at once. The files of a sibling therefore always compile, except for the moment of the exchange. `check-runner-3` installs the runner and the check files in one step.
- **Registered directories.** `src/storage` and `src/vault` are in `vault.json`, `src/session` in `session.json`, `src/gostd` in `foundation.json`, `src/bws/format` in `sync-plan.json`. While `check-runner-3` works, nobody else runs the scripts of `foundation`; `run foundation --only check --only imports --only tests` is enough. The safety checker is a script of some check files only: those of `vault`, `foundation`, `sync-plan` and `cli` do not have it. `vault-memory`, `state-memory`, `delivery-evidence` and `archive-timing` (for `src/storage`) therefore call `.agents/odin-safety/check.py --strict` for these directories themselves. `mise run verify:safety` covers the whole tree at integration.
- **Vector mode of self-tests.** A package that changes `tests/test_oracle.py`, `tests/test_package_checks.py`, `tests/test_bench.py`, `tests/test_differential.py` or a script of `sync-run` runs it also with `KINKO_CI_ORACLE_MODE=vectors`. Otherwise only the rehearsal of `final-evidence` would show a fault.
- **New output names.** Directories of `--out` and files of `--samples` must not exist. A repeated check, also one of the review, takes another name than the one in `checks`.
- **No whole tree on levels 1 to 3.** No `mise run test`, `run --all` or complete `run cli`. `delivery-evidence` runs `run cli --only tests` and single files of the gate, because it changes these tests.
- **Measurements on levels 1 to 3 are trials.** Several packages work then. They show that the tool works and which way a change goes, and never fill the matrix. One exception is a decision in the code: `archive-timing` decides about the directory syncs with the paired groups, which compare both programs under the same load.
- **Final measurements** are those of `final-evidence`, one at a time and beside no check of this checkout. Load of others is accepted.
- **Changes after `final-evidence`.** If integration changes `src`, `helper` or `scripts`, it repeats archives, transfer and the measurements that the change can touch. If it changes tests, checks or CI, it repeats the rehearsal. A change of documents alone repeats nothing.
- **Suite time.** The three runs of the [acceptance measurement](design-odin-verification.md#acceptance-measurement) belong to integration, because the runner compares runs of one tree and integration still edits documents before them. They come first, and no check starts beside them.
- **Status.** `tests/documentation.py` runs in lint and compares sentences in the documents with plan and matrix. Whoever changes a state in the plan or the matrix runs it and corrects the sentences that it names.
- Each package reports slot, heavy and keychain seconds of its new checks.

**What decides each open row:**

| Row | Tools and code | Decided by | Condition |
|---|---|---|---|
| X16 | check-runner-3 | Integration | Equal inventories, both runs with six workers at most 900 s |
| X19 | archive-timing | final-evidence | [Acceptance of A4](design-odin-folder-archive.md#acceptance-of-a4) |
| X23 | state-memory, vault-memory, sync-evidence-3 | final-evidence | [Limits of the store cases](design-odin-sync-run.md#limits-of-the-store-cases) and exact [publication counts](design-odin-sync-run.md#config-publications) |
| X24 | vault-memory, peer-memory | final-evidence | All three sizes pass [memory by role](design-odin-sync-iroh.md#memory-by-role) |
| X25 | sync-evidence-3 | final-evidence | [One-shot commit](design-odin-sync-run.md#one-shot-commit) with `--require-limits` |
| D10 | delivery-evidence | its review | No finding of `tests/documentation.py`, all failing examples fail |
| D06 | delivery-evidence, final-evidence | The user's push | The local rehearsal is a part. The row waits for the first hosted run |

A limit that is missed leaves the row as it is. Nobody changes a limit, drops a sample or removes a check to pass.

### Work packages of iteration 4

| Level | Work package | Waits for | Delivers | Rows and findings |
|---|---|---|---|---|
| 1 | `record-closure` | – | Policy for the records in `active` or `completed`, check of the links to them, timing note, three blank lines | D10, A12, A14, A15 |
| 1 | `reproducible-archives` | – | Stable source names in release programs, check for private paths, comparison of two source roots | D08, D09, A13 |

Both start at once, share no file and need nothing from each other. A package uses its own `TMPDIR` and `ODIN_BUILD_ROOT` as in [iteration 2](#work-packages-of-iteration-2). It prepares shared scripts in a private copy and puts them in place at once.

**Checks.** The [closing-round rule](../../.riela/workflows/kinko-odin-migration/CONSTRAINTS.md#round-4-is-a-small-closing-round) decides:

- A package runs only the checks of the files that it changed. No package runs a whole suite, a benchmark, the rehearsal or a Linux release build.
- Nobody repeats the optimized gate, the one-worker run, a benchmark, the packaged transfer, the rehearsal or a comparison with the oracle outside the suite. The change of A13 reaches only the path texts in release programs, and that of A12 only a policy script. If integration has to change something else, it repeats what that change can touch.

**Integration** works alone, in this order:

1. Integration requests, then the checks of the changed files and `git diff --check ae1971b`.
2. The [two source roots](design-odin-cli-delivery.md#two-source-roots) for all three targets and both layouts. The build inputs do not change afterwards.
3. Results of steps 1 and 2 in matrix, plan and manifest.
4. [The move](design-odin-verification.md#the-move) to `completed`, the policy, then the complete suite once with `KINKO_CHECK_JOBS=6 KINKO_CHECK_HEAVY_LIMIT=2 mise run -j 1 test`, then the move back to `active`. The suite runs in the checkout, because a second one would need its own tools, caches and trust for mise. The workflow reads the manifest in `active` once more after this step.
5. The result of the suite in the records, then only `tests/repository_policy.py` and `git diff --check`.

If its review sends integration back, the suite is repeated only when a file other than the records or a design changed. **Audit** moves the records for good, updates the index, runs the policy and commits.

**What decides each open row:**

| Row | Code | Decided by | Condition |
|---|---|---|---|
| D08, D09 | reproducible-archives | Integration | Six equal pairs of archives from two source roots, equal manifests, sidecars and formulas, all archive checks in both roots |
| D10 | record-closure | Integration | Policy and complete suite pass with the records in `completed`, and the timing note has the measured times |
| D06 | – | The user's push | The first hosted run. No package works on it, and it does not block closing |

### Decisions

| No. | Decision | Reason |
|---|---|---|
| 1 | `fault.Error` everywhere | Three designs had three error types |
| 2 | `src/process` is one package below `session`, `shell`, `folder` and `bws` | Four areas start programs; the Darwin status mask and `EINTR` must not be solved four times |
| 3 | `src/secret` holds the wiping arena and `sanitize_password` | `input` then needs no vault and can be built in the second wave |
| 4 | `admin` gets the mount check as a value | `admin` and `folder` can be built at the same time |
| 5 | `collect_local` is in `src/sync/run` | Planning stays pure and does not wait for the vault |
| 6 | Tests through `cli.run` and tests of command line parsing belong to `cli`. Besides the earlier ones these are T21:772, T37:55, T42:502, T42:519, T44:183, T44:211 and T55:157 | An area can finish without the dispatcher, and its handlers get finished options |
| 7 | T15:77, T15:98, T59:337, T68:16 and T68:46 belong to `bws` | They test only the classification, the write canary and the choice of the project in `src/bws`. Neither `run_write_canary` nor `resolve_project` is then a shared interface |
| 8 | T02:553 is a test of the command and expects exit 1 | No command reaches Go's exit 11, see [session-admin](design-odin-session-admin.md#decisions-and-deviations) |
| 9 | T48:49 and T55:161 change one case each | The provider is now chosen after authentication |
| 10 | macOS arm64 and Linux amd64 and arm64 releases | The 2026-12-29 platform decision drops Intel Macs and closes native Linux verification. The [earlier Windows decision](../user-qa/pending-windows-arm64.md) still applies. |
| 11 | T62:72, T62:98, T62:111 and T63:78 belong to `sync-run`, like T61:286, T72:29 and T72:91 | They test its preflight, fresh read and prune plan, which need `src/provider` and `src/sync/run` |
| 12 | `Host.backing` in every domain that handles secrets, and `secret.init` | Without it a handler could only use the run arena, which rule 3 forbids |
| 13 | The system calls of a captured child are a contracted table | `process` writes it and `bws` replays its model on it, one wave later |
| 14 | Retired on 2026-12-29. It concerned Windows only | – |
| 15 | The check runner supports instance modules, kernel and replay mutants, and programs of other work packages from the start | It has one writer in wave 1 and refuses unknown fields |
| 16 | Import rules are one table of direct imports, checked for all platforms, in place of `require` and `forbid` in each check file | Those would fail for directories of later waves, for `src/sync/model` below `src/sync`, and for the directories that two work packages share |
| 17 | The scenario, benchmark and `tests/oracle.py` interfaces are complete before wave 1 | `harness` and `foundation` are their only writers, and seven later packages write files for them |
| 18 | T28:201, T28:558, T28:575 and T28:590 belong to `input` | They call only `src/input`. `fd_read_timeout` then needs no shared signature |
| 19 | Declared package names are fixed by a table and checked | Odin refuses two packages with one name in a program. `sync` collides with `core:sync` as soon as a test of `src/sync` is built, and the drafts declared several kernels as `kernel`, which is the name of `slap/kernel` |
| 20 | `ODIN_CHECK_RELEASE=1 mise run verify:safety` is the release check, for all programs and tests | The variable had no effect in the scaffold, so the gate would have passed without optimized code |
| 21 | A one-shot provider has its own three calls beside those of a store | Pretending that a device can be listed and changed record by record would need fake record IDs and rereads. The code for `bws` does not change |
| 22 | The mutation lock is held from the permission to send until the first content has left | A revoke that has returned can then never be followed by a delivery |
| 23 | The device key is sealed a second time inside the encrypted configuration | `config show` of every version prints the values of that file |
| 24 | `Piped` belongs to `src/process`, beside the capture | The rules for kill and reap stay in one package, on the proved kernel |
| 25 | `helper_path` has no override, not even for tests | The helper receives the private key of the device |
| 26 | One script runs cargo, `scripts/build-helper.py` | Environment, cache and flags are fixed in one place, and a check cannot reach the network by mistake |
| 27 | Policy rules of all areas are written by one package | Four areas add rules to the same file |
| 28 | Resources of a check are declared, not guessed from its name | Guessing stopped all workers for 35 checks. Only the benchmark needs a quiet machine |
| 29 | Tests of the iroh packages are split by work package, `tests/parity/iroh-formats` and `iroh-transfer` | Each check file then tests what its package wrote, and no test runs twice |
| 30 | `sync-evidence` waits for `one-shot-sync` | Both write `tests/parity/sync-run` and may have to fix `src/sync/run` |
| 31 | Transfers between two vaults are measured by the loopback test and not by `scripts/bench.py`. So the task `bench` does not prepare the helper | A sample needs two vaults and two programs at once |
| 32 | `replay/iroh_send` runs `sync_direction` with `iroh.open_with`, and `src/sync/run` exports no `Offer` | The replay then covers `open`, `approve`, `commit`, `done` and `settle` as they run in production. A public constructor would exist for one test only |
| 33 | `peer-cli` waits for all packages of levels 2 and 3 | It edits `src/cli`, and its gate runs the scenarios of all areas |
| 34 | Every registered oracle script has the vector mode | They all run in hosted CI, where there is no oracle |
| 35 | `helper-delivery` tests its scripts on a frozen copy of the sources. `release-evidence` compares the final archives, completes D11 and rehearses D06 locally. D06 closes after the first hosted run. | On level 2 five siblings edit the tree. Waiting for them would delay `peer-cli` |
| 36 | One `ODIN_BUILD_ROOT` per work package, and no `run cli` before `peer-cli` | Three packages of level 2 build the same `kinko` at the same time. A lock in `odin-build.py` would not help, because the program must also stay unchanged while a test runs it |
| 37 | The scratch memory of the password check is a `virtual.Arena` that ends with the call, not the heap | Sync-iroh had asked for the heap, sync-run for the arena. Only the arena lowers the peak of `sync status --online` below Go's. Compiled for the three targets; a trial with a right and a wrong password passed with and without the address sanitizer and left nothing in the caller's allocator |
| 38 | `tests/oracle.py` gets CPU time, polling interval and footprint in one change of `check-runner-3` | All three change the loop that waits for a child. Two writers would do it twice |
| 39 | `archive-timing` waits for `vault-memory` | Both change `src/storage`, and the benchmark must judge the new reading |
| 40 | One package at the end measures everything except the suite time | Paired measurements need an unchanged tree. The step limit of six hours does not hold them together with three suites and the release check |
| 41 | `ci-omissions.json` starts with the label of the sharded exchange | Its writer and `check-runner-3` work at the same time. A partial rehearsal allows a missing label, a complete one runs only after both |
| 42 | The live gate keeps testing a `-o:none` build | Project rule. The [question to the user](../user-qa/pending-optimized-live-gate.md) is open and nothing waits for it |
| 43 | Exactly two tests of `tests/test_oracle.py` need the live oracle | `delivery-evidence` checks their names in the rehearsal while `check-runner-3` adds tests to the same file |
| 44 | A script builds its mutant into a temporary directory below `oracle.output_root()` | `tests/oracle.py` refuses programs in a private tree, and a fixed path in the shared build root could be replaced by a second group. Tried with two builds at once |
| 45 | Two packages for A12 to A15, and no closing package | The findings touch two separate groups of files. The final evidence needs the combined tree and is a few commands of integration |
| 46 | The suite with the completed layout runs in the checkout, and integration moves the records back | Dispatch reads `active` after integration. A staged copy would test the same files with other caches and tools |
| 47 | The digest of the two source roots covers the build inputs only | `record-closure` edits tests and a document while the archives are built |

Deviations from Go are listed once, in the area designs, and have rows X01 to X09 in the matrix. Rows X10 to X25 cover what Go does not have, such as the provider boundary, the one-shot transfers, the check tools and the measurements. Linux compilation and native execution are recorded separately. The release and verification gates follow the supported platform set.

## Usage Examples

```sh
python -B scripts/package_checks.py run process
mise run verify:packages
mise run test
python -B scripts/package_checks.py program kinko_iroh
python -B tests/differential.py --scenarios tests/scenarios/archive --reference-only
```

## References

See `design-docs/references/README.md` for external references.

- [Workflow constraints](../../.riela/workflows/kinko-odin-migration/CONSTRAINTS.md)
- [Parity matrix](../../impl-plans/completed/odin-migration-parity.md)
- [Architecture](architecture.md) and [command interface](command.md)
