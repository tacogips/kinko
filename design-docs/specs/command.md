# Command Design

This document describes CLI command interface design specifications for `kinko`.

## Overview

`kinko` is a local-first encrypted environment variable manager for development workflows.
It stores secrets in encrypted local storage and injects values into child process environments or shell export output only when unlocked.

---

## Command Principles

- Default profile: `default`
- Default path scope: current working directory (`$PWD`)
- Locked-by-default model: most read/export operations require an unlocked session
- Non-persistent plaintext: avoid writing decrypted values to disk
- Scriptable but safe defaults: machine-readable output should require explicit opt-in
- `exec` is the default recommended runtime path; `export` is convenience mode

## CLI Metadata Source of Truth

- The slap command tree in `src/cli/commands.odin` and its command definitions supply subcommands, flags, help text, and examples.
- Help output must be generated from that same command tree rather than maintained in a second manual structure.
- New commands or flags are incomplete until both execution and `--help` output are covered by runtime-level regression tests.
- Duplicate command metadata layers are intentionally avoided because they drift independently and silently hide missing commands.
- The public command surface includes the documented kinko commands and standard help.
- Help-only parent commands accept zero positional arguments. Unsupported subcommands or stray positional arguments must fail with a non-zero result rather than silently falling back to help output.

## Subcommands

### `kinko init`

Initialize local vault and config files.

Examples:

```bash
kinko init
kinko init --kinko-dir ~/.local/kinko --config ~/.config/kinko/bootstrap.toml
```

`init` writes `kinko_dir` into the bootstrap config at `--config` only when
that file is absent or already points at the same data directory. If the
file exists and points elsewhere, an explicit `--kinko-dir`/`KINKO_DATA_DIR`
is never allowed to rewrite it (a NOTICE is printed instead); this keeps
initializing a secondary/throwaway vault from silently repointing bare
`kinko` invocations away from the existing default vault.

If the target data dir already contains a fully initialized vault, `init`
does not simply refuse. It instead requires and runs the exact same
authorization flow as `kinko explosion` (verified password re-entry, the
"Are you absolutely sure? [y/N]" confirmation, and the confirmation-token
entry) before destroying that vault, and only then proceeds to create the
fresh one. This calls the same shared flow `kinko explosion` uses, not a
separate lookalike confirmation. Aborting at either the y/N prompt or the
confirmation-token prompt prints `aborted` and leaves the existing vault
completely untouched; `init` performs no changes in that case.

A data dir holding only partial or broken vault artifacts (not a complete,
valid vault) is still refused outright rather than entering the explosion
flow, since there is no valid vault to authenticate a password against in
that state; move it aside or run `kinko explosion` first.

### `kinko lock`

Immediately lock the current kinko session.

Examples:

```bash
kinko lock
```

### `kinko unlock`

Unlock the vault for a bounded-by-default or explicitly permanent session.
Prompts for passphrase (or OS-backed auth in future mode).

Examples:

```bash
kinko unlock
kinko unlock --timeout 9h
kinko unlock --permanent
```

Behavior:
- Default unlock timeout is `9h`.
- `--timeout` is the supported timeout override. Encrypted config does not
  currently provide an unlock-timeout source.
- `--permanent` creates a session without automatic expiry. The session remains
  revocable through `kinko lock` and is invalidated by password changes.
- `--permanent` and an explicitly supplied `--timeout` are mutually exclusive.
- Refreshing an already-unlocked session with either `--timeout` or
  `--permanent` relocks first and requires password authentication again.
- Successful permanent unlock and status output use `unlocked (permanent)`;
  bounded sessions continue to report their local auto-lock time.

### `kinko password change`

Change the vault password by re-wrapping the existing DEK with a new password-derived KEK.
This command does not re-encrypt all vault secret payloads.

Examples:

```bash
kinko password change
printf '%s\n%s\n' "$OLD_PASSWORD" "$NEW_PASSWORD" | kinko password change --current-stdin --new-stdin
exec 3<<<"$OLD_PASSWORD"
exec 4<<<"$NEW_PASSWORD"
kinko password change --current-fd 3 --new-fd 4
```

Security behavior:
- Requires current password verification before any write.
- Requires new password confirmation in interactive mode.
- On success, vault transitions to globally locked state and invalidates active unlocked sessions.
- Non-interactive mode requires paired `--current-fd/--new-fd` (preferred) or `--current-stdin/--new-stdin`.
- Password input from command arguments or environment variables is not supported.
- New password validation is limited to the shared password sanitation rules plus rejection of unchanged passwords.

Exit codes:
- `0`: success
- `10`: current password authentication failed
- `11`: new password policy validation failed
- `12`: lock conflict / concurrent mutation in progress
- `13`: persistence / I/O failure
- `14`: metadata/KDF parameters rejected by safety validation

### `kinko migration`

Inspect and apply backward-compatible vault metadata migrations.

```bash
kinko migration [--yes|-y] [--json]
```

Behavior:
- Preview is the default. It lists named pending steps without changing the
  vault or requesting the vault password.
- `--yes`/`-y` verifies the vault password, acquires the mutation lock, and
  persists all still-pending steps through the atomic metadata rewrite path.
- `--json` emits the mode and each step's `name`, `pending`, and `applied`
  fields without secret values.
- The initial migration step is `assign-machine-id`, which gives legacy
  vaults the 16-lowercase-hex `machine_id` now created by `kinko init`.
- A repeat invocation with no remaining work succeeds and reports
  `no pending migrations`.

Exit codes:
- `0`: preview, successful apply, or no pending migrations
- `10`: vault password authentication failed
- `11`: policy/argument validation failed
- `12`: mutation lock conflict
- `13`: metadata read/write or other local I/O failure
- `14`: malformed or safety-invalid metadata

### Sync provider selection

For online sync, `--provider` takes precedence over the encrypted
`sync.provider` setting. With neither set, kinko uses the sole configured
provider and names it on stderr. If zero or both are configured, it fails and
lists the choices.

For new setups between your own devices, choose `iroh` for end-to-end
encrypted transfers without an account or a server-side copy. Choose `bws`
when the devices cannot be online together, you need a stored copy or
deletion propagation, or your team already uses Bitwarden. If you already
have BWS configured, creating an identity with `kinko peer id` configures
`iroh` as well. Select `--provider=bws` on push and pull or run
`kinko config set sync.provider bws` once.

kinko itself opens no network connections. Sync starts `bws` or
`kinko-iroh` to make the connections. The release archive
`kinko_<version>_<os>_<arch>.tar.gz` contains a platform-named executable,
`kinko-iroh`, `THIRD_PARTY_LICENSES`, and `RUST_LIBRARY_LICENSES.html`.
Copy the two executables into the same directory, keeping the helper's
name. Homebrew archives contain `bin/kinko`, `libexec/kinko-iroh`,
`README.md`, and the same license files. Only `iroh` transfers need the
helper.

### `kinko peer`

Peer commands use the unlocked vault session.

| Command | Effect |
|---|---|
| `kinko peer id` | Prints the device's 64-hex-digit public ID and creates an identity if needed. |
| `kinko peer allow NAME ID` | Allows the named device to receive sends and creates the local identity if needed. Repeating an existing name and ID leaves the list as it was. |
| `kinko peer list` | Prints each allowed name and ID on one line, in name order. |
| `kinko peer revoke NAME` | Removes the named device from the allow list. |

Names have 1 to 64 ASCII letters, digits, dots, underscores, or hyphens
and start with a letter or digit. The device identity and allow list are
stored in the encrypted vault config. A restore can bring back a peer
revoked since the backup. A second device restored from the backup has the
same identity and can receive sends intended for that ID. To discard the
identity and allow list on that copy, run `kinko config set sync.iroh.v1 ""`.
Run `kinko peer id` to create a new ID.

### `kinko sync` with iroh

```bash
kinko sync push --provider=iroh --to NAME [--timeout DURATION] [--dry-run]
kinko sync pull --provider=iroh --from TICKET [--timeout DURATION] [--dry-run]
```

Both directions ask for the vault password again. Push selects and previews
entries, prints a ticket, and waits for the device identified by `NAME` in
the sender's allow list. The receiver needs its own identity from
`kinko peer id`. Pull authenticates the sender ID in the ticket, receives
the batch, then previews and applies it using the receiver's conflict
policy. Both devices must stay online with their commands running until
the send ends.

The ticket is valid for one send. It contains public information, including
the sender's device ID and addresses. Share it privately. Only the allowed
receiver can use it. A push dry run previews without making a ticket.
A pull dry run consumes the send and previews without writing to the vault.

`--timeout` accepts durations from `1s` through `1h`. Push defaults to
`10m` to wait for the receiver. Pull defaults to `1m` to try to reach the
sender. Start a new push if you need to pull again.

The provider handles additions and updates through push and pull only.
It has no deletions, baseline, checkpoint, resume, automatic retry, sync
status, or maintenance commands. A value that differs on both sides is a
conflict, as in a first BWS pull. An unresolved conflict exits with code 15.
On pull, `--on-conflict` accepts `fail`, `remote`, and `skip`.
`--resolve ID=RULE` accepts `remote` and `skip`, and root `--force` selects
the remote value. These conflict options apply only on pull.
A transfer is no substitute for a backup.

By default an iroh public relay can help the devices connect. It sees device
IDs, network addresses, timing, and transfer size. The content is encrypted
end to end. Set the encrypted `sync.iroh.relay` key with
`kinko config set sync.iroh.relay VALUE`. Use `none`, `default`, or an
`https://` relay URL. Custom URLs require an ASCII hostname or IPv4 address.
kinko rejects IPv6 literals and Punycode hostnames. With `none`, a send may
fail across networks.

Exit code 16 covers a missing, incompatible, or failing helper, a connection
timeout or refusal, or a failed transfer. See the
[iroh design](design-odin-sync-iroh.md#results) for the exact messages.

### `kinko sync` with BWS

Synchronize selected secret-entry payloads with Bitwarden Secrets Manager.
Existing push/pull syntax and defaults remain compatible.

```bash
kinko sync push --provider=bws [--force] [--dry-run] [--project-id <id>] [--json]
kinko sync pull --provider=bws [--force] [--dry-run] [--project-id <id>] [--json]
kinko --force sync push --provider=bws
kinko sync bootstrap --provider=bws --from-machine-id <id> [--merge] [--yes]
kinko sync status --provider=bws [--online]
kinko sync reset --provider=bws [--checkpoint|--baseline] [--yes]
kinko sync reconcile --provider=bws [--upgrade-metadata] [--yes]
kinko sync prune --provider=bws [--machine-id <id> --ack-retired-machine <id>] [--secret-id <id>]... [--ack-malformed] [--yes]
```

Behavior:
- Both directions require vault password re-entry before scope enumeration or
  provider access and acquire the vault mutation lock.
- Offline `status` and `reset` can read state without opening the provider.
- `--dry-run` prints the complete value-free action plan without changing the
  vault, encrypted sync state, or BWS.
- `--force` is the root persistent flag. For sync it preserves the existing
  "command direction wins" rule: local wins push and remote wins pull. It
  cannot be combined with explicit `--on-conflict` or `--resolve`, and never
  bypasses selection, duplicate-name, note, project, or revision validation.
- Push/pull/bootstrap/status/reset/reconcile/prune accept repeatable
  `--select-profile`, `--select-path`, `--select-key`, `--exclude-profile`,
  `--exclude-path`, and
  `--exclude-key`, plus `--shared=include|exclude|only`. Exclusions win and
  unselected entries/state are untouched. `glob:` explicitly introduces key
  glob matching.
- `--map-path <anchor>=<absolute-root>` is repeatable and materializes portable
  logical scopes. Persistent maps live in encrypted config `sync.paths.v1`.
- `--select-path` and `--exclude-path` require `logical:<portable-path>` or
  `local:<absolute-path>`; this prevents legacy absolute and portable identity
  from being confused. Existing root `--profile`/`--path` remain ignored.
- `--on-conflict=fail|local|remote|skip` sets a default; repeatable
  `--resolve <entry-id>=local|remote|delete-local|delete-remote|skip` resolves
  the exact value-free ids emitted by the current plan.
  `--delete=auto|keep|confirm` controls baseline-proven deletion. `auto`
  preserves existing behavior; `confirm` requires `--yes` when needed.
- `--project-id` overrides `KINKO_BWS_PROJECT_ID`, encrypted config key
  `sync.bws.project_id`, and sole-project auto-resolution.
- `--bws-config-file`, `--bws-profile`, and `--bws-server-url` resolve after
  flags from corresponding `KINKO_BWS_*` variables, encrypted config, then
  BWS defaults. Parent `BWS_CONFIG_FILE`, `BWS_PROFILE`, and `BWS_SERVER_URL`
  are ignored. `--bws-transport=auto` requires an available, approved
  value-safe capability for create/update and never falls back. The current
  CLI mutation adapter is available only with both
  `--bws-transport=cli-legacy` and `--allow-secret-argv`, and always warns.
- `--max-retries`, `--retry-max-delay`, `--resume=auto|require|never`, and
  `--progress=auto|plain|none|jsonl` control bounded retry/checkpoint behavior
  and value-free stderr progress without changing final stdout JSON.
- `--json` emits stable counts, actions, scope metadata, and conflict reasons;
  secret values and token values are never emitted.
- `KINKO_BWS_ACCESS_TOKEN` overrides the same-named shared secret.
  `BWS_ACCESS_TOKEN` is ignored and cannot leak into the isolated child
  environment. `KINKO_BWS_BIN` selects a custom `bws` executable.
- Push records confirmed remote actions in an encrypted, value-free resumable
  checkpoint. Pull/bootstrap revalidate their pinned remote read set and write
  all vault changes once before persisting the encrypted baseline or
  provenance.
- A deletion is propagated only when the encrypted baseline proves the entry
  was previously synchronized and the surviving side is unchanged. `sync
  prune` is preview-first orphan cleanup; `path prune-missing` remains local
  filesystem-scope cleanup.
- `bootstrap` copies a named source-machine namespace into the current
  machine identity and never mutates the source. `status` is read-only.
  `reset` changes only baseline/checkpoint state. `reconcile` adopts only exact
  matches. `prune` requires `--yes`; a different namespace additionally needs
  matching `--machine-id` and `--ack-retired-machine`, and malformed cleanup
  needs exact `--secret-id` values plus `--ack-malformed`.
- `kinko doctor --provider=bws` preserves ordinary `kinko doctor` behavior and
  adds local provider checks. `--online` checks auth/project/read access;
  `--check-write --yes` alone performs a create/read/delete canary.

Exit codes:
- `0`: success, including a successful dry-run
- `10`: vault password authentication failed
- `11`: invalid flags/provider/project, missing machine id, scope collision,
  or ambiguous/malformed remote metadata
- `12`: mutation lock conflict
- `13`: local persistence or I/O failure
- `14`: malformed encrypted vault/config/sync-state metadata
- `15`: unresolved synchronization conflict
- `16`: missing/failing/timed-out `bws` process or invalid provider JSON

Detailed data model and decision tables:
`design-docs/specs/design-bws-sync.md`.

### `kinko status`

Show lock state, active timeout, data dir, and current path/profile resolution.

### `kinko explosion`

Permanently remove kinko vault persistence after password re-entry and explicit
confirmation.

Folder-vault interaction:
- A safe root `folders/` directory is allowed in the data-dir layout.
- The command refuses to proceed while any registered folder is mounted.
- Confirmed explosion removes root `folders/` storage together with the core
  vault files.

`kinko init` reuses this identical authorization-and-purge flow (verified
password re-entry, y/N confirmation, confirmation token, locked and
re-validated purge) when it is asked to initialize a data dir that already
holds a fully initialized vault, rather than a duplicated confirmation
gate; see `kinko init` above.

### `kinko folder`

Manage project-scoped encrypted folder vaults.

Parent behavior:
- `kinko folder` is a help-only command and accepts no positional arguments.
- Folder commands resolve `--profile` and `--path` the same way as secret
  commands.
- Folder commands require initialized kinko metadata and an unlocked kinko
  session because folder registrations are stored in encrypted config.

#### `kinko folder add <name>`

Register `<name>` as an encrypted folder vault under the current resolved path.

Examples:

```bash
kinko folder add private
kinko --profile dev --path . folder add agent-work
```

Behavior:
- `<name>` must be one relative path element.
- `<name>` must not be empty, `.`, `..`, start with `-`, contain control
  characters, or contain path separators.
- The plaintext mountpoint is `<resolved-path>/<name>`.
- The command fails if the mountpoint already exists as a non-directory.
- The command creates encrypted folder metadata in the encrypted config payload.
- The command creates backend storage under the kinko data directory.
- On macOS, backend storage is an encrypted sparsebundle created with a
  current fixed default capacity of `1g`; a user-selectable `--size` flag is
  future work.
- The command adds `<name>/` to `.gitignore` in the resolved path when absent.
- Commented `.gitignore` rules and negated rules do not count as active
  protection for the folder mountpoint.
- A symlinked `.gitignore` is rejected instead of followed.
- If saving the encrypted registration fails before replacement, kinko
  leaves the updated `.gitignore` as it finds it. For an intact append,
  the error names the file and reports that manual cleanup is needed.
  A concurrent append or replacement stays intact.
- The command does not mount the folder.
- The registration and derived folder secret are bound to the resolved
  profile/path/name. Moving or renaming the project directory requires a future
  reattach/move workflow.

Output:

```text
folder added: private
```

#### `kinko folder unlock <name>`

Mount the encrypted folder so the plaintext directory appears in the project.

Examples:

```bash
kinko folder unlock private
```

Behavior:
- Requires an unlocked kinko session.
- Derives the backend secret from kinko key material and folder identity.
- Fails if the registered backend storage is missing instead of creating a new
  empty vault.
- Creates the mountpoint directory immediately before mounting when needed.
- Uses the OS default backend: `hdiutil` on macOS. Linux is intentionally
  unavailable for the current release and returns an unsupported-platform
  backend error.
- Fails if the folder has not been registered.
- Fails rather than mounting over unrelated content.
- Refuses to take ownership of an already-mounted folder.
- Serializes the status check and mount transition with a folder-scoped
  lifecycle lock, but does not hold that lock for the full foreground mount
  lifetime.
- Waits in the foreground after mounting and attempts a soft unmount when the
  command exits, including interrupt or terminate. A failed detach preserves
  the mount and mountpoint.
- After a successful detach or a failed attach, directory cleanup removes
  only an empty mountpoint that this command created and can still identify.
  It preserves existing directories, replacements, and newly added content.
- A later `kinko lock` while this command is running does not force-unmount the
  folder; the running folder command remains responsible for cleanup.

Output:

```text
folder unlocked: private
path: ./private
holding folder unlock; send interrupt or terminate to lock: private
```

After soft unmount, stdout includes a final lock message.

#### `kinko folder lock <name>`

Soft-unmount the plaintext folder.

Examples:

```bash
kinko folder lock private
```

Behavior:
- Performs normal detach/unmount only.
- Requires an unlocked kinko session to read encrypted folder registration
  metadata. If `kinko lock` was already run while a foreground `folder unlock`
  owner is active, exit or interrupt that owner process to trigger cleanup.
- Does not force detach busy filesystems.
- Serializes status-changing lock/unmount work with a folder-scoped lifecycle
  lock.
- If the backend reports busy, the command fails with guidance and leaves the
  mount intact so the user can close files and retry `kinko folder lock <name>`.
- Does not infer ownership of an existing mountpoint directory. Directory
  cleanup is performed by the foreground `folder unlock` owner only when that
  command created the mountpoint for its own mount lifecycle, and only if it is
  empty and still the same directory. Otherwise it stays.

#### `kinko folder remove <name>`

Remove a folder registration from encrypted config and delete its encrypted
backend storage by default.

Examples:

```bash
kinko folder remove private
kinko folder remove private --yes
kinko folder remove private --keep-storage
```

Behavior:
- Requires an unlocked kinko session.
- Refuses to remove a folder while the backend reports it as mounted.
- Removes the encrypted folder registration from config.
- Deletes encrypted storage under the kinko data directory unless
  `--keep-storage` is set.
- Prompts before deleting encrypted storage unless `--yes` is set.
- Serializes removal with folder unlock/lock status-changing operations through
  the folder-scoped lifecycle lock.

Output:

```text
folder removed: private
```

#### `kinko folder status [name]`

Show configured folder vaults and mount state.

Examples:

```bash
kinko folder status
kinko folder status private
```

Default text output lists names and states. JSON output can be added in a later
phase once the status schema is stable.

#### `kinko folder path <name>`

Print the plaintext mountpoint path for a currently mounted folder.

Examples:

```bash
kinko folder path private
```

Behavior:
- Succeeds only when the folder is registered and mounted.
- Prints the resolved mountpoint path.
- Does not unlock or mount by itself.

### `kinko backup <directory>`

Create a password-locked ZIP archive in the specified destination directory.
The archive contains the vault persistence artifacts needed to restore stored data, plus the bootstrap config file when present.

Examples:

```bash
kinko backup ./backups
printf '%s\n' "$KINKO_PASSWORD" | kinko backup ./backups --current-stdin
kinko backup ./backups --current-fd 3
```

Behavior:
- Requires the current password even if the vault is already unlocked.
- Does not require an active unlocked session; it authenticates directly against persisted vault metadata.
- Creates the destination directory if needed.
- Includes all regular persisted files under the kinko data directory, not only a fixed allowlist of known vault files.
- Excludes root `folders/` encrypted folder-vault storage. Folder vault backup
  is intentionally out of scope until a streaming/ZIP64 folder backup design
  exists.
- Produces a ZIP archive that standard PKZIP-compatible readers can open with the current vault password.
- Uses traditional PKZIP-compatible password protection for interoperability;
  treat the backup password as an access-control convenience, not the primary
  confidentiality boundary. The encrypted vault/config blobs remain the primary
  cryptographic boundary.
- Refuses to embed transient unlock state such as `lock/session.token`.
- Rejects symlinks and other non-regular filesystem entries in the backup source tree, including a symlinked bootstrap config path.
- Refuses destination directories inside the kinko data directory, including destinations that only resolve inside it through symlinks.
- Fails if a concurrent vault mutation is in progress.

Input modes:
- interactive prompt on TTY stdin
- `--current-stdin` for non-interactive stdin
- `--current-fd` for descriptor-based password input
- `--force-tty` to allow line-based interactive prompting when stdin is redirected

### `kinko restore <archive>`

Restore a vault from an archive produced by `kinko backup` into the target kinko data directory.

Examples:

```bash
kinko restore ./backups/kinko-backup-20260712T010203Z.zip
printf '%s\n' "$KINKO_PASSWORD" | kinko restore --current-stdin --kinko-dir /tmp/kinko-restore kinko-backup-20260712T010203Z.zip
kinko restore --include-bootstrap kinko-backup-20260712T010203Z.zip
```

Behavior:
- Refuses to run if the target kinko data directory already contains vault state; use a different `--kinko-dir` or run `kinko explosion` first.
- Verifies, before writing anything, that the supplied password unlocks the restored vault (DEK unwrap plus vault/config blob decrypt).
- The restored vault always starts in the LOCKED state; no session or lock state is restored. Run `kinko unlock` afterward.
- A restore also brings back the backed-up peer identity and list. This can
  reinstate revoked peers and duplicate the device identity onto a second
  machine. See [`kinko peer`](#kinko-peer).
- `--include-bootstrap` also refuses to overwrite an existing file at the `--config` path.
- Acquires the mutation lock on the target data directory before writing.
- Applies strict archive-format validation and rejects anything that does not match exactly what `kinko backup` produces, including hostile or malformed archives, as a policy failure.
- Requires the archive path to be a regular file; symlinks and directories are rejected.

Input modes:
- interactive prompt on TTY stdin (prompts "Backup password:")
- `--current-stdin` for non-interactive stdin
- `--current-fd` for descriptor-based password input
- `--force-tty` to allow line-based interactive prompting when stdin is redirected

Detailed design:
- `design-docs/specs/design-restore.md`

### `kinko set <key>=<value> [<key>=<value> ...]`

Create or update one or more secret values under the resolved profile/path scope.
`set` accepts `KEY=VALUE` assignments as arguments or via non-interactive stdin.

Examples:

```bash
kinko set DATABASE_URL='postgres://...'
kinko set OPENAI_API_KEY="$OPENAI_API_KEY" SENTRY_DSN="$SENTRY_DSN"
printf '%s\n' "API_KEY=abc" "DB_URL=postgres://..." | kinko set
```

Shared scope:
- `--shared` writes to vault-wide shared scope instead of repository-specific scope.
- Example: `kinko set --shared API_BASE_URL='https://example.com'`

### `kinko set-key <key> --value <value>`

Set one key at a time using explicit value input (`--value` or stdin).

Value normalization:
- `--value` preserves the provided argument exactly.
- stdin value mode reads one line and trims surrounding whitespace.

Shared scope:
- `--shared` writes the key to vault-wide shared scope.

### `kinko get <key>`

Read one secret value from resolved profile/path scope.
Default output is masked unless `--reveal` is explicitly set.

If the key is absent from the resolved scope (including shared fallback), return
exit status `1` and no value on stdout. A registered empty value is valid.

### `kinko show`

Show grouped key-value entries for resolved profile/path scope (current dir + selected profile).
Default output is masked; plaintext requires `--reveal`.

Default grouped sections:
- `# shared`
- `# path=<resolved path>`

Important semantics:
- No merge/override is applied between sections in output mode.
- Duplicate keys may appear in both sections.

Extended scope view:
- `--all-scopes` shows grouped entries for the current profile across all stored paths, plus shared scope.
- Intended as an inspection view; no cross-profile aggregation.
- Requires password verification before any output because it may display scopes outside the current directory, including when values are masked.
- A verified unlocked session alone is not enough for this command mode; the user must re-enter the vault password for the cross-scope display.
- Detailed format/semantics are documented in the dedicated `show --all-scopes` design spec.

Examples:

```bash
kinko show
kinko show --profile dev --path .
kinko show --reveal
kinko show --all-scopes
```

### `kinko delete <key>`

Delete a key from resolved profile/path scope.
`kinko delete --all` deletes all keys in the resolved scope.

Bulk delete authorization:
- `kinko delete --all` and `kinko delete --shared --all` ask for destructive confirmation before direct vault password verification in the interactive flow.
- If the user declines interactive confirmation, the command must preserve the existing aborted stdout, must not prompt for the vault password, and must leave vault data unchanged.
- If the user confirms, the command must verify the vault password before deleting keys.
- `--yes` skips only the destructive confirmation prompt; because there is no confirmation step, password verification remains required before loading, listing, or deleting target keys.
- Password prompts and authentication errors are written to stderr.
- Failed or canceled password verification must write no stdout and must leave vault data unchanged.
- Single-key delete behavior is unchanged and does not add this extra password verification requirement.

Shared scope:
- `kinko delete --shared <key>` deletes from shared scope.
- `kinko delete --shared --all` deletes all shared keys.

### `kinko copy local-to-local --from-path <dir> <key|*>`

Copy one key or every key from another local path scope in the selected profile into the current local profile/path scope.
The operation preserves source values and does not expose plaintext values in output.

Examples:

```bash
kinko copy local-to-local --from-path /work/project-a GITHUB_TOKEN
kinko copy local-to-local --from-path /work/project-a '*'
kinko copy local-to-local --from-path /work/project-a '*' --overwrite
```

Behavior:
- Source scope is the selected `profile` plus the normalized `--from-path` directory.
- Destination scope is the resolved current `profile` plus `path`.
- The key argument must be exactly one environment key or `*`.
- `*` selects all keys currently present in the source scope.
- The command requires an unlocked session and the normal vault mutation lock.
- If any selected destination local key already exists, the command fails without changing either scope unless `--overwrite` is set.
- Wildcard copy checks all selected keys before writing, so conflict failures do not partially copy non-conflicting keys.
- If the source key does not exist, or wildcard source scope is empty, the command fails without creating or changing destination data.
- Source keys are never deleted.
- Output must never include secret values.

### `kinko copy local-to-shared <key|*>`

Copy one key or every key from the current local profile/path scope into vault-wide shared scope while preserving the local source.

Examples:

```bash
kinko copy local-to-shared GITHUB_TOKEN
kinko copy local-to-shared '*'
kinko copy local-to-shared '*' --overwrite
```

Behavior:
- Source scope is the resolved current `profile` plus `path`.
- Destination scope is vault-wide `shared`.
- The key argument must be exactly one environment key or `*`.
- The command requires an unlocked session and the normal vault mutation lock.
- Destination shared keys are not replaced unless `--overwrite` is set.
- Wildcard copy fails without partial writes if any selected destination key already exists and `--overwrite` is absent.
- Source keys are never deleted.
- Output must never include secret values.

### `kinko copy shared-to-local <key|*>`

Copy one key or every key from vault-wide shared scope into the current local profile/path scope while preserving the shared source.

Examples:

```bash
kinko copy shared-to-local GITHUB_TOKEN
kinko copy shared-to-local '*'
kinko copy shared-to-local '*' --overwrite
```

Behavior:
- Source scope is vault-wide `shared`.
- Destination scope is the resolved current `profile` plus `path`.
- The key argument must be exactly one environment key or `*`.
- The command requires an unlocked session and the normal vault mutation lock.
- Destination local keys are not replaced unless `--overwrite` is set.
- Wildcard copy fails without partial writes if any selected destination key already exists and `--overwrite` is absent.
- Source keys are never deleted.
- Output must never include secret values.

### `kinko move local-to-shared <key>`

Move one key from the current local profile/path scope into vault-wide shared scope.
The operation transfers the existing plaintext value without exposing it in output.

Examples:

```bash
kinko move local-to-shared GITHUB_TOKEN
kinko move local-to-shared GITHUB_TOKEN --yes
kinko move local-to-shared GITHUB_TOKEN --overwrite --yes
```

Behavior:
- Source scope is the resolved current `profile` + `path`.
- Destination scope is vault-wide `shared`.
- Exactly one key is accepted per invocation.
- The command requires an unlocked session and the normal vault mutation lock.
- If the destination shared key already exists, the command fails without changing either scope unless `--overwrite` is set.
- If the source key does not exist in the current local scope, the command fails without creating or changing shared data.
- On success, the destination receives the same value and the source local key is deleted in the same persisted vault mutation.
- Missing or empty local path scopes are not created by this direction.
- Output must never include the secret value.

Confirmation:
- Interactive mode asks for confirmation before deleting the source key.
- `--yes` / `-y` skips only this confirmation prompt.
- No additional direct password re-entry is required beyond the existing unlocked-session requirement because this is a single-key mutation, matching `set` and single-key `delete` semantics.

### `kinko move shared-to-local <key>`

Move one key from vault-wide shared scope into the current local profile/path scope.
The operation transfers the existing plaintext value without exposing it in output.

Examples:

```bash
kinko move shared-to-local GITHUB_TOKEN
kinko move shared-to-local GITHUB_TOKEN --yes
kinko move shared-to-local GITHUB_TOKEN --overwrite --yes
```

Behavior:
- Source scope is vault-wide `shared`.
- Destination scope is the resolved current `profile` + `path`.
- Exactly one key is accepted per invocation.
- The command requires an unlocked session and the normal vault mutation lock.
- If the destination local key already exists, the command fails without changing either scope unless `--overwrite` is set.
- If the source shared key does not exist, the command fails without creating or changing local data.
- On success, the local destination receives the same value and the shared source key is deleted in the same persisted vault mutation.
- The local profile/path map is created only after the source key is found and destination conflict checks pass.
- Output must never include the secret value.

Confirmation:
- Interactive mode asks for confirmation before deleting the source key.
- `--yes` / `-y` skips only this confirmation prompt.
- No additional direct password re-entry is required beyond the existing unlocked-session requirement because this is a single-key mutation, matching `set` and single-key `delete` semantics.

### `kinko export <shell>`

Resolve profile/path and emit shell-specific export statements.

Supported shell names:
- `posix` (base renderer)
- `bash` (alias of `posix`)
- `zsh` (alias of `posix`)
- `sh` (alias of `posix`)
- `fish`
- `nushell` (alias of `nu`)

Examples:

```bash
eval "$(kinko export bash --profile default --path . --force --confirm=false)"
eval "$(kinko export zsh --path . --force --confirm=false)"
kinko export fish --path . --force --confirm=false | source
kinko export nu --path . --force --confirm=false
kinko export bash --exclude API_KEY,DB_URL --force --confirm=false
```

Export-specific flags:
- `--with-scope-comments` (default: true): include `# kinko:scope=...` marker comments
- `--exclude <k1,k2,...>`: exclude selected keys from export output (repeatable)

Security guardrails:
- TTY-only by default for plaintext-affecting export/reveal flows.
- Block pipe/redirection by default unless `--force` is explicitly set.
- Support optional confirmation prompt for TTY (`--confirm` true by default).
- Stdout includes scope comment blocks (`shared`, then repository-specific) and shell assignments.

Scope and precedence:
- Export emits shared keys and repository-specific keys for current `profile` + `path`.
- If the same key exists in both scopes, repository-specific assignment is emitted later and takes precedence.
- Keys listed in `--exclude` are removed from both scopes before rendering.

Detailed design:
- `design-docs/specs/design-export-exclude-keys.md`

### `kinko direnv export [shell]`

Export helper optimized for `direnv` `.envrc` usage.

Behavior:
- defaults shell to `bash`
- resolves scope path from `DIRENV_DIR` when available
  - trims leading `-` from `DIRENV_DIR`
  - if value points to a directory, uses that directory as `path`
  - if value points to a file, uses file parent directory as `path`
  - if value is missing/invalid, falls back to resolved global `--path`
- enforces non-interactive-safe export behavior internally
  - equivalent to `--force --confirm=false`
- supports same export formatting flags:
  - `--with-scope-comments`
  - `--exclude <k1,k2,...>` (repeatable)

Examples:

```bash
eval "$(kinko direnv export)"
eval "$(kinko direnv export bash --exclude AWS_SECRET_ACCESS_KEY)"
```

### `kinko hook enter|leave [shell]`

Emit shell code for directory lifecycle hooks. The initial supported shell is
`bash`; unsupported shell names fail with a usage error.

`kinko hook enter bash`:
- resolves the active profile and path using the normal global options
- applies non-interactive-safe export behavior internally
- emits a reserved `KINKO_HOOK_KEYS` variable containing only exported key names
- emits the resolved secret exports after the tracking variable
- excludes `KINKO_HOOK_KEYS` from vault-derived exports

`kinko hook leave bash`:
- does not read or unlock the vault
- validates names inherited through `KINKO_HOOK_KEYS`
- emits `unset` statements for every tracked key and the tracking variable
- emits only the tracking-variable unset when no active hook state exists

Examples:

```bash
eval "$(kinko --path "$MISE_PROJECT_ROOT" hook enter bash)"
eval "$(kinko hook leave bash)"
```

Lifecycle limitations:
- leaving unsets injected variables; it does not restore values that existed
  before entry
- nested hook activation replaces the prior tracking list
- callers must evaluate the emitted shell code in the current shell

Security requirements:
- enter output is plaintext-sensitive and follows the same safe
  non-interactive behavior as `direnv export`
- leave output contains names only and never secret values
- invalid or manipulated tracking names are rejected before rendering shell
  code

### `kinko import [shell]`

Parse shell-specific assignment content and import it into the resolved profile/path scope.
This command is the inverse of `kinko export`.

Supported shell names:
- `posix` (base parser)
- `bash` (alias of `posix`)
- `zsh` (alias of `posix`)
- `sh` (alias of `posix`)
- `fish`
- `nushell` (alias of `nu`)

Input:
- `--file <path>`: read content from file
- stdin pipe: read content from stdin when non-interactive
- `--file` and stdin pipe are mutually exclusive
- if stdin is TTY and `--file` is omitted, import fails with usage error
- when stdin pipe is used and interactive confirmation is enabled, prompt input must be read from `/dev/tty`
- if `/dev/tty` is unavailable in piped mode, import must fail with guidance to use `--yes`
- Posix-like parsers deliberately do not expand `$VAR` inside double-quoted
  input. This is safer than shell evaluation and keeps import parsing
  deterministic.
- Quoted shell values preserve leading and trailing whitespace inside the
  quotes. Parser whitespace around syntax tokens is ignored.

Confirmation and safety:
- Import confirmation is required by default.
- Confirmation shows keys only by default.
- `--confirm-with-values` can be used to include values in confirmation output.
- Parse errors must report line/context safely without printing secret values.
- For `--confirm-with-values`, value-bearing confirmation output on `stderr` follows sensitive-output guardrails:
  - non-TTY/redirected `stderr` is blocked unless `--force` is set
  - TTY output requires explicit confirmation

Import-specific flags:
- `--file <path>`: import source file path
- `--yes`: skip import confirmation flow (no prompts, no summary output)
- `--confirm-with-values`: show values in confirmation output (opt-in)
- `--allow-shared`: compatibility flag (shared scope markers are already allowed by default)

Flag precedence:
- `--yes` skips the entire import confirmation flow.
- global `--confirm` does not affect import behavior.

MVP accepted assignment formats:
- `posix`/`bash`/`zsh`/`sh`: `export KEY='value'`
- `fish`: `set -gx KEY 'value';`
- `nu`/`nushell`: `$env.KEY = "value"`

Error redaction contract:
- Parse errors include line number and reason category.
- Parse and validation errors must never include raw values or raw assignment lines.
- Import parser must not reuse raw-input error formatting patterns (for example `%q` with full assignment lines).

Examples:

```bash
kinko import bash --file ./secrets.export
kinko export bash | kinko import bash --yes
kinko import fish --file ./secrets.fish
```

### `kinko exec -- <command...>`

Run a child process with resolved secrets injected into environment variables without exporting to parent shell.

Select secrets with `--all` or `--env KEY[,KEY...]`. If any key explicitly
requested with `--env` is absent from the resolved secrets, return exit status
`1` before starting the child, even if the parent environment contains that key.
Registered empty values are valid. Local values take precedence over shared
values, and shared values provide fallback.

Examples:

```bash
kinko --profile dev --path . exec --all -- ./run-tests.sh
kinko exec --env API_KEY -- ./run-some.sh
```

### `kinko profile`

Manage profiles.

Implemented subcommands:
- `kinko profile list`

### `kinko path`

Manage path-scoped mappings and inspect path resolution.

Implemented subcommands:
- `kinko path prune-missing`

### `kinko path prune-missing`

Preview or prune stored local path scopes whose directories no longer exist.
This command is a local data maintenance command for repository/path-scoped vault entries only.
It never deletes vault-wide shared scope data.

Examples:

```bash
kinko path prune-missing
kinko path prune-missing --profile dev
kinko path prune-missing --all-profiles
kinko path prune-missing --yes
kinko path prune-missing --json
```

Scope selection:
- Default target is the selected profile (`--profile`, default `default`).
- `--all-profiles` scans path scopes in every stored profile.
- `--all-profiles` must not be combined with an explicitly supplied inherited `--profile`.
- Shared scope is out of scope and must not be listed as a prune candidate or deleted.
- `--path` is ignored for this command because the command operates over stored path scopes instead of the current resolved path.

Safety and authorization:
- Default mode is preview-only and deletes nothing.
- Destructive pruning requires explicit `--yes`; no mutation occurs without it.
- The command requires direct vault password verification before any profile/path-scope output, including preview output, because stored paths and key counts are vault metadata.
- A previously unlocked session is not sufficient for the cross-scope enumeration or destructive pruning authorization.
- `--yes` confirms only the prune operation; it does not skip or weaken password verification.

Output:
- Text preview reports each stale path scope as `profile`, `path`, and key count.
- Successful destructive output reports the same pruned profile/path scopes and a final total.
- `--json` emits machine-readable objects with `mode` (`preview` or `prune`), `profile`, `path`, `keyCount`, and aggregate totals.
- Secret values are never printed. Key names are not required for this command and should be omitted from default output.

Filesystem matching:
- A stored path scope is stale only when the normalized absolute stored path no longer exists as a directory at scan time.
- Existing files, broken symlinks, permission-denied paths, relative stored paths, and path normalization collisions are not pruned automatically; they are reported as skipped diagnostics.
- Symlinks are evaluated by their directory existence result after resolution. A symlink that resolves to an existing directory is not stale.

### `kinko config`

Read or edit encrypted configuration.

Implemented subcommands:
- `kinko config show`
- `kinko config set <key> <value>`

### Planned Commands

These commands are design ideas and are not shipped behavior yet:
- `kinko tui`
- `kinko config path`
- `kinko config edit`
- `kinko config export --format toml|json`
- `kinko profile create <name>`
- `kinko profile delete <name>`
- `kinko profile rename <old> <new>`
- `kinko path list`
- `kinko path show --path <dir>`

### `kinko doctor`

Run local diagnostics: permissions, lock-state health, config validity, vault integrity.

Current diagnostics include:
- Warn when `meta.v1.json` has no `machine_id` and direct the user to
  `kinko migration`; the warning disappears after successful migration.
- Warn when `meta.v1.json` has no `session_key_source`, which identifies
  pre-migration session metadata. Users should unlock once with a current
  release, rotate the vault password, and treat old `meta.v1.json` backups as
  sensitive.

## Persistent Flags

| Flag | Type | Default | Description |
|------|------|---------|-------------|
| `--profile` | string | `default` | Profile name |
| `--path` | string | current directory | Logical path scope for key lookup |
| `--kinko-dir` | string | `KINKO_DATA_DIR`, bootstrap `kinko_dir`, or `~/.local/kinko` | Data directory. An explicit flag or `KINKO_DATA_DIR` always wins over the bootstrap config for the current invocation, but `kinko init` never uses it to rewrite an existing config that already points at a different directory (see `kinko init` above). |
| `--config` | string | `~/.config/kinko/bootstrap.toml` | Bootstrap config path |
| `--keychain-preflight` | enum | `required` | Keychain preflight mode: `required`, `best-effort`, or `off` |
| `--force` | bool | `false` | Override non-TTY / redirection guardrails |
| `--confirm` | bool | `true` | Require confirmation on sensitive TTY output |

## Command-Local Flags

| Command | Flags |
|---------|-------|
| `unlock` | `--timeout`, `--permanent` |
| `get`, `show` | `--reveal` |
| `show` | `--all-scopes` |
| `path prune-missing` | `--all-profiles`, `--yes`/`-y`, `--json` |
| `backup` | `--dest-path`, `--current-stdin`, `--current-fd`, `--force-tty` |
| `restore` | `--current-stdin`, `--current-fd`, `--force-tty`, `--include-bootstrap` |
| `export`, `direnv export` | optional shell argument, `--shared-only`, `--with-scope-comments`, `--exclude` |
| `import` | optional shell argument, `--file`, `--yes`/`-y`, `--confirm-with-values`, `--allow-shared` |
| `exec` | `--all`, `--env` |
| `password change` | `--current-stdin`, `--new-stdin`, `--current-fd`, `--new-fd`, `--force-tty` |
| `migration` | `--yes`/`-y`, `--json` |
| `sync push`, `sync pull` | `--provider`, `--dry-run`, selectors/exclusions, `--shared`, `--map-path`, `--progress`, `--json` |
| `sync push` with iroh | `--to NAME`, `--timeout DURATION` |
| `sync pull` with iroh | `--from TICKET`, `--timeout DURATION`, `--on-conflict`, `--resolve` |
| `sync push`, `sync pull` with BWS | `--project-id`, `--on-conflict`, `--resolve`, `--delete`, BWS runtime/transport flags, retry/resume flags |
| `sync bootstrap` | push/pull common flags, `--from-machine-id`, `--merge`, `--yes`/`-y` |
| `sync status` | selectors/exclusions, `--online`, BWS runtime flags, `--json` |
| `sync reset` | selectors/exclusions, `--checkpoint`, `--baseline`, `--yes`/`-y`, `--json` |
| `sync reconcile` | selectors/exclusions, `--upgrade-metadata`, `--yes`/`-y`, `--json` |
| `sync prune` | selectors/exclusions, `--machine-id`, `--ack-retired-machine`, repeatable `--secret-id`, `--ack-malformed`, `--prune-empty-scopes`, `--yes`/`-y`, `--json` |
| `doctor` BWS mode | `--provider=bws`, `--online`, `--check-write`, `--yes`/`-y`, `--json` |
| `folder remove` | `--keep-storage`, `--yes`/`-y` |

### Environment Variables

The `KINKO_BWS_*` variables apply only to the `bws` provider.

| Variable | Required | Default | Description |
|----------|----------|---------|-------------|
| `KINKO_PROFILE` | No | `default` | Default profile override |
| `KINKO_PATH` | No | current directory | Default path override |
| `KINKO_DATA_DIR` | No | `~/.local/kinko` | Data directory override |
| `KINKO_CONFIG` | No | `~/.config/kinko/bootstrap.toml` | Bootstrap config override |
| `KINKO_KEYCHAIN_PREFLIGHT` | No | `required` | Keychain preflight mode override |
| `KINKO_BWS_ACCESS_TOKEN` | For BWS sync unless stored as a shared secret | - | Token supplied only to the selected isolated provider transport |
| `KINKO_BWS_PROJECT_ID` | No | encrypted config or sole project | BWS project id override |
| `KINKO_BWS_ORGANIZATION_ID` | No | encrypted config or BWS config file | BWS organization id override |
| `KINKO_BWS_BIN` | No | `bws` from `PATH` | BWS executable path or name |
| `KINKO_BWS_CONFIG_FILE` | No | encrypted config or BWS default | Explicit BWS config file; parent `BWS_CONFIG_FILE` is ignored |
| `KINKO_BWS_PROFILE` | No | encrypted config or BWS default | Explicit BWS config profile; parent `BWS_PROFILE` is ignored |
| `KINKO_BWS_SERVER_URL` | No | encrypted config or BWS default | Explicit BWS endpoint; parent `BWS_SERVER_URL` is ignored |

## Integration Use Cases

### Use Case 1: direnv integration

Goal:
- Run `kinko` inside `.envrc` and load secrets into direnv-managed environment.

Example `.envrc`:

```bash
export KINKO_PROFILE=default
KINKO_SCOPE_DIR="${DIRENV_DIR#-}"
export KINKO_DATA_DIR="${KINKO_SCOPE_DIR}/.direnv/kinko"
eval "$(kinko direnv export)"
```

Operational notes:
- `kinko direnv export` output remains machine-parseable export assignments.
- `direnv` is non-interactive; the command applies safe non-interactive defaults internally.
- `direnv` users should run `kinko unlock` before entering directory (or use short-lived unlock flow).

### Exit Codes

| Code | Meaning |
|------|---------|
| 0 | Success |
| 1 | Command failure, including usage errors without a specific status |
| 10 | Authentication failed |
| 11 | Policy validation failed |
| 12 | Lock conflict or concurrent mutation |
| 13 | Persistence or I/O failure |
| 14 | Metadata or KDF validation failure |
| 15 | Synchronization conflict |
| 16 | Remote provider, peer helper, or peer transfer failure |

Command handlers return a status through `src/fault`. Unclassified failures
return `1`. `kinko exec` propagates a non-zero child exit status.

Current command-specific structured mappings:

| Command | Condition | Exit code |
|---------|-----------|-----------|
| `password change` | Current password authentication failure | `10` |
| `password change` | New password policy failure | `11` |
| `password change` | Mutation lock conflict | `12` |
| `password change` | Persistence / I/O failure | `13` |
| `password change` | Metadata/KDF validation failure | `14` |
| `migration` | Current password authentication failure | `10` |
| `migration` | Invalid metadata policy failure | `11` or `14` |
| `migration` | Mutation lock conflict | `12` |
| `migration` | Metadata persistence / I/O failure | `13` |
| `sync push` / `sync pull` | Current password authentication failure | `10` |
| `sync push` / `sync pull` | Policy, project, scope, or remote metadata validation | `11` |
| `sync push` / `sync pull` | Mutation lock conflict | `12` |
| `sync push` / `sync pull` | Local persistence / I/O failure | `13` |
| `sync push` / `sync pull` | Invalid encrypted metadata or sync state | `14` |
| `sync push` / `sync pull` | Divergent values or deletion conflict | `15` |
| `sync push` / `sync pull` with BWS | Missing/failing/timed-out provider or invalid JSON | `16` |
| `sync push` / `sync pull` with iroh | Missing, incompatible, or failing helper, timeout, refused connection, or failed transfer | `16` |
| `unlock` | Current password authentication failure | `10` |
| `unlock` | Invalid arguments / timeout policy failure | `11` |
| `unlock` | Session/keychain persistence / I/O failure | `13` |
| `backup` | Current password authentication failure | `10` |
| `backup` | Mutation lock conflict | `12` |
| `backup` | Invalid destination policy | `11` |
| `backup` | Persistence / I/O failure | `13` |
| `restore` | Invalid arguments / mixed password modes | `11` |
| `restore` | Target vault already exists / bootstrap overwrite | `11` |
| `restore` | Malformed or disallowed archive structure | `11` |
| `restore` | Wrong password (check byte/CRC/DEK unwrap auth failure) | `10` |
| `restore` | Mutation lock conflict | `12` |
| `restore` | File read/write failures | `13` |
| `restore` | Restored metadata fails safety validation | `14` |
| `export` | Invalid shell / exclude / sensitive-output policy failure | `11` |
| `export` | Session/vault/output I/O failure | `13` |
| `import` | Invalid shell / input / confirmation policy failure | `11` |
| `import` | Mutation lock conflict | `12` |
| `import` | File/vault/session persistence / I/O failure | `13` |
| `delete --all` | Current password authentication failure | `10` |
| `delete` / `delete --all` | Mutation lock conflict | `12` |
| `delete` / `delete --all` | Persistence / I/O failure | `13` |
| `folder add/unlock/lock/remove/status/path` | Validation / state policy failure | `11` |
| `folder add/unlock/lock/remove/status/path` | Mutation or lifecycle lock conflict | `12` |
| `folder add/unlock/lock/remove/status/path` | Storage/backend/config I/O failure | `13` |
| `exec` | Child process exits non-zero | Child exit code |

No additional command-specific structured mappings are currently planned for
this P4 pass.

---
