# Odin Folders, Backup and Restore

This document specifies encrypted folder vaults, the backup archive and restore in the Odin port of kinko.

## Overview

Shared names, owners, signatures, errors and test paths are fixed by the [migration contract](design-odin-migration.md). It wins where this document differs.

The behaviour reference is Go source at `main` (`0e4fdef`, version 0.1.11). Go paths below are relative to `internal/kinko/` on `main`. Where this document says "as Go", read the named procedure; its logic, order and texts are unchanged.

It covers matrix rows C44-C52, F15-F23, G04, G21-G27, G36-G38 and suites T03, T17-T21, T32-T36 with 118 tests.

Everything on disk stays interchangeable with Go: folder records, storage directories, image secrets, lock files and archives. The port differs from Go only where the table [Deviations from Go](#deviations-from-go) says so. Five of those entries (V1, V2, V3, V5, V7) fix defects that were reproduced with the Go oracle.

Both packages exist, are in use and passed their functional checks. The third iteration changes only how they are measured: row X19 and the timing part of A4, see [Benchmarks](#benchmarks). It changes no archive byte, message, exit code, proof or model. The fault sweep of the restore commit gets stricter, without a change of the code it tests, see [Commit of a restore](#commit-of-a-restore). One change of that commit is prepared and is made only if a measurement asks for it, see [Directory syncs of a restore](#directory-syncs-of-a-restore).

The second iteration changed three things:

| Audit item | Change | Sections |
|---|---|---|
| A4 | `backup` reads each source once, into one buffer of its exact size | [Reading a source](#reading-a-source), [Sized read](#sized-read), V20 |
| A5 | Errors of a malformed `folders.v1` equal Go's byte for byte, including invalid times | [Decoding errors](#decoding-errors), V13 |
| A7 | The cleanup rules in this document agree with V12 and V19 and with the code | [Project .gitignore](#project-gitignore-f19), [Folder handlers](#folder-handlers-c45-c50), [Regression evidence](#regression-evidence) |

kinko supports macOS and Linux only. The [platform cleanup](design-odin-platform-cleanup.md) removes the Windows code first; no rule for Windows remains here except V9, which concerns old archives.

### Terms

- **Record**: the registration of one folder, stored in the encrypted configuration.
- **Storage**: the directory `folders/<folder_id>` in the data directory. It holds `meta.json` and the image.
- **Image**: the encrypted sparse bundle `macos.sparsebundle`.
- **Mountpoint**: `<project>/<name>`, where the image appears while it is mounted.
- **Owner**: the `folder unlock` process that holds a mount in the foreground.
- **Lifecycle lock**: the lock file of one folder. It serializes mount, unmount and removal.

## Technical Details

### Packages

| Package | Files | Imports from this repository |
|---|---|---|
| `src/folder` | `records.odin`, `record_time.odin` (new), `storage.odin`, `gitignore.odin`, `lifecycle.odin`, `hold.odin`, `query.odin`, `backend.odin`, `unsupported.odin`, `hdiutil_darwin.odin`, `plist.odin`, `owner_exit_posix.odin` | `app`, `fault`, `gostd`, `secret`, `storage`, `vault`, `session`, `input`, `process` |
| `src/archive/kernel` | `kernel.odin` | none, extracted to Lean |
| `src/archive` | `archive.odin`, `zip.odin`, `zip_crypto.odin`, `zip_write.odin`, `manifest.odin`, `backup.odin`, `restore.odin` | `archive/kernel`, `app`, `fault`, `gostd`, `secret`, `storage`, `vault`, `input` |

- `folder` never imports `admin`, `archive`, `cli` or slap. `admin` does not import `folder` either: `src/cli` connects the [mount guard](#mount-guard-for-other-areas) to `admin.Host.mounts`.
- `archive` never imports `folder`, `session`, `admin`, `cli` or slap. Backup and restore work on a locked vault and need no session.
- `verify:packages` checks these rules with the [import table](design-odin-migration.md#import-rules) of the contract.

| Go file | Odin file |
|---|---|
| `folder_model.go` (G27) | `folder/records.odin`, `folder/record_time.odin`; `meta.json` in `folder/storage.odin` |
| `folder.go` (G21) | `folder/lifecycle.odin`, `folder/hold.odin`, `folder/query.odin`, `folder/storage.odin`, `folder/gitignore.odin` |
| `folder_backend.go` (G22) | `folder/backend.odin` |
| `folder_backend_darwin.go` (G23) | `folder/hdiutil_darwin.odin`, `folder/plist.odin` (no build tag, so it is tested everywhere) |
| `folder_backend_linux.go`, `_other.go`, `_unsupported.go` (G24-G26) | `folder/unsupported.odin`, one file for all three |
| `backup.go` (G04) | `archive/backup.odin`, `archive/zip.odin` |
| `restore.go`, `restore_manifest.go`, `restore_zip.go` (G36-G38) | `archive/restore.odin`, `archive/manifest.odin`, `archive/zip.odin` |

### Memory and secrets

- Every allocating procedure takes an explicit `allocator`. Handlers pass the command arena, except for secrets. Those live on `Host.backing`: passwords (`secret.init(&s, h.backing)`), the configuration from `vault.load_config`, the arena of a child process, and in `archive` the calls of `read_zip`, `check_restorable` and `write_archive`, which get `h.backing` as their `allocator`.
- `Records` and `Zip` own their strings and have a `destroy_*` procedure that takes a pointer, clears the value and accepts a zero value. `Record` and `Restored` values borrow from them.
- Wipe with `crypto.zero_explicit` in a `defer`: the DEK, the image secret with its line feed, the password, the ZipCrypto keys, and the decrypted archive buffer. The configuration is wiped by `vault.destroy_config`. Every byte of a backup source, also of a read that failed, is wiped before its memory is released, see [Sized read](#sized-read).
- `folder unlock` wipes the DEK, the secret and the configuration **before** it waits for its exit signal. Go keeps the DEK in memory for the whole mount. Keep only a clone of the record.
- No secret appears in argv, environment, error text or test output.

### Errors and exit codes

Signatures below that share a type are written in one line. All procedures return `fault.Error` from the [CLI design](design-odin-cli-delivery.md). Texts are Go's; read them in the named Go procedure.

**Folder commands** choose the code from the text, as `folderErrorExitCode`. `lifecycle.odin` applies this once, at the end of each handler:

```odin
exit_code :: proc(err: fault.Error) -> int
```

| Order | Condition | Code |
|---:|---|---:|
| 1 | `err.code` is neither 0 nor `fault.EXIT_FAILURE` | `err.code` |
| 2 | text contains `vault mutation in progress` or `folder lifecycle in progress` | 12 |
| 3 | text contains `requires`, `unknown folder subcommand`, `invalid folder`, `folder already registered`, `folder not registered`, `folder already mounted`, `folder is mounted`, `folder is not mounted` or `mountpoint` | 11 |
| 4 | otherwise | 13 |

Keep the substring rule, also its odd results. Confirmed with the oracle:

| Case | Code |
|---|---:|
| `locked`, `folder name must not ...`, `folder add -- -x`, `a/b` | 13 |
| name ` x`, empty name (`folder add requires <name>`), duplicate, not registered, `path` of a folder that is not mounted | 11 |

`exit_code` is called only for an error whose kind is not `.None`. Errors of `session` and `storage` arrive with code 1, and a failure without a code has 0, which `fault.exit_status` would turn into 1. Rules 2 to 4 classify both, so a failure never exits 0.

**Backup**

| Failure | Code and text |
|---|---|
| Password input | 1. `mixed stdin/fd password input modes are not supported`; `stdin is a TTY; non-interactive stdin mode is not allowed`; `read current password: ...`; `interactive password prompts require a TTY; use --current-stdin or --current-fd` |
| Sanitizing | 10 `current password is invalid` |
| Lock, also when the data directory does not exist | 12 `Backup could not acquire mutation lock.` |
| Password check | 10 with the four texts of `verifyCurrentBackupPassword` |
| Collecting files | 13 with the texts of `collectBackupSourceFiles`, `walkBackupDataFiles` and `readBackupSourceFile` |
| A source is larger than 64 MiB (V18) | 13 `backup entry NAME exceeds maximum allowed size of 67108864 bytes`; `NAME` is the archive name |
| A source changed during the read (V20) | 13 `backup source changed while it was read: PATH` |
| Destination inside the data directory | 11 `destination directory must not be inside kinko data dir: DIR` |
| Creating the destination, also if it is an existing file outside the data directory, and an error of `storage.contains` | 13 `Failed to create backup destination directory.` |
| Archive exists | 11 `backup archive already exists: PATH`; another `stat` failure is 13 `Failed to check backup archive path.` |
| Writing | 13 with the texts of `writePasswordLockedZip` |

**Restore**

| Failure | Code and text |
|---|---|
| Archive path | 13 `Failed to stat archive path: PATH.`; 11 for a link, a directory or another file type, as `validateRestoreArchivePath` |
| Password input | As backup, with `read backup password: ...` |
| Sanitizing | 10 `Backup password is invalid.` |
| Archive cannot be read | 13 `read backup archive PATH: ...` |
| Wrong ZIP password | 10 `failed to decrypt archive: incorrect password` |
| Any other archive or manifest rule | 11 |
| Archived vault does not open | 10 `Backup password does not unlock the archived vault.` for `Decrypt_Failed` of the wrapped DEK, the vault or the configuration; otherwise 14 `Restored vault metadata failed safety validation.` |
| Layout | 13 `Failed to prepare kinko data directory layout.` |
| Lock | 12 `Restore could not acquire mutation lock.` |
| Target has vault state, or the bootstrap file exists | 11, as `checkRestoreTargetStatePolicy` and `checkRestoreBootstrapPolicy` |
| Stage, commit, bootstrap file | 13 `stage restore file NAME: ...`, `commit restore file NAME: ...`, `create`, `write`, `sync` or `close restored bootstrap config PATH: ...` (`sync` is new, V11) |

Handlers write success messages with `app.write` and ignore a returned error, as Go does.

### Folder records (F15)

```odin
package folder

CONFIG_KEY  :: "folders.v1"
FOLDER_ROOT :: storage.FOLDER_ROOT // "folders", below the data directory

Record :: struct {
	name, profile, path, backend, folder_id: string,
	created_at, updated_at: string, // normalized RFC 3339
}
Records :: struct { items: [dynamic]Record, allocator: mem.Allocator }

load_records    :: proc(config: ^vault.Config, allocator: mem.Allocator) -> (Records, fault.Error)
store_records   :: proc(config: ^vault.Config, records: ^Records, allocator: mem.Allocator) -> fault.Error
destroy_records :: proc(records: ^Records)
find            :: proc(records: ^Records, profile, path, name: string, allocator: mem.Allocator) -> (index: int, err: fault.Error) // -1 if absent
mountpoint      :: proc(record: ^Record, allocator: mem.Allocator) -> (string, fault.Error)
check_name      :: proc(name: string, allocator: mem.Allocator) -> fault.Error // validateFolderName
```

**Encoding.** `{"folders":[{"name":...,"profile":...,"path":...,"backend":...,"folder_id":...,"created_at":...,"updated_at":...}]}`, compact, with the string rules of `gostd.json_append_string` and HTML escapes. Records are sorted by profile, path and name, comparing bytes. An empty list removes the key from the configuration. Example from the oracle: the name `a<b*é` is stored as `"a\u003cb*é"`.

**Decoding.** The trimmed value; a missing or blank one means no records. Errors get the prefix `decode folder config: ` and follow [Decoding errors](#decoding-errors). A `null` element is a zero record. Unknown members are ignored and lost on the next save.

`load_records` sorts the decoded records with the order of the encoder, as `loadFolderRecordsFromConfig`. `ensure_none_mounted` and `folder status` print in this order. Sort the stored text of `path`, not the cleaned one. Go's sort is not stable; the port keeps the stored order of records whose three keys are equal.

#### Decoding errors

A syntax error anywhere wins, with the texts of the [vault design](design-odin-vault.md#json-parser). Otherwise the first mismatch in document order is reported, whether it is a type or a time. `KIND` is `bool`, `number`, `string`, `array` or `object`; a number is never quoted here. `KEY` is the decoded name of the array member as the document spells it: `FOLDERS`, `folderſ` and `"\u0066olders"` give `FOLDERS`, `folderſ` and `folders`. `FIELD` keeps its spelling in the same way.

| Mismatch | Text after `decode folder config: ` |
|---|---|
| Document | `json: cannot unmarshal KIND into Go value of type kinko.folderConfigPayload` |
| `KEY` is neither an array nor `null` | `json: cannot unmarshal KIND into Go struct field folderConfigPayload.KEY of type []kinko.FolderRecord` |
| Element `N` is neither an object nor `null` | `json: cannot unmarshal KIND into folderConfigPayload.KEY.N of type kinko.FolderRecord` |
| Text field | `json: cannot unmarshal KIND into Go struct field folderConfigPayload.KEY.N.FIELD of type string` |
| Time field that is not a string | the same with `of type time.Time` |
| Time that `normalize_rfc3339` refuses | `parsing time ...`, see below |

The third row lacks `Go struct field `. `UnmarshalTypeError.Error` of Go 1.27 leaves the phrase out if the last part of the path consists of digits, because it then looks like an array index. `type_error` applies this rule to `field` itself, not to the call site:

```odin
last := field[strings.last_index_byte(field, '.') + 1:]
into := "" if last != "" && strings.trim_left(last, "0123456789") == "" else "Go struct field "
```

`decode_record` gets a new parameter `key: string`, for which `decode_records` passes `member.name`. A name matches only by case folding, so it has at most 8 bytes (`folderſ`) and never contains `/`, `~` or `.`; no JSON pointer escape can occur. Size the buffer of the prefix for the key, a dot and 20 digits (48 bytes), and that of the field for 64 bytes more.

**Invalid times.** `record_time.odin` ports the error side of Go's `time.Parse` for the one layout `2006-01-02T15:04:05Z07:00`. It runs only after `normalize_rfc3339` refused the value, so it decides about the text and never about acceptance.

```odin
@(private) Time_Fault :: struct { element, at, range, extra: string } // slices of the value or literals
@(private) find_time_fault :: proc(value: string) -> Time_Fault
@(private) time_error      :: proc(value: string, a: mem.Allocator) -> fault.Error
```

| Result | Text |
|---|---|
| `element` | `parsing time Q(value) as "2006-01-02T15:04:05Z07:00": cannot parse Q(at) as Q(element)` |
| `range` | `parsing time Q(value): RANGE out of range` |
| `extra` | `parsing time Q(value): extra text: Q(extra)` |

`Q` is `gostd.quote_time`, which already exists and equals the private `quote` of Go's `time` package: `"` and `\` get a backslash, every byte below 0x20 or from 0x80 on becomes `\xNN`, and 0x7F stays. Do not write a second one. `gostd.quote` would differ. `value` is the decoded JSON string: `\u00e9` counts as `é`, and an invalid UTF-8 byte is already U+FFFD, printed as `\xef\xbf\xbd`.

`find_time_fault` reads from left to right and returns at the first failure:

1. Four digits, element `2006`, `at` = the whole value.
2. For month, day, hour, minute and second: first the separator (`-`, `-`, `T`, `:`, `:`), which is its own element with `at` starting at the wrong byte. Then the number, element `01`, `02`, `15`, `04`, `05`, with `at` starting at the number. Two digits are required, except that the hour may have one. Then the range: `month` 1 to 12, `hour` to 23, `minute` and `second` to 59. The day is not checked here.
3. A fraction is skipped if `.` or `,` is followed by a digit. Otherwise nothing is consumed.
4. The zone, element `Z07:00`. On every syntax failure of this step `at` is the whole rest from the start of the zone, including any text behind it. More text after a complete zone is no failure here; step 5 reports it.
   1. If the rest starts with `Z`, consume that one byte and go to step 5.
   2. Otherwise the rest needs **at least** six bytes and `:` at index 3; if not, syntax failure.
   3. The hour is bytes 1 and 2, the minute bytes 4 and 5. Each needs two digits. If the hour is no number, syntax failure; the minute is not looked at.
   4. If the minute is a number over 60, `range` = `time zone offset minute`. Otherwise, if the hour is over 24, `range` = `time zone offset hour`. The minute wins if both are too large, because Go tests the hour first and then overwrites the result.
   5. Only then: a minute that is no number, or a byte 0 other than `+` and `-`, is a syntax failure.
   6. Consume the six bytes.
5. A rest is `extra`.
6. What remains is the day: `range` = `day`.

Examples for steps 4 and 5, each after `2024-02-29T01:02:03`, from Go 1.27.3:

| Zone | Result |
|---|---|
| `+25:61`, `x25:61`, `+24:61` | `range` `time zone offset minute` |
| `+25:60`, `+25:x1`, `-25:00Z` | `range` `time zone offset hour` |
| `+x5:61`, `x24:60`, `+0000`, `+09:1`, `z`, `.Z`, nothing | `element`, `at` = the zone as written |
| `x00:00extra` | `element`, `at` = `x00:00extra` |
| `Zextra`, `+00:00extra` | `extra` = `extra` |
| `ZZ` | `extra` = `Z` |

`time_error` quotes `value` and, if needed, `at` or `extra` with `gostd.quote_time`, joins the parts with `message` and frees the quoted texts, as `quoted_error` does. The names of `element` need no escapes. If an allocation fails, the error is `Out_Of_Memory`. The value of a time field is no secret; Go prints it too.

**Lookup.** `find` returns the first record with the same profile, name and cleaned path, as `findFolderRecord`. A stored path need not be clean, so both paths go through `gostd.clean_path` in `allocator`. Compare profile and name first; then only a candidate allocates. The scope filter of `status` uses the same comparison. The stored path is never rewritten.

**Identity.**

```text
folder_id = hex(SHA256(join(NUL, "kinko.folder.v1", profile, clean(path), name)))
secret    = base64_raw_std(HMAC_SHA256(DEK, join(NUL, "kinko.folder.secret.v1", profile, clean(path), name, folder_id)))
```

The secret is 43 characters. Compute it into `[44]byte` with a final line feed, which is the standard input of `hdiutil`. `clean` is `gostd.clean_path`. `core:crypto/hmac` and `core:crypto/sha2` gave Go's values, see [Known answers](#known-answers).

**Names.** Port `validateFolderName` with `gostd.trim_space` and `gostd.is_control`. U+0085 and 0x7F are control characters, U+00A0 at an end is `invalid folder name`, and U+200B is allowed. `folder add` also rejects invalid UTF-8 with `invalid folder name %q` (V10).

**Times.** A new record has `format_rfc3339(now, nanos = true)` in both fields. Stored times are kept as text, because no code computes with them. Decoding calls a new helper that accepts and normalizes like Go's `time.Time`:

```odin
package gostd
normalize_rfc3339 :: proc(s: string, buffer: []byte) -> (text: string, ok: bool) // 35 bytes suffice
```

| Input | Result |
|---|---|
| `null`, or the member is missing | `0001-01-01T00:00:00Z` |
| One-digit hour | two digits |
| Fraction after `.` or `,` | cut to 9 digits, trailing zeros removed, `.` |
| Offset `+00:00` or `-00:00` | `Z` |
| Offset hour up to 24, minute up to 60 | kept, minutes carried: `+09:60` becomes `+10:00` |
| `+0900`, second 60, lower-case `t`, a space, an empty fraction, a one-digit month, an impossible day | rejected |

Rejection gives the text of [Decoding errors](#decoding-errors). An offset of 24 hours is accepted, but saving fails with `encode folder config: timezone hour outside of range [0,23]`; an unrelated `folder add` then fails and changes nothing, as in Go.

### Folder storage (F16)

```odin
check_storage_id :: proc(id: string, allocator: mem.Allocator) -> fault.Error // validateFolderStorageID
storage_dir      :: proc(data_dir: string, record: ^Record, allocator: mem.Allocator) -> (string, fault.Error) // checked
storage_exists   :: proc(sys: ^storage.System, data_dir: string, record: ^Record, allocator: mem.Allocator) -> (bool, fault.Error)
ensure_storage   :: proc(sys: ^storage.System, data_dir: string, record: ^Record, allocator: mem.Allocator) -> fault.Error
write_metadata   :: proc(sys: ^storage.System, data_dir: string, record: ^Record, allocator: mem.Allocator) -> fault.Error
remove_storage   :: proc(sys: ^storage.System, data_dir: string, record: ^Record, allocator: mem.Allocator) -> fault.Error
```

- Port the Go procedures of `folder.go` from `folderStorageExists` to `removeFolderStorage`. One local `check_dir(path, label)` replaces the repeated `lstat`, link and directory checks. The labels are `folder storage root` and `folder storage`; note that the link text of the second is `folder storage path must not be a symlink: `.
- The ID is checked before any file access, also before the root is created (T20:14). It comes from the encrypted configuration, but it selects a directory that `remove` deletes.
- Directories have mode 0700. `meta.json` is written with `storage.replace_file` after the checks of `writeFolderStorageMetadata`, mode 0600.
- `cleanupFolderStorage` is `remove_storage` with the result ignored.

`meta.json`, two-space indent, final line feed:

```json
{
  "format_version": 1,
  "backend": "hdiutil",
  "folder_id": "f2577579b89c3f33a3af1b17016958954fab3740ef3e685b1bf5ff3ea97e0348",
  "created_at": "2026-12-27T05:40:16.888239Z",
  "updated_at": "2026-12-27T05:40:16.888239Z"
}
```

Nothing reads this file. It exists for a user who finds leftover storage.

### Project .gitignore (F19)

```odin
Gitignore :: struct {
	file: storage.File, path: string,
	added: string,          // the bytes this attempt appends, owned like path
	old_size: i64,          // size before the append
	created, changed: bool, // changed is set only after a complete append
}
ignore_folder :: proc(sys: ^storage.System, project, name: string, g: ^Gitignore, allocator: mem.Allocator) -> fault.Error
undo_ignore   :: proc(sys: ^storage.System, g: ^Gitignore, allocator: mem.Allocator) -> fault.Error // closes the file
close_ignore  :: proc(sys: ^storage.System, g: ^Gitignore, allocator: mem.Allocator)                 // harmless after undo_ignore
```

The entry is the name with `\` before each of `*?[]` and before a leading `#` or `!`, followed by `/`. An existing line counts if, after trimming, it is not empty, does not start with `#` or `!`, and equals the entry, `name`, `name/`, `/name` or `/name/`. A CRLF line matches. A line after a byte order mark does not.

`ignore_folder`:

1. `lstat`. Refuse a link: `.gitignore must not be a symlink: PATH`. Errors: `stat .gitignore: ...`.
2. Read the file. Errors: `read .gitignore: ...`. If the entry is present, return with `changed = false`. A read-only file that has the entry therefore works.
3. If it exists, open it with `storage.open_append`. If it does not, create it with `storage.create_new` and set `created`. Prefix of errors: `write .gitignore: `. If the file appeared or disappeared in between, start again at step 1.
4. Read the content again, now through the open file. If the entry is present, close and return with `changed = false`. Otherwise `old_size` is the length of this content.
5. `added` is a line feed if the content **is not empty** and its last byte is not a line feed, then the entry and a line feed. An empty or new file thus gets `private/` and a line feed, without a blank first line, as in Go. The decision uses the content of step 4, never that of step 2.
6. Append `added` with `storage.file_write`. On an error, also after a part was written, call `undo_ignore` with `changed` still false, and return `write .gitignore: ...`. If the undo fails too, add its text as below.
7. `file_stat`. If the size is not `old_size + len(added)`, another program wrote between steps 4 and 6, and the entry may have been joined to its line. Close the file and start again at step 1: step 2 finds the entry, or a new one is appended.
8. Set `changed`. Keep the file open for `undo_ignore`.

Every restart clears `g` first. All restarts together are limited to 100. Then fail with `write .gitignore: ` and the last error, or `file changed concurrently` after step 7.

The resulting bytes and mode equal Go's. Go rewrites the whole file, so a full disk destroys the user's file, and a concurrent edit is lost.

`undo_ignore` never truncates and never removes the file (V12). Another program can append between any check and a destructive call, and nothing locks this file. The procedure only decides what to report:

1. The path must still name the open file: a regular file with the same device and inode from `lstat` and `file_stat`. Otherwise the result is `file changed concurrently`.
2. Read the content through the open file. It must be at least `old_size` bytes long, and the bytes from `old_size` on must be a prefix of `added`. This covers a complete, a partial and an empty write. Otherwise the result is `file changed concurrently`.
3. If the file existed before and is still `old_size` bytes long, nothing was written: success.
4. Otherwise the result is `manual cleanup needed for PATH: the file may still contain the folder entry or a partial write`. This includes a file that `ignore_folder` created, even if it is empty.
5. Close the file in every case and clear `g`. Report a failed close only if the result was success.

If the undo does not succeed, the caller appends to its error `; additionally failed to restore .gitignore: ` and the text of the undo. The result keeps code 1, so the text decides the exit code by the usual rule, 13 for a failed write or save.

A complete entry that stays behind is harmless: it ignores a directory that does not exist, and the next `folder add` of the same name finds it. A partial one can ignore other names, so the user has to check the file. After a restart at step 7 the first, joined line stays.

Folder add runs steps 1 and 2 once before it creates storage, so that these errors appear at Go's position.

### Backend

```odin
Mount_Status :: struct { mounted: bool, detail: string } // detail is a literal
Target       :: struct { sys: ^storage.System, data_dir: string, record: ^Record, mountpoint: string, backing: mem.Allocator }
Backend :: struct {
	ctx:     rawptr,
	ensure:  proc(ctx: rawptr, t: ^Target, secret: string, allocator: mem.Allocator) -> fault.Error,
	mount:   proc(ctx: rawptr, t: ^Target, secret: string, allocator: mem.Allocator) -> fault.Error,
	unmount: proc(ctx: rawptr, t: ^Target, allocator: mem.Allocator) -> fault.Error,
	status:  proc(ctx: rawptr, t: ^Target, allocator: mem.Allocator) -> (Mount_Status, fault.Error),
}
Owner_Exit :: struct { ctx: rawptr, arm: proc(ctx: rawptr) -> fault.Error, wait, disarm: proc(ctx: rawptr) }
Deps       :: struct { backend: Backend, exit: Owner_Exit }

os_deps :: proc() -> Deps // production backend and signals
```

`secret` includes the final line feed. `BACKEND_NAME` is `hdiutil` on macOS and `linux` on Linux. `Deps` replaces the Go variables `newFolderBackend` and `waitForFolderOwnerExit`. A failing configuration save (Go's `saveFolderConfig` variable) is injected through `System.fault`.

**Linux.** All four procedures return `folder vault backend is unsupported on this platform`, code 13. This matters on Linux for a vault that was restored from a Mac: `folder status` and `explosion` fail with this text, as in Go.

### macOS backend (F17)

All commands use `/usr/bin/hdiutil` and the environment `LANG=C`, nothing else.

| Procedure | Arguments | Standard input |
|---|---|---|
| `ensure`, if the image does not exist | `create -type SPARSEBUNDLE -fs APFS -size 1g -volname NAME -encryption AES-256 -stdinpass IMAGE` | secret |
| `mount` | `attach IMAGE -stdinpass -mountpoint MOUNTPOINT -nobrowse` | secret |
| `unmount` | `detach MOUNTPOINT`, never with `-force` | none |
| `status` | `info -plist` | none |

- Checks before a command, their order and texts are those of `Ensure`, `Mount` and `hdiutilImagePathExists`: the storage directory and the image must be directories, not links.
- A failure is `/usr/bin/hdiutil failed: exit status N: STDERR`, or `signal: NAME` in place of `exit status N`. `STDERR` is not trimmed and is left out if empty. The secret with and without its line feed is replaced by `[redacted]` before the text leaves the backend. Both are done by `run_command`, see below.
- Never read meaning from this text. It starts with a deprecation warning, and it is translated even with `LANG=C`.

**Running a child.** `backend.odin` has the two procedures that every command goes through. It has no build tag, so T21:558 can call them on Linux as well:

```odin
run_command :: proc(path: string, args: []string, stdin: string, backing, allocator: mem.Allocator) -> (stdout: []byte, err: fault.Error)
redact      :: proc(output, secret: string, allocator: mem.Allocator) -> (string, mem.Allocator_Error) // redactFolderBackendOutput
```

`run_command` ports `runFolderBackendCommand` and `outputFolderBackendCommand`. It calls `process.run_captured` with `argv` = path and `args`, `env` = `LANG=C`, no deadline and `stdout_limit` 16 MiB. The secret allocator of that call is a `secret.Arena` on `backing`, which the backend takes from `Target.backing`. `run_command` redacts `stdin` in the error text and clones `stdout` of a successful command into `allocator`; no output of `hdiutil` contains the secret. Then it destroys the arena, on every path.

| Result | Text |
|---|---|
| Exit status, signal, failed start | `PATH failed: ` and `Result.text`, then `: STDERR` if there is any |
| Output over the limit | `PATH failed: output too large` |
| Failed pipe or wait | `PATH failed: cannot read its output` |

`run_captured` is the helper of the [bws design](design-odin-bws.md#child-processes). `folder unlock` depends on these rules, because its signal handler is already installed when `hdiutil` runs and Ctrl-C reaches both processes. The first three go beyond the text of that design; see [Needed](#needed):

1. Standard input is written and closed. EPIPE is ignored: the exit status tells more.
2. A deadline of 0 means none. Go has none here either, and creating an image can take long.
3. `write`, `poll`, `read` and `waitpid` are repeated after EINTR. `SA_RESTART` does not help: `poll` returned EINTR for a handler that was installed with it (confirmed on macOS).
4. kinko closes its copies of the child's pipe ends right after the start. Otherwise the outputs never end.
5. Both outputs are read at the same time. One after the other can deadlock.
6. **The procedure returns only after the child was reaped.** After too much output or a pipe error it closes the pipes, kills the child and waits for it. Otherwise the status check after a failed mount (V4) would run while `hdiutil` is still attaching.

**Mount status.** `plist.odin`:

```odin
listed_mount :: proc(sys: ^storage.System, plist: []byte, mountpoint: string, allocator: mem.Allocator) -> (bool, fault.Error)
same_mount   :: proc(sys: ^storage.System, a, b: string, allocator: mem.Allocator) -> bool
```

- Parse with `xml.parse_bytes`, `xml.Options{flags = {}}` and an error handler that does nothing, because the default one prints to stderr.
- With no flags, a DOCTYPE is accepted, the five XML entities and character references are decoded, and every other entity is an error, as in Go. Do not set `.Decode_SGML_Entities`: it accepts `&nbsp;`. Do not set `.Ignore_Unsupported`: with the DOCTYPE that `hdiutil` prints it keeps unknown entities as text. Both are confirmed.
- Write `defer xml.destroy(doc)` directly after the call and **before** the check of its error. The parser returns a document with live allocations also when it fails; `destroy` accepts nil.
- Walk the elements in document order. After a `key` whose trimmed text is `mount-point`, the next element counts if it is a `string`; any other element cancels it.
- `same_mount(a, b)` is true if the cleaned, trimmed strings are equal, or if both trimmed inputs are nonempty and `stat` gives the same device and inode. A blank listing must not match an absolute mountpoint through the working directory.
- A malformed document is an error with the prefix `parse hdiutil plist: `. It never means "not mounted", because `remove` would then delete storage in use.

The inode rule fixes a data-loss defect (V1). On the default case-insensitive file system, `hdiutil` reports the path as it was typed at the mount. Confirmed with the oracle: after `folder unlock` in `.../PROJ`, `folder status` in a scope that spells it `.../proj` says `locked`, a second unlock succeeds, and its exit says `folder already locked` while the volume stays mounted. `folder remove --yes` would delete the storage of the live mount. The Odin prototype recognised the mount through both spellings and rejected another directory.

Images that were attached elsewhere, for example by double-clicking in Finder, are not detected. This is as in Go.

### Lifecycle lock (F18)

`lock/folder-<id>.lifecycle.lock`, taken with `storage.acquire_lock` after `check_storage_id`. Protocol, contents and takeover are those of the mutation lock. Errors get the prefix `folder lifecycle in progress: `; those of the mutation lock get `vault mutation in progress: `.

Order: mutation lock, then lifecycle lock. No handler takes them in another order.

| Handler | Mutation lock | Lifecycle lock |
|---|---|---|
| `add` | from before the configuration is loaded to the end | not taken |
| `open_folder` | from before the configuration is loaded until the image is attached (V19) | from the lookup until the image is attached |
| Waiting for the exit signal | not held | not held |
| `close_folder`, `lock` | not taken | whole operation |
| `remove` | from before the second load to the end | the same |

`explosion` holds the mutation lock from its last mount check through the deletion. `open_folder` therefore cannot attach an image in between; it fails with `vault mutation in progress: ` and code 12.

### Folder handlers (C45-C50)

```odin
Host :: struct { rt: ^app.Runtime, env: ^session.Env, deps: Deps, backing: mem.Allocator } // backing: not the run arena
Remove_Options :: struct { name: string, keep_storage, yes: bool }

add, unlock, lock, path :: proc(h: ^Host, name: string) -> fault.Error
remove :: proc(h: ^Host, o: Remove_Options) -> fault.Error
status :: proc(h: ^Host, name: string) -> fault.Error // empty name: all folders of the scope
```

The scope is `rt.opts.profile` and `rt.opts.path`. All handlers start with `check_name`, except `status` without a name. An empty name gives `folder COMMAND requires <name>`. `load` is `session.load_dek`, `vault.load_config` and `load_records`.

**`add`**, in the order of `runFolderAddWithOptions`:

1. Check the project path and the mountpoint. Take the mutation lock and load.
2. Refuse a duplicate. Build the record. Check `.gitignore`. Note whether storage exists.
3. `ensure_storage`, `backend.ensure`, `write_metadata`, `ignore_folder`.
4. `store_records`, then `vault.save_config`. A save failure gets the prefix `write encrypted folder config: `.
5. Print `folder added: NAME`.

A failure before the configuration is replaced calls `undo_ignore`, which keeps the file and reports the manual cleanup, and removes the storage if this attempt created it. Existing storage is never removed. The outcome `Replaced_Unsynced` means that readers already see the new record. Then keep storage and `.gitignore`, and return the error (V8). Go deletes the storage of the registered folder in this case.

**`unlock`** is three procedures, so that the model can be replayed against them:

```odin
Hold :: struct {
	record: Record, mountpoint: string, created, armed: bool, allocator: mem.Allocator,
	mountpoint_identity: storage.Stat, // the directory that open_folder created, else zero
}
open_folder  :: proc(h: ^Host, name: string, hold: ^Hold) -> fault.Error
close_folder :: proc(h: ^Host, hold: ^Hold) -> (was_mounted: bool, err: fault.Error)
destroy_hold :: proc(h: ^Host, hold: ^Hold) // disarms and frees
```

`unlock` defers `destroy_hold` before it calls `open_folder`, so the signal handlers are removed on every path.

`open_folder`:

1. Take the mutation lock. Then load, find the record and take the lifecycle lock (V19).
2. Refuse missing storage (`folder storage path does not exist: DIR`) and a mounted folder (`folder already mounted: NAME`).
3. Prepare the mountpoint. Accept an empty directory that exists, also one that another process creates at this moment; `created` stays false. Otherwise create it with mode 0700 and record its identity with `lstat` directly afterwards. If the identity cannot be read, or the entry is no directory, fail and leave the entry alone: it is not known to be ours.
4. `exit.arm`, then `backend.mount`.
5. If `mount` fails, ask `backend.status`. If the folder is mounted anyway, unmount it and ignore the result. Then clean the mountpoint, see below. Return the error of `mount`.
6. Release both locks before the wait. Wipe the DEK, the secret and the configuration.

`unlock` then prints `folder unlocked: NAME`, `path: MOUNTPOINT` and `holding folder unlock; send interrupt or terminate to lock: NAME`, calls `exit.wait`, then `close_folder`.

`close_folder`:

1. Take the lifecycle lock. On `Lock_Conflict`, call `sys.pause` for 100 ms and try again, at most 50 times. Then return Go's error with code 12. Other errors return at once.
2. Ask for the status. If the folder is mounted, unmount it; the error text is that of `folderUnmountError`.
3. If the unmount failed, stop here with its error. The mountpoint stays, because the volume may still be there.
4. Clean the mountpoint.

**Cleaning the mountpoint.** Only if `created` is set, call `storage.remove_empty_dir(sys, mountpoint, identity)` and ignore its error. It opens the parent, compares the type, device and inode of the entry with the recorded ones, and removes it with `unlinkat(AT_REMOVEDIR)`. A file, a link, another directory and a directory with content therefore survive. Never use `remove_file` or `remove_tree` here.

One race remains, because POSIX cannot remove a directory by its inode. If another program replaces the mountpoint with its own **empty** directory between the comparison and `unlinkat`, that empty directory is removed. Files, links and content cannot be lost this way: the kernel refuses them. The [storage design](design-odin-vault.md#storage) states the same limit.

It prints `folder locked: NAME`, or `folder already locked: NAME` if there was no mount, and exits 0.

Rules while a folder is held, that is from step 4 of `open_folder` until `close_folder` returns:

- **Output must not end the process.** Write with `app.write_quiet`, which ignores every error and does not raise `SIGPIPE`. Confirmed: Go dies from `SIGPIPE` when the reader of its output has gone, and leaves the folder mounted.
- **The retry in step 1 matters.** Confirmed: when another live process holds the lifecycle lock at that moment, Go exits 12 and leaves the folder mounted.
- A failed detach at the end keeps the mount and the mountpoint and exits 13 with the text of `folderUnmountError`. The user closes the files and runs `folder lock`.
- The owner unmounts whatever is mounted at the path, also after another process closed and reopened the folder. This is as in Go; the model has a witness for it.
- `kinko lock` does not end a hold (T21:872).

**`lock`** needs an unlocked session, takes the lifecycle lock, unmounts if mounted, always prints `folder locked: NAME` and keeps the mountpoint.

**`remove`**, as `runFolderRemoveWithOptions`: look the record up, take both locks, load again, refuse `folder is mounted: NAME`. Without `--yes` and `--keep-storage`, ask on stderr `Remove folder %q and delete encrypted storage? [y/N]: ` with `input.confirm`; declining prints `aborted` on stdout and exits 0. Save the configuration first and delete the storage second. After `Replaced_Unsynced` keep the storage and return the error. If deletion fails, report where the storage is, with Go's text.

**`status`** prints `NAME<TAB>locked|mounted<TAB>DETAIL` per record, without the last column if the detail is blank, or `no folders configured`. The detail of the macOS backend is `mounted` or `not mounted`. **`path`** prints the mountpoint, or fails with `folder is not mounted: NAME`.

`--hold` is accepted and ignored.

### Owner exit signals

`owner_exit_posix.odin` (macOS and Linux):

- `arm` creates a pipe with `O_NONBLOCK` and close-on-exec at both ends and installs one handler for `SIGINT`, `SIGTERM` and `SIGHUP` with `SA_RESTART`. It saves the previous actions.
- The handler has the "c" calling convention, saves `errno`, writes one byte to the pipe and restores `errno`. It does nothing else. A full pipe loses nothing, because one byte is enough.
- `wait` polls the pipe without a time limit and repeats after EINTR. A signal that arrived earlier, for example during the mount, is already in the pipe.
- `disarm` restores the actions first and closes the pipe second.
- The pipe is a file-level variable, because a signal handler has no other access to it. It is the only mutable global of this area. `arm` fails if it is in use.
- Install the handler also when `SIGHUP` was ignored at the start. Confirmed: an oracle started that way still unmounts on `SIGHUP`.
- Do not block signals instead. `hdiutil` and the helper process that it leaves behind would inherit the mask.

Confirmed on macOS with a real image: signals raised between `arm` and the attach arrived at `wait`.

On Linux the same handler is installed, but never reached, because `status` fails first.

### Mount guard for other areas

```odin
ensure_none_mounted :: proc(deps: ^Deps, sys: ^storage.System, data_dir: string, records: ^Records, backing, allocator: mem.Allocator) -> fault.Error
```

It reads only. It checks every record of every scope, as `ensureNoMountedFolders`, with the texts `check folder mount status for NAME: ...` and `refusing explosion: folder is mounted: NAME`. The caller owns the code. Explosion decodes the records with `load_records`.

### Archive format (F20-F22)

The archive is a classic ZIP file with method Store and ZipCrypto, so that common tools can open it. ZipCrypto is weak. It protects names and structure hardly at all, and an attacker with known plaintext can recover the keys. The vault files inside are encrypted with the vault's own keys, so this layer is not relied on. Keep the format; stronger archive encryption would be a new format.

Entries, in this order:

1. `kinko-backup/manifest.json`
2. every data file as `kinko-backup/<relative path>`, sorted by bytes
3. `kinko-backup/config/<basename>` if the bootstrap file exists

`manifest.json`, two-space indent, final line feed:

```json
{
  "version": 1,
  "created_at_utc": "2026-12-27T06:14:07Z",
  "bootstrap_present": true,
  "files": [
    "kinko-backup/vault/.kinko-vault-marker"
  ]
}
```

`files` has all other entries in archive order.

| Local header, 30 bytes | Central header, 46 bytes |
|---|---|
| signature `50 4b 03 04` | signature `50 4b 01 02` |
| | made by 20 |
| version needed 20 | version needed 20 |
| flags 1, method 0 | flags 1, method 0 |
| DOS time, DOS date | the same |
| CRC-32 of the plaintext | the same |
| encrypted size = plain size + 12 | the same |
| plain size | the same |
| name length, extra length 0 | name length; extra, comment, disk, internal and external attributes all 0 |
| | offset of the local header |

After the local header come the name, 12 encrypted header bytes and the encrypted content. The 12 bytes are 11 random bytes and the top byte of the CRC. The end record has 22 bytes: `50 4b 05 06`, disks 0, the entry count twice, size and offset of the central directory, comment length 0. All integers are little-endian.

**DOS time.** The modification time of the file in UTC; the current time for the manifest. The year is clamped to 1980-2107, seconds are halved. Month, day and time of a clamped year stay.

**ZipCrypto.** Port `newZipCryptoKeys`, `zipCryptoUpdateKeys` and `zipCryptoMask`. Build the 256-entry CRC table at compile time or as a constant. Use `core:hash.crc32` for the content.

**Limits of the writer**, with Go's texts: 65,535 entries, 2^32-1 bytes for size and offset, and names that are relative without a leading `..`.

### Writing a backup (C51)

```odin
package kinko_archive

Password_Options :: struct { stdin, force_tty: bool, fd: int } // a negative fd means not given
Backup_Options   :: struct { destination: string, password: Password_Options }
Entry            :: struct { name: string, data: []byte, unix_seconds: i64 }
Host             :: struct { rt: ^app.Runtime, sys: ^storage.System, backing: mem.Allocator } // backing: not the run arena

backup         :: proc(h: ^Host, o: Backup_Options) -> fault.Error
collect        :: proc(sys: ^storage.System, data_dir, config_path: string, allocator: mem.Allocator) -> ([]Entry, fault.Error)
write_archive  :: proc(sys: ^storage.System, path, password: string, entries: []Entry, allocator: mem.Allocator) -> fault.Error
encrypt        :: proc(password: string, src, dst: []byte) // may be the same slice
decrypt        :: proc(password: string, src, dst: []byte)
```

Order of `backup`:

1. Make the destination absolute with `gostd.abs_path` and read the password. The prompt is `Current password: `.
2. Take the mutation lock. Check the password with `load_meta` and `unwrap_dek`.
3. `collect`: walk the data directory, read all files, build the manifest.
4. Refuse a destination inside the data directory. Create the destination with mode 0700. Check the archive name.
5. `write_archive`. Print `backup written: PATH`.

**Walking.** Visit names in byte order, without following links. Skip the directories `folders` and `lock` at the top and `vault/.mutation.lock`. Refuse links and special files anywhere else. Then check the required files in the order metadata, vault, configuration, marker; Go checks them in random order. A data directory that is itself a link counts as empty and fails with `backup required source missing: ...`, as in Go.

#### Reading a source

`read_source` returns the content and the modification time of one file. It allocates the content once:

1. `lstat`, then the checks and texts of `readBackupSourceFile`.
2. `storage.open_regular`. A failure is `read backup source PATH: open PATH: REASON`. It does not follow a link that replaced the file after step 1 (`too many levels of symbolic links`), and it does not wait for a writer if a FIFO took its place.
3. `storage.file_stat`. A failure is `stat backup source PATH: ...`. The entry must be a regular file with the device and inode of step 1. Otherwise V20.
4. If the size of step 3 is over `MAX_ENTRY_SIZE`, fail with the text of V18. Nothing was allocated or read yet.
5. `storage.file_read_sized` with this size, on `Host.backing`. A failure is `read backup source PATH: read PATH: REASON`. `Short` and `Grown` give V20.
6. `storage.file_close` on every path after step 2. Its error counts only if nothing failed before; then the content is wiped and released, and the text is `read backup source PATH: close PATH: REASON`.

Size and time both come from step 3, so they describe the file that was read. The caller moves the buffer into the entry. `destroy_entries` wipes and releases it. All codes are 13. A failure leaves no archive and no destination directory, because `collect` runs before either is created.

A file whose size stays the same while its bytes are changed in place is not detected; Go does not detect it either. For the vault files the mutation lock excludes kinko itself, and kinko replaces files instead of changing them.

The arena of `read_source` and the second copy go. Together with the growing buffer of `storage.read_file` they needed up to five more times the size of the file.

**Destination check.** `storage.contains` answers whether the destination, or the nearest directory that exists above it, is the data directory or lies below it, by device and inode, see [Needed](#needed). It runs before any directory is created. Go compares path strings. Confirmed with the oracle: with the data directory `.../data`, the destination `.../DATA/in` is accepted, the archive lands inside the vault, and every later backup contains it and is refused by `restore`.

A destination can also be a file, or lie below one. The codes are Go's:

| Destination | `contains` | Result |
|---|---|---|
| `DATA_DIR/vault/meta.v1.json`, or a path below it | true | 11 `destination directory must not be inside kinko data dir: DIR` |
| A file outside, a path below it, or a link outside to a file inside | false | `make_dirs` fails: 13 `Failed to create backup destination directory.` |
| A link loop, or a directory that may not be searched | error | 13, the same text |

**Files that cannot be restored.** `restore` accepts only the four vault files and the bootstrap file. Any other file in the data directory still goes into the archive, as in Go, but makes it useless: confirmed with a stray `notes.txt`, backup exits 0 and restore refuses with 11. After writing, print one line to stderr, exit code unchanged:

```text
warning: this backup cannot be restored until these files are removed from the data directory: notes.txt, vault/old.bin
```

The list has every file found in the data directory except the four vault files, relative and sorted, and written with `gostd.quote` if a name contains a character that is not printable. It includes a file such as `config/x`, whose archive name looks like a bootstrap entry, and a bootstrap file that lies inside the data directory: `restore` refuses both.

**`write_archive`.** Create the file exclusively with mode 0600. For each entry write header, name and content, encrypted in one buffer that is wiped before reuse. Then write the central directory and the end record, sync and close. Only then report success. On any error close and remove the file. A failure of the sync has the prefix `sync backup archive: `. The directory sync is best effort.

### Reading an archive

```odin
MAX_ENTRY_SIZE :: 64 * 1024 * 1024
Zip_Entry :: struct { name: string, data: []byte }
Zip       :: struct { entries: []Zip_Entry, plain: []byte, allocator: mem.Allocator } // data borrows plain

read_zip    :: proc(bytes: []byte, password: string, allocator: mem.Allocator) -> (Zip, fault.Error)
zip_entry   :: proc(z: ^Zip, name: string) -> ([]byte, fault.Error) // `archive entry missing: NAME`, 11
destroy_zip :: proc(z: ^Zip) // wipes plain
```

The reader is strict and accepts only what the writer produces. The first failed check gives the text, all code 11. Texts are in `restore_zip.go`.

1. End record: size of the file, signature exactly 22 bytes before the end, disks, comment, equal counts, ZIP64 sentinels, ZIP64 locator in the 20 bytes before, and offset + size = start of the end record.
2. For each central entry, in order: header in range, signature, ZIP64 values, method, encryption flag, descriptor flag, extra, comment, disk, plain size at most 64 MiB, name in range, no duplicate. Then its local header: range, signature, flags, method, CRC, encrypted size, plain size, extra, name in range, equal name, payload in range.
3. The entries end exactly at the end of the directory.
4. For each entry: encrypted size at least 12, then encrypted size - 12 = plain size.
5. Every entry occupies the range from its local header offset, 30 + name length of the local header + encrypted size bytes long. Each range must fit into the bytes before the central directory (`kernel.fits(central_offset, start, length)`), and after sorting by start no range may begin before the end of the previous one. Otherwise `archive entries overlap` (V6). Gaps are allowed, as in Go.
6. Allocate `plain` once, decrypt all entries, check them.

Names are cleaned with `gostd.clean_slash_path` before they are compared. `core:path/slashpath.clean` must not be used: it ignores a failed allocation, and a truncated name could then pass the comparison. Read integers with `core:encoding/endian`. All range checks use `kernel.fits` on `i64`, so no sum can wrap.

Step 5 is new. In Go the payload of one entry can contain the headers and payloads of others, so an archive of about 64 MiB can demand up to 65,535 times 64 MiB of memory. After step 5 the plaintext is smaller than the file. Comparing only the sum of the sizes is not enough: the headers leave room to hide the overlap of small entries (confirmed). A range is never empty, so two entries with the same offset are always found. Honest archives never overlap.

**Password or damage.** The top CRC byte tells whether the password fits an entry. If it fits no entry, the password is wrong (10). If any entry fails this or the CRC check, the archive is damaged: `archive integrity check failed for entry: NAME`, with the first such entry (11). A wrong password passes the one-byte check of an entry by chance in 1 of 256 cases and is then reported as damage. This is as in Go; the format has no better check.

The decision and the range check are the extracted kernel:

```odin
package archive_kernel

fits :: proc(limit, start, length: i64) -> bool {
	return start >= 0 && length >= 0 && length <= limit && start <= limit - length
}
Verdict :: enum u8 { Wrong_Password, Damaged, Intact }
verdict :: proc(count, checked, intact: u32) -> Verdict {
	if count > 0 && checked == 0 { return .Wrong_Password }
	if intact != count { return .Damaged }
	return .Intact
}
```

`checked` counts entries whose check byte fits, `intact` those whose check byte and CRC both fit.

### Checking the content

```odin
Restored :: struct { meta, vault, config, marker, bootstrap: []byte, has_bootstrap: bool } // borrows the Zip

check_manifest   :: proc(z: ^Zip, allocator: mem.Allocator) -> (Restored, fault.Error)
check_restorable :: proc(r: ^Restored, password: string, allocator: mem.Allocator) -> fault.Error
```

`check_manifest` ports `validateRestoreArchiveEntries` with its order and texts. JSON type errors use `restoreManifest.version`, `kinko.restoreManifest`, `int`, `bool`, `string` and `[]string`. The file list is compared as a sorted list, so repeated names count.

Go on Windows writes `\` in `files`, because it stores the path before it converts the separator. If the comparison fails and every name in `files` contains `\` and no `/`, compare again with `\` replaced by `/` (V9). The Odin writer always writes `/`. This was read in the source, not run. It stays although Windows is no longer supported, because such archives exist.

`check_restorable` ports `verifyRestoredVaultUsable`: `vault.parse_meta` with the restore label, `unwrap_dek`, then `open_blob` for the vault and the configuration. Wipe the DEK and both plaintexts.

### Restoring (C52, F23)

```odin
Restore_Options :: struct { archive: string, include_bootstrap: bool, password: Password_Options }

restore         :: proc(h: ^Host, o: Restore_Options) -> fault.Error
commit_restored :: proc(sys: ^storage.System, data_dir: string, r: ^Restored, allocator: mem.Allocator) -> fault.Error
```

Order, as `runRestoreWithOptions`: archive path, password, `read_zip`, `check_manifest`, `check_restorable`, `storage.ensure_layout`, mutation lock, target state, bootstrap target, commit, bootstrap file, summary. The layout comes before the lock, because the lock file lives in `vault/`. The prompt is `Backup password: `. The archive operand is used as typed, relative to the working directory.

`commit_restored`:

1. Stage `meta.v1.json`, `vault.v1.bin`, `config.v1.bin` and the marker with `storage.stage_file(dir = vault, prefix = NAME + ".", suffix = ".restore-tmp")`. Names are random and creation is exclusive, so an existing file or link is never opened.
2. Commit them in the same order with `storage.commit_file`. The marker is last and marks a complete vault.
3. If anything fails, also a directory sync after a rename, remove the committed files, marker first, and then the staged files. Remove nothing else.

A crash leaves either no marker or a complete vault. The next `restore` refuses the partial state and names the file, as Go.

The bootstrap file is written only with `--include-bootstrap`, exclusively, mode 0600, and synced. If this fails, the vault stays restored and the command exits 13, as Go. If the archive has no bootstrap entry, Go creates an empty file; keep this.

The summary is that of `printRestoreSummary`, including the hint for a legacy session key (`vault.uses_legacy_session_key`). It never prints content.

Folder records are part of the restored configuration, but their storage is not in the archive. `folder unlock` then says `folder storage path does not exist: ...` (confirmed).

### slap types

The structs live in `src/cli/commands.odin` and belong to cli-delivery. Field types and tags follow that design. Operands use `args:"pos=0"`; the node checks their number. `hidden` is a part of the `args` tag; slap rejects it as a tag of its own.

```odin
Folder_Add    :: struct { _: slap.Cmd `cmd:"add" usage:"Register an encrypted folder vault"`, name: string `args:"pos=0"` }
Folder_Unlock :: struct {
	_:    slap.Cmd `cmd:"unlock" usage:"Unlock and mount an encrypted folder vault"`,
	hold: bool `args:"hidden" usage:"accepted for compatibility; unlock already holds the mount in the foreground"`,
	name: string `args:"pos=0"`,
}
Folder_Lock   :: struct { _: slap.Cmd `cmd:"lock" usage:"Lock and unmount an encrypted folder vault"`, name: string `args:"pos=0"` }
Folder_Remove :: struct {
	_:            slap.Cmd `cmd:"remove" usage:"Remove an encrypted folder vault registration"`,
	keep_storage: bool `usage:"remove registration without deleting encrypted folder storage"`,
	yes:          bool `usage:"delete encrypted folder storage without prompting"`, // also -y
	name:         string `args:"pos=0"`,
}
Folder_Status :: struct { _: slap.Cmd `cmd:"status" usage:"Show encrypted folder vault status"`, name: string `args:"pos=0"` }
Folder_Path   :: struct { _: slap.Cmd `cmd:"path" usage:"Print a mounted folder vault path"`, name: string `args:"pos=0"` }
```

```odin
Backup :: struct {
	_:             slap.Cmd `cmd:"backup" usage:"Create a password-locked ZIP backup"`,
	current_stdin: bool   `usage:"read current password from stdin"`,
	current_fd:    int    `default:"-1" usage:"read current password from file descriptor"`,
	force_tty:     bool   `usage:"allow interactive prompts with redirected stdin"`,
	dest_path:     string `default:"." usage:"destination directory for backup archive"`,
	directory:     string `args:"pos=0"`,
}
Restore :: struct {
	_:                 slap.Cmd `cmd:"restore" usage:"Restore a vault from a password-locked ZIP backup"`,
	current_stdin:     bool `usage:"read backup password from stdin"`,
	current_fd:        int  `default:"-1" usage:"read backup password from file descriptor"`,
	force_tty:         bool `usage:"allow interactive prompts with redirected stdin"`,
	include_bootstrap: bool `usage:"also restore the archived bootstrap config to the --config path"`,
	archive:           string `args:"pos=0"`,
}
```

| Rule for the CLI layer | |
|---|---|
| Group `folder` | `Manage encrypted folder vaults`; without a subcommand it prints help, exit 0 |
| Operands | `add`, `unlock`, `lock`, `remove`, `path`: exactly 1. `status`, `backup`: at most 1. `restore`: exactly 1 |
| Preflight | `folder`: full. `backup`, `restore`: finalize only |
| `backup` with an operand and a changed `--dest-path` | Before the preflight, exit 1: `backup destination must be provided either as positional argument or --dest-path, not both` |
| `backup` destination | The operand if there is one, also an empty one; else `--dest-path` |
| Flag errors | The pflag text, exit 1 |

Any negative descriptor means "not given".

## Deviations from Go

| ID | Deviation | Reason |
|---|---|---|
| V1 | Mounts are compared by device and inode as well as by path | A different spelling of the project path hid a live mount. `remove` could delete its storage |
| V2 | At the end of a hold, a busy lifecycle lock is retried for 5 s | Go gave up at once and left the folder open |
| V3 | Output errors during a hold are ignored, also a broken pipe | Go died from `SIGPIPE` and left the folder open |
| V4 | After a failed mount the status is checked and a live mount is detached | A Ctrl-C also reaches `hdiutil`, which can fail after attaching |
| V5 | A destination inside the data directory is found by device and inode, before anything is created | A spelling in another case put the archive into the vault and spoiled all later backups. Through a link, Go also left an empty directory there. The check by text is dropped |
| V6 | Archives are refused if the ranges of two entries overlap, or a range reaches into the central directory | A small file could demand terabytes of memory |
| V7 | `backup` warns about files that `restore` will refuse. The archive and the exit code are unchanged | The user learned of it only when the vault was already lost |
| V8 | After a replaced but unsynced configuration, `add` keeps storage and `.gitignore` | Go deleted the storage of a folder that is registered |
| V9 | `files` in the manifest always has `/`; lists with `\` are accepted | Archives written on Windows could not be restored |
| V10 | `folder add` refuses a name that is not valid UTF-8, code 11 | JSON replaces the bytes, so the record would name another directory |
| V11 | The archive and the bootstrap file are synced and closed before success is reported | A backup must survive a power failure |
| V12 | `.gitignore` is appended to, never rewritten, truncated or removed. After a failure the appended bytes stay, and the error asks for manual cleanup. Go rewrites the file and restores or removes it. | A concurrent edit between validation and removal or truncation could otherwise be lost. |
| V13 | Different texts: rename onto a directory (`is a directory` instead of `file exists`), details after `parse hdiutil plist: `, a destination that exists but may not be searched (`Failed to create backup destination directory.` instead of `Failed to check backup archive path.`) | The Go texts would need extra code, and nothing depends on them. Prefixes and codes are equal |
| V14 | The whole `hdiutil` list must be well-formed. Go stops at the first match | Simpler, and only stricter |
| V15 | Required files are checked in a fixed order | Go's order is random |
| V16 | The parser for the plain text of `hdiutil info` is not ported | Only Go tests call it |
| V17 | Restore refuses an existing session token of any filesystem kind, and reports inspection errors before committing. | Restoring a vault with residual session state could reactivate it after reporting it as locked. |
| V18 | Backup refuses every entry larger than 64 MiB before publishing an archive. | Restore cannot read such entries. |
| V19 | Folder open holds the vault mutation lock before taking the lifecycle lock and through attachment. Mountpoint cleanup verifies the identity recorded at creation and uses directory-only removal. | Purge must exclude a new attachment, and a pathname can be replaced after a mount closes. The [storage design](design-odin-vault.md#storage) records the POSIX identity-check limit. |
| V20 | Backup fails with `backup source changed while it was read: PATH`, code 13, if a source is replaced after its check, or is longer or shorter than its size at the open. A link that takes its place is refused by the open. | Go stores whatever it reads, with the time of the file that was checked before. The archive could hold half of a file and still report success. The command can be repeated. |

Kept on purpose: the substring rule for exit codes; `unlock` does not load the record again after taking the lock; `remove` prompts while it holds both locks; the chance of 1 in 256 above; a linked data directory cannot be backed up; a failed bootstrap write after the commit leaves the restored vault in place; images attached by other programs are not detected.

## Verification

### Lean

`raven-ir` extracts `src/archive/kernel`. `proofs/ArchiveKernelProofs.lean` proves, for all inputs:

| Theorem | Statement |
|---|---|
| `fits_iff` | `fits` is true exactly if `0 <= start`, `0 <= length` and `start + length <= limit` over the integers. The subtraction never wraps |
| `intact_iff` | Data is accepted exactly if every entry passed both checks |
| `wrong_password_iff` | The password is blamed exactly if there are entries and none matched |

The proof was checked with Lean 4.36.0 and uses only the axioms `propext`, `Classical.choice` and `Quot.sound`; see the [draft](#lean-draft). Run `raven-ir` from the repository root; elsewhere it fails to find Python.

Mutants that must fail, all confirmed: `start + length <= limit` breaks `fits_iff`; `intact == 0` in the second test of `verdict` breaks `intact_iff`; `intact == 0` instead of `checked == 0` in the first test breaks `intact_iff` and `wrong_password_iff`.

The link from the kernel to the reader is the differential test, not a proof.

### Quint

`specs/folder_lifecycle.qnt` models one folder, two owners, other processes that hold the lifecycle lock, a purge that holds the mutation lock, a writer outside kinko that replaces the mountpoint, failures and crashes. Each action is one section under a lock. The file is the source; this document only explains it. A4 and A5 do not touch the state machine, so the model stays unchanged.

| Part of `safe` | Meaning |
|---|---|
| `record_has_storage` | The storage of a registered folder is never deleted |
| `no_live_delete` | Storage is never deleted under a live mount |
| `no_silent_leak` | A mount outlives its owner only after a crash, a failed detach or a lock that stayed busy until the deadline. The last two are reported |
| `freed_closes` | If the busy lock is released during the retry, the folder is closed |
| `directory_removed` | A mountpoint directory that an owner created does not exist any more after its clean end, or after its failed mount |
| `no_mount_during_purge` | Nothing is mounted while a purge holds the mutation lock (V19) |
| `replacement_preserved` | A directory that replaced the mountpoint survives the cleanup (V19) |

| Mutation switch set to false | Defect | Breaks |
|---|---|---|
| `RETRY_AT_EXIT` | Go's behaviour in V2 | `freed_closes` |
| `CHECK_BEFORE_REMOVE` | `remove` ignores a live mount | `no_live_delete` |
| `SAVE_BEFORE_DELETE` | `remove` deletes storage before it saves the configuration | `record_has_storage` |
| `KEEP_WHEN_REPLACED` | Go's behaviour in V8 | `record_has_storage` |
| `CLEAN_AT_EXIT` | `close_folder` leaves the directory that `open_folder` created | `directory_removed` |
| `CLEAN_FAILED_MOUNT` | `open_folder` leaves the directory after a failed mount | `directory_removed` |
| `LOCK_BEFORE_ATTACH` | `open_folder` does not take the mutation lock | `no_mount_during_purge` |
| `MATCH_DIRECTORY_IDENTITY` | The cleanup removes whatever is at the path | `replacement_preserved` |

`directory_removed` talks about the directory itself. The history variable `dir_owner` names the owner whose latest `unlock` created the directory that exists now. It is separate from `made`, which is what the program remembers, so forgetting to remove the directory cannot also remove the evidence. It is reset when the directory disappears or is replaced, and when the same owner unlocks again and finds the directory already there, for example after a crash. That directory then belongs to the user, as in Go, and stays.

**Checks.** `tests/checks/folder.json` registers the model; run it with `python -B scripts/package_checks.py run folder --only quint`. `safe` must hold and is checked exhaustively with Veil. The five witnesses (`never_second_owner`, `never_foreign_close`, `never_orphan_storage`, `never_leak`, `never_kept_directory`) and the eight mutants must be violated; the Rust simulator looks for them first, and Veil decides if it finds none. I120 records that these verdicts agree with an earlier TLC run. The TLC figures of the first draft of this model are history and no longer apply.

Not modelled: signals and output (tests), the image itself, and more than one folder. Folders share only the configuration, which the mutation lock protects.

**Replay.** `replay/folder_lifecycle` runs traces against the real handlers, with files in a temporary directory and an in-memory backend. Each owner has its own `System` and process ID.

| Action | Adapter |
|---|---|
| `add`, `lock_folder`, `remove` | The handler. `keep` is `--keep-storage`, `ok` is `--yes` |
| `unlock(p)`, `leave(p)` | `open_folder`, `close_folder` |
| `save_fails`, `unsynced` | `System.fault` fails `.Rename` or the following `.Sync_Dir` for `config.v1.bin` |
| `mount_fails`, `unmount_fails` | A flag of the backend |
| `crash_*` | `fault` fails every operation from that point on, and `process_state` reports the process as `Gone`. Its lock file stays and is taken over by the next action |
| `other` | A lock file of another live process is created or removed |
| `lock_freed` | The `pause` hook removes that lock file |
| `detach` | The backend forgets the mount |

`dir_owner` has no counterpart in the program and is not compared. `purge_lock` holds or frees the real mutation lock, and `replace_dir` renames the mountpoint away and creates another directory. After each action compare the record, the storage directory, the mount, the holding owners, the mountpoint directory and the exit code. The check file fixes 1,000 traces of 25 steps with seed 42, the kept regression trace and eight code mutants, among them one without the mutation lock in `open_folder` and one that cleans with `remove_file`. Coverage is required over the union of all shards. Keep a minimized failing trace under `tests/regression`.

### Commit of a restore

There is no model for this. The state is small enough to test every case on the real code: count the file operations of a successful `commit_restored`, then run it once per operation with that operation failing, and once more with that operation and all later ones failing, which is a crash. After each run:

- if the marker exists, all three data files are complete;
- after a reported failure without a crash, nothing of this attempt remains;
- a file that existed before has the same content, inode and mode.

`Sync_Dir` needs its own check. A file system in use shows a rename at once, also without a sync, so none of the three conditions notices a missing one: with every directory sync of `commit_file` removed, the present sweep still passes (tried). `Fault_Sweep` therefore gets three more fields, filled by `sweep_hook`, which runs before each operation:

| Field | Value |
|---|---|
| `last_data_rename` | Step number of the last `Rename` whose target is not the marker. Each one resets `data_sync` to 0 |
| `data_sync` | First `Sync_Dir` after `last_data_rename` and before `marker_rename` |
| `marker_sync` | First `Sync_Dir` after `marker_rename` |

`marker_rename` exists already. `restore_commit_fault_sweep` checks, in addition to the rules above:

| Run | Check | Diagnostic |
|---|---|---|
| Without a fault | `0 < last_data_rename < data_sync < marker_rename` | `the data files must be synced before the marker is renamed` |
| Without a fault | `marker_rename < marker_sync` | `the marker must be synced` |
| Fault at step `i < marker_rename` of the run without a fault, both as a single failure and as a crash | This run never reaches the rename of the marker | `a failure before the marker must stop the commit` |

The last rule makes the order real: the sync must have succeeded, not only have been called. These checks hold for the present code with four syncs and for the [variant with two](#directory-syncs-of-a-restore), so they are added in any case.

Mutants for this test, in `test_commit_mutants.py`: commit the marker first; remove the marker last in the rollback; new, leave out the directory syncs (in `replace_step`, `.Replaced_Unsynced, .Open_Dir` becomes `.Replaced, .Done`), which must fail with the first new diagnostic. An entry of `MUTANTS` gets the source file as a third value, because the new one is in `src/storage/replace.odin`.

### Known answers

DEK bytes 0 to 31, profile `default`, path `/tmp/proj`, name `a<b*é` (composed form). Go and Odin gave the same values.

| Value | Expected |
|---|---|
| Folder ID | `f2577579b89c3f33a3af1b17016958954fab3740ef3e685b1bf5ff3ea97e0348` |
| Secret | `o+zgLu9dd/NClZ9HaywLXuyCR7rPl5Kui++5gW+fGVE` |
| ZipCrypto, password `päss`, text `hello world` | `175130e9ec40b25b62ec7a` |

| DOS time, from Go | Time | Date |
|---|---|---|
| 1970-01-02T03:04:05Z | `1882` | `0022` |
| 2026-12-27T06:14:07Z | `31c3` | `5d9b` |
| 2107-12-31T23:59:59Z | `bf7d` | `ff9f` |
| 2150-02-03T04:05:06Z | `20a3` | `fe43` |

Go's zero time and Unix time 0 both give `0000` and `0021`.

## Tests

### Parity suites

One Odin test per Go test, with the same name, in `tests/parity/folder` (T17 to T21) and `tests/parity/archive` (T03, T32 to T36). T03:353, T21:772, T21:942 and T35:12 go through `cli.run` and are written by the `cli` package.

| Suite | File | Tests | Attention |
|---|---|---:|---|
| T03 | `backup_test.odin` | 14 | T03:353 tests flags: run it through `cli.run` with the public texts. The Go parser it calls is not reachable |
| T17 | `folder_backend_darwin_test.odin` | 18 | The plist tests run on every platform. T17:225, 277, 284 and 291 test the parser that is not ported (V16): keep their names and paths, but give them to `listed_mount` as a plist. T17:361 and 377 check `same_mount` |
| T18 | `folder_backend_linux_test.odin` | 1 | Runs on every platform against the unsupported backend, and on Linux checks `os_deps` |
| T19 | `folder_lifecycle_test.odin` | 12 | T19:398 and 434 raise real signals in the program `tests/folder_owner`, because the test runner has several threads and its own handlers |
| T20 | `folder_storage_test.odin` | 4 | |
| T21 | `folder_test.odin` | 28 | A failing save is `System.fault` on `config.v1.bin`. T21:942 goes through `cli.run`. So does T21:772, because `--hold` is parsed and dropped by the command line and no handler sees it. T21:558 calls `folder.run_command("/bin/sh", {"-c", "cat >&2; exit 1"}, "supersecret\n", ...)` on macOS and Linux |
| T32 | `restore_e2e_test.odin` | 8 | T32:59 and T32:136 unlock a session in Go to show that the password opens the vault. Here they use `vault.unwrap_dek` and `load_vault`, because `archive` does not depend on `session`. The scenarios unlock the restored vault for real |
| T33 | `restore_manifest_test.odin` | 9 | |
| T34 | `restore_staging_security_test.odin` | 3 | |
| T35 | `restore_test.odin` | 9 | T35:12 as T03:353. T35:414 calls `vault.parse_meta` with the restore label |
| T36 | `restore_zip_test.odin` | 12 | |

The fake backend is in `tests/fixture/folders`:

```odin
Fake_Folders :: struct {
	mounted: map[string]bool, ensures, mounts, unmounts, statuses: int, mutex: sync.Mutex,
	fail: bit_set[enum { Ensure, Mount, Mount_After_Attach, Unmount, Status }],
	hook: proc(ctx: rawptr, op: string), hook_ctx: rawptr, // may block, for T19:167 and T19:266
}
Exit_Script :: struct { release: sync.Sema, armed: bool }
fake_backend    :: proc(f: ^Fake_Folders) -> folder.Backend
scripted_exit   :: proc(s: ^Exit_Script) -> folder.Owner_Exit // waits until the test releases it
```

### Additional tests

- **Every deviation** has a test. V1 and V5 need a case-insensitive file system. On others, use a second path through a link, and report the case test as not run.
- **Hold:** the lock is freed during the retry, and never freed (12 after 50 pauses, with a fake clock). A real child process with a closed standard output, with `SIGHUP` ignored at the start, and with each of the three signals before, during and after the mount.
- **Record errors (A5):** `tests/vectors/folder/decode-errors.tsv` has one JSON document and Go's full text per line, without the prefix. It was written by Go 1.27.3 and works without the live oracle. It has at least: the 16 [element documents](#element-documents); `[]`, `{"folders":{}}` and `{"FOLDERS":{}}`; a wrong element at index 2 and at index 12; the keys `folderſ` and `"\u0066olders"`; every field with a wrong type, once as `NAME`; a type error before and after an invalid time; one time per rule under [Decoding errors](#decoding-errors) and every zone of its example table, with `"`, `\`, a control byte, `é` and an invalid UTF-8 byte in the value. The test requires `err.text == "decode folder config: " + text`; the substring checks of `record_decoder_go_type_errors` go. The rows with `null` and without an error compare the stored text. A failing allocation at every position is covered for a type error and a time error.
- **Record errors through the command line:** scenario 5 below.
- **Sized read (A4):** `tests/parity/archive/sized_read_test.odin` works on real files with a chunk of 1 MiB. The `Read` step runs before every chunk, so its hook can change the file at an exact point. Sizes 0, 1, 2 MiB and 2 MiB + 5; growth before the second chunk, before the last probe and of an empty file; truncation during the read; an error at the first, a middle and the last call. Each case checks the bytes, the number of reads and, with `fixture.wiping_allocator`, that nothing is left and nothing was released unwiped. Further: a link and a FIFO at the path, neither of which may block; an allocation failure.
- **Source changes (V20):** through `collect` and `backup`, for a vault file and the bootstrap file. The hook of `Open` replaces the file by a file, a link and a FIFO; the hook of `Read` appends and truncates; `Stat`, `Read` and `Close` fail. Each case gives the documented text and code 13, no archive, no destination directory, and an empty `Host.backing`. `backup_enforces_restore_entry_size_limit` stays and covers the limit and the limit plus one.
- **Memory of a backup (A4):** `collect` with a vault file of 8 MiB and a `mem.Tracking_Allocator`. The peak may exceed the sum of all entry sizes by at most 64 KiB. This is exact and does not depend on the load of the machine. The old code exceeded it by 41.6 MB, the new one by 2.6 KB.
- **Mutants of the read:** `tests/parity/archive/test_read_mutants.py`, in the form of `test_commit_mutants.py`: accept a short read; skip the probe for growth; do not wipe after a failure; do not compare device and inode; open without `NOFOLLOW`. Each must fail in the named test with the expected diagnostic.
- **Records:** names with `<`, U+2028 and non-ASCII letters; repeated, unknown and `null` members; every row of the time table; a file from the oracle.
- **.gitignore:** every pattern character; CRLF; a missing and an empty file, which get no blank first line; missing final line feed; read-only file with and without the entry; an append by another program before the open, and between the read and the write, without a final line feed; a write that fails after 0 and after 3 bytes (`RLIMIT_FSIZE` in a child process) for a new and an existing file; undo after a foreign append and a replaced file; no `Truncate` and no `Remove` step during any undo.
- **Destination:** every row of the table in [Writing a backup](#writing-a-backup-c51); a destination below a directory of mode 0111, which may be searched but not read; a path near the length limit; a dangling link. No case may leave a new directory in the data directory.
- **Child process:** output over the limit and a caught signal during `poll`, after which no child is left; a child that closes its input at once; the backend error texts.
- **XML:** the list of `hdiutil` with its DOCTYPE; `&nbsp;` and `&foo;` are errors; every malformed input frees all memory.
- **Lookup:** a stored path that is not clean, and records out of order.
- **Reader:** the generator with 60,000 mutated archives against the oracle's result; every truncation of one archive; a run in which every allocation fails in turn.
- **Overlap (V6):** two small entries, one inside the other. Take 12 random bytes and the complete inner entry as the ciphertext of the outer one, decrypt it, and store the CRC of the result. Repeat until the check byte fits, about 256 times. The oracle gets past its ZIP reader and says `unexpected archive entry name: ...`; Odin says `archive entries overlap`. Also two central entries with the same offset, and a payload that ends inside the central directory.
- **Writer:** `unzip -t` accepts an archive; the central and local fields agree; every write, sync and close failing leaves no file.
- **Sweep** for the commit, as above.
- **Memory:** all suites with address sanitizer and `ODIN_TEST_FAIL_ON_BAD_MEMORY`, by `mise run verify:safety`.
- **macOS image test** `tests/hdiutil`: register, unlock, write a file, status through both spellings, lock, unlock again and read it, busy detach, remove. It uses a temporary data directory, the in-memory secret store and a fixed DEK. A `finally` step detaches every image below the temporary root, checks `hdiutil info`, and only then deletes. It runs alone and takes about 10 s. A second case mounts an image that the oracle created and the reverse.

- **Benchmark driver (A4):** new file `tests/test_bench.py`, with scripted programs in place of kinko and with made-up blocks. The existing benchmark tests in `tests/test_differential.py` stay; only the two expected texts for `go_ns` in `test_in_process_labels_baseline_and_quick` change, see [Report and samples](#report-and-samples). It needs no `machine`, because it checks no real time. A test that calls `bench.main` sets or removes `KINKO_CI_ORACLE_MODE` with `mock.patch.dict` and captures the output. The hosted run and the rehearsal set `vectors`, and there `--reference-only` skips Go cases and prints omission lines. The file passes in both modes with the same number of tests.
  - *Order:* members rotate, programs alternate, the reset happens before every command, warm-up blocks are not counted, and nothing overlaps.
  - *Pairing of control and workload,* in `costs`: a disturbance added to all samples of one block cancels, so all costs are equal. A mutant of `costs` that takes the control of the next block gives unequal costs and so fails. Swapping the controls of two blocks changes exactly these two costs.
  - *Pairing of Go and Odin,* in `judge`: 20 blocks with `d[i] = 5 * (7 * i % 20)`, `base[i] = 100 + d[i]`, `odin[i] = 115 + d[i]` and limit 1.2. Nothing was subtracted, so the disturbance is still in both lists. The verdict is `within`, because each resample has `median(odin) - median(base) = 15`. The mutant replaces `resample` by one that draws the block numbers of `base` and `odin` separately; its interval contains 0, it says `inconclusive` and so fails.
  - *Labels of a program:* `minus` lowers only `of`; with `to` smaller than `minus` the base stays positive. A `minus` larger than `of` is `inconclusive`, never `within`. The samples have `cpu_ns` `null` and the report has no CPU ratio. `no_limit` gives the verdict `none` and no excess.
  - *Missing control:* `minus` or `of` without a member, a block without the control, and a control with exit 0, with another `stderr` or below `min_peak` are errors without a verdict.
  - *Unstable base:* Go costs around zero give `inconclusive` and an `unbounded` or `undefined` ratio, never a crash or `within`, also if Odin's costs are more negative.
  - *Known slowdown:* costs of 0.8, 1.5 and 2 times Go with little noise give `within`, `above`, `above`; exactly 1.2 with noise gives `inconclusive`; 9 blocks give `inconclusive`. A mutant that judges by the point estimate must fail at 1.2.
  - *Peak:* one sample above the limit fails, although the medians are equal.
  - *Format:* each wrong form of every new field; `move` with no match, two matches and an existing target; a setup `program` that is not registered.
  - *Options:* `--only` keeps the needed control; samples have the order of execution; an existing samples file is refused; the exit codes of `--require-limits`.
  - *Samples file:* one file with a group, a plain case with `lines`, a `go_ns` case, a `labels` case with `compare` and the startup case, so with several programs. `--from` prints the same report as the run. The keys at every level equal the lists under [Samples file](#samples-file). Each path, argument, environment value and secret of the cases has a unique marker, and none occurs in the file. `--from` refuses an unknown or missing key at every level, a wrong type, an unknown and an unused program, and a block with a missing or repeated sample. A command that fails in the third block leaves two blocks and `"complete": false`; then `--from` gives no verdict and exits 1.
  - *Historical:* a `go_ns` case never has a verdict and says that its value is historical.

#### Element documents

The 16 documents that the audit compared (I134) are `{"KEY":[ELEMENT]}` for both values of `KEY`, `folders` and `FOLDERS`, with each of these elements:

| `ELEMENT` | Text after `decode folder config: json: cannot unmarshal ` |
|---|---|
| `true` | `bool into folderConfigPayload.KEY.0 of type kinko.FolderRecord` |
| `1` | `number into folderConfigPayload.KEY.0 of type kinko.FolderRecord` |
| `"word"` | `string into folderConfigPayload.KEY.0 of type kinko.FolderRecord` |
| `[]` | `array into folderConfigPayload.KEY.0 of type kinko.FolderRecord` |
| `{"NAME":5}` | `number into Go struct field folderConfigPayload.KEY.0.NAME of type string` |
| `{"path":{}}` | `object into Go struct field folderConfigPayload.KEY.0.path of type string` |
| `{"created_at":5}` | `number into Go struct field folderConfigPayload.KEY.0.created_at of type time.Time` |
| `null` | no error; one zero record |

### Regression evidence

The documentation check of cli-delivery (D10) compares the statements of this document with these tests. Names are tests of `tests/parity/folder` unless a path is given.

| Statement | Regression |
|---|---|
| V12: the undo neither truncates nor removes | `gitignore_undo_avoids_destructive_operations_after_inspection`, `gitignore_preserves_zero_and_partial_writes_without_destructive_rollback` |
| V12: foreign bytes and a replaced file survive | `gitignore_undo_keeps_foreign_appends_and_replacements`, `gitignore_reads_after_open_and_retries_racing_append` |
| V12: a failed save reports manual cleanup | `TestFolderAddRestoresGitignoreWhenConfigSaveFails`, `TestFolderAddRemovesNewGitignoreWhenConfigSaveFails`. The names are Go's; the assertions are those of V12 |
| V19: no attachment during a purge | `explosion_blocks_attachment_after_its_final_guard`, `purge_refuses_attachment_completed_during_confirmation` |
| V19: no lock is held during the wait | `owner_wait_has_released_both_attachment_locks` |
| V19: file, link and directory at the mountpoint survive, after detach, at the removal and during a failed attach | `mountpoint_cleanup_preserves_replacements` |
| V19: content in the mountpoint survives | `held_mountpoint_with_new_contents_survives_cleanup` |
| V19: an existing mountpoint survives a failed attach | `failed_attachment_preserves_preexisting_mountpoint`, `owner_preserves_mountpoint_created_by_another_process` |
| V4: a failed attach that mounted is detached | `failed_mount_that_attached_gets_detached` |
| V2: a busy lock at the end | `owner_timeout_keeps_mount_and_reports_contention` |
| A failed detach at the end keeps mount and mountpoint, code 13 | `leave(p, unmount_fails)` in the replay. New: `close_after_failed_detach_keeps_mountpoint`, which closes again after the failure is lifted and then finds the directory gone |
| The mountpoint is left alone if its identity cannot be read | New: `mountpoint_without_identity_is_kept`, with a fault at the `Lstat` after `Make_Dir` |

Rows of the [parity matrix](../../impl-plans/completed/odin-migration-parity.md) of this area:

| Row | Evidence on Darwin arm64 | Remains open |
|---|---|---|
| C49, F15, G27 | `decode-errors.tsv`, scenario 5, `records_test.odin`, `archived_folder_record_survives_without_image_storage` | nothing |
| F18, G23 | T17, T19, T20, `tests/hdiutil/check.py` with images of both programs, which are always detached; model and replay | None under D02 |
| F23 | `restore_commit_fault_sweep`, `test_commit_mutants.py`, T34 | None under D03 |
| G24, G26, T18, T18:11 | `TestLinuxFolderBackendUnavailable` with the generic backend, `odin check` for both Linux targets | None under D03 |
| X05 | The table above; V1 in `tests/hdiutil` through a case alias or a link; V3 `foreground_exit_signals_and_closed_stdout`; V8 `retains_storage_after_config_replaced_but_unsynced`; V10 `folder_add_refuses_invalid_utf8`; V14 `whole_plist_and_entity_validation` | nothing |
| X09 | V5 `backup_rejects_destination_under_case_alias`, `backup_destination_file_rules`; V6 `overlap_is_refused_before_decryption`; V7 scenario 2; V9 `manifest_windows_backslashes_and_type_errors`; V11 `backup_writer_fault_sweep`; V17 `restore_rejects_residual_session_token` and its neighbours; V18 `backup_enforces_restore_entry_size_limit`; V20 the new tests, all in `tests/parity/archive` | None under D03 |
| X19 | Memory: I146, I170. Time: the [acceptance run](#acceptance-of-a4) of the third iteration | The acceptance run |

An open native run is recorded once under D02 or D03. It is not a reason to skip or weaken a local check.

### Differential scenarios

Files in `tests/scenarios/archive` (1 to 3) and `tests/scenarios/folder` (4 and 5), run in all four role combinations:

1. `backup` by a, `restore --include-bootstrap` by b into another directory, `unlock`, `show --all-scopes --reveal`, `folder status` by both.
2. `backup` of a vault with a stray file, `restore` refused. The warning of V7 is stated in `differs`, see [documented deviations](design-odin-cli-delivery.md#documented-deviations). It is not masked.
3. Wrong password, existing vault, existing bootstrap file, missing archive, both password modes.
4. Folder records without mounting: `add` by a (macOS), `status`, duplicate `add`, `remove --keep-storage`, `add` over kept storage by b, `remove --yes` by a.
5. `malformed-records.json` (A5), on macOS and Linux: for each of the 16 [element documents](#element-documents), `[]`, `{"folders":{}}`, a wrong element at index 2 and the two invalid times `2024-02-29T01:02:03+25:61` and `2024-02-29T01:02:03Zextra` in `created_at`, a runs `config set folders.v1 DOCUMENT` and b runs `folder status`. The exit code is 13, or 0 for the two documents with a `null` element. The runner compares both streams and the code with Go. There is no `differs` entry. A draft with 45 steps passed in all four role combinations with the prototype and failed at step 4 with the old decoder. It creates no image.

The archive differs in its name, the random header bytes, the times and all ciphertext. The steps name it with `save` and `archives`. The runner then decrypts it and compares names, order, header fields, sizes and content with the times masked, see [backup archives](design-odin-cli-delivery.md#backup-archives). The random folder ID is a saved value too: `{"path": "data/folders/*"}`.

For the unmounted folder scenarios, a successful `folder add` can create fresh encrypted bands and a token. The runner compares their paths, modes and lengths across runs and checks that their bytes stay unchanged within each run while the files exist. It checks the token header, compares the other sparse-bundle files byte for byte, and compares the tree when storage is retained or omitted. The mounted image tests verify the encrypted data in both directions by writing and reading fixture contents through the other implementation.

Scenarios with an unlocked session use the keychain and follow the cleanup rules of the [CLI design](design-odin-cli-delivery.md#tests).

## Benchmarks

### What was wrong with the old measurement

Up to iteration 2 every case ran once per program and round with the normal key derivation (Argon2id, 64 MiB, 3 passes, 0.1 to 0.6 s on a busy host). `vault-one-kdf`, itself a complete small backup, was measured in separate rounds and subtracted as "the derivation". So the small backup was compared with itself, the control was not paired with the case, and the noise of two derivations hid an archive cost of 2 to 10 ms. The large restore ended at 1.212 times Go with an interval from 0.856 to 1.568 (I177), which proves nothing.

Three changes fix this:

1. **A control that does one derivation and no archive work:** `backup --current-stdin` with a wrong password. It starts, takes the mutation lock, reads the metadata, derives one key, fails to unwrap and exits 10 before `collect`.
2. **Blocks.** One block runs the control and all four workloads with both programs. Costs are differences within a block, and the statistics resample whole blocks.
3. **A second fixture with the cheapest derivation** (1 pass, 8 KiB, 1 lane), which both programs accept on reading. It removes the derivation instead of subtracting it. A real vault never gets these values: `init` and `password change` keep their minimum.

### Fixture

`tests/bench/archive/main.odin` (`bench_archive`) gets a second mode. The runner puts `--kinko-dir DIR --config FILE` before the arguments, so the program reads its directory from there and never has a default:

| Arguments after the two options | Result |
|---|---|
| none | The ZipCrypto microbenchmark, unchanged |
| `fixture COUNT SIZE PASSES MEMORY_KIB` | Always one lane. Reads one password line from stdin, then `storage.ensure_layout`, `vault.init_vault` with these parameters, `load_meta`, `unwrap_dek`, COUNT times `put_secret` (`ARCHIVE_KEY_<i>`, SIZE bytes of `0123456789abcdef`, profile `default`, path `/fixture`), `save_vault` |

Anything else, an existing `vault/meta.v1.json`, or a SIZE that is not a multiple of 16 exits 2. Wipe the DEK and the password as in `src/archive`. `init_vault` already takes the parameters; no file in `src` changes. The vault is locked and has no session, so the cases need no keychain, no `import` and no `unlock`. 2,000 values of 8 KiB give a `vault.v1.bin` of 21,902,689 bytes, the empty vault has 137.

### Case format

`scripts/bench.py` gets a third kind of case beside `run` and `program`: a **group**. An unknown field stays an error.

```json
{"name": "archive-minimal-kdf", "secrets": ["archive-benchmark-fixture"],
 "env": {"KINKO_KEYCHAIN_PREFLIGHT": "off"}, "peak_limit": 1.0,
 "setup": [
  {"program": "bench_archive", "at": "large", "args": ["fixture", "2000", "8192", "1", "8"],
   "stdin": "archive-benchmark-fixture\n", "exit": 0},
  {"at": "large", "args": ["backup", "--current-stdin", "{root}/made/large"],
   "stdin": "archive-benchmark-fixture\n", "exit": 0},
  {"move": {"made/large/kinko-backup-*.zip": "archives/large.zip"}}],
 "reset": ["backups", "at/copy"],
 "members": {
  "control": {"at": "small", "args": ["backup", "--current-stdin", "{root}/backups"],
              "stdin": "wrong-password-fixture\n", "exit": 10, "stderr": "current password is invalid\n"},
  "restore-large": {"at": "copy", "args": ["restore", "--current-stdin", "{root}/archives/large.zip"],
                    "stdin": "archive-benchmark-fixture\n", "exit": 0}},
 "compare": [{"name": "restore-large", "of": "restore-large", "limit": 1.2}]}
```

| Field | Rule |
|---|---|
| `members` | At least one name with a command step. `differs`, `save`, `masks` and `archives` are not allowed. `stderr` is an optional text that the whole stream must equal; without it only the exit code counts |
| `min_peak` in a member | Every sample of both programs needs at least this peak memory. The normal control has 67108864: a run that skipped the derivation cannot reach it |
| `compare` | A nonempty list with distinct names, see below. Also allowed in a `program` case with `labels`, not in one with `go_ns` |
| `peak_limit` | Optional, also for a plain `run` case, never for `program`. The highest peak of Odin divided by that of Go, for each member, may not be larger |
| `limit` | In a plain `run` case: as a comparison of that command without control |
| Setup step `program` | A step whose binary is a registered program instead of kinko. Setup only |
| Setup step `move` | Each pattern below the root must match exactly one file, the target must not exist. `save` cannot replace it: two archives of the same second have the same name, and `save` refuses equal values |

Names of cases, members, labels and comparisons match `[A-Za-z0-9][A-Za-z0-9._-]*`, as all present ones do. So `CASE/COMPARISON` is unambiguous and no name is a path.

A comparison has these fields:

| Field | Meaning |
|---|---|
| `name`, `of` | Name in the report and in `--only`; the member that is judged |
| `minus` | Optional member, other than `of` and `to`, subtracted from `of` within the same block. In a group it is subtracted from `of` of both programs. In a `program` case it is subtracted **only from `of`, never from `to`** |
| `limit` | Largest ratio to Go. Alternatively `no_limit` with a nonempty reason; exactly one of the two |
| `advisory` | Optional, with `limit`: only `above` fails, `inconclusive` does not |
| `bytes` | Optional size difference. The report adds the cost per MiB |
| `to` | Only and always in a `program` case, where the labels are the members and one run of the program is one block. The cost is compared with this label instead of with Go |
| `allowance_ns` | Optional, needs `limit` and `allowance_reason`. A fixed amount added to the right side |

The two sides of a comparison in block `i` are:

| Case | `base[i]` | `odin[i]` |
|---|---|---|
| Group | Go: `of - minus` | Odin: `of - minus` |
| Plain `run` with `limit` | Go: the command | Odin: the command |
| `program` | label `to`, unchanged | label `of - minus` |

`to` and `allowance_ns` are for the one-shot measurements of [sync-run](design-odin-sync-run.md) (X25). There `push-commit-N` contains the durable lock, but `load-plan-N` never takes it (`load_and_plan` in `tests/bench/sync-run/main.odin`). Subtracting the lock from both would lower the base by time that it does not contain, possibly below zero. For every size sync-run can write two comparisons with `"of": "push-commit-N", "to": "load-plan-N"`: one without `minus`, which keeps the original ratio of I171, and one with `"minus"` and its label for the lock. A program whose base needs a reduction prints a label that is already reduced; there is no field for it.

Plain `run` and `program` cases without the new fields behave as before.

### Measuring

- Each program has its own root and makes its own fixture. `reset` is restored before every command, outside the measured time.
- Block `i` starts with member `i` modulo the number of members and goes round. For each member the two programs run directly after each other; Go is first in even blocks, Odin in odd ones. Plain cases keep Go first, because documented deviations need its snapshot.
- The warm-up is whole blocks. Nothing runs at the same time: parallel samples would disturb each other. If any command fails, the group fails and has no verdict. A sample is never dropped as an outlier.
- Each case reports the load average before and after.

```python
class Sample(NamedTuple): ns: int; cpu_ns: int | None; peak: int | None
Block = dict[tuple[str, str], Sample]                 # (member, "Go" or "Odin")

def run_group(case, programs, *, warmup, count, reference_only=False) -> Iterator[Block]  # measured blocks only
def costs(blocks, program, of, minus=None) -> list[int]  # one per block; a missing sample is Invalid
def resample(rng, base, odin) -> tuple[list, list]       # one draw of block numbers, used for both lists
def judge(base, odin, limit: float | None, *, seed: str, allowance_ns=0, positive=False) -> Verdict

@dataclass(frozen=True)
class Verdict:
    base_ns: float; odin_ns: float          # medians of the costs
    nonpositive: tuple[int, int]            # blocks with a cost <= 0
    unstable: float                         # share of resamples that rule 2 below counts
    ratio: float | None; ratio_low: float | None; ratio_high: float | None
    excess_ns: float | None; excess_low: float | None; excess_high: float | None  # None without a limit
    verdict: str                            # within, above, inconclusive, or none without a limit
```

- `run_group` yields each block when it is complete, so the blocks before a failure are kept for the samples file.
- Plain `run`, `program` and startup cases still go through `benchmark` and `Samples`, which additionally keeps the CPU time and the peak of each run. One function turns them into blocks: a plain case has its own name as the only member; one run of a `program` gives one sample per label, all with `"Odin"`.
- **`cpu_ns` is `None` for every label of a `program` and for the startup case.** `wait4` knows only the CPU time of the whole process, with the fixture and all sizes, so it belongs to no label. `peak` of a label is that of the whole process, as in the report today. It is `None` only for the startup case.
- For a `program` comparison call `judge(costs(blocks, "Odin", to), costs(blocks, "Odin", of, minus), limit, positive=True, ...)`.

### Statistics

For a comparison, `g[i]` and `o[i]` are `base[i]` and `odin[i]` of the table under [Case format](#case-format). Without `limit` (`no_limit`), `judge` gets `None`: the ratio and its interval are calculated as usual, the three excess values are `None`, and the verdict is `none`.

1. The estimate is `ratio = median(o) / median(g)` and `excess = median(o) - limit * median(g) - allowance`.
2. Draw 10,000 resamples of `n` block numbers with replacement. A drawn block brings its samples of all members and both programs. `random.Random(seed)` with the text `CASE/COMPARISON/42` makes the result repeatable and independent of the order of cases.
3. Each interval goes from the 250th to the 9,750th of the sorted 10,000 values (95 %). For the ratio a resample with `median(g) <= 0` counts as infinite. An infinite bound is printed as `unbounded`; if the observed `median(g)` over all blocks of the run is at most 0, the estimated ratio is `undefined` and is not calculated.
4. The verdict uses the excess, not the ratio, because it needs no division:

| First rule that applies | Verdict |
|---|---|
| Fewer than 10 blocks, or `--quick` | `inconclusive` |
| More than 2.5 % of the resamples have `median(g) <= 0`, or with `positive` also `median(o) <= 0` | `inconclusive`; the report adds `unstable` |
| upper bound of the excess at most 0 | `within` |
| lower bound of the excess above 0 | `above` |
| otherwise | `inconclusive` |

The second rule can only apply with `minus`, because every raw sample is at least 1 ns. `positive` is set for `program` cases: there `minus` is a part of `of`, so a control that is larger than the whole shows a wrong control. Without this rule it would pass as `within`.

CPU time (user and system) gets the same ratio and interval, but no verdict. A comparison without `cpu_ns` has no CPU ratio, and its line is left out. It barely depends on foreign load and shows whether a wide interval comes from the code or from waiting for the disk.

The rule was tried on real blocks, resampled and scaled to a known ratio, 100 trials for each of four comparisons:

| True ratio, limit 1.2 | 20 blocks | 60 blocks |
|---|---|---|
| 0.8 | `within` 35 to 100, never `above` | `within` 88 to 100, never `above` |
| 1.2 | `within` 0 to 2, `above` 2 to 4 | `within` 0 to 4, `above` 1 to 4 |
| 1.5 | `above` 28 to 79, never `within` | `above` 71 to 99, never `within` |
| 2.0 | `above` 84 to 100, never `within` | `above` 99 to 100, never `within` |

So a wrong pass is rare, and a real slowdown of moderate size can need the repetition with 60 blocks.

### Report and samples

| Option | Effect |
|---|---|
| `--only NAME...` | Only these cases or comparisons (`CASE/COMPARISON`). A group then runs just the members they need. An unknown name is an error |
| `--runs N` | Measured rounds of the selected cases, instead of `runs` |
| `--samples FILE` | Writes all samples, also of a run that failed later. The file must not exist, mode 0600 |
| `--from FILE` | Prints the report of such a file again and measures nothing. Only `--require-limits` may be combined with it |
| `--require-limits` | Exit 1 if a verdict is `above`, a peak limit is broken, or a verdict without `advisory` is `inconclusive`. Refused together with `--quick` and `--reference-only`. Without the option only errors change the exit code, as today |

For each member the report prints median, 5th and 95th percentile, minimum and peak of both programs. For each comparison it prints both costs in ms, the ratio with interval, the CPU ratio with interval, the excess with interval, the number of nonpositive blocks, the share of unstable resamples and the verdict. Without a limit it prints the reason in place of the excess.

**Historical values.** `go_ns` stays for programs without a live reference. Its lines are now `Go LABEL: recorded N ns, historical Go value, not measured in this run`, and the ratio `1.500x Go` carries no `(slower)`. A plain case with a live reference keeps `(slower)`. No verdict may use `go_ns`. This changes one existing test, `test_in_process_labels_baseline_and_quick` in `tests/test_differential.py`: it demands `1.500x Go (slower)` today. It then demands a line with `1.500x Go` and no line with `(slower)`, and keeps `recorded 38 ns` with the new words after it.

`--reference-only` runs only Go and prints members without comparisons. In vector mode a group counts members times rounds as omitted.

#### Samples file

The file is written from this list and from nothing else. A field of a case that is not listed here, such as `files`, `links`, `setup`, `reset`, `env`, `secrets`, `run` or the steps of the members, never reaches it, and neither does a field that a later version of the case format adds.

```json
{"version": 1, "quick": false, "reference_only": false,
 "programs": {"Go": {"sha256": "...", "bytes": 1}, "kinko": {"sha256": "...", "bytes": 1},
              "bench_archive": {"sha256": "...", "bytes": 1}},
 "cases": [
  {"name": "archive-minimal-kdf", "kind": "group", "complete": true, "warmup": 1, "runs": 20,
   "uses": {"Go": "Go", "Odin": "kinko"}, "helpers": ["bench_archive"],
   "members": ["control", "restore-large"], "min_peak": {}, "peak_limit": 1.0,
   "compare": [{"name": "restore-large", "of": "restore-large", "limit": 1.2}],
   "load": [[1.0, 1.0, 1.0], [1.0, 1.0, 1.0]],
   "blocks": [[["control", "Go", 9000000, 8000000, 7000000], ["control", "Odin", 8000000, 7000000, 3000000]]]}]}
```

The programs are a map, because one run measures several: `archive.json` alone uses the Go binary, `kinko` and `bench_archive`. The key `Go` is the oracle; every other key is the registered name.

| Field of a case | Present | Value |
|---|---|---|
| `name`, `complete` | always | `complete` is false if a command failed. The text of the error is not stored, because it can contain a path |
| `kind` | always | `group`, `run`, `program` or `startup` |
| `warmup`, `runs` | always | The numbers that were used, after `--runs` and `--quick` |
| `uses` | always | Which program of the map ran as `Go` and as `Odin`. For `program` and with `--reference-only` one entry. For `startup` it is `{"fake_bws": "fake_bws"}` |
| `helpers` | always | Sorted names of the other registered programs from `links` and setup steps, possibly none |
| `members` | always | The members that ran, or the labels. For `run` and `startup` the name of the case |
| `load` | always | Load average before and after, three numbers each |
| `blocks` | always | In the order they ran. Each block lists its samples in order: member, program, `ns`, `cpu_ns`, `peak`. The last two may be `null` as defined for `Sample` |
| `compare` | `group`; optional for `program` | The selected comparisons with exactly the fields of the [case format](#case-format) |
| `min_peak` | `group` | Members with this limit, possibly none |
| `peak_limit` | optional for `group` and `run` | As in the case |
| `limit` | optional for `run` | As in the case |
| `go_ns`, or `no_reference` | `program`, exactly one | As in the case |
| `line_deltas` | `run` with `lines` | `{"calls.log": {"Go": [1], "Odin": [1]}}`, one count per block |

- **Line files** have a path in the case (`bin/calls.log`). Only the last element is stored, and the report prints the same name, in a live run too. The last elements of one case must be distinct and contain no `{`; a violation is an error of the case file.
- **Texts** (`no_limit`, `allowance_reason`, `no_reference`) are constants of the checked-in case. They pass through the redactor of the case.
- **`--from`** checks the file as strictly as a case file: exactly these keys for the kind, types (a boolean is no number), names, comparisons that refer to listed members, one sample for each member and program in each block, `runs` blocks if `complete`, and otherwise fewer. Each program in `uses` and `helpers` is in the map, and the map has no other. It then prints the same lines for every case as the run that wrote it, except for skipped cases and the final count. Seeds use only stored names, so the intervals are equal. An incomplete case prints `INCOMPLETE NAME: N of M blocks, no verdict` and makes the exit code 1.

### Cases of this area

`tests/bench/archive.json` has two groups with the same members `control`, `backup-small`, `restore-small`, `backup-large` and `restore-large`, one warm-up block and 20 measured ones, and `peak_limit` 1.0. `archive-minimal-kdf` uses `1 8`, `archive-default-kdf` uses `3 65536` and `min_peak` in the control. `archive-zipcrypto-64-mib` stays. The four old command cases go; the groups replace them. `vault-one-kdf` stays in `vault.json` as the backup it is, and is not used as a control any more.

| Comparison | `minus` | Minimal KDF | Default KDF |
|---|---|---|---|
| each of the four workloads | – | 1.2 | 1.2 |
| `restore-large-size`, `backup-large-size` | the small workload | 1.2, `bytes` 21902552 | 1.2 advisory, `bytes` 21902552 |
| `restore-large-adjusted`, `backup-large-adjusted` | `control` | 1.2 | 1.2 advisory |
| `restore-small-adjusted`, `backup-small-adjusted` | `control` | `no_limit` | `no_limit` |

- **The adjusted time of A4 is the time apart from the derivation.** That was the target from the start: "no case may need more than 1.2 times the time of Go apart from the derivation". The first row with the minimal KDF measures exactly this, without a subtraction. The rows with `control` also remove process start, lock and metadata, so they are stricter for the large cases and have limits there.
- **Small cases minus control have no limit.** What remains is 1 to 9 ms. Odin does work there that Go does not: it flushes the archive (V11) and syncs the directory of a restore. These flushes protect the backup and stay. The row is always reported in ms, and its reason names the flushes. A ratio limit here would ask for less durability.
- **The default KDF rows are advisory where they subtract,** because the noise of the derivation is larger than the cost. The first row there has a limit: it is what the user waits for.

### First measurement of the method

Prototype with the release build of the iteration 2 audit and the Go oracle, one-minute load 53 to 61 with heavy swapping, minimal KDF, 13 blocks after one warm-up block, 30 s in total. Medians, 95 % intervals in brackets:

| Comparison | Go | Odin | Wall ratio | CPU ratio |
|---|---:|---:|---|---|
| `backup-small` | 10.7 ms | 9.8 ms | 0.911 [0.642, 1.159] | 0.722 [0.647, 0.862] |
| `restore-small` | 15.6 ms | 15.8 ms | 1.018 [0.801, 1.224] | 0.784 [0.635, 0.856] |
| `backup-large` | 320.5 ms | 97.8 ms | 0.305 [0.211, 0.430] | 0.547 [0.517, 0.593] |
| `restore-large` | 1,004.4 ms | 751.9 ms | 0.749 [0.661, 0.850] | 0.608 [0.594, 0.648] |
| `backup-large-size` | 311.2 ms | 87.3 ms | 0.280 [0.188, 0.407] | 0.539 [0.507, 0.591] |
| `restore-large-size` | 988.9 ms | 723.7 ms | 0.732 [0.663, 0.831] | 0.606 [0.589, 0.645] |
| `backup-small-adjusted` | 1.5 ms | 2.5 ms | 1.620, 4 and 5 of 13 blocks nonpositive | not usable |
| `restore-small-adjusted` | 9.2 ms | 8.5 ms | 0.921 [0.653, 1.527] | 1.005 [0.858, 1.403] |

- The large cases are clearly faster than Go. The 1.212 of I177 was noise of the method. The CPU cost per MiB of vault file is 2.6 ms against 4.8 ms in Go for `backup` and 8.3 ms against 13.8 ms for `restore`. This replaces the comparison with the historical ZipCrypto values, which came from an idle machine.
- With the default KDF and 8 blocks the same subtraction gave 0.910 [0.597, 1.811] for the large restore, and most small blocks were useless. The CPU cost of the large cases in Go was the same with both fixtures (289 and 288 ms, 101 and 100 ms). In Odin it was 13 and 23 ms higher with the default KDF, still 0.68 and 0.69 times Go. So the minimal KDF does not hide a cost, but the default group stays in the acceptance run.
- `restore-small` is the only case near its limit. An earlier run of 8 blocks gave 15.5 against 13.3 ms.

These are values of a prototype. They do not close X19.

### Directory syncs of a restore

`commit_restored` syncs the directory after each of its four renames; Go never does. One such sync took 0.83 ms (95th percentile 1.88 ms). **Change this only if `restore-small` with the minimal KDF is `above` in the repetition with 60 blocks.** Then two syncs are enough for the same promise:

1. Rename metadata, vault and configuration, then sync the directory once.
2. Rename the marker, then sync the directory again.

A crash still leaves either no marker or a complete vault, because the first sync ends before the marker is renamed. It needs one procedure in `src/storage/replace.odin`, beside `commit_file`, whose callers do not change:

```odin
// Renames in order, then syncs dir once. All targets are in dir.
commit_files :: proc(sys: ^System, dir: string, staged, targets: []string, outcomes: []Replace_Outcome, allocator: mem.Allocator) -> Error
```

- The three slices have the same length, which is asserted. All strings are borrowed. First set every outcome to `.Not_Replaced`.
- For each file make a `Replace_Op` that starts at `.Rename` and call `replace_step` once. After a success its outcome is `.Replaced_Unsynced`. At the first failure return the error at once: later files are not renamed and the directory is not synced.
- Then one `Replace_Op` that starts at `.Open_Dir`, as in `archive.sync_directory`, does `Open_Dir`, `Sync_Dir` and the close. If one of them fails, return the error and leave all outcomes at `.Replaced_Unsynced`. After a success all are `.Replaced`.
- **Staged files.** A file whose rename failed is removed by `replace_step`, as in `commit_file`. The later ones, which were never tried, stay for the caller. `rollback` removes each staged file that did not replace its target; for the one that is already gone this is a silent `Not_Exist`, as today.

`commit_restored` calls `commit_files` for the first three of `VAULT_FILES` and then `commit_file` for the marker. `replaced[i]` is `outcomes[i] != .Not_Replaced` before the error is looked at, so `rollback` keeps its code. The message keeps its form, `commit restore file NAME: REASON`:

| Failure | Outcomes | `NAME` |
|---|---|---|
| Rename of one of the three | The first `.Not_Replaced` is the failed file | That file |
| Open, sync or close of the shared directory step | No `.Not_Replaced` | `config.v1.bin`, the last file before the sync |
| Rename or directory step of the marker | – | The marker |

So `NAME` follows from the outcomes, and `commit_files` needs no second result. Today a failure of the first directory sync names `meta.v1.json`; only this name changes. `restore_reports_rename_onto_directory` stays valid as it is.

Tests of this variant:

- `restore_commit_fault_sweep` with the checks of [Commit of a restore](#commit-of-a-restore). It has two steps fewer of each of `Open_Dir`, `Sync_Dir` and `Close`, and covers every remaining one.
- New: `restore_names_file_of_failed_commit` with a failing rename of `meta.v1.json`, `config.v1.bin` and the marker, a failing `Open_Dir` and a failing `Sync_Dir`. It checks the name, code 13 and that nothing of the restore is left.
- `test_commit_mutants.py`: the mutant of the marker order commits the marker before `commit_files`; that of the rollback stays; the mutant without directory syncs is replaced by two of `commit_files`:

| Mutant | Diagnostic |
|---|---|
| Start the shared operation at `.Done` instead of `.Open_Dir` | `the data files must be synced before the marker is renamed` |
| Destroy the error of the shared operation and continue | `a failure before the marker must stop the commit` |

No other flush, of a file, an archive or a directory, may be removed for speed.

### Acceptance of A4

Release builds, foreground, one benchmark at a time, on the busy host as it is:

```bash
mise run bench -- --cases tests/bench/archive.json --samples "$TMPDIR/archive-samples.json" --require-limits
```

1. Expected duration: under one minute for the minimal group, two to three minutes for the default group, about one minute for ZipCrypto.
2. For each `inconclusive` verdict repeat by name, once, with `--only CASE/COMPARISON --runs 60` and a new samples file. The repetition alone decides; never pool it with the first run or repeat until it passes. Report both.
3. A comparison that is still `inconclusive` and not advisory keeps X19 open, with its name and interval.
4. An `above` is a finding, also when advisory. For `restore-small` see the section before.
5. X19 closes when all limits and peak limits hold. Record the tree, commands, exit codes, load, table and samples file in the matrix, and next to it the historical ratios, labelled as such.

The memory results of iteration 2 stay valid (large backup 92.8 against 143.0 MB, large restore 161.5 against 203.6 MB, I170); the run repeats them. The exact memory test, the exact-limit, growth, failure, wipe and fault-sweep tests, the 60,000 archive reads and both directions of the exchange stay as they are.

Folder commands are not measured: `hdiutil` takes from tenths of a second to one second.

## What was confirmed

Probes ran on macOS arm64 with Odin `dev-2026-12` in temporary directories, which are deleted.

| Claim | Evidence |
|---|---|
| Archives are interchangeable | An archive rewritten by the Odin prototype had the same size, passed `unzip -tq` and was restored by the oracle, exit 0 |
| The reader decides like Go | 60,001 generated archives: the same kind and text, except 188 that fail in the manifest comparison, which the prototype lacks. The overlap rule of that run compared only the sum of the sizes and never fired |
| Kernel, proof and mutants | See [Lean](#lean) |
| Folder ID and secret | Equal to Go for the values above |
| `hdiutil` from Odin | Create (about 1 s), attach, info, detach with pipes, `LANG=C` and the secret on standard input, all exit 0. A wrong secret exits 1, a busy volume 16 |
| V1, V2, V3, V5, V7 | The defect was reproduced with the oracle |
| V1, V5 fixes | The inode comparison recognised another spelling, a link and the firmlink `/System/Volumes/Data`, and rejected other directories |
| XML | With no flags: unclosed, mismatched, empty and garbage input, `&nbsp;` and `&foo;` are errors although a DOCTYPE is present. `&amp;`, `&#38;` and CDATA are decoded, spaces are kept. With the two flags of an earlier draft `&nbsp;` and `&foo;` were accepted. After an error 3 to 11 allocations were live until `xml.destroy` |
| `contains` | A macOS prototype gave the results of the destination table, and true for another spelling, a link and the firmlink. It worked for paths of 920 and 1,020 bytes and through a directory of mode 0111, where `O_RDONLY` fails with EACCES. The Linux calls were only type-checked |
| `.gitignore` | A prototype passed 13 cases: new, empty, with and without a final line feed, entry present, the three concurrent changes, failed writes after 0 and 3 bytes, and undo after a foreign append and a replaced file |
| V6 | An archive with nested entries got past the ZIP reader of the oracle. The sum of the sizes was 90 with the central directory at 129, so a sum rule accepts it; the range rule rejects it |
| EINTR | `poll` returned EINTR for a handler installed with `SA_RESTART` |
| slap | `slap.check` reports ``unknown tag `hidden` `` for a separate tag and nothing for `args:"hidden"` |
| Sized read (A4) | The prototype passed 11 cases of size, growth, truncation and read failure on real files, a link (`ELOOP`) and a FIFO (no wait), and all 75 tests of `tests/parity/archive`, four of the read and ownership tests also with the address sanitizer. Replacing the source at the open was accepted before and is refused now. `odin check -vet` passed for the other three targets |
| Mutants of the read | All five listed mutants changed the result of their test |
| Decoding errors (A5) | A corpus of 895 documents and 20,011 documents with mutated times, 18,846 of them errors: text, code and stored result equal Go 1.27.3 with the prototype. Before, 370 of the 895 differed, for only three reasons: the phrase for array elements, the spelling of `folders`, and invalid times. Offsets of 24 hours are accepted by both and refused by both when saved |
| Zone rules of invalid times (A5) | A new prototype written from the numbered steps above, with `gostd.quote_time`, against Go 1.27.3: 153,403 documents, 151,111 of them errors, no difference in text or acceptance. They include the 16 element documents, every example zone and all combinations of 5 signs, 7 hours, 8 minutes, 2 separators and 3 endings |
| Scenario 5 and the existing scenarios of `archive` and `folder` | All passed in four role combinations with the prototype |
| Composed and decomposed names | `hdiutil` returns the bytes it was given, so detection works |
| Process start | Pipes of `core:os` have close-on-exec. A killed child reports its signal |

Of the third iteration, on 2026-12-30 with the audit's release build (`-o:speed`) and the oracle:

| Claim | Evidence |
|---|---|
| The control fails alike | Both programs exit 10 with exactly `current password is invalid` and a line feed on stderr |
| Control, backup and restore each derive one key | Vaults of 16 MiB with 1 and with 10 passes, 19 blocks. The 9 further passes cost 103.9 ms of CPU in the control, 99.4 in `backup` and 103.7 in `restore` in Go; 62.6, 62.9 and 62.4 ms in Odin. A second derivation would double the value. In the source, `unwrapDEKWithPassword` is called once in `backup.go` and once in `restore.go` |
| The normal control derives at all | Peak 72 MiB in Go and 67 MiB in Odin, against 7 and 3 MiB with the minimal KDF |
| Both programs accept the minimal KDF | Backup and restore of such a vault, empty and with 2,000 values of 8 KiB, exit 0 in both |
| Verdict rule | The simulation under [Statistics](#statistics), with 400 resamples per trial |
| Polling of the runner | The same command took 8.9 ms with a blocking wait, 9.6 ms with the present 2 ms polling and 8.8 ms with 0.2 ms. The extra time is the same for both programs, so it moves ratios of short commands towards 1 |

Of the revision after the review, on the same day, with copies of the package and tests in the debug build:

| Claim | Evidence |
|---|---|
| The present sweep does not see a missing directory sync | With all directory syncs removed from `replace_step`, `restore_commit_fault_sweep` passed. With the new checks it failed with the named diagnostic, and it passed with the unchanged code |
| `commit_files` keeps the promises of the commit | A prototype passed all 90 tests of `tests/parity/archive`, with the new checks and `restore_names_file_of_failed_commit`, and with `ODIN_TEST_FAIL_ON_BAD_MEMORY` |
| Mutants of the two-sync variant | All four failed in the sweep, each with its diagnostic |
| Pairing in `judge` | For the 20 blocks of the test the excess was -18.5 to -10.5, `within`. With separate draws it was -47.0 to 17.5, `inconclusive` |
| A control larger than its workload | `within` without `positive`, `inconclusive` with it |
| Names | All present case names and labels in `tests/bench` match the pattern, and the last elements of `lines` are distinct in each case |

Not tried: the groups inside `scripts/bench.py`. The prototype was a separate script with the same order, control and statistics.

The probes of the first iteration came before the implementation; the package checks have since covered the replay, the sanitizers, the benchmarks and images mounted by both programs (I62, I103, I137). Never run: anything natively on Linux or on macOS amd64, and an archive written by Go on Windows. V4, V8 and the memory demand behind V6 follow from reading the source; for V4, interrupts from 60 to 600 ms after the start left no mount in Go.

## Shared interfaces

### Offered

| To | Interface |
|---|---|
| cli | `load_records` and `ensure_none_mounted` for `admin.Mount_Guard` |
| cli-delivery | Handlers and options of `folder` and `archive`; `os_deps` for `cli.Services`; scenario files |
| `tests/fixture/folders` | `Fake_Folders`, `fake_backend`, `scripted_exit` |
| platform-cleanup | The [sized read](#sized-read): two procedures and one open mode, added after the removal. No existing procedure changes |
| cli-delivery (D10) | [Regression evidence](#regression-evidence) for V12 and V19; this document needs no further correction |
| cli-delivery | `tests/vectors/folder/decode-errors.tsv` and the scenario `malformed-records.json` for `folder status` |
| sync-run | The [case format](#case-format): `to`, `minus` and `allowance_ns` for labels of `bench_sync_run`, `limit` and `peak_limit` for the store cases, `--only`, `--runs`, `--samples`. `minus` lowers only `of`, so the base `load-plan-N` stays without the lock. Labels have wall time only, no CPU ratio. sync-run chooses its labels, limits and reasons, and writes `tests/bench/sync-run.json` and its program |
| All benchmark files | Existing cases stay valid without a change. `scripts/bench.py` has one writer in this iteration, the work package `archive-timing` of this area |
| verification | The rules for [sharding the exchange](#sharding-the-exchange) |
| verification | New checks: `test_read_mutants.py` without a resource, as `test_commit_mutants.py`; `malformed-records.json` with `keychain` and without `disk-image`; no new test needs `machine`. The parity tests stay one variant per sanitizer |

#### Sized read

In `src/storage/tree.odin` and `sys_posix.odin`:

```odin
READ_CHUNK :: 1024 * 1024
Read_End   :: enum u8 { Exact, Short, Grown }

// Never follows a link in the last element and never waits for the writer of a FIFO.
open_regular    :: proc(sys: ^System, path: string, file: ^File, allocator: mem.Allocator) -> Error
// Reads from the current position into one buffer of exactly size bytes.
file_read_sized :: proc(sys: ^System, file: ^File, size: int, allocator: mem.Allocator) -> (data: []byte, end: Read_End, err: Error)
```

- `open_regular` uses the new private mode `Open_Mode.Read_Regular`: `O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK`. The flag `O_NONBLOCK` has no effect on a regular file. The procedure does not check the kind; the caller compares `file_stat` with what it expects before it reads.
- `file_read_sized` allocates `size` bytes once, before the first read, with `make`. The caller has checked the size against its own limit; a negative one is an assertion failure. It then reads at most `READ_CHUNK` bytes per call until `size` bytes have arrived. A short read continues; `EINTR` repeats in `native_read`. After the last byte it reads **one more byte** into a local variable, which it wipes.
- It never reads more than `size + 1` bytes and never grows the buffer.

| Outcome | `data` | `end` | `err` |
|---|---|---|---|
| All bytes, then the end | owned by the caller, exactly `size` bytes, possibly none | `Exact` | none |
| The end came early | nil | `Short` | none |
| One more byte was there | nil | `Grown` | none |
| Read error | nil | no meaning | `read PATH: REASON` |
| Allocation failed | nil | no meaning | `Out_Of_Memory`, nothing was read |

- **Wiping.** Every outcome except `Exact` wipes all `size` bytes with `crypto.zero_explicit` and then releases them. After `Exact` this duty passes to the caller. Set a flag directly before the successful return and let one `defer` act on it, so that no path is forgotten. The allocator may therefore be an ordinary one; no `secret.Arena` is needed. There is never a second copy.
- **Fault injection.** `Open` once, `Stat` once in `file_stat`, `Read` before every call of `read` including the last probe, `Close` once. A hook of `Read` may change the file; the next `read` sees it. Names and meaning of the steps do not change.
- **What it does not detect:** bytes changed in place without a change of the size.
- `read_file`, `file_read` and `read_contents` keep their results and callers. They serve files without a known limit. `restore` keeps `read_file` for the archive, because it has no limit for a whole archive and stays below Go's memory.

#### Sharding the exchange

verification owns the split of `tests/parity/archive/test_exchange.py` and its IDs. These properties of the check must survive:

- The two directions of the exchange, with `unzip -t` and the comparison of the four files and the bootstrap file, are one shard with its own root.
- The distinct inputs of `mutations(base)` are divided by their index, so every index is in exactly one shard. All shards use the same base archive: make it once and hand it over, because its header bytes are random. The live oracle judges each distinct input once.
- The shards together read 60,000 archives. Each reads its share repeatedly in one process and in a shuffled order, to cover the lifetime of the reader.
- `[effective]` reports `reads` and `distinct` per shard; the sums equal those of the unsharded run. A missing or repeated index fails.
- Vector mode compares one digest over all outcomes and needs no oracle. It stays one shard.

### Needed

| From | Interface |
|---|---|
| verification (`tests/oracle.py`) | `Result.cpu_seconds: float = 0.0`, user plus system time from the `wait4` that already gives the peak. It follows `peak_bytes`; `footprint_bytes: int = 0` for sync-iroh comes after it as the last field. `_reap` keeps its result, because `tests/iroh_loopback.py` uses it; move its loop into a helper that returns the whole usage record. `Root.run(..., poll: float = 0.002)` |
| verification (`tests/differential.py`) | `Trial.command(step, program, *, timeout=oracle.DEFAULT_TIMEOUT, poll: float = 0.002)`, which only hands `poll` to `Root.run`. `execute` in `scripts/bench.py` passes 0.0002 for every kind of case except startup, which does not use `Root.run`. Other callers and results do not change, so the scenarios keep their present waiting |
| verification | `["python", "-B", "tests/test_bench.py"]` in `tests/checks/harness.json`, without a resource. No benchmark joins `mise run test` |
| sync-run | Its measurement needs in terms of the case format, through the serial contract, before `scripts/bench.py` is implemented |
| cli-delivery | Its table of benchmark fields points to [Case format](#case-format) |
| Serial contract | One writer for `scripts/bench.py`, `tests/test_bench.py`, `tests/bench/archive.json`, `tests/bench/archive/main.odin` and, for the one test named under [Report and samples](#report-and-samples), `tests/test_differential.py`. The new text and this test must land together, or `tests/checks/harness.json` fails. The two requests to verification land before them. In any case also `tests/parity/archive/restore_staging_security_test.odin` and `test_commit_mutants.py`, for the stricter sweep. The limits of [Cases of this area](#cases-of-this-area) as the reading of A4, with the reason for the rows without a limit. `src/storage/replace.odin` and `src/archive/restore.odin` only under the condition of [Directory syncs of a restore](#directory-syncs-of-a-restore) |
| vault | `acquire_lock`, `acquire_mutation_lock`, `release_lock`, `replace_file`, `stage_file`, `commit_file`, `ensure_layout`, `remove_file`, `read_file`, `load_config`, `save_config`, `put_config`, `remove_config`, `load_meta`, `parse_meta`, `unwrap_dek`, `open_blob`, `uses_legacy_session_key`, and the file procedures below |
| `gostd` | JSON, `quote`, `quote_time`, `trim_space`, `is_control`, `clean_path`, `abs_path`, `format_rfc3339`, `normalize_rfc3339`, `clean_slash_path`; `secret.sanitize_password` |
| session-admin | `session.load_dek`; `input.read_no_trim`, `read_password_line`, `read_fd`, `confirm` |
| cli-delivery | `app.write`, `app.write_quiet`; `fault` |
| process | `run_captured`, with the rules below |
| platform-cleanup | The removal lands first; then `src/storage/tree.odin` and `sys_posix.odin` have one writer for the sized read, which `src/archive/backup.odin` needs before it can compile. `storage.remove_empty_dir` stays as it is |
| Serial contract | `open_regular`, `file_read_sized`, `Read_End` and `READ_CHUNK` in its storage section, and the deviation V20 in the matrix under X09. No import rule changes |
| cli-delivery | `config set KEY VALUE` and `folder status` in scenarios, as they are today |
| verification | The resources of its registration table; one benchmark at a time, not at the same time as a check run of this checkout. Foreign load is allowed |

`src/storage/tree.odin`, written by the `vault` package, has these file procedures. They are there because `System.fault` must cover them, and the purge needs the first two as well.

```odin
list_dir    :: proc(sys: ^System, path: string, allocator: mem.Allocator) -> ([]string, fault.Error) // sorted by bytes; `open PATH: ...`
remove_tree :: proc(sys: ^System, path: string, allocator: mem.Allocator) -> fault.Error // os.RemoveAll, never through a link; `unlinkat PATH: ...`
File_Kind   :: enum u8 { Other, Regular, Directory, Symlink }
Stat        :: struct { kind: File_Kind, size, mtime_seconds: i64, device, inode: u64 }
lstat, stat :: proc(sys: ^System, path: string, allocator: mem.Allocator) -> (Stat, fault.Error)
make_dir, make_dirs :: proc(sys: ^System, path: string, allocator: mem.Allocator) -> fault.Error // 0700; os.Mkdir, os.MkdirAll
contains    :: proc(sys: ^System, dir, path: string, allocator: mem.Allocator) -> (bool, fault.Error) // both absolute and clean

File          :: struct { handle: Handle, path: string } // path borrows
create_new    :: proc(sys: ^System, path: string, file: ^File, allocator: mem.Allocator) -> fault.Error // exclusive, 0600, read and append
open_append   :: proc(sys: ^System, path: string, file: ^File, allocator: mem.Allocator) -> fault.Error // read and append, refuses a link
file_read     :: proc(sys: ^System, file: ^File, allocator: mem.Allocator) -> ([]byte, fault.Error) // whole file from offset 0
file_stat     :: proc(sys: ^System, file: ^File, allocator: mem.Allocator) -> (Stat, fault.Error)
file_write    :: proc(sys: ^System, file: ^File, bytes: []byte, allocator: mem.Allocator) -> fault.Error // all bytes, or an error after a possible partial write
file_truncate :: proc(sys: ^System, file: ^File, size: i64, allocator: mem.Allocator) -> fault.Error
file_sync, file_close :: proc(sys: ^System, file: ^File, allocator: mem.Allocator) -> fault.Error
```

- `Step` gets `Stat`, `List_Dir` and `Truncate`.
- `contains(dir, path)`:
  1. `stat` of `dir` gives the device and inode to look for.
  2. Open the start directory. Try `path`. After ENOENT or ENOTDIR drop the last element of the text and try again, at most down to `/`. ENOTDIR means that the path is a file or lies below one; its directory is then the start. Any other error is returned.
  3. `fstat` the directory. Equal to `dir`: true.
  4. Open its parent with `openat(fd, "..")`, close the previous descriptor and `fstat` the new one. If it equals the child, this is the root: false. Otherwise go to step 3.
- Flags of these opens: close-on-exec and directory-only, without read access, because a directory above may be searchable but not readable, such as `/home` with mode 0711. On macOS that is `posix.O_SEARCH + {.DIRECTORY, .CLOEXEC}`. On Linux `posix.O_SEARCH` is empty; use `core:sys/linux` with `{.PATH, .DIRECTORY, .CLOEXEC}`. All calls are repeated after EINTR. Report them as the steps `.Open_Dir` and `.Stat`.
- The kernel resolves links, so no path resolution is needed. Never append `/..` to the text: it fails for a file and can exceed the length limit.
- `remove_tree` opens each directory without following a link and removes entries relative to it, so that a directory replaced by a link during the walk is not followed.

The child-process helper is `process.run_captured` of the [bws design](design-odin-bws.md#interface). This area needs these rules, and `/usr/bin/security` needs the first two as well:

- `Request.stdin: []byte`, on macOS and Linux. With content, descriptor 0 of the child is a pipe instead of `/dev/null`. Its write end is close-on-exec and non-blocking in kinko and takes part in the same `poll`. It is closed after the last byte or after EPIPE, which is no failure. kinko's handler for `SIGPIPE` (cli-delivery) must be installed.
- `timeout_ns` = 0 means no deadline.
- `write`, `read` and `waitpid` are repeated after EINTR, not only `poll`.
- Already in that design and required here: the write ends of the outputs are closed after the start, the first failure is kept, and the call returns only after the child was reaped, killed if necessary. `Result.text` has the status and signal names of secrets-shell.

## Usage Examples

```bash
# Temporary vault, real HOME.
tmp=$(mktemp -d)
export KINKO_DATA_DIR="$tmp/vault" KINKO_CONFIG="$tmp/bootstrap.toml"
kinko_dev() { bin/kinko --kinko-dir "$tmp/vault" --config "$tmp/bootstrap.toml" "$@"; }

kinko_dev backup --current-stdin "$tmp/out" < "$tmp/password"
bin/kinko --kinko-dir "$tmp/copy" --config "$tmp/copy.toml" \
  restore --include-bootstrap --current-stdin "$tmp"/out/kinko-backup-*.zip < "$tmp/password"

kinko_dev --path "$tmp/project" folder add private
kinko_dev --path "$tmp/project" folder unlock private   # holds until Ctrl-C
```

## References

- [Folder vault](design-folder-vault.md), [restore](design-restore.md), [architecture](architecture.md), [command interface](command.md), [security review](design-security-review-2026-11.md)
- [Vault design](design-odin-vault.md), [session design](design-odin-session-admin.md), [CLI design](design-odin-cli-delivery.md), [secrets and shell design](design-odin-secrets-shell.md)
- [Migration plan](../../impl-plans/completed/odin-migration.md), [parity matrix](../../impl-plans/completed/odin-migration-parity.md)
- See `design-docs/references/README.md` for external references, among them the hdiutil manual.

## Appendix: checked drafts

These texts passed the checks described above. The kernel proof was the starting point for `proofs/ArchiveKernelProofs.lean`, which is the current source.

### Lean draft

```lean
import proofs.extracted.ArchiveKernel
namespace ArchiveKernel

/-- `fits` is the exact range test over the integers. The subtraction never wraps. -/
theorem fits_iff (limit start length : Int64) :
    ArchiveKernel.fits limit start length = true ↔
      0 ≤ start.toInt ∧ 0 ≤ length.toInt ∧ start.toInt + length.toInt ≤ limit.toInt := by
  have z : (0 : Int64).toInt = 0 := by decide
  have hl := Int64.toInt_lt limit
  have hm := Int64.le_toInt limit
  simp only [ArchiveKernel.fits, Id.run, pure, Bool.and_eq_true, decide_eq_true_eq, ge_iff_le, Int64.le_iff_toInt_le, z]
  constructor
  · rintro ⟨⟨⟨h1, h2⟩, h3⟩, h4⟩
    have e : (limit - length).toInt = limit.toInt - length.toInt := by
      rw [Int64.toInt_sub, Int.bmod_def]; split <;> omega
    rw [e] at h4; omega
  · rintro ⟨h1, h2, h3⟩
    have e : (limit - length).toInt = limit.toInt - length.toInt := by
      rw [Int64.toInt_sub, Int.bmod_def]; split <;> omega
    rw [e]; omega

/-- Data is accepted only if every entry passed both checks. -/
theorem intact_iff (count checked intact : UInt32) :
    ArchiveKernel.verdict count checked intact = .Intact ↔ intact = count ∧ (count = 0 ∨ checked ≠ 0) := by
  have pos : count > 0 ↔ count ≠ 0 := by
    simp only [gt_iff_lt, UInt32.lt_iff_toNat_lt, ne_eq, ← UInt32.toNat_inj]; simp; omega
  simp only [ArchiveKernel.verdict, Id.run, pure, Bool.and_eq_true, decide_eq_true_eq, pos]
  by_cases a : count = 0 <;> by_cases b : checked = 0 <;> by_cases c : intact = count <;> simp [a, b, c]

/-- The password is blamed only if no entry matched it. -/
theorem wrong_password_iff (count checked intact : UInt32) :
    ArchiveKernel.verdict count checked intact = .Wrong_Password ↔ count ≠ 0 ∧ checked = 0 := by
  have pos : count > 0 ↔ count ≠ 0 := by
    simp only [gt_iff_lt, UInt32.lt_iff_toNat_lt, ne_eq, ← UInt32.toNat_inj]; simp; omega
  simp only [ArchiveKernel.verdict, Id.run, pure, Bool.and_eq_true, decide_eq_true_eq, pos]
  by_cases a : count = 0 <;> by_cases b : checked = 0 <;> by_cases c : intact = count <;> simp [a, b, c] <;> split <;> simp
end ArchiveKernel
```
