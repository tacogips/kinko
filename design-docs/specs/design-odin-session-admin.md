# Odin design: sessions and administration

Area `session-admin` of the Go to Odin migration.

## Overview

Shared names, owners, signatures, errors and test paths are fixed by the [migration contract](design-odin-migration.md). It wins where this document differs.

This document specifies the Odin replacement for `app.go`, `doctor.go`, `io.go`, `migration.go`, `password_change.go`, `password_change_fd_*.go`, `runtime_admin.go` and `session.go`. The Go sources are read with `git show main:internal/kinko/FILE`. Where behaviour is unchanged, this document names the Go function and gives only what Odin needs in addition.

Rows covered: C07 to C14, C16 to C19, E02, F10, F11, G03, G19, G29, G30, G32 to G34, G39, G43, T02, T15, T16, T23, T25, T27, T28, T30 and T43 (109 tests and the `TestMain` fixture).

Contents:

1. [Packages](#packages)
2. [Types from other areas](#types-from-other-areas)
3. [Memory and secrets](#memory-and-secrets)
4. [Session](#session)
5. [Key stores](#key-stores)
6. [Credential input](#credential-input)
7. [Command handlers](#command-handlers)
8. [Go library behaviour to reproduce](#go-library-behaviour-to-reproduce)
9. [slap types](#slap-types)
10. [Decisions and deviations](#decisions-and-deviations)
11. [What was confirmed](#what-was-confirmed)
12. [Tests](#tests)
13. [Quint model](#quint-model), [Lean theorems](#lean-theorems), [Benchmarks](#benchmarks)
14. [Limits](#limits)
15. [Shared interfaces](#shared-interfaces)
16. [Appendix: checked drafts](#appendix-checked-drafts)

## Packages

| Path | Content | Imports from this repository |
|---|---|---|
| `src/session/kernel` | Token classification and expiry arithmetic. No imports. Extracted to Lean. | none |
| `src/session` | `token.odin` (bytes, unlock, lock, status, load), `store.odin` (interface, account names, wrap key, preflight), `verify.odin` (password check), `store_darwin.odin`, `store_linux.odin`, `store_windows.odin` | `session/kernel`, `session/dbus` (Linux only), `process`, `app`, `fault`, `gostd`, `secret`, `storage`, `vault` |
| `src/session/dbus` | Secret Service client over an injected byte transport. Compiles on every host, so its codec is tested on macOS. | `fault`, `gostd`, `secret` |
| `src/input` | `line.odin`, `prompt.odin`, `password.odin`, `term_unix.odin`, `term_windows.odin`, `fd_unix.odin`, `fd_other.odin` | `app`, `fault`, `gostd`, `secret` (`sanitize_password`) |
| `src/admin` | `lifecycle.odin` (init, unlock, lock, status), `doctor.odin`, `migration.odin`, `password_change.odin`, `explosion.odin`, `base_path.odin`, `config.odin`, `localtime.odin`, `localtime_unix.odin`, `localtime_windows.odin` | `session`, `input`, `storage`, `vault`, `app`, `fault`, `gostd`, `secret` |

- The credential readers are in `src/input`, because backup, restore, folder and secrets handlers read passwords too.
- `admin` does not import `folder`. It checks for mounted folders through `Host.mounts`, a procedure value that `src/cli` fills.
- `admin` never imports `cli`, `bws` or slap. The CLI layer fills the option structs and calls a handler.

`verify:packages` checks this with the [import table](design-odin-migration.md#import-rules) of the contract: `src/session/kernel` imports nothing, `src/input` neither `src/session` nor `src/admin`, `src/session` neither `src/admin` nor `src/input`, and `src/admin` neither `src/cli` nor `src/bws`.

Core packages used: `core:crypto`, `core:crypto/ed25519`, `core:crypto/sha2`, `core:encoding/hex`, `core:encoding/base64` (encoding only), `core:io`, `core:os`, `core:sys/posix`, `core:sys/linux`, `core:sys/windows`, `core:time`, `core:time/datetime`, `core:encoding/endian`, `core:fmt` (never with secrets), `core:unicode`, `core:unicode/utf8`. `core:time/timezone` is not used (see [Local time](#local-time)). No third-party package replaces go-keyring, godbus or x/term.

## Types from other areas

This design uses the contracts in [cli-delivery](design-odin-cli-delivery.md) and [vault](design-odin-vault.md) as they stood when it was written:

| Type | Owner | Use here |
|---|---|---|
| `fault.Error`, `EXIT_*` | cli-delivery | Every exported procedure returns `fault.Error`. Codes below are given as numbers. |
| `app.Runtime`, `Input`, `Output`, `Environment` | cli-delivery | Handlers read options, streams and environment variables from it, never from the process. |
| `storage.System`, `Replace_Outcome` | vault | Files, clock, entropy, process ID and injected faults |
| `vault.Meta`, `vault.Dek` and the key procedures | vault | Metadata and data key |
| `gostd` | vault, cli-delivery | Go library behaviour |
| `secret.Secret`, `secret.sanitize_password` | contract | Password buffers and rules |
| `process.run_captured` | bws | `/usr/bin/security` |

Errors of `storage` and `vault` have code 1. A handler adds a prefix with `fault.wrap` or a code with `fault.recode`. `fault.fail(13, "Fixed message.", err.text)` replaces `newCLIError`: the message is fixed, and the original text is only the hidden cause, because Go never prints it. T28:357 reads that original text; it checks the error of `acquire_mutation_lock` instead.

Go's sentinel errors are values of `fault.Kind`: `Not_Found` (key store), `Credential`, `Locked` and `End_Of_Input`.

## Memory and secrets

1. Error texts follow the `fault.Error` ownership rule: the caller destroys them. Other non-secret scratch strings live in `context.temp_allocator`. Handlers never call `free_all`; the process exits after one command, and the test runner clears the temp allocator after each test.
2. Secrets never enter the temp allocator, a `string` built by `fmt`, or an error text. The data key (`vault.Dek`) and the wrap key are 32-byte arrays on the stack or in a caller's struct. Passwords use `secret.Secret`, which its owner sets up with `secret.init` and the backing allocator of its host. `src/input` creates a second value, for example for a confirmation, on the allocator of the one it got.
3. Every owner of a secret writes `defer crypto.zero_explicit(...)` or `defer secret.destroy(...)` on the line after acquiring it, before any other return path.
4. `secret.Secret` grows by allocating a new block, copying, wiping the old block, then freeing it. It never uses `append` on a `[dynamic]byte`, because growth would leave an unwiped copy.
5. Returned metadata is owned by the caller and released with the vault package's `destroy_meta`. `session.State` holds no pointers.
6. The 4096-byte buffer inside a `Line_Reader` holds passwords. `line_reader_destroy` wipes it.

## Session

### Types

```odin
package session
Store :: struct {
	ctx:    rawptr,
	get:    proc(ctx: rawptr, service, account: string, out: ^[STORE_MAX]byte) -> (n: int, err: fault.Error),
	set:    proc(ctx: rawptr, service, account: string, secret: []byte) -> fault.Error,
	delete: proc(ctx: rawptr, service, account: string) -> fault.Error,
}
STORE_MAX :: 2560                                    // Windows blob limit
Env   :: struct { store: Store, sys: ^storage.System } // sys holds the clock, entropy and file faults
State :: struct { permanent: bool, expires_at: i64 }   // expires_at is 0 when permanent
Password_Result :: enum u8 { Ok, Unreadable, Wrong, Invalid_Metadata }
```

There is one clock, `System.now_unix_ns`. Split its value into seconds and nanoseconds for the kernel.

`get` copies the secret into the caller's array, so no store allocates secret memory for others. A missing item has the kind `Not_Found` and the text `secret not found in keyring`. A longer item yields the error `secret too long`. Go would return it and then fail with `invalid session wrap key`; both end in `locked`.

`Store` is a borrowed handle. The state behind it has one owner:

```odin
OS_Store :: struct { ... } // private fields, declared in each store_<os>.odin
os_store_init    :: proc(s: ^OS_Store, env: ^app.Environment, allocator := context.allocator) -> Store
os_store_destroy :: proc(s: ^OS_Store) // safe on a zero value and when called twice
```

- `OS_Store` holds the environment and the allocator. On Linux it also holds the `dbus.Client`, the socket and a `connected` flag. On macOS and Windows `os_store_destroy` has nothing to release.
- `Store.ctx` points to the `OS_Store`. Do not copy or move it after `os_store_init`, and let it outlive every `session.Env` that uses the handle.
- `os_store_init` does no I/O and cannot fail. The connection opens at the first operation.
- `os_store_destroy` calls `dbus.destroy`, then closes the socket. A transport error does the same before the next operation reconnects.
- `src/main.odin` owns the only one: initialize it before `cli.run`, destroy it after `cli.run` and before `os.exit`, which skips `defer`. Tests use `defer`.
- Tests that use `Fake_Store` need no `OS_Store`. There are no package-level mutable stores.

### Procedures

```odin
unlock        :: proc(env: ^Env, dir: string, timeout: time.Duration, permanent: bool, password: string) -> fault.Error
lock          :: proc(env: ^Env, dir: string, warnings: ^app.Output) -> fault.Error
status        :: proc(env: ^Env, dir: string) -> (unlocked: bool, state: State, err: fault.Error)
load_dek      :: proc(env: ^Env, dir: string, dek: ^vault.Dek) -> (state: State, err: fault.Error)
load_dek_with :: proc(env: ^Env, dir: string, meta: ^vault.Meta, dek: ^vault.Dek) -> (state: State, err: fault.Error)
diagnose      :: proc(env: ^Env, dir: string, meta: ^vault.Meta) -> (warning: string)
inspect       :: proc(env: ^Env, dir: string, meta: ^vault.Meta, dek: ^vault.Dek) -> (stage: Stage, state: State, err: fault.Error)
preflight     :: proc(env: ^Env) -> fault.Error
delete_wrap_key     :: proc(env: ^Env, dir: string) -> fault.Error
delete_wrap_key_for :: proc(env: ^Env, dir: string, meta: ^vault.Meta) -> fault.Error
verify_password     :: proc(env: ^Env, dir, password: string, dek: ^vault.Dek) -> (result: Password_Result, err: fault.Error)
```

On any error `dek` is all zero. `warnings` may be nil.

| Odin | Go | Notes |
|---|---|---|
| `unlock` | `unlockSessionWithMode` | A `Decrypt_Failed` from the unwrap becomes the kind `Credential` with the text `unlock failed`. Other texts as in Go. |
| `lock` | `lockSessionWithWarning` | Remove the token first, then the wrap key. Only the first failure is an error. |
| `status` | `sessionStatusWithState` | Metadata errors pass through unchanged; everything else means locked. |
| `load_dek_with` | `verifyAndLoadSessionDEK` | Text `locked`, kind `Locked`, exit 1. The only other text comes from an invalid public key in the metadata. |
| `diagnose` | `diagnoseSessionToken` | Returns `""` or one line, including the `WARNING session-token:` prefix. |
| `inspect` | none | The checks shared by `load_dek_with` and `diagnose`. Reads only. |
| `preflight` | `ensureSessionSecretStoreReady` | Set, get, compare, delete, and one more best-effort delete on every path after a successful set. |
| `verify_password` | `verifyVaultPasswordValue` | Texts and codes in [Password verification](#password-verification). |

`load_dek_with` and `diagnose` both call `inspect`, which returns the stage reached, so the two cannot disagree about what counts as valid. `inspect` never writes a file or changes the store. `err` is set only for `Unreadable` (the read error that `doctor` prints) and `Bad_Public_Key`.

```odin
Stage :: enum u8 { Missing, Unreadable, Bad_JSON, Bad_Payload_B64, Bad_Signature_B64, Bad_Public_Key,
	Bad_Signature, Bad_Payload_JSON, Permanent_With_Expiry, Bad_Expiry, Expired, No_Wrap_Key, Bad_DEK, Active }
```

The order of the checks is the order of the enum and equals Go's order in both functions. `load_dek_with` maps `Active` to success, `Bad_Public_Key` to the key error, and everything else to `locked`. On `Expired` it first calls `lock` and ignores the result. `diagnose` maps `Missing`, `Expired` and `Active` to no warning, and wipes the data key it does not need. Only `load_dek_with` locks on expiry, so `status`, and with it the first step of `unlock`, can delete the token and the wrap key. A caller that must not change anything uses `inspect`.

### Authorization kernel

`src/session/kernel/kernel.odin` holds two pure procedures. `load_dek_with` and `diagnose` call `classify`; `unlock` calls `expiry_seconds`.

```odin
MAX_EXPIRY :: i64(9223371974719179007) // Go's time.Unix wraps above this value
classify       :: proc(permanent: bool, expires_at, now: i64) -> u8 // INVALID 0, EXPIRED 1, ACTIVE 2
expiry_seconds :: proc(now_seconds, now_nanos, timeout: i64) -> i64  // floor((now + timeout) in seconds)
```

`now` is in whole seconds. Go compares with nanosecond precision, but expiry is a whole second, so `now < expiry` has the same answer on whole seconds. Above `MAX_EXPIRY` Go's conversion wraps into the past and the token counts as expired. The kernel keeps that result.

The procedure must not be called `decide`. Lean reserves the word and the extractor renames it.

### Token bytes (F10)

File `lock/session.token`, mode 0600, written with `storage.replace_file`. `Replaced_Unsynced` is an error, as in Go. Content, without a trailing newline:

```text
{"payload_b64":"<standard base64 of payload>","sig_b64":"<standard base64 of 64-byte signature>"}
```

Payload, compact JSON in this key order. `permanent` appears only when true; its expiry is then 0.

```text
{"expires_at_unix":1767225600,"enc_dek":"{\"nonce_b64\":\"...\",\"ciphertext_b64\":\"...\"}"}
{"expires_at_unix":0,"permanent":true,"enc_dek":"..."}
```

- `enc_dek` is the encrypted-blob JSON from the vault package as a JSON string. Go escapes `<`, `>` and `&` as `\u003c`, `\u003e` and `\u0026`, and U+2028 and U+2029 likewise. Use `gostd.json_append_string`.
- The blob is the data key sealed with the wrap key and the context `kinko.session_dek.v1`.
- The signature is Ed25519 over the payload bytes exactly as stored. Verification uses the decoded bytes. It never re-encodes.
- The stored private key is Go's 64-byte form, seed followed by public key. `core:crypto/ed25519` takes the first 32 bytes. Wipe both copies after signing.
- Reading uses `gostd.json_parse` and follows `encoding/json`: case-insensitive keys, unknown keys ignored, last duplicate wins, `null` leaves the zero value, trailing data rejected, and only integer literals in range for `expires_at_unix` (`5.0` and `1e3` are errors).
- Base64 decoding is `gostd.base64_decode`. Verification is `vault.verify_signature`.
- A signature whose length is not 64 is a bad signature, not an error.

### Unlock sequence

1. If bounded and `timeout <= 0`: `timeout must be positive`.
2. Load metadata: `load meta: ...`.
3. Unwrap the data key: kind `Credential`, or `unwrap data key: ...`.
4. If `session_key_source` is blank after trimming: take the mutation lock, reload the metadata, check again, then write a new random session key pair. Any failure is wrapped as `migrate session key metadata: ...`. Inner texts are in `migrateLegacySessionKeyLocked`. A normal unlock never takes the lock (T43:376).
5. Acquire `lock/.session.lock` and keep it through token publication. Reload the metadata to verify that the vault's machine ID still matches. Load the wrap key, creating it only when the store says `Not_Found`. Any other store failure gets `prepare session wrap key: ...`.
6. Seal the data key: `encrypt session dek: ...`. Open the private key: `load session private key: ...`.
7. Read the clock, build the payload, sign, write.

A password change can run between steps 2 and 7. The token is then signed with the old session key and fails verification against the new metadata. The handler's final status check reports `locked` with exit 13. The model covers this as `race`. A wrap key may remain under the old account name; without its token it opens nothing. Go behaves the same way.

Expiry cleanup acquires the same session lock and compares the current token bytes with the expired token it observed. It revokes the wrap key only after removing that token. Explicit lock also uses the session lock when the lock directory exists.

## Key stores

### Names (F11)

| Item | Value |
|---|---|
| Service | `kinko-session-wrap` |
| Account | `kinko-session-wrap:` + lower hex SHA256(`kinko.session.wrap.account.v1:` + Clean(dir) + `:` + `session_pub_key_b64`) |
| Secret | standard base64 of 32 random bytes (44 characters) |
| Probe account | `kinko-session-wrap-probe:<pid>:<unix nanoseconds>` |
| Probe secret | standard base64 of 16 random bytes |

`Clean` is Go's `filepath.Clean` for the target OS. It does not resolve symlinks, so another spelling of the same directory is another account. A stored value that does not decode to 32 bytes gives `invalid session wrap key`. The value is not overwritten.

### macOS

`store_darwin.odin` starts `/usr/bin/security` by absolute path, as go-keyring 0.2.6 does. Items written by either implementation are then readable by the other without a new keychain prompt. It never links Security.framework.

| Operation | Command | Result |
|---|---|---|
| get | `find-generic-password -s SERVICE -wa ACCOUNT` | Combined stdout and stderr. On nonzero exit, output containing `could not be found` means `Not_Found`. |
| set | `-i`, with one line on stdin: `add-generic-password -U -s SERVICE -a ACCOUNT -w go-keyring-base64:B64` and a newline | The secret never appears in argv. Output is discarded. Lines above 4096 bytes are refused: `data passed to Set was too big`. |
| delete | `delete-generic-password -s SERVICE -a ACCOUNT` | Same `could not be found` rule. |

- `B64` is the standard base64 of the secret string, so our base64 text is encoded twice. On get, trim the output, then decode the prefix `go-keyring-base64:` (base64) or `go-keyring-encoded:` (hex). Without a prefix the text is the secret.
- Go quotes service and account with shellescape when a character is outside `[A-Za-z0-9_@%+=:,./-]`. Our names never contain one. The Odin store refuses such names instead of quoting them. This also blocks command injection into `security -i`.
- Any other failure has the text `exit status N`, or `signal: NAME` when killed.
- Start it with `process.run_captured`: the resolved path, `Request.stdin` for `set`, no deadline. The combined output is `stdout` followed by `stderr`. Exit codes and signal names come from `process.decode_status` and its tables. Do not use `os.process_start`, `os.process_wait` or `os.process_exec`: on Darwin the reported code has extra high bits (see [What was confirmed](#what-was-confirmed)).
- Both output buffers and the command line live in a `secret.Arena` that is wiped before the store returns.
- The child inherits the environment unchanged. A changed `HOME` makes macOS show a dialog, so the store never alters it.

### Linux

`store_linux.odin` supplies the transport and `src/session/dbus` the protocol. godbus 5.1.0 and go-keyring's `secret_service` define the behaviour.

Bus address, first match (variables come from `app.Environment`):

1. `DBUS_SESSION_BUS_ADDRESS`, unless empty or `autolaunch:`.
2. `/run/user/<uid>/bus` if it exists, as `unix:path=...`.
3. `/run/user/<uid>/dbus-session`, if it starts with `DBUS_SESSION_BUS_ADDRESS=`: the rest without trailing CR and LF.
4. Combined output of `dbus-launch`: the text between the first `=` and the first newline. Otherwise `dbus: couldn't determine address of session bus`.

An address is a `;`-separated list. Try each `unix:` entry with `path=` or `abstract=` (percent-decoded) in order. Other transports are a recorded deviation.

Handshake: send one NUL byte, then `AUTH`. Expect `REJECTED <mechanisms>`. If `EXTERNAL` is offered, send `AUTH EXTERNAL <hex of decimal euid>` and expect `OK <guid>`. Send `BEGIN`, then call `org.freedesktop.DBus.Hello`. Skip `NEGOTIATE_UNIX_FD`, because no descriptor is ever passed. Lines end with CRLF.

Messages are little-endian, protocol version 1. The codec needs the types `y b u s o g v`, arrays, structs and dict entries, with the usual alignment. Limits: 128 MiB per message, 64 MiB per array, nesting depth 32. Every length is checked against the remaining bytes before use. An error reply becomes an error with its first string argument as text, or the error name if there is none, as godbus does.

| Step | Call on `org.freedesktop.secrets` |
|---|---|
| Session | `Service.OpenSession("plain", variant "")` at `/org/freedesktop/secrets`; closed on every path |
| Collection | `Properties.Get(Service, Collections)`: `/org/freedesktop/secrets/collection/login` if listed, else `/org/freedesktop/secrets/aliases/default` |
| Unlock | `Service.Unlock([path])`. If a prompt path other than `/` is returned, run the prompt. The unlocked and prompted paths together must be exactly one, and equal to the request unless the request was the alias. Otherwise, and whenever the prompt was dismissed: `failed to unlock correct collection 'PATH'` |
| Find | `Collection.SearchItems({username: ACCOUNT, service: SERVICE})`; the first path, or `Not_Found` |
| Get | Unlock the item, then `Item.GetSecret(session)`, returning `(oayays)`; the third field is the secret |
| Set | `Collection.CreateItem(properties, (session, [], secret, "text/plain; charset=utf8"), true)`, then its prompt. Properties: `org.freedesktop.Secret.Item.Label` = `Password for 'ACCOUNT' on 'SERVICE'` and `org.freedesktop.Secret.Item.Attributes` = the two attributes |
| Delete | `Item.Delete`, then its prompt |

Go's order is: set opens the session before unlocking the collection; get finds the item before opening the session; delete does not open one. Keep it.

A prompt means: add a match rule for the prompt path and interface, call `Prompt.Prompt("")`, wait for the `Completed` signal `(dismissed, result)`, then remove the rule. Go waits without a limit because a person answers. Keep that. Signals for other paths are ignored.

`dismissed` is true when the user cancels. No operation may then report success. The prompt procedure returns `dismissed` to its caller; the match rule is removed on that path too.

| Operation | Result when dismissed | Visible effect |
|---|---|---|
| Unlock of a collection or item | `failed to unlock correct collection 'PATH'`, as in Go | the calling operation fails |
| Set | `prompt dismissed` | `unlock` fails: `unlock failed: prepare session wrap key: prompt dismissed`, exit 13. Preflight: `keychain set failed: prompt dismissed`. |
| Delete | `prompt dismissed` | Password change rolls back: `Failed to revoke previous session wrap key. Password change was rolled back.` `lock` removes the token, prints its warning and exits 0. |

go-keyring ignores `dismissed` for set and delete and reports success. That is a [deviation](#decisions-and-deviations): a password change must not claim that the old key is revoked when it still exists.

One connection per process is enough. Its socket is opened with `SOCK_CLOEXEC`, so `kinko exec` does not pass it to a child. The lifecycle is described under [Types](#types).

Message buffers follow the growth rule of `secret.Secret`. `get_secret` and `set_secret` wipe the buffers with `defer` before they return, so wrap-key bytes do not stay in memory while a child runs. `destroy` wipes again and frees.

```odin
package dbus
Transport :: struct {
	ctx:   rawptr,
	read:  proc(ctx: rawptr, dst: []byte) -> (n: int, err: fault.Error), // n is 0 at end of stream
	write: proc(ctx: rawptr, src: []byte) -> fault.Error,                  // writes everything or fails
}
connect    :: proc(c: ^Client, t: Transport, euid: int, allocator := context.allocator) -> fault.Error
get_secret :: proc(c: ^Client, service, account: string, out: []byte) -> (n: int, err: fault.Error)
set_secret :: proc(c: ^Client, service, account: string, secret: []byte) -> fault.Error
delete_secret :: proc(c: ^Client, service, account: string) -> fault.Error
destroy    :: proc(c: ^Client) // wipes and frees the message buffers; safe on a zero value. The caller closes the transport.
```

### Windows

Credential Manager through Advapi32. `core:sys/windows` has no binding for it, so `store_windows.odin` declares `CredReadW`, `CredWriteW`, `CredDeleteW` and `CredFree` and asserts `size_of(CREDENTIALW) == 80`.

| Field | Value |
|---|---|
| Target name | `SERVICE:ACCOUNT` |
| Type, persist | generic (1), local machine (2) |
| User name | `ACCOUNT` |
| Blob | the secret bytes, at most 2560: `data passed to Set was too big` |

Error 1168 (`ERROR_NOT_FOUND`) is `Not_Found`. Delete reads first, then deletes. Wipe the blob before `CredFree`. Other errors use the Windows system message, as Go's `syscall.Errno` does.

## Credential input

### Types

```odin
package input
Line_Reader :: struct { input: ^app.Input, data: [4096]byte, start, end: int }
Answers     :: struct { input: ^app.Input, reader: ^Line_Reader } // reader is nil on a terminal
Change_Options :: struct { current_stdin, new_stdin, force_tty: bool, current_fd, new_fd: int } // -1: not given
```

An `app.Input` without a file is never a terminal. Terminal tests pass a pseudo-terminal from `tests/fixture/pty` as the file, so no hook for the terminal check or the no-echo read is needed.

`Line_Reader` stands for `*bufio.Reader`. It issues one `read` at a time, into its free space, and only when it holds no newline. This matters: how much input one reader takes ahead decides what the next one sees. It does not remember an end of input, so a terminal can go on after Ctrl-D.

### Procedures

| Odin | Go | Behaviour |
|---|---|---|
| `read_line(r, out)` | `ReadString('\n')` | Includes the newline. At the end, returns the partial line and the kind `End_Of_Input`. |
| `read_secret(src, stderr, prompt)` | `readSecret` | Prompt, no-echo read, newline, trim. `empty secret not allowed`. If the no-echo read fails, continues with a new `Line_Reader`. |
| `read_secret_buffered(r, stderr, prompt)` | `readSecretWithPromptBuffered` | Prompt, line, trim, same empty text. |
| `read_with_confirm(src, shared, stderr)` | `readPasswordWithConfirm` | On a terminal, `read_secret` twice. Otherwise uses `shared`, or a new reader if `shared` is nil. `password mismatch`. |
| `read_no_trim(src, stderr, prompt)` | `readSecretNoTrim` | For password change, backup and restore. |
| `read_password_line(r)` | `readPasswordLine` | `EOF` when no byte was read; otherwise `normalize`. |
| `read_change(src, stderr, options)` | `readPasswordChangeInputs` | Returns current and new password. |
| `read_fd(env, fd)` | `readPasswordFromFD` | Timeout from `fd_read_timeout`, 4096-byte cap, `normalize`. |
| `fd_read_timeout(env)` | `passwordFDReadTimeout` | In `password.odin`, on all platforms: `proc(env: ^app.Environment) -> time.Duration`, with `DEFAULT_FD_TIMEOUT :: 5 * time.Second`. Reads `KINKO_PASSWORD_FD_TIMEOUT` in `app.Environment`. Only this package and its tests use it. |
| `normalize`, `normalize_confirmed` | `normalizePasswordInput`, `normalizeConfirmedPassword` | The second applies `secret.sanitize_password` to both values. |
| `confirm(r, stderr, prompt)` | `confirmPrompt` | True for `y` or `yes` after trimming, any ASCII case. End of input is not an error. |
| `confirm_tty(src, stderr, prompt)` | `confirmPromptTTYAware` | Opens `/dev/tty`, or `CONIN$` on Windows. |
| `answers(src, reader)` | `passwordVerificationInputFor` | Returns `Answers`: the terminal, or one shared `Line_Reader` for the password and all later answers. |

`src` is a `^app.Input` and `stderr` a `^app.Output`. `secret.sanitize_password` applies in this order: trim, `password must not be empty after trimming whitespace`, `password must be valid UTF-8`, `control characters are not allowed in password`.

### Password change input modes

Evaluated in this order. Every failure exits 11 with the text shown.

| Condition | Result |
|---|---|
| Any descriptor and any stdin flag | `mixed stdin/fd password input modes are not supported` |
| One descriptor only | `both --current-fd and --new-fd are required` |
| Both descriptors | Read the current password fully, then the new one |
| One stdin flag only | `both --current-stdin and --new-stdin are required` |
| Both stdin flags on a terminal | `stdin is a TTY; non-interactive stdin mode is not allowed` |
| Both stdin flags | Two lines from one reader. Failures: `read current password: ...`, `read new password: ...` |
| None, terminal | Three no-echo prompts: `Current password: `, `New password: `, `Confirm new password: ` |
| None, no terminal, `--force-tty` | The same three prompts, read as lines |
| None, no terminal | `interactive password prompts require a TTY; use --current-stdin/--new-stdin or --current-fd/--new-fd` |

A negative descriptor counts as not given, so `--current-fd=-5` falls through to the interactive mode. A mismatch in the confirmation gives `new password confirmation does not match`.

### Descriptor reading (E02)

`fd_unix.odin` (`#+build darwin, linux`) follows `readPasswordBytesFromFD`:

1. `dup`; failure: `dup file descriptor: ERRNO`.
2. Save the flags with `F_GETFL`, then set `O_NONBLOCK`.
3. Register the restoration with `defer` right after a successful change. Close the duplicate after restoring. The flag belongs to the shared open file, so the caller's descriptor is affected until it is restored.
4. Poll with the remaining time in whole milliseconds, at least 1. Retry on `EINTR`.
5. Read 512-byte chunks until end of input, `EAGAIN` or a short read. Stop as soon as more than 4096 bytes are held.

Texts: `password input read timed out after 5s`, `password input fd reported poll error`, `password input exceeds maximum size (4096 bytes)`. The deadline uses the monotonic clock. `KINKO_PASSWORD_FD_TIMEOUT` is trimmed and parsed as a Go duration. Empty, invalid or not positive means 5s, without a warning.

`fd_other.odin` (`#+build windows`) returns `fd password input is not supported on this platform; use --current-stdin/--new-stdin`.

### No-echo reading

Unix, as `x/term` does: save the terminal state, clear `ECHO`, set `ICANON`, `ISIG` and `ICRNL`, apply with `TCSANOW`, restore on return. Windows: clear `ENABLE_ECHO_INPUT` and `ENABLE_LINE_INPUT`, set `ENABLE_PROCESSED_INPUT`, restore on return.

Then read one byte at a time. Backspace (`0x08`) deletes the last byte. On Unix `\n` ends the line and `\r` is dropped; on Windows `\r` ends it and `\n` is dropped. End of input returns what was read, or `EOF` if nothing was.

A descriptor is a terminal when `tcgetattr` (Unix) or `GetConsoleMode` (Windows) succeeds. Do not use `os.is_tty`: on Windows it also accepts `NUL`.

As in Go, a signal during the prompt ends the process without restoring echo. See [Decisions](#decisions-and-deviations).

### Password verification

`session.verify_password` is shared by `show`, bulk delete, path prune and sync. The result value lets a caller map the same failure to its own code, which secrets-shell needs.

| Result | Text | Code |
|---|---|---|
| `Unreadable` | `cannot verify password: ...` | 1 |
| `Wrong` | `password verification failed` | 10 |
| `Invalid_Metadata` | `vault password metadata is invalid` | 14 |

Migration and explosion use their own texts and call the vault unwrap directly.

## Command handlers

### Signatures

All handlers follow the convention `proc(h: ^Host, options) -> fault.Error`.

```odin
package admin
Host :: struct { rt: ^app.Runtime, env: ^session.Env, mounts: Mount_Guard, backing: mem.Allocator } // Mount_Guard: see the contract
Unlock_Options    :: struct { timeout: time.Duration, timeout_given, permanent: bool } // default 9h
Migration_Options :: struct { yes, json: bool }

init            :: proc(h: ^Host) -> fault.Error
unlock          :: proc(h: ^Host, o: Unlock_Options) -> fault.Error
lock            :: proc(h: ^Host) -> fault.Error
status          :: proc(h: ^Host) -> fault.Error
doctor          :: proc(h: ^Host) -> fault.Error
migration       :: proc(h: ^Host, o: Migration_Options) -> fault.Error
password_change :: proc(h: ^Host, o: input.Change_Options) -> fault.Error
explosion       :: proc(h: ^Host) -> fault.Error
config_show     :: proc(h: ^Host) -> fault.Error
config_set      :: proc(h: ^Host, key, value: string) -> fault.Error
```

Handlers borrow the host. `backing` is not the run arena. A handler sets up each password with `secret.init(&s, h.backing)` before it passes it to `src/input`, and loads `Vault_Data` and `Config` with it. `init` and `explosion` fail with 13 if `mounts.check` is nil. The data directory, bootstrap path, explicit marker and keychain preflight mode come from `h.rt.opts`, already finalized. Write errors on stdout and stderr are ignored where Go ignores them; only `migration` reports them, and prompts fail when stderr cannot be written.

### init (C07)

Follow `runInit` step by step. Points that are easy to miss:

1. All three of `meta.v1.json`, `vault.v1.bin`, `config.v1.bin` present (following symlinks, not directories): two warning lines, then the shared explosion flow. An abort ends with exit 0 and changes nothing.
2. Any of those three or the marker still present: `data dir DIR contains partial or complete vault data; move it aside or run 'kinko explosion' first`, exit 1.
3. The keychain preflight runs before any directory is created.
4. Three password attempts. `password setup failed after 3 attempts: ...`, exit 1. The prompts are `New password: ` and `Confirm password: `. The prompts only trim. `vault.init_vault` then sanitizes once; a failure is `normalize password: ...`, exit 1, with the directories already created and no further attempt.
5. Acquire the mutation lock. Inspect the three vault files and marker with `lstat`. Refuse any existing object or inspection failure. Keep the lock through `vault.init_vault` and `storage.write_bootstrap_after_init`. Print the notice on stderr.
6. `initialized` on stdout.

Readers: after a reinitialization with piped input, all password attempts use the reader returned by the explosion flow. Without one, each attempt creates a new `Line_Reader` on raw stdin, so a failed first attempt also discards whatever that reader had taken ahead. The oracle does this and Odin keeps it. On a terminal, attempts always read raw stdin.

### unlock, lock, status (C08 to C10)

`unlock` in order:

| Step | Failure | Code |
|---|---|---|
| `--permanent` with an explicit `--timeout`, before preflight | `--permanent and --timeout are mutually exclusive` | 11 |
| Read the status | `Failed to inspect session status.` | 13 |
| Unlocked and neither option given: print the status, stop | | 0 |
| Unlocked with an option: lock first | `Lock existing session before unlock refresh failed.` | 13 |
| Keychain preflight, required | `keychain unavailable for unlock` | 13 |
| Keychain preflight, best effort | A `WARNING:` line, continue | |
| Three attempts, one shared reader | see below | |
| Read the status again | `Failed to inspect session status after unlock.` | 13 |
| Still locked | `locked` | 13 |

Attempts: an input failure prints `Credential input failed: ERR. Try again (N attempts left).` and finally gives `unlock failed after 3 attempts: ERR` (13). A wrong password prints `Unlock failed. Try again (N attempts left).` and finally gives `unlock failed after 3 attempts: credential mismatch or wrapped-key integrity failure` (10). Any other failure stops at once with `unlock failed: ERR` (13).

Go derives code 10 by searching the message for two substrings. Only the last wrong-password text contains them, so Odin sets the code where the text is made.

The refresh locks before it asks for the password. A failed refresh therefore leaves the vault locked. The invariant `failed_refresh_locks` states this.

`status` prints `locked`, `unlocked (permanent)` or `unlocked (auto-lock at 2026-01-01 09:00:00 JST)`. Without metadata it fails with the path error and exit 1. `lock` prints nothing on success. Without metadata it succeeds silently.

### doctor (C14)

Follow `runDoctor`; the exact lines are in `doctor.go`. Output goes to stdout and the exit code stays 0 when there are warnings. The two `OK` lines appear only when there is no warning. Metadata failures: `Vault metadata is missing.` or `Failed to load vault metadata.`, both 13. `doctor` never locks, prompts or runs the keychain preflight.

The CLI layer picks between this handler and the `bws` doctor. Provider flags without `--provider=bws` give `Doctor provider flags require --provider=bws.` (11) before any preflight.

### migration (C13)

Follow `runMigrationWithOptions`. One step exists, so a table of steps is not needed; keep the result as `{mode, pending, applied}` and the name as a constant.

| Failure | Text | Code |
|---|---|---|
| First load | `Failed to load vault metadata.` | 13 for a path error, else 14 |
| Load under the lock | `Failed to reload vault metadata under mutation lock.` | 13 for a path error, else 14 |
| Invalid machine ID | `Vault machine_id is invalid.` | 14 |
| Password input | `Failed to read vault password.` | 13 |
| Lock | `Migration could not acquire mutation lock.` | 12 |
| Wrong password | `Vault password verification failed.` | 10 |
| Other unwrap failure | `Vault metadata is invalid.` | 14 |
| ID generation | `Migration "assign-machine-id" failed.` | 13 |
| Save | `Failed to persist migrated vault metadata atomically.` | 13 |
| Output | `Failed to write migration output.` | 13 |

The password is read before the lock and checked against metadata read under it (T25:212). JSON output is one line: `{"mode":"preview","steps":[{"name":"assign-machine-id","pending":true,"applied":false}]}`. After an apply, `pending` stays true and `applied` is true. With `--yes` and nothing pending the mode is `apply` and no password is asked.

Text output: `no pending migrations`; or `migration preview` or `migrations applied`, then `pending assign-machine-id` or `applied assign-machine-id`. If another process applied the step meanwhile, metadata is still saved and the output is `no pending migrations`.

### password change (C12)

| Step | Failure | Code |
|---|---|---|
| Read input | text from [input modes](#password-change-input-modes) | 11 |
| `sanitize_password`, current | `Current password is invalid.` | 11 |
| `sanitize_password`, new | `New password does not satisfy policy requirements.` | 11 |
| Mutation lock | `Password change could not acquire mutation lock.` | 12 |
| Load metadata | `Failed to load vault metadata.` | 13 |
| Unwrap, invalid metadata | `Metadata/KDF parameters rejected by safety validation.` | 14 |
| Unwrap, wrong password | `Current password is invalid.` | 10 |
| Unwrap, other | `Failed to verify current password.` | 13 |
| Same password | `New password must differ from current password.` | 11 |
| KDF floor | `Metadata/KDF parameters rejected by safety validation.` | 14 |
| New wrap | `Failed to produce new password wrap.` | 13 |
| New session key pair | `Failed to update session key material.` | 13 |

The same-password check comes after authentication, so it reveals nothing to someone without the password. Compare with `crypto.compare_constant_time`.

Commit, with the lock held:

1. Save the new metadata: new salt, wrap, session key pair, `session_key_source` `random`, floored KDF parameters, `updated_at`.
2. Outcome `Not_Replaced`: `Failed to persist password update atomically. No changes were applied.`
3. Outcome `Replaced_Unsynced`: save the previous metadata. If that succeeds, use the same text; it is now true. If not: `Failed to confirm password update, and rollback failed. The new password may already be in effect.` This is a [deviation](#decisions-and-deviations).
4. Delete the wrap key of the previous metadata. On failure save the previous metadata: `Failed to revoke previous session wrap key. Password change was rolled back.` or `Failed to revoke previous session wrap key after password update, and rollback failed.`
5. Lock, with warnings on stderr. On failure save the previous metadata: `Failed to revoke active sessions. Password change was rolled back.` or `Failed to revoke active sessions after password update, and rollback failed.`
6. `Password changed successfully. Vault is now locked.`

All failures in steps 2 to 5 exit 13. The rollback uses a deep copy taken before step 1.

### explosion (C19)

Follow `runExplosionFlow`. It takes a `^input.Line_Reader` as storage and returns `(destroyed: bool, err: fault.Error)`. `init` goes on reading from that storage.

Order is the three `DANGER` lines, password, target validation, mount check, confirmation and token prompt. Then take the mutation lock, validate the target and layout again, and take the session lock. Compare the authenticated metadata bytes and reload the folder configuration for a fresh mount check before deleting the wrap key and purging. Both locks are held through the purge. Failure to take the mutation lock gives exit 12 and `Explosion could not acquire mutation lock.` Other failures exit 1. A wrap key deletion failure warns and the purge proceeds. Declining or typing a wrong token prints `aborted` on stdout and exits 0. An empty token line gives `empty secret not allowed`. The token prompt is `Type confirmation token "TOKEN" to proceed: `.

- Token: upper hex of the first 6 bytes of SHA256(`kinko.explosion.v1:` + Clean(dir)).
- Allowed bases are `HOME/.local` and the temp directory, both cleaned. The home and temp directories come only from `rt.env`, never from the process or a Win32 call.
- Resolve the home directory first: `HOME`, or `USERPROFILE` on Windows. Empty or missing gives `resolve home dir: $HOME is not defined` (`%userprofile%` on Windows).
- Temp directory on Unix: `TMPDIR` if not empty, else `/tmp`.
- Temp directory on Windows: the first of `TMP`, `TEMP` and `USERPROFILE` that is not empty, made absolute with `abs_path` of secrets-shell. This is the search order of `GetTempPathW`. `USERPROFILE` is known to be set by then, so no fallback and no system call is needed. `GetTempPath2W` is not used: `core:sys/windows` lacks it, and older Windows 10 builds do not export it.
- Containment is `is_within`, which decides like Go's `filepath.Rel`. The [draft](#path-containment-draft) was compared with Go. It works on path elements after the volume name:
  - A base that ends with a separator, such as `/` or `C:\`, contains everything below it.
  - `/tmpfoo` is not inside `/tmp`.
  - A remainder that begins with `..` is refused, also for a name such as `..x`.
  - One rooted and one relative path never match.
  - On Windows every element and the volume, not only the drive letter, compare with `strings.equal_fold`.
- The denylist also contains the temp directory and compares exact bytes, as in Go.
- The layout check is `storage.validate_purge_layout` and the purge `storage.purge_data_files`. This handler owns the base, denylist, marker and mount checks. The purge must not follow symlinks inside `folders`. The data, `vault` and `lock` directories remain.

### config (C16 to C18)

`config show` prints `KEY=VALUE` sorted by key bytes. `config set` takes the lock first (12, `Vault mutation in progress.`), then loads the data key, changes one entry and saves. It keeps unrelated and internal entries and prints nothing. `showSecrets*`, `getSecret`, `sortedKeys` and `runProfile` from `runtime_admin.go` belong to secrets-shell. The bootstrap writer belongs to vault.

## Go library behaviour to reproduce

Trim, base64, quoting, path cleaning, JSON and file error texts are specified in the [vault design](design-odin-vault.md#go-library-behaviour) (`gostd`). Durations are specified in the [cli-delivery design](design-odin-cli-delivery.md) (`gostd`). This area depends on the following points, checked here against Go.

**Trim.** Use `gostd.trim_space`. Odin's `strings.trim_space` also strips U+200B, U+200E, U+200F and U+FEFF, which Go keeps. A password ending in one of them would stop working.

**Durations.** Vectors for `gostd.parse_duration` and `format_duration`:

| Input | Result |
|---|---|
| `""`, `.s`, `--5s`, `9223372036854775808ns`, `2562048h` | `time: invalid duration "INPUT"` |
| `5` | `time: missing unit in duration "5"` |
| `1H`, `1d`, `1e3s` | `time: unknown unit "H" in duration "1H"`, and so on |
| `1.s`, `.5s`, `1h30m`, `+5s`, `1us`, `1µs`, `1μs`, `-9223372036854775808ns` | valid |
| 1500 ns, 9 h, the largest value, 0 | print as `1.5µs`, `9h0m0s`, `2562047h47m16.854775807s`, `0s` |

### Local time

`status` and `unlock` print the expiry in Go's format `2006-01-02 15:04:05 MST`.

```odin
Zone :: struct { name: string, offset: i64, dst: bool }
local_zone   :: proc(env: ^app.Environment, sec: i64) -> Zone // localtime_unix.odin, localtime_windows.odin; name in the temp allocator
parse_tzif   :: proc(data: []byte) -> (f: Tz_File, ok: bool) // borrows data
lookup       :: proc(f: ^Tz_File, sec: i64) -> Zone          // sec > 0
format_local :: proc(sec: i64, zone: Zone, allocator := context.temp_allocator) -> string
```

`localtime.odin` is a small port of Go's `zoneinfo_read.go` and `zoneinfo.go`. Parsing and lookup allocate nothing. It compiles on every platform and uses only the calendar procedures of `core:time/datetime`. The [draft](#local-time-draft) was compared with Go. Do not use `core:time/timezone`, not even for parsing:

- It drops the table of local time types, which Go needs for instants before the first transition.
- It returns no region for a zone with a single type at offset 0. `TZ=GMT` would print `UTC`.
- It stores the first footer rule, the start of daylight time, as `std_date` and the second as `dst_date`.
- It rejects version 1 files, and it indexes the footer without checking its length.
- It gives a wrong offset exactly at a transition and wraps after the year 2262.

Behaviour of the port:

- Versions 1, 2 and 3. Version 1 has 32-bit times and usually no footer. All other versions, truncated files, files without types and out-of-range indexes are rejected.
- Lookup takes the last transition at or before the instant.
  - Before the first transition it follows `lookupFirstZone`.
  - Without transitions it takes type 0.
  - After the last transition, or without any, a valid footer decides. An invalid footer is ignored.
- Footer: names in `<...>` or at least 3 characters, offsets up to 168 hours, rules `Jn`, `n` and `Mm.w.d`, times that may be negative. A daylight name without rules means `,M3.2.0,M11.1.0`. If the second rule comes first in the year, the two zones swap (southern hemisphere).
- The abbreviation is printed as stored, for example `JST` or `-03`. An empty one prints the offset as `+0900`.

Zone source on Unix, from `rt.env`:

| `TZ` | Source |
|---|---|
| unset | `/etc/localtime` |
| empty, `:`, `UTC` or `:UTC` | UTC |
| absolute path, after one leading `:` is dropped | that file |
| other name, after one leading `:` is dropped | the first file that loads and parses in `/usr/share/zoneinfo/`, `/usr/share/lib/zoneinfo/`, `/usr/lib/locale/TZ/`, `/etc/zoneinfo/` |

If nothing loads, use the name `UTC` and offset 0. Files above 10 MiB count as not loaded.

Windows ignores `TZ`. `core:sys/windows` has the struct `TIME_ZONE_INFORMATION` but not the procedure, so declare `GetTimeZoneInformation` from `Kernel32`. Without a standard date the offset is `-Bias` minutes. Otherwise follow `initLocalFromTZI` and `pseudoUnix`, but compute the two transitions only for the year of the instant and its neighbours. Names follow Go's `abbrev`:

1. Look up the standard name in a copy of Go's `abbrs` table (`zoneinfo_abbrs_windows.go`, Go 1.27.3, BSD licence note in the file). Core's similar table is private.
2. If it is missing, find the English key name in the registry as `toEnglishName` does, and look that up.
3. Otherwise take the capital letters A to Z of the Windows names.

Vectors from Go with the system zone files:

| Zone | Unix seconds | Output |
|---|---|---|
| `GMT`, `Etc/GMT` | 1767225600 | `2026-01-01 00:00:00 GMT` |
| `Etc/UTC` | 1767225600 | `2026-01-01 00:00:00 UTC` |
| `America/Sao_Paulo` | 1767225600 | `2025-12-31 21:00:00 -03` |
| `Australia/Sydney` | 1767225600 | `2026-01-01 11:00:00 AEDT` |
| `Pacific/Chatham` | 1767225600 | `2026-01-01 13:45:00 +1345` |
| `Europe/Dublin` | 1782864000 | `2026-07-01 01:00:00 IST` |
| `America/New_York` | 1772953199, 1772953200 | `2026-03-08 01:59:59 EST`, `2026-03-08 03:00:00 EDT` |
| `America/New_York` | 1793512799, 1793512800 | `2026-11-01 01:59:59 EDT`, `2026-11-01 01:00:00 EST` |
| `America/New_York` | 2215061999, 2215062000 | `2040-03-11 01:59:59 EST`, `2040-03-11 03:00:00 EDT` |
| `America/New_York` | 10419778799, 10419778800 | `2300-03-11 01:59:59 EST`, `2300-03-11 03:00:00 EDT` |
| `Antarctica/Troll`, before its first transition | 1000000000 | `2001-09-09 01:46:40 -00` |

### Removing files

Used for the token through `storage`. Go's `os.Remove` tries `unlink`, then `rmdir`. If both fail it reports the `rmdir` error, unless that is ENOTDIR, in which case it reports the `unlink` error. A directory at `lock/session.token` therefore gets removed if empty and reported as `directory not empty` otherwise.

## slap types

The structs live in `src/cli/commands.odin` and belong to cli-delivery, as do global flags, short flags, `--`, empty values, cobra's error texts and the preflight. They are listed here because the option types of `admin` depend on them. Field types follow the table in the [cli-delivery design](design-odin-cli-delivery.md).

```odin
Init      :: struct { _: slap.Cmd `cmd:"init" usage:"Initialize encrypted vault metadata and local storage"`, overflow: [dynamic]string }
Lock      :: struct { _: slap.Cmd `cmd:"lock" usage:"Lock session"`, overflow: [dynamic]string }
Status    :: struct { _: slap.Cmd `cmd:"status" usage:"Print lock status"`, overflow: [dynamic]string }
Explosion :: struct { _: slap.Cmd `cmd:"explosion" usage:"Irreversibly destroy vault data"`, overflow: [dynamic]string }
Unlock :: struct {
	_:         slap.Cmd `cmd:"unlock" usage:"Unlock vault session"`,
	timeout:   time.Duration `args:"indistinct" default:"32400000000000" usage:"unlock timeout"`,
	permanent: bool     `usage:"unlock without automatic expiry"`,
	overflow:  [dynamic]string,
}
```

```odin
Password_Change :: struct {
	_:             slap.Cmd `cmd:"change" usage:"Rotate vault password"`,
	current_stdin: bool   `usage:"read current password from stdin"`,
	new_stdin:     bool   `usage:"read new password from stdin"`,
	force_tty:     bool   `usage:"allow interactive prompts with redirected stdin"`,
	current_fd:    int    `default:"-1" usage:"read current password from file descriptor"`,
	new_fd:        int    `default:"-1" usage:"read new password from file descriptor"`,
	overflow:      [dynamic]string,
}
Migration :: struct {
	_:        slap.Cmd `cmd:"migration" usage:"Preview or apply vault metadata migrations"`,
	yes:      bool `usage:"apply pending migrations"`,  // also -y
	json:     bool `usage:"emit JSON output"`,
	overflow: [dynamic]string,
}
Config_Show :: struct { _: slap.Cmd `cmd:"show" usage:"Show config"`, overflow: [dynamic]string }
Config_Set  :: struct { _: slap.Cmd `cmd:"set" usage:"Set config key"`, overflow: [dynamic]string }
```

Rules for the CLI layer:

| Command | Extra operands | Preflight | Flag errors |
|---|---|---|---|
| `init`, `unlock`, `lock`, `status`, `explosion`, `config show`, `password change` | ignored | full | cobra text, exit 1 |
| `config set` | `accepts 2 arg(s), received N`, exit 1 | full | cobra text, exit 1 |
| `migration` | `migration does not accept positional arguments`, exit 11 | finalize only | `Invalid migration arguments.`, exit 11 |
| `doctor` | `unknown command "x" for "kinko doctor"`, exit 1 | finalize only | see the bws design |
| `config`, `password` without a subcommand | group help, exit 0 | none | cobra text, exit 1 |

"Full" means bootstrap lookup, finalization and validation of the bootstrap file. "Finalize only" omits the validation.

- `overflow` accepts the operands that cobra ignores or that this layer counts itself.
- `timeout` and the descriptors are parsed as pflag does. Failure: `invalid argument "nope" for "--timeout" flag: time: invalid duration "nope"`, exit 1. Descriptors use `strconv.ParseInt(s, 0, 64)`: `0x10`, `1_0` and `010` (8) are valid.
- `timeout_given` is true when the flag was present, even with the default value.

## Decisions and deviations

| # | Decision | Reason |
|---|---|---|
| 1 | Password change undoes a commit whose directory sync failed, and reports an uncertain state if the undo fails too. New text, exit 13. | Go's `saveMetaAtomically` can fail after the rename. Go then says that no changes were applied although the new password is in effect. The user could lose access by trusting that message. The mutant `mutant_go_sync` shows it. |
| 2 | T02:553 is ported as a test of the command: `unlock --timeout not-a-duration` exits 1 with the pflag text. | The Go test calls the private helper `runUnlock` with arguments and gets exit 11. No command reaches that path: cobra parses the flag first. The oracle exits 1. The command is the contract, so a helper that returns 11 would be dead code. The matrix must record this. |
| 3 | In `input.read_fd`, descriptor numbers outside 32 bits give `dup file descriptor: bad file descriptor`. | Go truncates them to 32 bits, so 4294967296 would read descriptor 0. |
| 4 | Only `unix:` bus addresses and the `EXTERNAL` mechanism are supported on Linux. Others fail with `dbus: authentication failed` or `dbus: no usable session bus address`. | godbus also has TCP, nonce-TCP and `DBUS_COOKIE_SHA1`. Desktop session buses listen on a Unix socket with `EXTERNAL`. TCP would carry the secret unencrypted. |
| 5 | The macOS store refuses names that need shell quoting. | They cannot occur, and refusing is smaller and safer than quoting. |
| 6 | Interrupting a no-echo prompt leaves echo off, as in Go. | Restoring it needs a signal handler that touches terminal state. This is a pre-existing defect and outside a parity port. |
| 7 | Each init attempt on raw stdin keeps its own reader. | Matches the oracle. |
| 8 | A wrap key orphaned by the race between unlock and password change is not cleaned up. | Matches Go. It opens nothing without a valid token. |
| 9 | A dismissed Secret Service prompt fails set and delete with `prompt dismissed`. | go-keyring ignores the flag. A password change could then report success while the old wrap key remains. |
| 10 | On Windows the temp directory for explosion comes from `TMP`, `TEMP`, `USERPROFILE` in `rt.env`. | Go calls `GetTempPath2W` where it exists. The result differs only for a process running as SYSTEM: Go allows `C:\Windows\SystemTemp`, Odin the directory in `TMP`. The denylist, marker, layout, password and token checks apply in both cases. |
| 11 | The last zone source of Go, `$GOROOT/lib/time/zoneinfo.zip`, is not read. | It exists only on machines with a Go installation. Without system zone files the time prints in UTC. |
| 12 | On Windows daylight rules apply to every year. | Go builds a table that ends 99 years after the current year and keeps the last zone from then on. Only the printed time of an expiry a century away differs. |
| 13 | Initialization rechecks all vault artifacts and holds the mutation lock through initialization and bootstrap publication. | A concurrent initializer can otherwise publish a vault while the first initializer waits for input. |
| 14 | Explosion and reinitialization revalidate authorization and mount status after confirmation and coordinate with session publication through the session lock. | A replacement vault, a new mount or an active session publisher can invalidate the assumptions made before confirmation. |
| 15 | Expiry cleanup removes only the token it observed. Session publication rejects a changed vault machine ID. | A concurrent refresh could otherwise be revoked by an expiry reader, or an unlock could publish into a purged or replaced vault. |

Not possible with this toolchain: **`windows_arm64` is not an Odin target** in `dev-2026-12`. Go ships that archive. This affects delivery row D04, which cli-delivery owns.

## What was confirmed

The signatures in this document type-check against stub packages. Small programs were run in a temporary directory on Darwin arm64 with Odin `dev-2026-12` and deleted afterwards. Go values come from a test file added to a scratch copy of `main`, and from the oracle.

| Claim | Evidence |
|---|---|
| Ed25519, SHA-256 account names and AES-GCM blobs agree with Go | The known answers below match. Odin opened the token, data key and private key of a vault made by the oracle. A changed signature and a wrong context were rejected. |
| Keychain items are interchangeable | With a temporary data directory: the oracle unlocked and Odin read the key and token. Odin then replaced both, and the oracle accepted them for `status`, `config` and `doctor`. The oracle's `lock` removed the item. |
| `security` exit codes need masking | `os.process_wait` reported 16751916 for exit 44. `16751916 & 0xff` is 44. |
| Descriptor flags are restored | Before and after a read, after a timeout. EBADF and oversized input behave as designed. |
| No-echo works | On a pseudo-terminal nothing was echoed and the flags were restored. |
| A no-op SIGPIPE handler yields a write error | Children still get the default disposition, because a handler is reset by `exec`. |
| slap handles these structs | `slap.check` passes only if the first field is named `_`. Later duplicates win. slap has no `-y`, no `--` and no empty values. |
| Core time zones differ from Go | 12 of 140 samples: exactly at transitions and after 2262. `parse_tzif` returned no region for `GMT`. For New York it returned the March rule as `std_date` and the November rule as `dst_date`. |
| The local time draft agrees with Go 1.27.3 | 423,775 samples from 10,249 files: every system zone file, each also cut down to version 1, 3,000 damaged copies, and 6,000 random footers. Samples include each transition and one second on either side, and years up to 2350. Two samples differ. Both use an artificial footer whose daylight period runs past New Year. There Go's answer depends on the current date, because it caches the present zone period. |
| The path containment draft agrees with Go | 200,000 pairs. Unix cases against `filepath.Rel`; Windows cases against a copy of that function with the Windows separator and `strings.EqualFold`. |
| The store lifecycle works | A program with an owner on the stack, a real socket and a tracking allocator: reuse, destroy, a second destroy and reconnection left no allocation and no open descriptor. |
| The old model missed the expiry cleanup | `unlock(0, 1)`, `tick`, `unlock(7, 1)` kept the wrap key. The corrected model removes it. |
| Trim and base64 differ from Go | As described above. |
| The platform calls exist and type-check | `odin check` of small programs: Credential Manager, console and `GetTimeZoneInformation` calls for `windows_amd64`; both drafts for `windows_amd64` and `linux_amd64`; Unix socket, descriptor and terminal calls for `linux_amd64` and `linux_arm64`. **None of it was executed.** |

`core:crypto/ed25519` also rejects public keys of small order and uses the cofactored equation. Neither matters for keys that kinko generates.

### Known answers from Go

Session key seed: bytes 0 to 31. Public key: `A6EHv/POEL4dcN0Y50vAmWfk1jCbpQ1fHdyGZBJVMbg=`.

| Input | Output |
|---|---|
| Payload `{"expires_at_unix":0,"permanent":true,"enc_dek":"x"}` | `KSHMkA0PtUqC4Iwo6Dwf3BTwy8A1ykEltpF4APpW3ND2nIDBCxTDtPCuFrc8hSBlMlom0X14Q1VGt/K180gQAA==` |
| Expiry 1767225600, `enc_dek` = `{"nonce_b64":"AA+/","ciphertext_b64":"<&>"}` | `5ZhssLFZmrcpvYDfKTWkw0BCVf7hOEj39xVAPz7qdKxhtvjGkgBHsaSuwkyWv05MDF7i84uz2PbHN4yYrVexCA==` |
| Account for `/tmp/kinko-kat/` and that public key | `kinko-session-wrap:d601914452b68b5dec72abec3d8f884ba34184786faadeff7744e7e47fbb8a65` |
| Explosion token for `/tmp/kinko-kat/` | `D66EBAFCE936` |

The signed payload in the second row is:

```text
{"expires_at_unix":1767225600,"enc_dek":"{\"nonce_b64\":\"AA+/\",\"ciphertext_b64\":\"\u003c\u0026\u003e\"}"}
```

## Tests

### Fixtures

The in-memory store and script input replace `TestMain` (T43:17) and `hookReader`. Go swaps a global store. Odin tests run in parallel, so each test builds its own `session.Env`. `Script` is in `tests/fixture`, `Fake_Store` in `tests/fixture/stores`:

```odin
Fake_Store :: struct {
	items: map[string][]byte,                        // "service|account"
	fail:  bit_set[enum { Get, Set, Delete }],       // injected failures
	hook:  proc(ctx: rawptr, op: string), hook_ctx: rawptr, // runs once, before the operation
}
Script     :: struct { bytes: string, chunk: int, hook: proc(ctx: rawptr), hook_ctx: rawptr } // behind an app.Input stream
```

`Script.hook` runs once before the first read, as `hookReader` does in T25:212. `chunk` limits the bytes per read. Test vaults use the cheap KDF set that the vault design allows for tests. A password change raises it to the floor, so those tests take about a second per derivation at `-o:none`. The clock and file faults are those of `storage.System`. No unit test reaches a real keychain.

### Parity suites

One test per Go test, with the same name, in `tests/parity/session` (T43), `tests/parity/input` (T27 and the four cases T28:201, 558, 575 and 590, which call only `src/input`) and `tests/parity/admin` (the rest). Subtests in T25:110 stay eight separate cases. Tests that need the command line are written by the `cli` package: T02:22 to T02:125, T02:553, T15:266, T25:70, T25:97, T25:110, T30:157 and T30:195. T02:14 belongs to `foundation`, T15:77 and T15:98 to `bws`.

| Suite | File | Tests | Attention |
|---|---|---|---|
| T02 | `app_test.odin` | 32 | T02:14 to T02:125 test the CLI options module, and T02:125 needs an injected working directory and home. T02:553 follows decision 2. T02:674, 705 and 813 compare the output with the formatter itself; add one case with a fixed `Zone` passed to `format_local`, not set through `TZ`. |
| T15 | `doctor_test.odin` | 11 | T15:77 and T15:98 are in `tests/parity/bws`. T15:203 and T15:240 put a directory at the token path to force a read error. |
| T16 | `explosion_test.odin` | 17 | T16:86 sets a fake `admin.Mount_Guard` as `admin.Host.mounts`; `admin` does not know the folder backend. T16:380 uses a pseudo-terminal, so it checks the no-echo path that Go could only skip. |
| T23 | `init_reinit_test.odin` | 5 | Piped input must continue in the explosion reader. |
| T25 | `migration_test.odin` | 5 | T25:70 and T25:97 run the CLI entry point. |
| T27 | `password_change_fd_unix_test.odin` | 2 | |
| T28 | `password_change_test.odin` | 21 | 17 in `tests/parity/admin`. T28:201 (`normalize_confirmed`), T28:558 and T28:575 (`read_fd`, any error, so they also hold on Windows) and T28:590 (`fd_read_timeout`) are in `tests/parity/input`, in a file of the same name. T28:388 to T28:473 test the vault lock. T28:473 uses 12 threads and follows the thread rules of the odin-coding skill. |
| T30 | `permanent_unlock_test.odin` | 7 | T30:157 and T30:195 run the CLI entry point. |
| T43 | `session_test.odin` | 9 | T43:376 needs no thread. The lock fails at once in this code base, so a success while it is held proves that unlock did not take it. |

### Additional tests

- Known answers above; token files written by the oracle, stored under `tests/vectors/session` with a temporary vault's password.
- Every `Stage`, once through `load_dek` and once through `diagnose`.
- Password change with each fault in the model: failure before the rename, after the rename, after the rename twice, wrap key deletion, deletion with failed rollback, token removal.
- Duration, trim and base64 tables from Go.
- Local time: the vectors above, with small zone files stored under `tests/vectors/zoneinfo` instead of the system's. Add version 1, version 4, a truncation at every length, each case of `lookupFirstZone`, an invalid footer, and `TZ` unset, empty, `:NAME` and an absolute path.
- Path containment: bases `/`, `C:\` and `\\host\share`, `/tmpfoo` against `/tmp`, a name `..x`, relative against rooted, drive and element case on Windows. Explosion with `TMPDIR=/` and a valid marker reaches the next check.
- `inspect` on an expired token leaves the token file and the wrap key in place; `status` removes both.
- D-Bus: byte-exact messages against captures from godbus, a scripted peer for each call in the table, truncated and oversized lengths, a prompt with an unrelated signal first.
- D-Bus prompts: a dismissed prompt fails unlock, set and delete with the texts above, and the match rule is removed.
- D-Bus lifecycle: `destroy` after success, after a transport error, twice, and on a zero value, under the recording allocator from the wiping test.
- macOS store: exact argument vectors through an injected runner, both stored prefixes, text without a prefix.
- Terminal: pseudo-terminal test for no echo, backspace, CR, and restored flags.
- Wiping: a test allocator records freed blocks and asserts that no block holds the password or data key.

### Differential and platform checks

Run Odin and the oracle against two copies of the same temporary vault and compare stdout, stderr, exit code and the resulting files, except for random and time fields. Cover the exit-code rows above that need no fault. Then swap the binaries on one vault, in both directions, for `unlock`, `status`, `config set`, `password change` and `lock`.

The keychain part runs only on macOS with the real `HOME` and a temporary data directory, and deletes its items. Linux needs a private `dbus-daemon` with `gnome-keyring-daemon --unlock`, and Windows a native runner. Until those run, the matrix must show both stores as unverified.

## Quint model

File `specs/session_admin.qnt`. The checked draft is in the [appendix](#quint-draft).

**State.** The metadata generation, the password, the token (generation, wrap key, permanence, expiry), wrap keys per generation, and the clock. A ghost record keeps the password and deadline at the time the token was made. The implementation has no such record.

**Actions.** `unlock`, `lock`, `status`, `tick`, `change` with six faults, `race` (a password change inside an unlock, after the password check and before the wrap key is read), and `damage` (token altered, or keychain item removed by another program).

`status` removes an expired token and its wrap key. `unlock` reads the status first, so it does the same even if the password is wrong. The test `expiredThenWrongPasswordTest` fixes this.

| Invariant | Meaning |
|---|---|
| `current_password_only` | An accepted token was made with the password that is valid now. |
| `inside_deadline` | An accepted bounded token has not reached its deadline. |
| `lock_revokes` | After `lock` nothing is accepted, even if wrap key cleanup failed. |
| `failed_refresh_locks` | After a wrong password nothing is accepted. |
| `honest_change` | "Changed" means a new password and no session. "Unchanged" and "wrong password" mean the old password still works. |

Four witnesses must be violated, which shows that the interesting states are reachable: a session after a password change, an expired token on disk, an orphaned wrap key, and an uncertain password change.

| Mutant | Change | Result |
|---|---|---|
| `mutant_expiry` | accepts the token at its expiry second | rejected |
| `mutant_rotate` | password change keeps the session key | rejected |
| `mutant_go_sync` | reports "no changes" without undo, as Go does | rejected |
| `mutant_relock` | asks for the password before locking | rejected |

Results of the draft: 5000 random traces of 12 steps without a violation. TLC with `short_step` found no error in 13,165 distinct states, in about 9 seconds. The reported depth is 9 or 10, because the workers run in parallel. Every mutant fails in under 100 ms, each on exactly one invariant: `inside_deadline`, `current_password_only`, `honest_change` and `failed_refresh_locks`, in the order of the table. Every witness is violated. Two plain `quint verify` runs at once fail, because both use port 8822; `raven-quint verify` picks a free one.

**Running it.** `session_admin` has constants, so every run needs an instance: `--main session_ok` for the check, the witnesses and the traces, with `--step short_step` for TLC only. The mutants are verified with `--main mutant_expiry` and so on, the two regression runs with `quint test --main session_regression`. In a trace each variable then has the prefix `session_ok::session_admin::`. The check runner removes it, see the [contract](design-odin-migration.md#replay-entries); `raven.model.json` names the module `session_admin`.

**Replay adapter**, `replay/session_admin/main.odin`. It drives the real `session` and `admin` procedures on a temporary vault, with the fake store and a `storage.System` with a fake clock and `fault` hook.

| Model | Implementation |
|---|---|
| `unlock(guess, ttl)` | `admin.unlock` with `keychain_preflight` `off` and one scripted password line repeated three times; `ttl` 0 is `--permanent`, otherwise `ttl` seconds. Always pass the option, because the model always refreshes. |
| `change(guess, fault)` | `admin.password_change`. `sync`: the first `.Sync_Dir` fails. `sync_twice`: the undo also fails, at `.Rename`. `revoke`: the store's delete fails. `revoke_twice`: the rollback save fails too. `token`: `.Remove` of the token fails. |
| `race(ttl)` | As `unlock` with the current password. `Script.hook`, which runs before the first read, arms `Fake_Store.hook`. The next store operation is the wrap key read inside `session.unlock`; before it, the hook runs a full password change with its own runtime. |
| `damage` | Flip one signature byte, or delete the store item. |
| `tick` | Advance the fake clock by one second. |

Arming the hook from the script matters. The first status read of `unlock` can reach the store itself, when the wrap key is missing or the token has expired, and so can the preflight. A hook set before the command would run the password change too early.

After each step compare the following. The observer only reads, because `session.status` would delete an expired token that the model still has after `tick`.

| Model | Observation |
|---|---|
| `result` | The class from exit code and text, for commands |
| `authorized` | `session.inspect` returns `Active` |
| `token.live` | The token file exists |
| `wraps.get(g) != 0` | `Fake_Store.items` has the account of generation `g`. The adapter records the public key of each generation. Read the map directly, not through the store procedures, so that no hook or fault is used up. |
| `pw` | After `change` and `race`: the password for the model's `pw` opens the metadata. If `pw` moved, the password before the step no longer does. After other steps: the metadata bytes are unchanged, which saves the key derivation. |

Password `n` is the text `pw-n`.

**Not covered:** damaged JSON, token bytes, two concurrent password changes (the vault lock model covers exclusion), crashes between file operations, and clock changes backwards.

## Lean theorems

The kernel is extracted with `raven-ir extract-lean src/session/kernel`. Proofs are in `proofs/SessionKernelProofs.lean`; the checked draft is in the [appendix](#lean-draft).

| Theorem | Statement |
|---|---|
| `active_iff` | `classify` returns `ACTIVE` exactly for a permanent token with expiry 0, or a bounded one with `0 < expiry <= MAX_EXPIRY` and `now < expiry`. |
| `never_revives` | A bounded token that is not active stays inactive as time advances. |
| `expiry_is_floor` | For times up to the year 9999 and a positive timeout, `expiry_seconds` is the floor of `now + timeout`, without overflow. A session never outlives its timeout. |

The draft passes the definition and axiom audits. Four mutants of the kernel failed the proof: `now <= expires_at`, a permanent token with any non-negative expiry, no carry, and rounding up. Regenerate the extracted file in the check and compare it with the committed one.

## Benchmarks

Build with `-o:speed` and compare with `kinko-go.bin`. Use one temporary vault per binary, warm the cache with 5 runs, then take 50 runs, alternating the binaries. Report median and 95th percentile. Record the machine and whether other heavy work was running.

| Case | What it shows |
|---|---|
| `status` on a locked vault, preflight `off` | Process start and metadata parsing |
| `doctor` without a token | The same plus validation |
| `migration --yes` with a wrong password | Argon2id at 64 MiB, 3 passes. This dominates `unlock`, `init` and `password change`. |
| `status` on an unlocked vault, macOS only, real `HOME` | One `security` process |
| In-process `session.load_dek` with the fake store | Token verification alone, 10,000 iterations |

Targets: no case slower than Go by more than 10 percent, and peak memory not above Go's. A slower Argon2id is a finding for the vault area. It must not be fixed by lowering the cost.

## Limits

- The token holds the data key encrypted under a key in the OS store. Another program of the same user that can read both can open the session. Go has the same property.
- Expiry uses the wall clock. Setting the clock back extends a bounded session.
- The D-Bus client ran against scripted peers on Darwin. The Linux Secret Service and Windows Credential Manager adapters passed compiler checks for their targets and still need native runtime verification.
- The session suite uses a fake store or an injected macOS runner. Live Odin keychain operations and cross-binary session reuse await the command scenarios.
- Wiping covers memory that kinko owns. It does not cover pipe buffers in the kernel, the terminal, or the `security` process.

## Shared interfaces

### Offered

| Interface | Users |
|---|---|
| `session.Env`, `Store`, `OS_Store`, `os_store_init`, `os_store_destroy` | `src/main.odin` owns the `OS_Store` and destroys it before `os.exit`; every handler that opens the vault takes `^session.Env` |
| `session.load_dek`, `status`, `lock`, `verify_password` | secrets-shell, folder-archive, sync-run |
| `input.Line_Reader`, `Answers`, prompts, `confirm`, `confirm_tty`, `read_fd` | secrets-shell, folder-archive (backup, restore, folder), sync-run |
| `admin.Host`, option types and handlers | cli-delivery |
| `Fake_Store` in `tests/fixture/stores` | every suite with a session |

### Needed

| From | Need |
|---|---|
| vault | The interface listed for session-admin in its design. In addition: `storage.remove_file` with the semantics of `os.Remove` above, reporting through the `.Remove` step, and a mode-0600 `replace_file` for `lock/session.token`. From `gostd`: the length of a path's volume name (0 on Unix), next to `clean_path_windows`. |
| cli, folder-archive | `Mount_Guard`: `folder.load_records` and `folder.ensure_none_mounted` |
| cli-delivery | `Runtime`, options and preflight as designed there, an `env_lookup` that tells an empty `TZ` from an unset one, a call to `os_store_destroy` between `cli.run` and `os.exit`, and the no-op SIGPIPE handler: the macOS and D-Bus stores rely on `EPIPE`. |
| bws | `doctor` for `--provider=bws`; `src/cli` calls it through the provider table |
| gostd | `abs_path` for the Windows temp directory |
| secrets-shell | Scope resolution and `profile list` from `runtime_admin.go` |

## References

- [cli-delivery](design-odin-cli-delivery.md), [vault](design-odin-vault.md) and [secrets-shell](design-odin-secrets-shell.md) designs
- [Architecture: storage layout and session model](architecture.md)
- [Command reference](command.md)
- [Password change design](design-password-change.md)
- [Security review 2026-11](design-security-review-2026-11.md)
- [Migration plan](../../impl-plans/active/odin-migration.md) and [parity matrix](../../impl-plans/active/odin-migration-parity.md)
- [Design references](../references/README.md)
- go-keyring 0.2.6, godbus 5.1.0 and `golang.org/x/term`, as pinned in `go.mod` at `main`
- Secret Service API: https://specifications.freedesktop.org/secret-service-spec/latest/
- D-Bus specification: https://dbus.freedesktop.org/doc/dbus-specification.html

## Appendix: checked drafts

These files passed the checks reported above. The implementer moves them to the paths given and then deletes this appendix. They are kept here because this document is the only file the design step may write.

### Kernel draft

`src/session/kernel/kernel.odin`:

```odin
// Pure session decisions. Raven extracts this package to Lean.
package session_kernel

// Go's time.Unix wraps above this second, and Go then treats the token as expired.
MAX_EXPIRY :: i64(9223371974719179007)
NANOS :: i64(1_000_000_000)

INVALID :: u8(0)
EXPIRED :: u8(1)
ACTIVE :: u8(2)

// classify classifies signed token fields at now, in whole Unix seconds.
classify :: proc(permanent: bool, expires_at, now: i64) -> u8 {
	if permanent {
		if expires_at == 0 {
			return ACTIVE
		}
		return INVALID
	}
	if expires_at <= 0 {
		return INVALID
	}
	if expires_at > MAX_EXPIRY {
		return EXPIRED
	}
	if now < expires_at {
		return ACTIVE
	}
	return EXPIRED
}

// expiry_seconds floors now + timeout to seconds. It needs 0 <= now_nanos < 1e9
// and timeout > 0.
expiry_seconds :: proc(now_seconds, now_nanos, timeout: i64) -> i64 {
	carry := i64(0)
	if now_nanos + timeout % NANOS >= NANOS {
		carry = 1
	}
	return now_seconds + timeout / NANOS + carry
}
```

### Local time draft

`src/admin/localtime.odin`:

```odin
// Local time as Go's time package computes it. Everything borrows the TZif bytes; nothing allocates.
package admin

import "core:encoding/endian"
import "core:fmt"
import "core:time/datetime"

DAY :: i64(86400)
EPOCH_ORDINAL :: datetime.Ordinal(719163) // 1970-01-01

Zone :: struct { name: string, offset: i64, dst: bool }
Tz_File :: struct {
	times, indexes, types, abbrev: []byte,
	wide:   bool,   // 64-bit times
	footer: string, // POSIX TZ rule, may be empty
}

@(private) take :: proc(rest: ^[]byte, n: int) -> (out: []byte, ok: bool) {
	if n < 0 || n > len(rest) {
		return
	}
	out, rest^ = rest[:n], rest[n:]
	return out, true
}

// parse_tzif accepts and rejects the same files as Go's LoadLocationFromTZData.
parse_tzif :: proc(data: []byte) -> (f: Tz_File, ok: bool) {
	rest := data
	n: [6]int // utc, std, leap, time, type, char
	header :: proc(rest: ^[]byte, n: ^[6]int) -> (version: byte, ok: bool) {
		h := take(rest, 44) or_return
		for &v, i in n {
			v = int(endian.get_u32(h[20 + 4 * i:], .Big) or_return)
		}
		return h[4], true
	}
	if len(data) < 4 || string(data[:4]) != "TZif" {
		return
	}
	version := header(&rest, &n) or_return
	switch version {
	case 0:
	case '2', '3':
		take(&rest, n[3] * 5 + n[4] * 6 + n[5] + n[2] * 8 + n[1] + n[0]) or_return
		header(&rest, &n) or_return // Go checks neither magic nor version here
		f.wide = true
	case:
		return
	}
	size := 8 if f.wide else 4
	f.times = take(&rest, n[3] * size) or_return
	f.indexes = take(&rest, n[3]) or_return
	f.types = take(&rest, n[4] * 6) or_return
	f.abbrev = take(&rest, n[5]) or_return
	take(&rest, n[2] * (size + 4) + n[1] + n[0]) or_return
	if len(rest) > 2 && rest[0] == '\n' && rest[len(rest) - 1] == '\n' {
		f.footer = string(rest[1:len(rest) - 1])
	}
	if n[4] == 0 {
		return
	}
	for i in 0 ..< n[4] {
		if int(f.types[6 * i + 5]) >= n[5] {
			return
		}
	}
	for index in f.indexes {
		if int(index) >= n[4] {
			return
		}
	}
	return f, true
}

@(private) zone_at :: proc(f: ^Tz_File, index: int) -> Zone {
	t := f.types[6 * index:][:6]
	name := string(f.abbrev[t[5]:])
	for c, i in transmute([]byte)name {
		if c == 0 {
			name = name[:i]
			break
		}
	}
	offset, _ := endian.get_i32(t, .Big)
	return {name, i64(offset), t[4] != 0}
}

@(private) time_at :: proc(f: ^Tz_File, i: int) -> i64 {
	if f.wide {
		v, _ := endian.get_i64(f.times[8 * i:], .Big)
		return v
	}
	v, _ := endian.get_i32(f.times[4 * i:], .Big)
	return i64(v)
}

// first_zone is Go's lookupFirstZone, for an instant before the first transition.
@(private) first_zone :: proc(f: ^Tz_File) -> int {
	used := false
	for index in f.indexes {
		used ||= index == 0
	}
	if !used {
		return 0
	}
	if first := int(f.indexes[0]); zone_at(f, first).dst {
		for i := first - 1; i >= 0; i -= 1 {
			if !zone_at(f, i).dst {
				return i
			}
		}
	}
	for i in 0 ..< len(f.types) / 6 {
		if !zone_at(f, i).dst {
			return i
		}
	}
	return 0
}

// lookup returns the zone in effect at sec > 0.
lookup :: proc(f: ^Tz_File, sec: i64) -> Zone {
	count := len(f.indexes)
	index := 0 // without transitions Go uses the first zone for all time
	if count > 0 {
		if sec < time_at(f, 0) {
			return zone_at(f, first_zone(f))
		}
		lo, hi := 0, count
		for hi - lo > 1 {
			m := (lo + hi) / 2
			if sec < time_at(f, m) {
				hi = m
			} else {
				lo = m
			}
		}
		index = int(f.indexes[lo])
		if lo < count - 1 {
			return zone_at(f, index)
		}
	}
	if zone, ok := footer_zone(f.footer, sec); ok {
		return zone
	}
	return zone_at(f, index)
}

@(private) Rule :: struct { kind: enum { Julian, Day, Month }, day, week, month, time: i64 }

// footer_zone is Go's tzset. An invalid rule is not an error; the last transition then applies.
footer_zone :: proc(rule: string, sec: i64) -> (zone: Zone, ok: bool) {
	s := rule
	std, dst: Zone
	std.name = tz_name(&s) or_return
	std.offset = -(tz_offset(&s) or_return)
	if s == "" || s[0] == ',' {
		return std, true // Go ignores the text after the comma
	}
	dst.name = tz_name(&s) or_return
	dst.dst = true
	dst.offset = std.offset + 3600
	if s != "" && s[0] != ',' {
		dst.offset = -(tz_offset(&s) or_return) // ';' directly after the name is part of the name
	}
	if s == "" {
		s = ",M3.2.0,M11.1.0"
	}
	if s[0] != ',' && s[0] != ';' {
		return
	}
	s = s[1:]
	start := tz_rule(&s) or_return
	if s == "" || s[0] != ',' {
		return
	}
	s = s[1:]
	end := tz_rule(&s) or_return
	if s != "" {
		return
	}
	date, _ := datetime.ordinal_to_date(EPOCH_ORDINAL + sec / DAY)
	first, _ := datetime.date_to_ordinal({date.year, 1, 1})
	in_year := sec - (first - EPOCH_ORDINAL) * DAY
	a := rule_seconds(date.year, start, std.offset)
	b := rule_seconds(date.year, end, dst.offset)
	if b < a { // southern hemisphere
		a, b = b, a
		std, dst = dst, std
	}
	return dst if a <= in_year && in_year < b else std, true
}

@(private) tz_name :: proc(s: ^string) -> (name: string, ok: bool) {
	if s^ != "" && s[0] == '<' {
		for i in 1 ..< len(s) {
			if s[i] == '>' {
				name, s^ = s[1:i], s[i + 1:]
				return name, true
			}
		}
		return
	}
	i := 0
	loop: for ; i < len(s); i += 1 {
		switch s[i] {
		case '0' ..= '9', ',', '-', '+':
			break loop
		}
	}
	name, s^ = s[:i], s[i:]
	return name, i >= 3
}

@(private) tz_number :: proc(s: ^string, low, high: i64) -> (n: i64, ok: bool) {
	i := 0
	for ; i < len(s) && '0' <= s[i] && s[i] <= '9'; i += 1 {
		n = n * 10 + i64(s[i] - '0')
		if n > high {
			return
		}
	}
	s^ = s[i:]
	return n, i > 0 && n >= low
}

@(private) tz_offset :: proc(s: ^string) -> (offset: i64, ok: bool) {
	if s^ == "" {
		return
	}
	negative := s[0] == '-'
	if negative || s[0] == '+' {
		s^ = s[1:]
	}
	offset = 3600 * (tz_number(s, 0, 24 * 7) or_return)
	for unit in ([2]i64{60, 1}) {
		if s^ == "" || s[0] != ':' {
			break
		}
		s^ = s[1:]
		offset += unit * (tz_number(s, 0, 59) or_return)
	}
	return -offset if negative else offset, true
}

@(private) tz_rule :: proc(s: ^string) -> (r: Rule, ok: bool) {
	if s^ == "" {
		return
	}
	dot :: proc(s: ^string) -> bool {
		if s^ == "" || s[0] != '.' {
			return false
		}
		s^ = s[1:]
		return true
	}
	switch s[0] {
	case 'J':
		s^ = s[1:]
		r.day = tz_number(s, 1, 365) or_return
	case 'M':
		s^ = s[1:]
		r.kind = .Month
		r.month = tz_number(s, 1, 12) or_return
		dot(s) or_return
		r.week = tz_number(s, 1, 5) or_return
		dot(s) or_return
		r.day = tz_number(s, 0, 6) or_return
	case:
		r.kind = .Day
		r.day = tz_number(s, 0, 365) or_return
	}
	r.time = 2 * 3600
	if s^ != "" && s[0] == '/' {
		s^ = s[1:]
		r.time = tz_offset(s) or_return
	}
	return r, true
}

// rule_seconds returns the start of the rule in seconds since the start of the year.
@(private) rule_seconds :: proc(year: i64, r: Rule, offset: i64) -> i64 {
	day: i64
	switch r.kind {
	case .Julian:
		day = r.day - 1
		if datetime.is_leap_year(year) && r.day >= 60 {
			day += 1
		}
	case .Day:
		day = r.day
	case .Month:
		first, _ := datetime.date_to_ordinal({year, i8(r.month), 1})
		january, _ := datetime.date_to_ordinal({year, 1, 1})
		length, _ := datetime.last_day_of_month(year, i8(r.month))
		day = (r.day - i64(first) % 7 + 7) %% 7 // ordinal 1 is a Monday, Sunday is 0
		for _ in 1 ..< r.week {
			if day + 7 >= i64(length) {
				break
			}
			day += 7
		}
		day += i64(first - january)
	}
	return day * DAY + r.time - offset
}

// format_local writes "2006-01-02 15:04:05 MST".
format_local :: proc(sec: i64, zone: Zone, allocator := context.temp_allocator) -> string {
	local := sec + zone.offset
	date, _ := datetime.ordinal_to_date(EPOCH_ORDINAL + (local - local %% DAY) / DAY)
	t := local %% DAY
	stamp := fmt.tprintf("%04d-%02d-%02d %02d:%02d:%02d ", date.year, date.month, date.day, t / 3600, t / 60 % 60, t % 60)
	if zone.name != "" {
		return fmt.aprintf("%s%s", stamp, zone.name, allocator = allocator)
	}
	minutes := abs(zone.offset / 60)
	return fmt.aprintf("%s%s%02d%02d", stamp, "-" if zone.offset / 60 < 0 else "+", minutes / 60, minutes % 60, allocator = allocator)
}
```

### Path containment draft

`src/admin/base_path.odin`. Both paths are cleaned; the volume lengths are 0 on Unix.

```odin
// is_within reports whether the cleaned path equals the cleaned base or lies below it, as Go's filepath.Rel decides.
is_within :: proc(path, base: string, path_volume, base_volume: int, windows: bool) -> bool {
	same :: proc(a, b: string, fold: bool) -> bool { return strings.equal_fold(a, b) if fold else a == b }
	sep := byte('\\') if windows else byte('/')
	if same(path, base, windows) {
		return true
	}
	if !same(path[:path_volume], base[:base_volume], windows) {
		return false
	}
	p, b := path[path_volume:], base[base_volume:]
	if b == "." || b == "" && base_volume <= 2 {
		b = ""
	} else if b == "" {
		b = "\\" // \\host\share
	}
	rooted :: proc(s: string, sep: byte) -> bool { return s != "" && s[0] == sep }
	if rooted(p, sep) != rooted(b, sep) {
		return false
	}
	next :: proc(s: ^string, sep: byte) -> string { // one element, and the separator after it
		i := strings.index_byte(s^, sep)
		if i < 0 { i = len(s) }
		word := s[:i]
		s^ = s[min(i + 1, len(s)):]
		return word
	}
	for b != "" {
		if !same(next(&p, sep), next(&b, sep), windows) {
			return false
		}
	}
	return !strings.has_prefix(p, "..")
}
```

### Quint draft

`specs/session_admin.qnt`:

```quint
// Sessions, revocation and password change with faults. Every action is one
// command, except `race`, which runs a password change inside an unlock.
module session_admin {
  type Token = { live: bool, gen: int, wrap: int, permanent: bool, exp: int }
  type Ghost = { pw: int, deadline: int }
  const EXPIRY_SLACK: int     // 0. Mutant 1 accepts the token at its expiry.
  const ROTATE: bool          // true. Mutant 2 keeps the session key.
  const UNDO_SYNC: bool       // true. Mutant 3 reports "unchanged" without undo (Go).
  const RELOCK: bool          // true. Mutant 4 asks for the password before locking.

  pure val GENS = 0.to(5)
  pure val NONE: Token = { live: false, gen: 0, wrap: 0, permanent: false, exp: 0 }
  pure val FAULTS = Set("none", "sync", "sync_twice", "revoke", "revoke_twice", "token")

  var gen: int
  var pw: int
  var token: Token
  var ghost: Ghost
  var wraps: int -> int
  var now: int
  var fresh: int
  var op: str
  var arg: { guess: int, ttl: int, fault: str }
  var result: str
  var before: int

  def opens(t: Token, g: int, w: int -> int, n: int): bool = and {
    t.live, t.gen == g, t.permanent or n < t.exp + EXPIRY_SLACK,
    t.wrap != 0, w.get(g) == t.wrap,
  }
  val authorized = opens(token, gen, wraps, now)
  // A status read that finds a correctly signed but expired token removes it and its wrap key.
  val stale = and {
    token.live, token.gen == gen, not(token.permanent), now >= token.exp + EXPIRY_SLACK,
  }

  action record(o: str, g: int, ttl: int, f: str, r: str): bool = all {
    op' = o, arg' = { guess: g, ttl: ttl, fault: f }, result' = r, before' = pw,
  }
  action init = all {
    gen' = 0, pw' = 0, token' = NONE, ghost' = { pw: 0, deadline: 0 },
    wraps' = GENS.mapBy(_ => 0), now' = 0, fresh' = 1, op' = "init",
    arg' = { guess: 0, ttl: 0, fault: "none" }, result' = "", before' = 0,
  }
  // ttl 0 means permanent.
  def mint(g: int, w: int, ttl: int): Token =
    { live: true, gen: g, wrap: w, permanent: ttl == 0, exp: if (ttl == 0) 0 else now + ttl }
  action unlock(guess: int, ttl: int): bool = {
    // The first status read clears a stale token, whatever the password. RELOCK clears a valid one.
    val cleared = stale or (RELOCK and authorized)
    val w0 = if (cleared) wraps.set(gen, 0) else wraps
    val key = if (w0.get(gen) != 0) w0.get(gen) else fresh
    if (guess == pw) all {
      token' = mint(gen, key, ttl), ghost' = { pw: pw, deadline: now + ttl },
      wraps' = w0.set(gen, key), fresh' = if (key == fresh) fresh + 1 else fresh,
      gen' = gen, pw' = pw, now' = now, record("unlock", guess, ttl, "none", "unlocked"),
    } else all {
      token' = if (cleared) NONE else token, wraps' = w0,
      fresh' = fresh, ghost' = ghost, gen' = gen, pw' = pw, now' = now,
      record("unlock", guess, ttl, "none", "auth"),
    }
  }
  action lock(f: str): bool = all {
    token' = NONE, wraps' = if (f == "revoke") wraps else wraps.set(gen, 0),
    ghost' = ghost, fresh' = fresh, gen' = gen, pw' = pw, now' = now,
    record("lock", 0, 0, f, "locked"),
  }
  action status = all {
    token' = if (stale) NONE else token, wraps' = if (stale) wraps.set(gen, 0) else wraps,
    ghost' = ghost, fresh' = fresh, gen' = gen, pw' = pw, now' = now,
    record("status", 0, 0, "none", if (authorized) "unlocked" else "locked"),
  }
  action tick = all {
    now < 4, now' = now + 1, token' = token, wraps' = wraps, ghost' = ghost,
    fresh' = fresh, gen' = gen, pw' = pw, record("tick", 0, 0, "none", ""),
  }
  // Another program removes the keychain item, or the token is altered.
  action damage(f: str): bool = all {
    token' = if (f == "tamper") { ...token, gen: -1 } else token,
    wraps' = if (f == "lose") wraps.set(gen, 0) else wraps,
    ghost' = ghost, fresh' = fresh, gen' = gen, pw' = pw, now' = now,
    record("damage", 0, 0, f, ""),
  }
  action change(guess: int, f: str): bool = {
    val g1 = if (ROTATE) gen + 1 else gen
    val keeps = or { f == "sync" and UNDO_SYNC, f == "revoke", f == "token" }
    val told = if (guess != pw) "auth"
      else if (f == "none") "changed"
      else if (keeps or f == "sync") "unchanged" else "unknown"
    val moved = guess == pw and not(keeps)
    all {
      gen < 5, record("change", guess, 0, f, told),
      pw' = if (moved) pw + 1 else pw, gen' = if (moved) g1 else gen,
      wraps' = if (guess == pw and f.in(Set("none", "token"))) wraps.set(gen, 0) else wraps,
      token' = if (guess == pw and f == "none") NONE else token,
      ghost' = ghost, now' = now, fresh' = fresh,
    }
  }
  // The change runs after unlock has checked the password and before it reads the wrap key.
  // It deletes that key, so unlock creates a new one under the old account name.
  action race(ttl: int): bool = all {
    gen < 5, not(authorized),
    pw' = pw + 1, gen' = if (ROTATE) gen + 1 else gen, token' = mint(gen, fresh, ttl),
    wraps' = wraps.set(gen, fresh), ghost' = { pw: pw, deadline: now + ttl },
    now' = now, fresh' = fresh + 1, record("race", pw, ttl, "none", "locked"),
  }
  action step = {
    nondet guess = Set(pw, pw + 7).oneOf()
    nondet ttl = Set(0, 1, 2).oneOf()
    nondet f = FAULTS.oneOf()
    nondet lf = Set("none", "revoke").oneOf()
    nondet d = Set("tamper", "lose").oneOf()
    any { unlock(guess, ttl), lock(lf), status, tick, damage(d), change(guess, f), race(ttl) }
  }

  // Exhaustive checking bounds the generations, keys and clock.
  action short_step = all { gen < 2, fresh < 4, now < 3, step }

  // Invariants use the ghost record of the password and deadline at mint time.
  val current_password_only = authorized implies ghost.pw == pw
  val inside_deadline = (authorized and not(token.permanent)) implies now < ghost.deadline
  val lock_revokes = op == "lock" implies not(authorized)
  val failed_refresh_locks = (op == "unlock" and result == "auth") implies not(authorized)
  val honest_change = and {
    result == "changed" implies (pw == before + 1 and not(authorized)),
    result.in(Set("unchanged", "auth")) implies pw == before,
  }
  val safe = and { current_password_only, inside_deadline, lock_revokes, failed_refresh_locks, honest_change }
  // Witnesses: each must be violated.
  val never_authorized_after_change = not(authorized and pw > 1)
  val never_expired_live = not(token.live and not(token.permanent) and now >= token.exp and token.gen == gen)
  val never_orphan = not(gen > 0 and wraps.get(gen - 1) != 0 and token.live and token.gen == gen - 1)
  val never_unknown = result != "unknown"
}
module session_ok { import session_admin(EXPIRY_SLACK = 0, ROTATE = true, UNDO_SYNC = true, RELOCK = true).* }
module mutant_expiry { import session_admin(EXPIRY_SLACK = 1, ROTATE = true, UNDO_SYNC = true, RELOCK = true).* }
module mutant_rotate { import session_admin(EXPIRY_SLACK = 0, ROTATE = false, UNDO_SYNC = true, RELOCK = true).* }
module mutant_go_sync { import session_admin(EXPIRY_SLACK = 0, ROTATE = true, UNDO_SYNC = false, RELOCK = true).* }
module mutant_relock { import session_admin(EXPIRY_SLACK = 0, ROTATE = true, UNDO_SYNC = true, RELOCK = false).* }
// The first status read of unlock clears an expired session, also before a wrong password.
module session_regression {
  import session_admin(EXPIRY_SLACK = 0, ROTATE = true, UNDO_SYNC = true, RELOCK = true).*
  run expiredThenWrongPasswordTest = init.then(unlock(0, 1)).then(tick).then(unlock(7, 1))
    .expect(and { result == "auth", not(token.live), wraps.get(0) == 0 })
  run raceLeavesOrphanTest = init.then(unlock(0, 1)).then(tick).then(race(1))
    .expect(and { result == "locked", gen == 1, token.gen == 0, wraps.get(0) == token.wrap, not(authorized) })
}
```

### Lean draft

`proofs/SessionKernelProofs.lean`:

```lean
import proofs.extracted.SessionKernel
namespace SessionKernel

theorem zero : (0 : Int64).toInt = 0 := by decide
theorem top : (9223371974719179007 : Int64).toInt = 9223371974719179007 := by decide

/-- A token opens access exactly when it is a marked permanent token or an unexpired bounded one. -/
theorem active_iff (permanent : Bool) (e now : Int64) :
    SessionKernel.classify permanent e now = 2 ↔
      (permanent = true ∧ e.toInt = 0) ∨
      (permanent = false ∧ 0 < e.toInt ∧ e.toInt ≤ 9223371974719179007 ∧ now.toInt < e.toInt) := by
  have z := zero
  have m := top
  have hz : e = 0 ↔ e.toInt = 0 := by rw [← Int64.toInt_inj, z]
  cases permanent
  · simp only [SessionKernel.classify, Id.run, pure, Int64.le_iff_toInt_le, Int64.lt_iff_toInt_lt, gt_iff_lt, z, m,
      decide_eq_true_eq, Bool.false_eq_true]
    by_cases h1 : e.toInt ≤ 0
    · simp [h1]; omega
    · by_cases h2 : 9223371974719179007 < e.toInt
      · simp [h1, h2]; omega
      · by_cases h3 : now.toInt < e.toInt
        · simp [h1, h2, h3]; omega
        · simp [h1, h2, h3]
  · simp only [SessionKernel.classify, Id.run, pure, decide_eq_true_eq]
    by_cases h : e = 0 <;> simp [h, ← hz]

/-- Once a bounded token is not active, it never becomes active again. -/
theorem never_revives (e a b : Int64) (h : a.toInt ≤ b.toInt)
    (dead : SessionKernel.classify false e a ≠ 2) : SessionKernel.classify false e b ≠ 2 := by
  rw [ne_eq, active_iff] at *
  simp only [Bool.false_eq_true, false_and, true_and, false_or] at *
  omega

/-- The stored expiry is the floor of now + timeout, so a session never outlives its timeout. -/
theorem expiry_is_floor (s n t : Int64)
    (hs0 : 0 ≤ s.toInt) (hs : s.toInt ≤ 253402300799)
    (hn0 : 0 ≤ n.toInt) (hn : n.toInt < 1000000000) (ht : 0 < t.toInt) :
    let x := (SessionKernel.expiry_seconds s n t).toInt
    x * 1000000000 ≤ s.toInt * 1000000000 + n.toInt + t.toInt ∧
      s.toInt * 1000000000 + n.toInt + t.toInt < (x + 1) * 1000000000 := by
  have tl := Int64.toInt_lt t
  have g : (1000000000 : Int64).toInt = 1000000000 := by decide
  have o : (1 : Int64).toInt = 1 := by decide
  have z := zero
  have dv : Int.tdiv t.toInt 1000000000 = t.toInt / 1000000000 := Int.tdiv_eq_ediv_of_nonneg (by omega)
  have md : Int.tmod t.toInt 1000000000 = t.toInt % 1000000000 := Int.tmod_eq_emod_of_nonneg (by omega)
  have d1 : (Int64.ofInt (t.toInt / 1000000000)).toInt = t.toInt / 1000000000 :=
    Int64.toInt_ofInt_of_le (by omega) (by omega)
  have m1 : (Int64.ofInt (t.toInt % 1000000000)).toInt = t.toInt % 1000000000 :=
    Int64.toInt_ofInt_of_le (by omega) (by omega)
  have a1 : (n + Int64.ofInt (t.toInt % 1000000000)).toInt = n.toInt + t.toInt % 1000000000 := by
    rw [Int64.toInt_add, m1, Int.bmod_def]; split <;> omega
  have a2 : (s + Int64.ofInt (t.toInt / 1000000000)).toInt = s.toInt + t.toInt / 1000000000 := by
    rw [Int64.toInt_add, d1, Int.bmod_def]; split <;> omega
  simp only [SessionKernel.expiry_seconds, SessionKernel.raven_ofint_i64, Id.run, pure, dv, md, ge_iff_le,
    Int64.le_iff_toInt_le, a1, g, decide_eq_true_eq]
  split
  · have a3 : (s + Int64.ofInt (t.toInt / 1000000000) + 1).toInt = s.toInt + t.toInt / 1000000000 + 1 := by
      rw [Int64.toInt_add, a2, o, Int.bmod_def]; split <;> omega
    simp only [a3]; omega
  · have a3 : (s + Int64.ofInt (t.toInt / 1000000000) + 0).toInt = s.toInt + t.toInt / 1000000000 := by
      rw [Int64.toInt_add, a2, z, Int.bmod_def]; split <;> omega
    simp only [a3]; omega

end SessionKernel
```
