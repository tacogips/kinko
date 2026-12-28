# Go to Odin parity matrix

[Plan and common acceptance gates](odin-migration.md) · `main@0e4fdef808ce58b7e00465ebe05493baca3dd712` · 2026-12-27

**P** pending, **I** partial, **V** verified, **D** justified decision. The area names the design, the package the [work package](odin-migration.md#implementation-packages) that delivers and tests the row. IDs stay fixed across iterations. C covers command behaviour and flags, E process contracts, F formats, D delivery, X deviations and new obligations, G production files and T suites. Tnn:line identifies a case in its suite. Iteration 1 tracks 893 rows, 874 from the inventory and 19 from the contract, each with one package. V requires passing evidence for every listed obligation. D requires the design section, reason, impact and evidence.

Package acceptance follows the [dispatch manifest](odin-migration-packages.json). All 18 packages passed dedicated review and combined iteration 1 verification. Partial rows include the deferred native and hosted checks and the open audit items below.

## Commands and flags

The command column gives paths after `kinko` or names a shared flag set. Map each to the same spelling in the typed `src/cli` slap tree and the named handler. Parent rows include no-argument help and unknown-child behaviour. G (C01) applies at the root and every depth. S applies to **each** of the seven sync leaves, including flags parsed but unused by that leaf. An empty flags cell means only inherited/help flags. Check group and leaf help, aliases, placement, `--name=value`, explicit false, repeats, empty strings, `--` and errors against public dispatch. Preserve Go's actual operand validation even where usage is stricter.

| ID | Command or set | Operands and local flags | Odin target / required observation | Area | Package | State |
|---|---|---|---|---|---|---|
| C01 | G | --profile, --path, --kinko-dir, --config, --keychain-preflight, --force, --confirm | cli.global_options, preflight required/best-effort/off, force false, confirm true. Public command coverage (I102, I103). | cli-delivery | cli | V |
| C02 | root | --help, -h | cli.root, no args show help, no default completion command (I18, I25) | cli-delivery | cli-parser | V |
| C03 | help | [command ...] | cli.help, nested topics and unknown names, check Cobra-generated behaviour (I18, I25) | cli-delivery | cli-parser | V |
| C04 | __complete | [words ...] PREFIX | cli.complete, hidden, description after tab, directive on stdout and diagnostic on stderr (I18, I25) | cli-delivery | cli-parser | V |
| C05 | __completeNoDesc | [words ...] PREFIX | cli.complete, hidden, omit descriptions and retain directive (I18, I25) | cli-delivery | cli-parser | V |
| C06 | version |  | cli.version, trimmed build version or dev. Public command coverage (I102, I103). | cli-delivery | cli | V |
| C07 | init |  | admin.init, guarded reinitialization and bootstrap. Public command coverage (I102, I103). Handler checks cover concurrent initialization and the locked artifact recheck (I86, I87). | session-admin | admin | V |
| C08 | unlock | --timeout DURATION, --permanent | admin.unlock, 9h default, explicit timeout excludes permanent. Handler checks passed. Public command coverage (I102, I103). | session-admin | admin | V |
| C09 | lock |  | admin.lock, unlink before best-effort cleanup. Public command coverage (I102, I103). | session-admin | admin | V |
| C10 | status |  | admin.status, locked, local auto-lock time or permanent. Public command coverage (I102, I103). | session-admin | admin | V |
| C11 | password |  | cli.password. Public command coverage (I102, I103). | session-admin | admin | V |
| C12 | password change | --current-stdin, --new-stdin, --current-fd N, --new-fd N, --force-tty | admin.password_change, distinct sources, FD default -1. Handler checks passed. Public command coverage (I102, I103). | session-admin | admin | V |
| C13 | migration | --yes / -y, --json | admin.migration, preview/apply assign-machine-id. Handler checks passed. Public command coverage (I102, I103). | session-admin | admin | V |
| C14 | doctor |  | admin.doctor, metadata and active token warnings. Public command coverage (I102, I103). | session-admin | admin | V |
| C15 | doctor | --provider bws, --online, --check-write, --yes / -y, --json | bws.doctor, provider flag validation, write canary. Direct provider doctor checks passed with fake BWS. Public command coverage (I102, I103). | bws | bws | V |
| C16 | config |  | cli.config. Public command coverage (I102, I103). | session-admin | admin | V |
| C17 | config show |  | admin.config_show, sorted K=V. Public command coverage (I102, I103). | session-admin | admin | V |
| C18 | config set | KEY VALUE | admin.config_set, lock and retain unrelated entries. Handler checks passed. Public command coverage (I102, I103). | session-admin | admin | V |
| C19 | explosion |  | admin.explosion, verified password, mount check, confirmation, token, locked recheck. Public command coverage (I102, I103). Handler checks cover metadata and mount revalidation, session lock contention and purge (I86, I87). | session-admin | admin | V |
| C20 | set | [KEY=VALUE ...], --shared | secrets.set, stdin and assignment diagnostics. Handler checks passed. Public command coverage (I102, I103). | secrets-shell | secrets-shell | V |
| C21 | set-key | KEY, --shared, --value VALUE | secrets.set_key, distinguish absent from empty. Handler checks passed. Public command coverage (I102, I103). | secrets-shell | secrets-shell | V |
| C22 | get | KEY, --reveal | secrets.get, masked default, absent returns 1 with empty stdout. Handler checks passed. Public command coverage (I102, I103). | secrets-shell | secrets-shell | V |
| C23 | show | --reveal, --all-scopes | secrets.show, sorted, reauthenticate all scopes, detect aliases. Handler checks passed. Public command coverage (I102, I103). | secrets-shell | secrets-shell | V |
| C24 | delete | [KEY], --shared, --all, --yes / -y | secrets.delete_secret, confirm before bulk password check. Handler checks passed. Public command coverage (I102, I103). | secrets-shell | secrets-shell | V |
| C25 | copy |  | cli.copy. Public command coverage (I102, I103). | secrets-shell | secrets-shell | V |
| C26 | copy local-to-local | KEY or *, --from-path DIR, --overwrite | secrets.copy, collision preflight. Handler checks passed. Public command coverage (I102, I103). | secrets-shell | secrets-shell | V |
| C27 | copy local-to-shared | KEY or *, --overwrite | secrets.copy. Handler checks passed. Public command coverage (I102, I103). | secrets-shell | secrets-shell | V |
| C28 | copy shared-to-local | KEY or *, --overwrite | secrets.copy. Handler checks passed. Public command coverage (I102, I103). | secrets-shell | secrets-shell | V |
| C29 | move |  | cli.move. Public command coverage (I102, I103). | secrets-shell | secrets-shell | V |
| C30 | move local-to-shared | KEY, --overwrite, --yes / -y | secrets.move. Handler checks passed. Public command coverage (I102, I103). | secrets-shell | secrets-shell | V |
| C31 | move shared-to-local | KEY, --overwrite, --yes / -y | secrets.move. Handler checks passed. Public command coverage (I102, I103). | secrets-shell | secrets-shell | V |
| C32 | profile |  | cli.profile. Public command coverage (I102, I103). | secrets-shell | secrets-shell | V |
| C33 | profile list |  | secrets.profile_list, sorted stored names. Public command coverage (I102, I103). | secrets-shell | secrets-shell | V |
| C34 | path |  | cli.path. Public command coverage (I102, I103). | secrets-shell | secrets-shell | V |
| C35 | path prune-missing | --all-profiles, --yes / -y, --json | secrets.prune_missing, explicit profile conflict, preview/apply. Handler checks passed. Public command coverage (I102, I103). | secrets-shell | secrets-shell | V |
| C36 | export | [shell], --with-scope-comments, --shared-only, --exclude CSV | shell.export_scopes, posix default, comments on, repeatable denylist. Handler checks passed. Public command coverage (I102, I103). | secrets-shell | secrets-shell | V |
| C37 | import | [shell], --file PATH, --yes / -y, --confirm-with-values, --allow-shared | shell.import_scopes, posix default, shared on, disclosure gates. Handler checks passed. Public command coverage (I102, I103). | secrets-shell | secrets-shell | V |
| C38 | direnv |  | cli.direnv. Public command coverage (I102, I103). | secrets-shell | secrets-shell | V |
| C39 | direnv export | [shell], --with-scope-comments, --shared-only, --exclude CSV | shell.direnv_export, bash default, noninteractive, repeatable exclusions. Handler checks passed. Public command coverage (I102, I103). | secrets-shell | secrets-shell | V |
| C40 | hook |  | cli.hook. Public command coverage (I102, I103). | secrets-shell | secrets-shell | V |
| C41 | hook enter | [shell] | shell.hook_enter, Bash only, validated tracking. Handler checks passed. Public command coverage (I102, I103). | secrets-shell | secrets-shell | V |
| C42 | hook leave | [shell] | shell.hook_leave, Bash only, no vault preflight. Handler checks passed. Public command coverage (I102, I103). | secrets-shell | secrets-shell | V |
| C43 | exec | --all or --env CSV, -- COMMAND [ARGS...] | shell.exec, stop flag parsing at child, preserve child exit. Handler checks passed. Public command coverage (I102, I103). | secrets-shell | secrets-shell | V |
| C44 | folder |  | cli.folder. Public command coverage (I102, I103). | folder-archive | folder | V |
| C45 | folder add | NAME | folder.add, gitignore and storage rollback. Handler checks passed. Public command coverage (I102, I103). | folder-archive | folder | V |
| C46 | folder unlock | NAME, --hold | folder.unlock, hidden compatibility flag, foreground owner. Handler checks passed. Public command coverage (I102, I103). | folder-archive | folder | V |
| C47 | folder lock | NAME | folder.lock, unmount and preserve mountpoint. Handler checks passed. Public command coverage (I102, I103). | folder-archive | folder | V |
| C48 | folder remove | NAME, --keep-storage, --yes / -y | folder.remove, registration versus storage. Handler checks passed. Public command coverage (I102, I103). | folder-archive | folder | V |
| C49 | folder status | [NAME] | folder.status, exact mount identity. Handler checks passed. Public command coverage (I102, I103). Malformed array diagnostics differ from Go (I134). | folder-archive | folder | I |
| C50 | folder path | NAME | folder.path, mounted path. Handler checks passed. Public command coverage (I102, I103). | folder-archive | folder | V |
| C51 | backup | [directory], --dest-path DIR, --current-stdin, --current-fd N, --force-tty | archive.backup, default ., exclusive destination forms. Backup handler, Go interchange and backing allocator cleanup passed. Public command coverage (I102, I103). | folder-archive | archive | V |
| C52 | restore | ARCHIVE, --include-bootstrap, --current-stdin, --current-fd N, --force-tty | archive.restore, no overwrite. Restore handler, file-operation faults, marker-order mutants and backing allocator cleanup passed. Public command coverage (I102, I103). | folder-archive | archive | V |
| C53 | sync |  | cli.sync. Public command coverage (I102, I103). | cli-delivery | cli | V |
| C54 | S selection | --select-profile, --select-path, --select-key, --exclude-profile, --exclude-path, --exclude-key, --map-path, --shared | cli.sync_selector, repeat first seven, shared include/exclude/only, logical:/local: and glob:. Public command coverage (I102, I103). | cli-delivery | cli | V |
| C55 | S policy | --on-conflict, --resolve, --delete | cli.sync_policy, fail/local/remote/skip, repeated ID=resolution, auto/keep/confirm, force conflicts. Public command coverage (I102, I103). | cli-delivery | cli | V |
| C56 | S provider | --bws-config-file, --bws-profile, --bws-server-url, --bws-transport, --allow-secret-argv | cli.sync_provider, auto or acknowledged cli-legacy, both flags required for legacy value writes. Public command coverage (I102, I103). | cli-delivery | cli | V |
| C57 | S execution | --max-retries, --retry-max-delay, --resume, --progress | cli.sync_execution, 5 retries, 30s cap, auto/require/never, auto/plain/none/jsonl. Public command coverage (I102, I103). | cli-delivery | cli | V |
| C58 | sync status | S, --provider, --online, --json | run.sync_status, local or provider drift. The offline handler accepts another provider's flags when --provider is omitted and rejects them when an incompatible provider is named (I68). Public command coverage (I102, I103). | sync-run | sync-run | V |
| C59 | sync push | S, --provider, --project-id, --dry-run, --json, --yes / -y | run.sync_direction, secure dispatch even with no optional flags. Handler checks passed. Public command coverage (I102, I103). | sync-run | sync-run | V |
| C60 | sync pull | S, --provider, --project-id, --dry-run, --json, --yes / -y | run.sync_direction, preflight before local commit. Handler checks passed. Public command coverage (I102, I103). | sync-run | sync-run | V |
| C61 | sync bootstrap | S, --provider, --project-id, --from-machine-id, --merge, --yes / -y, --json | sync.bootstrap, pinned read-only source. Handler checks passed. Public command coverage (I102, I103). | sync-run | sync-run | V |
| C62 | sync reset | S, --provider, --baseline, --checkpoint, --yes / -y, --json | sync.reset, preserve ownership. The offline handler accepts another provider's flags when --provider is omitted and rejects them when an incompatible provider is named (I68). Public command coverage (I102, I103). | sync-run | sync-run | V |
| C63 | sync reconcile | S, --provider, --project-id, --upgrade-metadata, --yes / -y, --json | sync.reconcile, exact adoption or staged upgrade. Handler checks passed. Public command coverage (I102, I103). | sync-run | sync-run | V |
| C64 | sync prune | S, --provider, --project-id, --machine-id, --ack-retired-machine, --secret-id, --ack-malformed, --prune-empty-scopes, --yes / -y, --json | sync.prune, repeated exact IDs, ownership and acknowledgement checks. Handler checks passed. Public command coverage (I102, I103). | sync-run | sync-run | V |

The isolated oracle returns exit 0 for both hidden completion requests with prefix `ver`, suggesting `version` and directive `:4`. The visible `completion` command is disabled and returns exit 1. Check completion across the full command tree. Version and help bypass vault validation. Backup, restore, doctor and migration use option finalization without the extra bootstrap validation pass. Hook leave bypasses preflight.

## Environment and process contracts

| ID | Go inputs or outputs | Odin counterpart and comparison | Area | Package | State |
|---|---|---|---|---|---|
| E01 | KINKO_PROFILE, KINKO_PATH, KINKO_DATA_DIR, KINKO_CONFIG, KINKO_KEYCHAIN_PREFLIGHT | cli.defaults, explicit flags then nonempty env, bootstrap for implicit data dir, then platform defaults. Profile default `default`, path cwd. Test implicit paths via injected options only (I102, I103) | cli-delivery | cli | V |
| E02 | KINKO_PASSWORD_FD_TIMEOUT | input.read_change, input.read_fd, default 5s, invalid fallback and 4096-byte gate. Unix timeout and size limits and invalid-setting fallback passed. Native Linux execution remains open (I18, I24) | session-admin | input | I |
| E03 | stdin, TTY, stdout, stderr | Native Darwin stream, prompt and closed-stream checks passed (I23, I24, I103). Native Linux console checks remain open. | cli-delivery | foundation | I |
| E04 | ExitCode | `src/fault/fault.odin` I5 covers fault and exit status mapping. I18 and I23 cover process status decoding and exit text. Fault and child exit status propagated through production dispatch (I102, I103). | cli-delivery | foundation | V |
| E05 | DIRENV_DIR, KINKO_HOOK_KEYS | shell.scope, explicit path beats valid direnv file/directory then fallback. Bash cleanup validates, deduplicates, sorts and unsets tracking. Direct shell and child-helper tests passed. Direct shell tests and public direnv and hook dispatch passed (I102, I103). | secrets-shell | secrets-shell | V |
| E06 | Inherited exec environment | shell.exec, overlay selected values only, inherited names cannot satisfy missing selections. Direct shell and child-helper tests passed. Direct child-helper tests and public exec environment comparisons passed (I102, I103). | secrets-shell | secrets-shell | V |
| E07 | KINKO_BWS_ACCESS_TOKEN, KINKO_BWS_BIN, BWS_ACCESS_TOKEN | bws.client, KINKO env before same shared key, override binary, ignore ambient BWS token with notice, child only receives selected token. Token precedence, child isolation and ambient-token notice passed against the fake provider (I41). | bws | bws | V |
| E08 | KINKO_BWS_CONFIG_FILE, KINKO_BWS_PROFILE, KINKO_BWS_SERVER_URL, KINKO_BWS_ORGANIZATION_ID, KINKO_BWS_PROJECT_ID | bws.config, applicable flag then env then encrypted setting then profile/default, unique project fallback where supported. Config precedence and endpoint identity passed against the Go-derived fixtures (I41). | bws | bws | V |
| E09 | HOME, BWS_CONFIG_FILE, BWS_PROFILE, PATH, TMPDIR, LANG, LC_ALL, LC_CTYPE, SSL_CERT_FILE, SSL_CERT_DIR | bws.adapter, temporary home and pinned config/profile, allowlisted pass-through only, cleanup and redaction. Private home, environment filtering and cleanup passed on Darwin. Native Linux still needs verification (I41). | bws | bws | I |
| E10 | bws auto and cli-legacy | bws.transport, separate read/delete/value capabilities. Go legacy create/edit needs both acknowledgements and version 2.0.0. Require Go's warning. No other value-bearing child argv path. Fake only, no live values. Consent, exact version, one warning and capture behavior passed in the fake suite and model replay (I41). | bws | bws | V |
| E11 | KINKO_TEST_REAL_BWS, KINKO_TEST_BWS_ACCESS_TOKEN, KINKO_TEST_BWS_PROJECT_ID | bws fixture, no host lookup or network. Port ownership snapshot, cleanup manifest and assertions to synthetic fake, document live-test decision. The fake provider ports ownership, manifest and cleanup assertions. The design excludes live service access (I41). | bws | bws | D |

## Persistent formats and interchange

Relative paths use the selected data root unless otherwise stated. Verify read and write in both directions where writable. Compare ordered Go struct fields, sorted map keys, compact versus indented encoding, omitempty, HTML and Unicode escaping, null/empty and final newline at every JSON boundary. Check ciphertext by authenticated cross-read and fixed Go vectors. Preserve opaque embedded strings during unrelated edits.

| ID | Artifact at main | Odin owner and exact comparison points | Area | Package | State |
|---|---|---|---|---|---|
| F01 | `--config` / bootstrap.toml | storage.bootstrap, sole kinko_dir key, quoted Go %q with LF, comments, escapes, invalid/sensitive keys, existing different target (I18) | vault | vault | V |
| F02 | data root, vault/, lock/ | storage.layout, private directories and regular files, incomplete layout rejection and purge allowlist. Native Darwin layout and purge checks passed. Native Linux filesystem checks remain open (I18) | vault | vault | I |
| F03 | vault/.kinko-vault-marker | vault.init, literal `kinko-vault-v1` plus LF (I18) | vault | vault | V |
| F04 | vault/meta.v1.json | vault.meta, two-space indented v1, salt_password_b64, wrapped_dek_pass_b64, session_pub_key_b64, enc_session_priv_key_b64, optional session_key_source, kdf_params_password, updated_at UTC RFC3339, machine_id absent or 16 lowercase hex (I18) | vault | vault | V |
| F05 | kdf_params_password | vault.kdf, algorithm argon2id, time/memory KiB/threads/key_len defaults 3/65536/1/32, positive caps 10/1048576/16, key length 32, legacy defaults and change floors, 16-byte generated salt (I18) | vault | vault | V |
| F06 | encryptedBlob and nested metadata strings | vault.blob, compact nonce_b64, ciphertext_b64 with tag, optional aad_b64, standard base64, AES-GCM, legacy omitted AAD. Wrapped DEK and private key are JSON strings containing encoded objects (I18) | vault | vault | V |
| F07 | AEAD domains | vault.context, `kinko.wrapped_dek_pass.v1`, `kinko.session_priv_key.v1`, `kinko.vault_data.v1`, `kinko.config.v1`, `kinko.session_dek.v1`, reject mismatch (I18) | vault | vault | V |
| F08 | vault/vault.v1.bin | vault.data, blob around profiles → paths → string pairs and optional shared string map, normalize nil maps (I18) | vault | vault | V |
| F09 | vault/config.v1.bin | vault.config, blob around string map including embedded JSON strings. Retain unrecognized keys (I18) | vault | vault | V |
| F10 | lock/session.token | session.token, payload_b64 and sig_b64, Ed25519 over ordered expires_at_unix, optional permanent, enc_dek string. Permanent requires zero expiry, bounded requires positive future. Go token byte vectors, expiry verification and oracle doctor diagnostics passed. Expiry cleanup preserves a concurrent refresh (I86, I87). | session-admin | session | V |
| F11 | OS wrap item | session.store, service `kinko-session-wrap`, account `kinko-session-wrap:` + hex SHA256 of `kinko.session.wrap.account.v1:` + clean data path + `:` + session_pub_key_b64. 32-byte key as standard base64, match keyring backend wrappers and temporary probe lifecycle. Account names and the injected macOS runner passed. Darwin arm64 exercised the real store across binaries (I103, I122). Native Linux Secret Service remains open (D03). | session-admin | session | I |
| F12 | vault/.mutation.lock and .takeover | storage.lock, exclusive lock with indented pid/hostname/created_at JSON plus LF, empty exclusive takeover intent, serialized stale takeover and recheck. Darwin lock exchange with Go and both Quint lock and takeover replays passed. Native Linux lock verification remains open (I18) | vault | vault | I |
| F13 | sibling `*.tmp` | storage.replace, private same-dir temporary, file sync, close, rename, directory sync, cleanup. Darwin replacement and injected faults passed. Native Linux replacement verification remains open (I18) | vault | vault | I |
| F14 | shell files and pipes | shell.codec, posix/sh/bash/zsh, fish, nu/nushell, `kinko:scope=shared` and `kinko:scope=repo` markers, assignment quoting, escaping and multiline parsing (I18) | secrets-shell | shell-codec | V |
| F15 | config key `folders.v1` | folder.records, nested folders array, name/profile/path/backend/folder_id/created_at/updated_at, sort and preserve, provide purge guard. Darwin handler checks and cross-binary restore of records without image storage passed (I62, I103). Malformed array diagnostics differ from Go (I134). | folder-archive | folder | I |
| F16 | folders/`<id>`/meta.json | folder.storage, indented format_version 1, backend, folder_id, created_at, updated_at. ID from NUL-joined kinko.folder.v1, profile, cleaned path, name via SHA256 hex. Darwin handler, storage and image checks passed (I62). | folder-archive | folder | V |
| F17 | folders/`<id>`/macos.sparsebundle | folder.darwin, APFS sparsebundle, AES-256, derived HMAC-SHA256 kinko.folder.secret.v1 input and raw standard base64, stdinpass, exact canonical mount checks. Darwin handler, storage and image checks passed (I62). | folder-archive | folder | V |
| F18 | lock/folder-`<id>`.lifecycle.lock and .takeover | folder.lifecycle, same metadata lock protocol, validate single component before access. Darwin handler, storage and image checks passed (I62). Darwin amd64 lifecycle checks remain open under D02. | folder-archive | folder | I |
| F19 | project .gitignore and mountpoint | folder.registration, escaped entries, preserve existing mode and empty directories, preserve concurrent edits and report manual cleanup for possible residual appends (V12). Darwin handler, storage and image checks passed (I62). | folder-archive | folder | V |
| F20 | kinko-backup-YYYYMMDDTHHMMSSZ.zip | archive.zip, UTC name, classic encrypted ZIP Store, ZipCrypto header, CRC, DOS timestamps, local/central agreement, reject ZIP64, traversal and duplicate names. Odin and Go exchanged locked-vault ZIP archives. The reader matched 60,000 results across 3,159 distinct changed inputs (I52). | folder-archive | archive | V |
| F21 | kinko-backup/manifest.json | archive.manifest, two-space indented version 1, created_at_utc, bootstrap_present, files excluding manifest, exact membership. Manifest bytes, required entries, duplicate entries and legacy Windows separators passed (I41). | folder-archive | archive | V |
| F22 | kinko-backup/vault/ and kinko-backup/config/`<basename>` | `src/archive/backup.odin` and `src/archive/restore.odin`. Vault and bootstrap bytes exchanged in both orders. A folder record survives an Odin backup and restore while image storage and locks are omitted (I52, I62). | folder-archive | archive | V |
| F23 | vault/`<name>`.*.restore-tmp and restored bootstrap | archive.stage, exclusive private files, marker last, rollback and explicit bootstrap restore only. Injected filesystem faults and marker-order mutants passed on Darwin. Native Linux filesystem behavior remains to be checked (I41, I42). | folder-archive | archive | I |
| F24 | config keys sync.bws.config_file, sync.bws.profile, sync.bws.server_url, sync.bws.organization_id, sync.bws.project_id | bws.settings, string precedence and canonical scoped identity. Config and identity vectors passed (I41). | bws | bws | V |
| F25 | selected .bws/config and isolated child .bws/config | bws.config, secure owner/mode and profile parser, generated [profiles.default], server_base/api/identity and state_opt_out, private temporary files. Config mode, file shape and isolated environment passed on Darwin. Native Linux checks remain open (I41). | bws | bws | I |
| F26 | config key `sync.paths.v1` | sync.path_map, encrypted anchor/root records, longest prefix, containment and invocation overrides. Both binaries read the other's encrypted path map and used it for preview. An explicit map overrode the stored map (I18, I27, I103, I124). | sync-plan | sync-plan | V |
| F27 | config key `sync.bws.v1` format 1 | bws/format state_v1, machine_id, project_id, entries with ID/name/profile/scope/path/key/revision_date/value_sha256, collisions and legacy boundaries. The adapter, Go vectors and encrypted state round trips T72:29 and T72:91 passed (I18, I27, I62). | sync-plan | sync-plan | V |
| F28 | same key format 2 | bws/format state_v2, context, entries with `kinko.sync.state.entry.v2` schema, ownership, optional checkpoint and metadata_upgrade, preserve unknown and unselected raw fields. The adapter, checkpoint vectors, raw entry preservation and public encrypted state round trips passed (I18, I27, I103, I118). | sync-plan | sync-plan | V |
| F29 | checkpoint format 1 | sync/run resume and durable, operation, provider_identity, selector_digest, plan_digest, actions, phase prepared/executing/complete, confirmed action IDs, secret IDs and revisions, no values. Handler parity and replay passed, including crash and resume. Four-role production CLI scenarios and replay passed (I86, I103, I105). | sync-run | sync-run | V |
| F30 | metadata_upgrade | Handler parity and replay cover crash, resume and replacement verification before deletion. The production CLI scenario compares preview with apply, checks that preview leaves both stores unchanged, and verifies migration of the active baseline (I86, I118). | sync-run | sync-run | V |
| F31 | config key `sync.bootstrap.provenance.v1` | sync/run bootstrap, format, plan digest, provider, source/target machines, selector and path-map digests, selected count. Handler parity and replay passed, including crash and resume. Four-role production CLI scenarios and replay passed (I86, I103, I105). | sync-run | sync-run | V |
| F32 | BWS names and note JSON v1/v2 | bws/format name and note, machineID_scopeHash_key, first four SHA256 bytes as eight hex, NUL-separated kinko.scope.v1/v2 domains, physical path versus logical_path, shared omissions (I18, I27) | sync-plan | sync-plan | V |
| F33 | BWS project/secret JSON and payload | bws.client, camelCase IDs and dates, secret-entry/v1, 256 KiB value limit, pin ID, project, organization, revision and response shape. Go response validation, type errors and redaction passed with synthetic responses. The borrowing parser and exact-key lookup preserve response parity and wiping (I41, I94). | bws | bws | V |
| F34 | Plans, results, progress | sync/run output and progress, stable identity/action/selector/plan digests, JSON summaries and JSONL progress, no values, preserve stream split. Handler parity and replay passed, including crash and resume. Four-role production CLI scenarios and replay passed (I86, I103, I105). | sync-run | sync-run | V |
| F35 | Synthetic BWS test cleanup manifest | bws fixture, project_id, run_prefix, secret_ids and ownership note, fake-only cleanup. The fake cleanup manifest and ownership-scoped deletion passed (I41). | bws | bws | V |

## Platform and delivery coverage

| ID | Source of record | Odin counterpart and required evidence | Area | Package | State |
|---|---|---|---|---|---|
| D01 | main internal/build/VERSION and build.Version | The checkout and both packaged Darwin arm64 executables reported version 0.1.11 with explicit isolated paths (I123, I125). | cli-delivery | delivery | V |
| D02 | macOS amd64 and arm64 | Darwin arm64 passed private PTY, process, native image interchange, packaged production smoke and four-role CLI keychain scenarios. Darwin amd64 passed cross-checking and archive verification. Its native run is deferred by project decision (I23, I24, I122, I125). | cli-delivery | acceptance | I |
| D03 | Linux amd64 and arm64 | Both targets passed compiler vet, static musl linkage and production archive verification. Native Secret Service, password FD, unsupported folder backend and packaged CLI execution are deferred by project decision (I93, I95, I123, I125). | cli-delivery | acceptance | I |
| D04 | Windows amd64 and arm64 | Both targets were dropped by the [2026-12-28 decision](../../design-docs/user-qa/pending-windows-arm64.md). Release archives and supported verification cover macOS and Linux on amd64 and arm64 (I93, I95). | cli-delivery | acceptance | D |
| D05 | main go.mod and go.sum | Pinned tools, slap provenance and dependency policy passed (I3, I5, I10, I15). Go archive interchange, private PTY checks and production macOS keychain scenarios passed. Native Linux Secret Service remains open (I23, I24, I103). | cli-delivery | foundation | I |
| D06 | main mise.toml and .github/workflows/ci.yml | Odin tasks and the hosted workflow preserve the verification gates. With both Go files blocked, the CLI vector gate validated all 24 definitions, matched the recorded parser digest and reported omitted live comparisons. Default mode failed as expected. The real CI secret scan also runs in the local delivery gate and detects a planted value at each allowlisted path. The first hosted run remains open (I64, I69, I106, I111). | cli-delivery | delivery | I |
| D07 | scripts/dev-e2e.sh | All 15 scenarios and the metadata-upgrade preview/apply scenario passed through production dispatch using isolated data and bootstrap paths (I118). | cli-delivery | acceptance | V |
| D08 | dist/release naming contract | All four production `kinko_VERSION_OS_ARCH.tar.gz` archives passed architecture and `SHA256SUMS` checks. Staged archives repacked byte for byte (I125). | cli-delivery | delivery | V |
| D09 | scripts/build-homebrew-release.sh, scripts/render-homebrew-formula.sh and packaging/homebrew/ | Darwin and Linux arm64/x64 production archives, checksum sidecars and formula entries verified. Repacked archives were byte-identical, and independently built executables matched the release archives (I125). | cli-delivery | delivery | V |
| D10 | README.md, design-docs/specs/, AGENTS.md, CLAUDE.md and release skills | The current workflow documents and agent guides describe Odin commands, platform verification, the first-push baseline reset and TLS requirements. Repository policy detects obsolete implementation instructions (I119). Correct the independent build note, folder cleanup instructions and model verification commands (I135). | cli-delivery | acceptance | I |

## Deviations and new obligations

19 rows added by the contract. A deviation becomes **D** when its test passes and the design section gives reason and effect. X10 to X19 have no counterpart in Go.

| ID | Subject | Area | Package | State |
|---|---|---|---|---|
| X01 | Deviations of [cli-delivery](../../design-docs/specs/design-odin-cli-delivery.md#decisions-and-deviations) (I102, I103) | cli-delivery | cli | V |
| X02 | D1 to D9 of [vault](../../design-docs/specs/design-odin-vault.md#deviations-from-go). D1–D9 have tests. D04 closes platform-only assertions. Supported-platform test evidence is in I18 and I86 | vault | vault | I |
| X03 | All of [session-admin](../../design-docs/specs/design-odin-session-admin.md#decisions-and-deviations). The reviewed handlers and replay cover locked initialization, purge revalidation and coordination with token publication (I86, I87). Public administration scenarios passed (I102, I103). | session-admin | admin | I |
| X04 | All of [secrets-shell](../../design-docs/specs/design-odin-secrets-shell.md#deviations). Handler and package checks passed. Public shell and secrets scenarios passed (I102, I103). | secrets-shell | secrets-shell | I |
| X05 | V1 to V4, V8, V10, V12, V14, V16, V19 and the folder texts of V13 of [folder-archive](../../design-docs/specs/design-odin-folder-archive.md#deviations-from-go). Handler and package checks passed. Folder scenarios and mounted image interchange passed on Darwin arm64 (I102, I103). The cleanup instructions still contradict V12 and V19 (D10). | folder-archive | folder | I |
| X06 | All of [bws](../../design-docs/specs/design-odin-bws.md#decisions-and-deviations). Transport and provider fixtures, public fake-provider and doctor scenarios, and comparative command benchmarks passed on Darwin arm64 (I102, I103, I121). Native Linux remains open under D03. | bws | bws | I |
| X07 | D1 to D5 as far as the planner decides them, and all others of [sync-plan](../../design-docs/specs/design-odin-sync-plan.md#decisions-and-deviations). Planner tests, vectors and dual-format replay passed. The planner rejects distinct identities that target the same local key. Online status decodes state once, and the deletion witness replays a real deletion (I86, I87). Public sync preview scenarios passed (I102, I103). | sync-plan | sync-plan | I |
| X08 | R1 to R9, D1 to D5 through the executor, and all others of [sync-run](../../design-docs/specs/design-odin-sync-run.md#decisions-and-deviations). The handler tests cover destination collisions, one state decode, checkpoint proof eligibility and transfer policy (I86, I87). Public sync checkpoint, policy and maintenance scenarios passed (I102, I103). | sync-run | sync-run | I |
| X09 | V5, V6, V7, V9, V11, V15, V17, V18 and the archive texts of V13 of [folder-archive](../../design-docs/specs/design-odin-folder-archive.md#deviations-from-go). The archive suite covers overlap rejection, case aliases, links to files, link loops, a searchable-only destination parent, Windows manifest separators, durability and V7 warning quoting. Public archive scenarios passed, including the V7 stderr deviation (I102, I103). Native Linux archive filesystem checks remain open under D03. | folder-archive | archive | I |
| X10 | Neutral provider boundary: table, interface and choice in `src/provider`, a second fake row, no provider name in `src/sync`. The provider interface, selection fixtures and neutral import checks passed. Provider-table dispatch and the separate in-memory peer executor fixture passed (I102, I103). | bws | bws | V |
| X11 | Choice of the provider: `--provider`, config key `sync.provider`, the only configured one, else the documented error (I102, I103) | cli-delivery | cli | V |
| X12 | The engine runs a second in-memory provider without realm, record IDs, state, `Reread`, `Write` and `Delete`. The independent peer provider is exercised by `tests/parity/sync-run/peer_test.odin` (I62). | sync-run | sync-run | V |
| X13 | `src/process`: lookup, start, capture with limits and deadline, status on Darwin and Linux. Native Darwin capture and Go differential passed. Native Linux execution remains open. The interleaved environment and capture benchmarks passed (I88) | bws | process | I |
| X14 | `tests/parity/foundation/fault_secret_test.odin` checks wiping with a tracking allocator. `go_rules_test.odin` compares `src/gostd` with the Go 1.27.3 vectors in `tests/vectors/foundation` and covers trim spans, Base64 blocks and borrowing JSON lifetime (I5, I6, I9, I94). `tests/parity/archive/ownership_test.odin` confirms archive handlers release wiped backing storage and return owned errors on the run arena (I54). | vault | foundation | V |
| X15 | `src/storage/tree.odin`: listing, removal and streams without following links. Darwin tree and link tests passed. Native Linux execution remains open (I18) | folder-archive | vault | I |
| X16 | `tests/test_package_checks.py` verifies schema, imports, reuse, interruption, replay pruning and strict mutant results. All eight replay adapters preserve full coverage when sharded. Release checks use a separate optimized output root (I104, I105, I108). The six-worker runtime misses the fifteen-minute target (I136). | cli-delivery | foundation | I |
| X17 | The harness detects message, file and archive changes. Fresh sparse bundles retain checked paths, modes, lengths and within-run contents. The benchmark runner forwards setup and measurement timeouts and measures fixture startup (I76–I78, I103). | cli-delivery | harness | V |
| X18 | Random command lines, completion and help equal the oracle. Both oracle seeds passed. Probe coverage ends where the handler would run (I18, I25) | cli-delivery | cli-parser | V |
| X19 | All 24 four-role scenarios and all 50 registered benchmark cases passed on Darwin arm64. The retained gate-controller and harness checks passed after the listed scaffold removal (I121, I122, I128). Large backup peak RSS exceeds the archive budget (I137). | cli-delivery | acceptance | I |

## Go file inventory

70 production files. Targets are responsibility assignments. A many-to-one mapping retains the observable contracts and the test rows below. A source owner accounts for every declaration, including calls implemented through another area's API. See the [handoffs](odin-migration.md#shared-interfaces-and-dependencies) for mixed files. The legacy sync plan, run and exec paths supply compatibility tests for the shared implementation.

| ID | Go at main | Odin counterpart | Area | Package | State |
|---|---|---|---|---|---|
| G01 | `cmd/kinko/main.go` | `src/main.odin` (I102, I103) | cli-delivery | cli | V |
| G02 | `internal/build/build.go` | `VERSION`, `src/cli/version.odin` (I18, I25) | cli-delivery | cli-parser | V |
| G03 | `internal/kinko/app.go` | `src/admin/lifecycle.odin`. `Run` is part of G14 (I86, I102, I105) | session-admin | admin | V |
| G04 | `internal/kinko/backup.go` | `src/archive/backup.odin`, `src/archive/zip.odin`. `src/archive/zip_write.odin` and the writer fault sweep also cover this port (I41). | folder-archive | archive | V |
| G05 | `internal/kinko/bootstrap.go` | `src/storage/bootstrap.odin` (I18) | vault | vault | V |
| G06 | `internal/kinko/bws_cli_adapter.go` | `src/bws/adapter.odin` (I41) | bws | bws | V |
| G07 | `internal/kinko/bws_client.go` | `src/bws/client.odin` (I41) | bws | bws | V |
| G08 | `internal/kinko/bws_config.go` | `src/bws/config.odin` (I41) | bws | bws | V |
| G09 | `internal/kinko/bws_sdk_disabled.go` | `src/bws/sdk_gate.odin` (I41) | bws | bws | V |
| G10 | `internal/kinko/bws_sdk_gate.go` | `src/bws/sdk_gate.odin` (I41) | bws | bws | V |
| G11 | `internal/kinko/bws_transport.go` | `src/bws/transport.odin` (I41) | bws | bws | V |
| G12 | `internal/kinko/cli_error.go` | `src/fault`, `src/cli/errors.odin` (I18, I25) | cli-delivery | cli-parser | V |
| G13 | `internal/kinko/cobra_hook.go` | `src/cli/hook.odin`, `src/cli/hook_commands.odin` (I102, I103) | cli-delivery | cli | V |
| G14 | `internal/kinko/cobra_runtime.go` | `src/cli/commands.odin`, `src/cli/hook_commands.odin`, `src/cli/sync_commands.odin`, `src/cli/compat.odin`, `src/cli/walk.odin`, `src/cli/canonical.odin`, `src/cli/number.odin`, `src/cli/help.odin`, `src/cli/complete.odin`, `src/cli/getwd.odin`, `src/cli/defaults.odin`, `src/cli/options.odin`, `src/cli/dispatch.odin` (I102, I103) | cli-delivery | cli | V |
| G15 | `internal/kinko/cobra_runtime_sync.go` | `src/cli/doctor.odin`, `src/cli/sync.odin`, `src/cli/sync_commands.odin` (I102, I103) | cli-delivery | cli | V |
| G16 | `internal/kinko/constants.go` | `src/cli/names.odin`, `src/cli/commands.odin`, `src/cli/sync_commands.odin`, `src/cli/hook_commands.odin` (I18, I25) | cli-delivery | cli-parser | V |
| G17 | `internal/kinko/copy.go` | `src/secrets/copy.odin` (I62) | secrets-shell | secrets-shell | V |
| G18 | `internal/kinko/direnv.go` | `src/shell/direnv.odin` (I62) | secrets-shell | secrets-shell | V |
| G19 | `internal/kinko/doctor.go` | `src/admin/doctor.odin` (I86, I102, I105) | session-admin | admin | V |
| G20 | `internal/kinko/doctor_bws.go` | `src/bws/doctor.odin` (I41) | bws | bws | V |
| G21 | `internal/kinko/folder.go` | `src/folder/storage.odin`, `src/folder/lifecycle.odin`, `src/folder/gitignore.odin`, `src/folder/hold.odin`, `src/folder/query.odin` (I62) | folder-archive | folder | V |
| G22 | `internal/kinko/folder_backend.go` | `src/folder/backend.odin`, `src/process` (I62) | folder-archive | folder | V |
| G23 | `internal/kinko/folder_backend_darwin.go` | `src/folder/hdiutil_darwin.odin`, `src/folder/plist.odin`, `src/folder/owner_exit_posix.odin` (I62). Native arm64 mount and image tests passed. Native amd64 remains open under D02. | folder-archive | folder | I |
| G24 | `internal/kinko/folder_backend_linux.go` | `src/folder/unsupported.odin` (I62). Linux compiler checks passed. Native execution remains open under D03 and T18. | folder-archive | folder | I |
| G25 | `internal/kinko/folder_backend_other.go` | `src/folder/unsupported.odin` (I62). The Go build tag excludes Darwin and Linux. No supported release target selects this fallback (D04). The shared unsupported backend is covered by G26. | folder-archive | folder | D |
| G26 | `internal/kinko/folder_backend_unsupported.go` | `src/folder/unsupported.odin` (I62). The generic fallback passed on Darwin. Native Linux dispatch remains open under D03 and T18. | folder-archive | folder | I |
| G27 | `internal/kinko/folder_model.go` | `src/folder/records.odin`, `src/folder/storage.odin` (I62). Malformed array diagnostics differ from Go (I134). | folder-archive | folder | I |
| G28 | `internal/kinko/hook.go` | `src/shell/hook.odin` (I62) | secrets-shell | secrets-shell | V |
| G29 | `internal/kinko/io.go` | `src/input/line.odin`, `src/input/prompt.odin`, `src/input/password.odin`. `guardSensitiveOutput` is part of G40 (I18, I24) | session-admin | input | V |
| G30 | `internal/kinko/migration.go` | `src/admin/migration.odin` (I86, I87) | session-admin | admin | V |
| G31 | `internal/kinko/move.go` | `src/secrets/move.odin` (I62) | secrets-shell | secrets-shell | V |
| G32 | `internal/kinko/password_change.go` | `src/admin/password_change.odin`, `src/storage/lock.odin`, `src/storage/replace.odin` (I86, I87) | session-admin | admin | V |
| G33 | `internal/kinko/password_change_fd_other.go` | The non-Unix FD branch was specific to the dropped platform. The supported Unix FD reader remains covered by E02 and T27–T28. See D04. | session-admin | input | D |
| G34 | `internal/kinko/password_change_fd_unix.go` | `src/input/fd_unix.odin`. Darwin runtime and Linux amd64 type check passed. Native Linux runtime remains open (I18, I24) | session-admin | input | I |
| G35 | `internal/kinko/path_prune_missing.go` | `src/secrets/prune.odin` (I62) | secrets-shell | secrets-shell | V |
| G36 | `internal/kinko/restore.go` | `src/archive/restore.odin` (I41, I52) | folder-archive | archive | V |
| G37 | `internal/kinko/restore_manifest.go` | `src/archive/manifest.odin` (I41, I52) | folder-archive | archive | V |
| G38 | `internal/kinko/restore_zip.go` | `src/archive/zip.odin` (I41, I52) | folder-archive | archive | V |
| G39 | `internal/kinko/runtime_admin.go` | `src/admin/explosion.odin`, `src/admin/config.odin`. Scope views are part of G42 (I86, I102, I105) | session-admin | admin | V |
| G40 | `internal/kinko/runtime_display.go` | `src/secrets/display.odin`, `src/secrets/scope.odin` (I62) | secrets-shell | secrets-shell | V |
| G41 | `internal/kinko/runtime_io_commands.go` | `src/shell/codec.odin`, `src/shell/import_scan.odin`, `src/shell/exclude.odin`, `src/shell/import_export.odin`, `src/shell/exec.odin` and `src/process`. Codec, handler and public shell scenarios passed (I62, I103). | secrets-shell | secrets-shell | V |
| G42 | `internal/kinko/runtime_mutation.go` | `src/secrets/mutation.odin`, `src/secrets/scope.odin`, `src/secrets/validate.odin` (I62) | secrets-shell | secrets-shell | V |
| G43 | `internal/kinko/session.go` | `src/session/token.odin`, `src/session/store.odin`, `src/session/verify.odin`, `src/session/kernel`. The token, fake store and scripted D-Bus tests passed. The Linux store awaits native verification (I38, I41). | session-admin | session | I |
| G44 | `internal/kinko/sync_bootstrap.go` | `src/sync/run/bootstrap.odin` (I62) | sync-run | sync-run | V |
| G45 | `internal/kinko/sync_bootstrap_output.go` | `src/sync/run/bootstrap_output.odin` (I62) | sync-run | sync-run | V |
| G46 | `internal/kinko/sync_checkpoint.go` | `src/sync/run/resume.odin`, `src/sync/run/durable` (I62) | sync-run | sync-run | V |
| G47 | `internal/kinko/sync_conflict.go` | `src/sync/policy.odin`, `src/sync/kernel` (I18, I27) | sync-plan | sync-plan | V |
| G48 | `internal/kinko/sync_delete_policy.go` | `src/sync/policy.odin`, `src/sync/kernel` (I18, I27) | sync-plan | sync-plan | V |
| G49 | `internal/kinko/sync_direction_v2_run.go` | `src/sync/run/direction.odin` (I62) | sync-run | sync-run | V |
| G50 | `internal/kinko/sync_exec.go` | `src/sync/run/result.odin`, `src/sync/run/executor.odin`, `src/sync/run/remote.odin`, `src/sync/run/baseline.odin`, `src/bws/format/note.odin` (I62) | sync-run | sync-run | V |
| G51 | `internal/kinko/sync_executor_v2.go` | `src/sync/run/executor.odin`, `src/sync/run/resume.odin`, `src/sync/run/baseline.odin` (I62) | sync-run | sync-run | V |
| G52 | `internal/kinko/sync_maintenance_plan.go` | `src/sync/run/maintenance_plan.odin` (I62) | sync-run | sync-run | V |
| G53 | `internal/kinko/sync_maintenance_run.go` | `src/sync/run/snapshot.odin`, `src/sync/run/handlers.odin`, `src/sync/run/output.odin` (I62) | sync-run | sync-run | V |
| G54 | `internal/kinko/sync_path_map.go` | `src/sync/path_map.odin`, `src/sync/model/path.odin` (I18, I27) | sync-plan | sync-plan | V |
| G55 | `internal/kinko/sync_plan.go` | `src/sync/run/collect.odin`, `src/sync/plan.odin`, `src/sync/kernel`, `src/bws/format/name.odin` (I62) | sync-plan | sync-run | V |
| G56 | `internal/kinko/sync_plan_v2.go` | `src/sync/plan.odin`, `src/sync/kernel`, `src/bws/format/format.odin` (I18, I27) | sync-plan | sync-plan | V |
| G57 | `internal/kinko/sync_progress.go` | `src/sync/run/progress.odin` (I62) | sync-run | sync-run | V |
| G58 | `internal/kinko/sync_provider.go` | `src/provider` (I41) | bws | bws | V |
| G59 | `internal/kinko/sync_prune.go` | `src/sync/run/prune.odin` (I62) | sync-run | sync-run | V |
| G60 | `internal/kinko/sync_reconcile.go` | `src/sync/run/reconcile.odin`, `src/sync/run/upgrade.odin` (I62) | sync-run | sync-run | V |
| G61 | `internal/kinko/sync_reset.go` | `src/sync/run/reset.odin` (I62) | sync-run | sync-run | V |
| G62 | `internal/kinko/sync_retry.go` | `src/sync/run/retry.odin`, `src/sync/run/durable`, `src/provider/classify.odin` (I62) | sync-run | sync-run | V |
| G63 | `internal/kinko/sync_run.go` | `src/sync/run/errors.odin`, `src/sync/run/output.odin`, `src/bws/project.odin`. Handler parity, production scenarios and metadata-upgrade preview and apply passed (I62, I103, I118). | sync-run | sync-run | V |
| G64 | `internal/kinko/sync_scope.go` | `src/bws/format/name.odin`, `src/bws/format/note.odin` (I18, I27) | sync-plan | sync-plan | V |
| G65 | `internal/kinko/sync_scope_v2.go` | `src/bws/format/name.odin`, `src/bws/format/note.odin` (I18, I27) | sync-plan | sync-plan | V |
| G66 | `internal/kinko/sync_selector.go` | `src/sync/selector.odin`, `src/sync/glob.odin` (I18, I27) | sync-plan | sync-plan | V |
| G67 | `internal/kinko/sync_state.go` | `src/bws/format/state_v1.odin` (I18, I27) | sync-plan | sync-plan | V |
| G68 | `internal/kinko/sync_state_v2.go` | `src/bws/format/state_v2.odin` (I18, I27) | sync-plan | sync-plan | V |
| G69 | `internal/kinko/sync_status.go` | `src/sync/status.odin` (I18, I27) | sync-plan | sync-plan | V |
| G70 | `internal/kinko/vault.go` | `src/vault/data.odin`, `src/vault/crypto.odin`, `src/vault/meta.odin`, `src/storage/replace.odin` (I18) | vault | vault | V |

## Test file inventory

75 test files. T numbers identify proposed suites, including their platform constraints and helpers. T numbers stay fixed when files move. The package of a suite owns all cases that name no other package below. Test counts exclude the session fixture. T54 owns the synthetic provider and sync fixture helpers, including the private legacy fixture entry point. Replace embedded Go test programs with non-Go equivalents. The repository policy checks transfer the 1,000-line source limit and default SDK exclusion to the Odin tree and build graph.

| Suite | Go at main | Counterpart | Tests | Area | Package | State |
|---|---|---|---:|---|---|---|
| T01 | `internal/build/build_test.go` | `tests/parity/cli/dispatch_test.odin` (I102, I103) | 1 | cli-delivery | cli | V |
| T02 | `internal/kinko/app_test.go` | `tests/parity/admin/app_test.odin`, with cross-package cases mapped below (I86, I105). | 32 | session-admin | admin | V |
| T03 | `internal/kinko/backup_test.go` | `tests/parity/archive/backup_test.odin`, with CLI dispatch covered by the corresponding case below (I105). | 14 | folder-archive | archive | V |
| T04 | `internal/kinko/bootstrap_test.go` | `tests/parity/vault/bootstrap_test.odin` (I18) | 4 | vault | vault | V |
| T05 | `internal/kinko/bws_cli_adapter_test.go` | `tests/parity/bws/bws_cli_adapter_test.odin` (I41) | 6 | bws | bws | V |
| T06 | `internal/kinko/bws_client_test.go` | `tests/parity/bws/bws_client_test.odin` (I41) | 13 | bws | bws | V |
| T07 | `internal/kinko/bws_config_test.go` | `tests/parity/bws/bws_config_test.odin`, `tests/parity/bws/config_unix_test.odin` (I41) | 5 | bws | bws | V |
| T08 | `internal/kinko/bws_real_test.go` | `tests/parity/bws/fake_bws_ownership_test.odin`. The fake-provider suite preserves the ownership and cleanup assertions (I41). | 1 | bws | bws | D |
| T09 | `internal/kinko/bws_transport_test.go` | `tests/parity/bws/bws_transport_test.odin` (I41) | 3 | bws | bws | V |
| T10 | `internal/kinko/cli_error_test.go` | `tests/parity/cli/dispatch_test.odin`, `tests/parity/cli/wiring_test.odin` (I102, I103) | 2 | cli-delivery | cli | V |
| T11 | `internal/kinko/cobra_runtime_test.go` | `tests/parity/cli/dispatch_test.odin`, `tests/parity/cli/wiring_test.odin` (I102, I103) | 11 | cli-delivery | cli | V |
| T12 | `internal/kinko/cobra_runtime_wiring_test.go` | `tests/parity/cli/dispatch_test.odin`, `tests/parity/cli/wiring_test.odin` (I102, I103) | 15 | cli-delivery | cli | V |
| T13 | `internal/kinko/copy_test.go` | `tests/parity/secrets-shell/copy_test.odin`, with cross-package cases mapped below (I86, I105). | 9 | secrets-shell | secrets-shell | V |
| T14 | `internal/kinko/direnv_test.go` | `tests/parity/secrets-shell/direnv_hook_test.odin`, with cross-package cases mapped below (I86, I105). | 5 | secrets-shell | secrets-shell | V |
| T15 | `internal/kinko/doctor_test.go` | `tests/parity/admin/doctor_test.odin`, with cross-package cases mapped below (I86, I105). | 11 | session-admin | admin | V |
| T16 | `internal/kinko/explosion_test.go` | `tests/parity/admin/`, mapped by case below (I86, I87). | 17 | session-admin | admin | V |
| T17 | `internal/kinko/folder_backend_darwin_test.go` | `tests/parity/folder/folder_backend_darwin_test.odin` (I62). | 18 | folder-archive | folder | V |
| T18 | `internal/kinko/folder_backend_linux_test.go` | `tests/parity/folder/folder_backend_linux_test.odin` (I62). Generic backend tested on Darwin. Native Linux verification remains open. | 1 | folder-archive | folder | I |
| T19 | `internal/kinko/folder_lifecycle_test.go` | `tests/parity/folder/folder_lifecycle_test.odin` (I62). | 12 | folder-archive | folder | V |
| T20 | `internal/kinko/folder_storage_test.go` | `tests/parity/folder/folder_storage_test.odin` (I62). | 4 | folder-archive | folder | V |
| T21 | `internal/kinko/folder_test.go` | `tests/parity/folder/folder_test.odin`, with cross-package cases mapped below (I86, I105). | 28 | folder-archive | folder | V |
| T22 | `internal/kinko/hook_test.go` | `tests/parity/secrets-shell/direnv_hook_test.odin`, with cross-package cases mapped below (I86, I105). | 10 | secrets-shell | secrets-shell | V |
| T23 | `internal/kinko/init_reinit_test.go` | `tests/parity/admin/init_reinit_test.odin` (I86, I87). | 5 | session-admin | admin | V |
| T24 | `internal/kinko/machine_id_test.go` | `tests/parity/vault/machine_id_test.odin` (I18) | 3 | vault | vault | V |
| T25 | `internal/kinko/migration_test.go` | `tests/parity/admin/migration_test.odin`, with cross-package cases mapped below (I86, I105). | 5 | session-admin | admin | V |
| T26 | `internal/kinko/move_test.go` | `tests/parity/secrets-shell/move_test.odin`, with cross-package cases mapped below (I86, I105). | 13 | secrets-shell | secrets-shell | V |
| T27 | `internal/kinko/password_change_fd_unix_test.go` | `tests/parity/input/password_change_fd_unix_test.odin` (I18, I24) | 2 | session-admin | input | V |
| T28 | `internal/kinko/password_change_test.go` | `tests/parity/admin/password_change_test.odin` (I86, I87). | 21 | session-admin | admin | V |
| T29 | `internal/kinko/path_prune_missing_test.go` | `tests/parity/secrets-shell/prune_test.odin` (I62). | 7 | secrets-shell | secrets-shell | V |
| T30 | `internal/kinko/permanent_unlock_test.go` | `tests/parity/admin/`, with cross-package cases mapped below (I86, I105). | 7 | session-admin | admin | V |
| T31 | `internal/kinko/repository_policy_test.go` | `tests/repository_policy.py`, I5 and I12 | 2 | cli-delivery | foundation | V |
| T32 | `internal/kinko/restore_e2e_test.go` | `tests/parity/archive/restore_e2e_test.odin` (I41, I52) | 8 | folder-archive | archive | V |
| T33 | `internal/kinko/restore_manifest_test.go` | `tests/parity/archive/restore_manifest_test.odin` (I41, I52) | 9 | folder-archive | archive | V |
| T34 | `internal/kinko/restore_staging_security_test.go` | `tests/parity/archive/restore_staging_security_test.odin` (I41, I52) | 3 | folder-archive | archive | V |
| T35 | `internal/kinko/restore_test.go` | `tests/parity/archive/restore_test.odin`, with CLI dispatch covered by the corresponding case below (I105). | 9 | folder-archive | archive | V |
| T36 | `internal/kinko/restore_zip_test.go` | `tests/parity/archive/restore_zip_test.odin` (I41, I52) | 12 | folder-archive | archive | V |
| T37 | `internal/kinko/runtime_get_exec_profile_test.go` | `tests/parity/secrets-shell/`, with cross-package cases mapped below (I86, I105). | 13 | secrets-shell | secrets-shell | V |
| T38 | `internal/kinko/runtime_import_export_test.go` | `tests/parity/secrets-shell/import_export_test.odin` (I62). | 31 | secrets-shell | secrets-shell | V |
| T39 | `internal/kinko/runtime_import_multiline_test.go` | `tests/parity/shell-codec/runtime_import_multiline_test.odin`. Seven scanner cases passed. T39:215 and T39:233 belong to secrets-shell (I18). The remaining handler cases passed (I62). | 9 | secrets-shell | shell-codec | V |
| T40 | `internal/kinko/runtime_missing_secret_test.go` | `tests/parity/cli/wiring_test.odin` (I102, I103). T40:129 is covered by the process child helper (I18). | 4 | secrets-shell | cli | V |
| T41 | `internal/kinko/runtime_security_test.go` | `tests/parity/secrets-shell/`, mapped by case below (I62). | 3 | secrets-shell | secrets-shell | V |
| T42 | `internal/kinko/runtime_show_test.go` | `tests/parity/secrets-shell/`, with cross-package cases mapped below (I86, I105). | 22 | secrets-shell | secrets-shell | V |
| T43 | `internal/kinko/session_test.go` | `tests/parity/session/session_test.odin` (I41) | 9 | session-admin | session | V |
| T44 | `internal/kinko/set_test.go` | `tests/parity/secrets-shell/`, with cross-package cases mapped below (I86, I105). | 32 | secrets-shell | secrets-shell | V |
| T45 | `internal/kinko/sync_bootstrap_e2e_test.go` | `tests/parity/sync-run/sync_bootstrap_e2e_test.odin` (I62). | 3 | sync-run | sync-run | V |
| T46 | `internal/kinko/sync_bootstrap_test.go` | `tests/parity/sync-run/sync_bootstrap_test.odin` (I62). | 5 | sync-run | sync-run | V |
| T47 | `internal/kinko/sync_checkpoint_test.go` | `tests/parity/sync-run/sync_checkpoint_test.odin` (I62). | 2 | sync-run | sync-run | V |
| T48 | `internal/kinko/sync_cobra_test.go` | `tests/parity/cli/sync_dispatch_test.odin` (I102, I103) | 6 | cli-delivery | cli | V |
| T49 | `internal/kinko/sync_conflict_test.go` | `tests/parity/sync-plan/sync_conflict_test.odin` (I18, I27) | 2 | sync-plan | sync-plan | V |
| T50 | `internal/kinko/sync_default_security_test.go` | `tests/parity/sync-run/sync_default_security_test.odin` (I62). | 3 | sync-run | sync-run | V |
| T51 | `internal/kinko/sync_delete_e2e_test.go` | `tests/parity/sync-run/sync_delete_e2e_test.odin` (I62). | 1 | sync-run | sync-run | V |
| T52 | `internal/kinko/sync_delete_policy_test.go` | `tests/parity/sync-plan/sync_delete_policy_test.odin` (I18, I27) | 1 | sync-plan | sync-plan | V |
| T53 | `internal/kinko/sync_direction_v2_run_test.go` | `tests/parity/sync-run/sync_direction_v2_run_test.odin` (I62). | 6 | sync-run | sync-run | V |
| T54 | `internal/kinko/sync_e2e_helpers_test.go` | `tests/parity/bws/fake_bws_helpers_test.odin` exercises the executable and fixture helpers. The large benchmark fixture decodes only the selected line during lookup. The direct probe compared response bytes with the full-array path (I41, I76). | 0 | bws | bws | V |
| T55 | `internal/kinko/sync_e2e_test.go` | `tests/parity/sync-run/sync_e2e_test.odin`, with cross-package cases mapped below (I86, I105). | 8 | sync-run | sync-run | V |
| T56 | `internal/kinko/sync_exec_test.go` | `tests/parity/sync-run/sync_exec_test.odin` (I62). | 10 | sync-run | sync-run | V |
| T57 | `internal/kinko/sync_executor_resume_test.go` | `tests/parity/sync-run/sync_executor_resume_test.odin` (I62). | 11 | sync-run | sync-run | V |
| T58 | `internal/kinko/sync_executor_v2_test.go` | `tests/parity/sync-run/sync_executor_v2_test.odin` (I62). | 4 | sync-run | sync-run | V |
| T59 | `internal/kinko/sync_maintenance_test.go` | `tests/parity/sync-run/sync_maintenance_test.odin` (I62). | 18 | sync-run | sync-run | V |
| T60 | `internal/kinko/sync_path_map_test.go` | `tests/parity/sync-plan/sync_path_map_test.odin` (I18, I27) | 4 | sync-plan | sync-plan | V |
| T61 | `internal/kinko/sync_plan_test.go` | `tests/parity/sync-plan/sync_plan_test.odin`. Five planner cases passed. T61:286 belongs to sync-run (I18, I27). The remaining handler cases passed (I62). | 6 | sync-plan | sync-plan | V |
| T62 | `internal/kinko/sync_plan_v2_policy_test.go` | `tests/parity/sync-plan/sync_plan_v2_policy_test.odin`. Four planner cases passed. T62:72, T62:98 and T62:111 belong to sync-run (I18, I27). The remaining handler cases passed (I62). | 7 | sync-plan | sync-plan | V |
| T63 | `internal/kinko/sync_plan_v2_test.go` | `tests/parity/sync-plan/sync_plan_v2_test.odin`. Seven planner cases passed. T63:78 belongs to sync-run (I18, I27). The remaining handler cases passed (I62). | 8 | sync-plan | sync-plan | V |
| T64 | `internal/kinko/sync_provider_test.go` | `tests/parity/bws/sync_provider_test.odin` (I41) | 3 | bws | bws | V |
| T65 | `internal/kinko/sync_reconcile_test.go` | `tests/parity/sync-run/sync_reconcile_test.odin` (I62). | 3 | sync-run | sync-run | V |
| T66 | `internal/kinko/sync_reserved_e2e_test.go` | `tests/parity/sync-run/sync_reserved_e2e_test.odin` (I62). | 1 | sync-run | sync-run | V |
| T67 | `internal/kinko/sync_retry_test.go` | `tests/parity/sync-run/sync_retry_test.odin` (I62). | 2 | sync-run | sync-run | V |
| T68 | `internal/kinko/sync_run_test.go` | `tests/parity/sync-run/sync_run_test.odin` (I62). | 10 | sync-run | sync-run | V |
| T69 | `internal/kinko/sync_scope_test.go` | `tests/parity/sync-plan/sync_scope_test.odin` (I18, I27) | 7 | sync-plan | sync-plan | V |
| T70 | `internal/kinko/sync_scope_v2_test.go` | `tests/parity/sync-plan/sync_scope_v2_test.odin` (I18, I27) | 3 | sync-plan | sync-plan | V |
| T71 | `internal/kinko/sync_selector_test.go` | `tests/parity/sync-plan/sync_selector_test.odin` (I18, I27) | 4 | sync-plan | sync-plan | V |
| T72 | `internal/kinko/sync_state_test.go` | `tests/parity/sync-plan/sync_state_test.odin`. Three codec cases passed. T72:29 and T72:91 belong to sync-run (I18, I27). The remaining handler cases passed (I62). | 5 | sync-plan | sync-plan | V |
| T73 | `internal/kinko/sync_state_v2_test.go` | `tests/parity/sync-plan/sync_state_v2_test.odin` (I18, I27) | 6 | sync-plan | sync-plan | V |
| T74 | `internal/kinko/vault_nonce_security_test.go` | `tests/parity/vault/vault_nonce_security_test.odin` (I18) | 1 | vault | vault | V |
| T75 | `internal/kinko/vault_test.go` | `tests/parity/vault/vault_test.odin` (I18) | 7 | vault | vault | V |

## Test cases

608 distinct Go tests plus TestMain. Each target is the suite above with the same case identifier as the Go function unless another path is given. The line after the suite is the declaration at the pinned main revision. Run sites list all 150 t.Run locations, including dynamically named tables. Port every table row and assertion. TestMain maps to isolated fake-store setup and teardown. Preserve helper subprocess checks. A case that needs `cli.run` or another package names its own target; the rest of a suite stays together. T11:69 keeps its 22 runs. Exercise the complete root surface at integration.

| Suite and line | Go function | Target case in suite | Run sites | Area | Package | State |
|---|---|---|---|---|---|---|
| T01:5 | `TestVersion` | `tests/parity/cli/dispatch_test.odin` `version_and_error_status` (I102, I103) | – | cli-delivery | cli | V |
| T02:14 | `TestNormalizePathInput_DirenvPrefix` | `tests/parity/foundation/app_test.odin`, same ID, I5, I6, I9 | – | session-admin | foundation | V |
| T02:22 | `TestFinalizeGlobalOptions_PathCleanTrailingSlash` | `tests/parity/cli/app_test.odin` `finalized_options_reach_handlers` (I102, I103) | – | session-admin | cli | V |
| T02:40 | `TestFinalizeGlobalOptions_PathFromDirenvFormat` | `tests/parity/cli/app_test.odin` `finalized_options_reach_handlers` (I102, I103) | – | session-admin | cli | V |
| T02:58 | `TestFinalizeGlobalOptions_KinkoDirSet` | `tests/parity/cli/app_test.odin` `finalized_options_reach_handlers` (I102, I103) | – | session-admin | cli | V |
| T02:76 | `TestFinalizeGlobalOptions_ConfigPathSet` | `tests/parity/cli/app_test.odin` `finalized_options_reach_handlers` (I102, I103) | – | session-admin | cli | V |
| T02:94 | `TestFinalizeGlobalOptions_KeychainPreflightSet` | `tests/parity/cli/app_test.odin` `finalized_options_reach_handlers` (I102, I103) | – | session-admin | cli | V |
| T02:111 | `TestFinalizeGlobalOptions_KeychainPreflightInvalid` | `tests/parity/cli/dispatch_test.odin` `preflight_order` (I102, I103) | – | session-admin | cli | V |
| T02:125 | `TestRun_ReturnsDefaultGlobalOptionsError` | `tests/parity/cli/dispatch_test.odin` `preflight_order` (I102, I103) | – | session-admin | cli | V |
| T02:143 | `TestIsInitializedDataDir` | `tests/parity/admin/app_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T02:165 | `TestRunInit_RefusesWhenPartialVaultArtifactPresent` | `tests/parity/admin/app_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T02:208 | `TestAnyVaultArtifact` | `tests/parity/admin/app_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T02:224 | `TestRunInit_NonTTYWithoutForceSucceeds` | `tests/parity/admin/app_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T02:243 | `TestRunInit_WithForceSucceeds` | `tests/parity/admin/app_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T02:262 | `TestRunInit_TrimsWhitespaceFromPassword` | `tests/parity/admin/app_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T02:284 | `TestRunInit_ExplicitKinkoDirDoesNotOverwriteExistingConfigPointingElsewhere` | `tests/parity/admin/app_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T02:328 | `TestRunInit_WritesConfigWhenNoneExists` | `tests/parity/admin/app_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T02:361 | `TestRunInit_ExistingConfigPointingAtSameDirSucceeds` | `tests/parity/admin/app_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T02:406 | `TestRunInit_KeychainPreflightFailure` | `tests/parity/admin/app_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T02:434 | `TestRunInit_KeychainPreflightBestEffortContinues` | `tests/parity/admin/app_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T02:462 | `TestRunInit_KeychainPreflightOffSkipsCheck` | `tests/parity/admin/app_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T02:487 | `TestRunUnlock_FailsFastWhenKeychainUnavailable` | `tests/parity/admin/app_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T02:517 | `TestRunUnlock_KeychainPreflightOffSkipsEarlyFailure` | `tests/parity/admin/app_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T02:553 | `TestRunUnlock_InvalidTimeoutExitCode` | `tests/parity/cli/dispatch_test.odin` `preflight_order` (I102, I103). Exit 1 under contract decision 8. | – | session-admin | cli | V |
| T02:563 | `TestRunUnlock_KeychainPreflightBestEffortWarns` | `tests/parity/admin/app_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T02:593 | `TestUnlockWithRetries_CorruptMetaFailsFast` | `tests/parity/admin/app_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T02:624 | `TestRunUnlock_AlreadyUnlockedDoesNotPromptForCredential` | `tests/parity/admin/app_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T02:648 | `TestUnlockWithRetries_SurfacesNonCredentialFailure` | `tests/parity/admin/app_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T02:674 | `TestRunStatus_UnlockedShowsAutoLockTimeInLocalTimezone` | `tests/parity/admin/app_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T02:705 | `TestRunUnlock_ShowsAutoLockTimeWhenAlreadyUnlocked` | `tests/parity/admin/app_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T02:737 | `TestRunUnlock_WithTimeoutWhenAlreadyUnlockedRefreshesAfterPassword` | `tests/parity/admin/app_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T02:779 | `TestRunUnlock_WithTimeoutWhenAlreadyUnlockedRelocksBeforeCredentialFailure` | `tests/parity/admin/app_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T02:813 | `TestRunUnlock_ShowsAutoLockTimeAfterSuccessfulUnlock` | `tests/parity/admin/app_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T03:52 | `TestRunBackup_CreatesPasswordLockedArchive` | same ID (I41, I52) | – | folder-archive | archive | V |
| T03:138 | `TestRunBackup_OmitsFolderStorage` | same ID (I41, I52) | – | folder-archive | archive | V |
| T03:172 | `TestRunBackup_RejectsWrongPassword` | same ID (I41, I52) | – | folder-archive | archive | V |
| T03:187 | `TestRunBackup_MutationLockConflictExitCode` | same ID (I41, I52) | – | folder-archive | archive | V |
| T03:212 | `TestRunBackup_WorksWhileVaultIsLocked` | same ID (I41, I52) | – | folder-archive | archive | V |
| T03:231 | `TestRunBackup_OmitsBootstrapWhenConfigMissing` | same ID (I41, I52) | – | folder-archive | archive | V |
| T03:264 | `TestRunBackup_RejectsDestinationInsideDataDir` | same ID (I41, I52) | – | folder-archive | archive | V |
| T03:280 | `TestWritePasswordLockedZip_RejectsTooManyEntries` | same ID (I41, I52) | – | folder-archive | archive | V |
| T03:295 | `TestRunBackup_RejectsDestinationSymlinkIntoDataDir` | same ID (I41, I52) | – | folder-archive | archive | V |
| T03:316 | `TestRunBackup_DefaultsToCurrentWorkingDirectory` | same ID (I41, I52) | – | folder-archive | archive | V |
| T03:353 | `TestRunBackup_DestinationArguments` | `tests/parity/cli/dispatch_test.odin` `archive_dispatch` (I102, I103) | 354, 372, 387, 397 | folder-archive | cli | V |
| T03:408 | `TestCollectBackupSourceFiles_RejectsSymlinkInDataDir` | same ID (I41, I52) | – | folder-archive | archive | V |
| T03:428 | `TestCollectBackupSourceFiles_RejectsBootstrapSymlink` | same ID (I41, I52) | – | folder-archive | archive | V |
| T03:450 | `TestZipCryptoEncrypt_MatchesPKZIPVector` | same ID (I41, I52) | – | folder-archive | archive | V |
| T04:9 | `TestValidateBootstrapConfigFile_OK` | `tests/parity/vault/bootstrap_test.odin`, same ID (I18) | – | vault | vault | V |
| T04:20 | `TestValidateBootstrapConfigFile_RejectSensitiveKey` | `tests/parity/vault/bootstrap_test.odin`, same ID (I18) | – | vault | vault | V |
| T04:31 | `TestValidateBootstrapConfigFile_RejectUnsupportedKey` | `tests/parity/vault/bootstrap_test.odin`, same ID (I18) | – | vault | vault | V |
| T04:42 | `TestLoadBootstrapDataDir` | `tests/parity/vault/bootstrap_test.odin`, same ID (I18) | – | vault | vault | V |
| T05:14 | `TestInspectBWSVersionExactMutationGate` | same ID (I41) | 20 | bws | bws | V |
| T05:41 | `TestInspectBWSVersionRedactsTokenAndIsolatedEnvironment` | same ID (I41) | – | bws | bws | V |
| T05:59 | `TestIsolatedBWSEnvironmentPinsConfigAndCleansUp` | same ID (I41) | – | bws | bws | V |
| T05:99 | `TestIsolatedBWSConfigContentsMatchesBWSCLIExpectations` | same ID (I41) | – | bws | bws | V |
| T05:126 | `TestBWSCLIAdapterMutationValidationGateAndWarning` | same ID (I41) | – | bws | bws | V |
| T05:163 | `TestSelectBWSTransportRequiresBothLegacyAcknowledgements` | same ID (I41) | – | bws | bws | V |
| T06:15 | `TestResolveBWSAccessToken` | same ID (I41) | 32 | bws | bws | V |
| T06:60 | `TestBuildBWSChildEnvIsMinimalAndOverridesParentToken` | same ID (I41) | – | bws | bws | V |
| T06:83 | `TestBWSClientJSONCallAndArguments` | same ID (I41) | – | bws | bws | V |
| T06:116 | `TestBWSClientProviderFailureKindsAndRedaction` | same ID (I41) | 151 | bws | bws | V |
| T06:164 | `TestNewBWSClientMissingBinaryAndParentNotice` | same ID (I41) | – | bws | bws | V |
| T06:190 | `TestBWSClientCreateEditDeleteCalls` | same ID (I41) | – | bws | bws | V |
| T06:236 | `TestBWSClientCreateAndEditFailuresRedactSecretValues` | same ID (I41) | 279 | bws | bws | V |
| T06:302 | `TestBWSClientDeleteAcceptsPlainTextSuccess` | same ID (I41) | 313 | bws | bws | V |
| T06:330 | `TestBWSClientDeleteFailureRemainsRedacted` | same ID (I41) | – | bws | bws | V |
| T06:350 | `TestBWSClientDocumentCallsRejectEmptyOutput` | same ID (I41) | 386 | bws | bws | V |
| T06:403 | `TestBWSClientListCallsRejectInvalidResponseShapes` | same ID (I41) | 484 | bws | bws | V |
| T06:501 | `TestBWSClientCreateAndEditRejectInvalidResponseShapes` | same ID (I41) | 566 | bws | bws | V |
| T06:583 | `TestBWSClientMutationResponsesMustMatchRequests` | same ID (I41) | 615 | bws | bws | V |
| T07:11 | `TestResolveBWSRuntimeConfigPrecedenceAndParentIsolation` | same ID (I41) | – | bws | bws | V |
| T07:44 | `TestResolveBWSRuntimeConfigUsesDefaultFileWithoutBWSParentVariables` | same ID (I41) | – | bws | bws | V |
| T07:68 | `TestCanonicalizeBWSEndpointsSecurity` | same ID (I41) | – | bws | bws | V |
| T07:100 | `TestReadSecureBWSConfigRejectsUnsafeFilesAndDuplicates` | `tests/parity/bws/config_unix_test.odin`, same ID (I41, I131) | – | bws | bws | V |
| T07:124 | `TestDeriveBWSProviderIdentityIsCanonicalAndScoped` | same ID (I41) | – | bws | bws | V |
| T08:44 | `TestRealBWSCRUDOwnershipScoped` | TestFakeBWSCRUDOwnershipScoped. Synthetic CRUD and cleanup passed. The design excludes the live service (I41). | – | bws | bws | D |
| T09:9 | `TestValidateBWSTransportSelection` | same ID (I41) | 23 | bws | bws | V |
| T09:35 | `TestSelectBWSTransportCLILegacyGrantsValueSafeMutation` | same ID (I41) | – | bws | bws | V |
| T09:52 | `TestSelectBWSTransportAutoStripsValueSafeMutationFromCLIOnlyProvider` | same ID (I41) | – | bws | bws | V |
| T10:10 | `TestExitCode_WrappedCLIError` | `tests/parity/cli/dispatch_test.odin` `version_and_error_status` (I102, I103) | – | cli-delivery | cli | V |
| T10:18 | `TestExitCode_PropagatesChildExitStatus` | `tests/parity/cli/wiring_test.odin` `shell_and_child_dispatch` (I102, I103) | – | cli-delivery | cli | V |
| T11:14 | `TestRuntimeRootCommandSurface` | `tests/parity/cli/wiring_test.odin` `command_tree_and_arity` (I102, I103) | – | cli-delivery | cli | V |
| T11:69 | `TestRun_CobraBasedRegression_AllCommands` | Grouped dispatch and wiring regressions plus the four-role CLI scenarios (I102, I103) | 72, 82, 114, 132, 164, 180, 200, 215, 231, 246, 264, 301, 319, 329, 339, 378, 387, 427, 438, 477, 491, 509 | cli-delivery | cli | V |
| T11:522 | `TestRun_CobraUnlockAlreadyUnlockedWithoutTimeoutDoesNotPrompt` | `tests/parity/cli/dispatch_test.odin` `session_lifecycle_and_refresh` (I102, I103) | – | cli-delivery | cli | V |
| T11:543 | `TestRun_CobraUnlockAlreadyUnlockedWithTimeoutRefreshesAfterPassword` | `tests/parity/cli/dispatch_test.odin` `session_lifecycle_and_refresh` (I102, I103) | – | cli-delivery | cli | V |
| T11:581 | `TestRun_PathPruneMissingRegisteredThroughCobra` | `tests/parity/cli/dispatch_test.odin` `secrets_and_config_dispatch` (I102, I103) | – | cli-delivery | cli | V |
| T11:599 | `TestRun_PathPruneMissingRejectsExplicitProfileWithAllProfiles` | `tests/parity/cli/dispatch_test.odin` `preflight_order` (I102, I103) | – | cli-delivery | cli | V |
| T11:619 | `TestRun_ShowAllScopesRequiresPasswordThroughCobra` | `tests/parity/cli/dispatch_test.odin` `delete_and_sensitive_output_require_authentication` (I102, I103) | – | cli-delivery | cli | V |
| T11:657 | `TestRun_DeleteAllRequiresPasswordThroughCobra` | `tests/parity/cli/dispatch_test.odin` `delete_and_sensitive_output_require_authentication` (I102, I103) | – | cli-delivery | cli | V |
| T11:693 | `TestRun_DeleteAllDeclineSkipsPasswordThroughCobra` | `tests/parity/cli/dispatch_test.odin` `delete_and_sensitive_output_require_authentication` (I102, I103) | – | cli-delivery | cli | V |
| T11:725 | `TestRun_DeleteSharedAllRequiresPasswordThroughCobra` | `tests/parity/cli/dispatch_test.odin` `delete_and_sensitive_output_require_authentication` (I102, I103) | – | cli-delivery | cli | V |
| T11:767 | `TestRun_DeleteSharedAllDeclineSkipsPasswordThroughCobra` | `tests/parity/cli/dispatch_test.odin` `delete_and_sensitive_output_require_authentication` (I102, I103) | – | cli-delivery | cli | V |
| T12:16 | `TestCobraMoveCommands` | `tests/parity/cli/dispatch_test.odin` `secrets_and_config_dispatch` (I102, I103) | – | cli-delivery | cli | V |
| T12:46 | `TestCobraCopyCommands` | `tests/parity/cli/dispatch_test.odin` `secrets_and_config_dispatch` (I102, I103) | – | cli-delivery | cli | V |
| T12:85 | `TestCobraCopyHelpIncludesDirections` | `tests/parity/cli/wiring_test.odin` `command_tree_and_arity` (I102, I103) | – | cli-delivery | cli | V |
| T12:98 | `TestCobraMoveHelpIncludesDirections` | `tests/parity/cli/wiring_test.odin` `command_tree_and_arity` (I102, I103) | – | cli-delivery | cli | V |
| T12:109 | `TestCobraMoveRejectsInvalidArgs` | `tests/parity/cli/wiring_test.odin` `command_tree_and_arity` (I102, I103) | 123 | cli-delivery | cli | V |
| T12:132 | `TestRun_CobraHelpIncludesProfileCommand` | `tests/parity/cli/wiring_test.odin` `command_tree_and_arity` (I102, I103) | – | cli-delivery | cli | V |
| T12:142 | `TestRun_CobraHelpForProfileShowsList` | `tests/parity/cli/wiring_test.odin` `command_tree_and_arity` (I102, I103) | – | cli-delivery | cli | V |
| T12:152 | `TestRun_CobraHelpDoesNotExposeImplicitCompletion` | `tests/parity/cli/wiring_test.odin` `command_tree_and_arity` (I102, I103) | – | cli-delivery | cli | V |
| T12:162 | `TestRun_CobraFolderUnlockHelpHidesCompatibilityHoldFlag` | `tests/parity/cli/wiring_test.odin` `command_tree_and_arity` (I102, I103) | – | cli-delivery | cli | V |
| T12:176 | `TestRun_CobraFolderRemoveWiring` | `tests/parity/cli/wiring_test.odin` `folder_hold_and_admin_mount_guard` (I102, I103) | – | cli-delivery | cli | V |
| T12:199 | `TestRun_CobraRejectsImplicitCompletionCommand` | `tests/parity/cli/wiring_test.odin` `command_tree_and_arity` (I102, I103) | – | cli-delivery | cli | V |
| T12:206 | `TestRun_CobraRejectsUnknownRootSubcommand` | `tests/parity/cli/wiring_test.odin` `command_tree_and_arity` (I102, I103) | – | cli-delivery | cli | V |
| T12:213 | `TestRun_CobraRejectsUnknownNestedSubcommand` | `tests/parity/cli/wiring_test.odin` `command_tree_and_arity` (I102, I103) | – | cli-delivery | cli | V |
| T12:220 | `TestRun_NoArgs_ShowsCobraHelp` | `tests/parity/cli/wiring_test.odin` `command_tree_and_arity` (I102, I103) | – | cli-delivery | cli | V |
| T12:247 | `TestNewExecCommand_SetInterspersedPassesFlagLikeArgsThrough` | `tests/parity/cli/wiring_test.odin` `shell_and_child_dispatch` (I102, I103) | – | cli-delivery | cli | V |
| T13:10 | `TestCopyLocalToLocalKeySuccess` | `tests/parity/secrets-shell/copy_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T13:31 | `TestCopyLocalToLocalAllSuccess` | `tests/parity/secrets-shell/copy_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T13:58 | `TestCopyRequiresOverwriteForDestinationConflict` | `tests/parity/secrets-shell/copy_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T13:87 | `TestCopyOverwriteReplacesDestination` | `tests/parity/secrets-shell/copy_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T13:109 | `TestCopyLocalSharedDirections` | `tests/parity/secrets-shell/copy_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T13:142 | `TestCopyLocalSharedAllDirections` | `tests/parity/secrets-shell/copy_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T13:180 | `TestCopyDoesNotPrintSecretValues` | `tests/parity/secrets-shell/copy_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T13:195 | `TestCopyRejectsInvalidArguments` | `tests/parity/cli/wiring_test.odin` `command_tree_and_arity` (I102, I103) | 212 | secrets-shell | cli | V |
| T13:241 | `TestRunCopy_MutationLockConflictExitCode` | `tests/parity/secrets-shell/copy_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T14:11 | `TestResolveDirenvScope` | `tests/parity/secrets-shell/direnv_hook_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T14:43 | `TestResolveDirenvScope_ExplicitPathWins` | `tests/parity/secrets-shell/direnv_hook_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T14:66 | `TestResolveDirenvScope_ImplicitPathPreservesDirenvDirPrecedence` | `tests/parity/secrets-shell/direnv_hook_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T14:77 | `TestRunDirenvExport_UsesDirenvScopeAndBypassesRedirectGuard` | `tests/parity/secrets-shell/direnv_hook_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T14:114 | `TestRun_DirenvExportCobra_ExplicitPathFlagWinsOverDirenvDir` | `tests/parity/cli/wiring_test.odin` `shell_and_child_dispatch` (I102, I103) | – | secrets-shell | cli | V |
| T15:13 | `TestRunDoctorWarnsForLegacySessionKeyMetadata` | `tests/parity/admin/doctor_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T15:40 | `TestRunDoctorReportsRandomSessionKeyMetadata` | `tests/parity/admin/doctor_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T15:59 | `TestRunDoctorLegacyOutputGolden` | `tests/parity/admin/doctor_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T15:77 | `TestDoctorBWSErrorTaxonomyAndRedaction` | `tests/parity/bws/doctor_test.odin`, same ID (I41) | – | session-admin | bws | V |
| T15:98 | `TestDoctorBWSOutputGolden` | `tests/parity/bws/doctor_test.odin`, same ID (I41) | – | session-admin | bws | V |
| T15:122 | `TestRunDoctorWarnsForCorruptSessionToken` | `tests/parity/admin/doctor_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T15:144 | `TestRunDoctorWarnsForMissingSessionWrapKey` | `tests/parity/admin/doctor_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T15:174 | `TestDiagnoseSessionToken_MissingTokenIsSilentNoWarning` | `tests/parity/admin/doctor_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T15:203 | `TestDiagnoseSessionToken_NonNotExistReadErrorProducesWarning` | `tests/parity/admin/doctor_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T15:240 | `TestRunDoctorWarnsForUnreadableSessionToken` | `tests/parity/admin/doctor_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T15:266 | `TestRunCobraDoctorWiring` | `tests/parity/cli/wiring_test.odin` `admin_password_migration_and_doctor` (I102, I103) | – | session-admin | cli | V |
| T16:24 | `TestRunExplosion_DoubleConfirmAndWipe` | `tests/parity/admin/explosion_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T16:59 | `TestRunExplosion_RemovesFolderStorage` | `tests/parity/admin/explosion_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T16:86 | `TestRunExplosion_RefusesMountedFolder` | `tests/parity/admin/explosion_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T16:118 | `TestRunExplosion_Abort` | `tests/parity/admin/explosion_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T16:140 | `TestRunExplosion_WrongPassword` | `tests/parity/admin/explosion_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T16:161 | `TestRunExplosion_BadTokenAborts` | `tests/parity/admin/explosion_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T16:182 | `TestRunExplosion_MissingMarkerRejected` | `tests/parity/admin/explosion_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T16:204 | `TestRunExplosion_UnexpectedRootFileRejected` | `tests/parity/admin/explosion_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T16:229 | `TestRunExplosion_UnexpectedVaultFileRejected` | `tests/parity/admin/explosion_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T16:254 | `TestRunExplosion_RemovesWrapKeyFromStore` | `tests/parity/admin/explosion_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T16:288 | `TestRunExplosion_ContinuesWhenWrapKeyCleanupFails` | `tests/parity/admin/explosion_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T16:331 | `TestVerifyExplosionPassword_NonTerminalPathMatchesPriorBehavior` | `tests/parity/admin/explosion_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T16:380 | `TestVerifyExplosionPassword_TerminalPathUsesNoEchoReadSecret` | `tests/parity/admin/explosion_unix_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T16:416 | `TestRunExplosion_LockHeldDuringConfirmationBlocksDestructivePurge` | `tests/parity/admin/explosion_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T16:459 | `TestValidateKinkoDataDirLayout_ToleratesPresentMutationLockFile` | `tests/parity/admin/explosion_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T16:485 | `TestRunExplosion_RevalidatesLayoutUnderLockAfterConfirmation` | `tests/parity/admin/explosion_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T16:523 | `TestRunConfig_SetMutationLockConflictExitCode` | `tests/parity/admin/explosion_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T17:14 | `TestHdiutilPathUsesSystemBinary` | `tests/parity/folder/folder_backend_darwin_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T17:20 | `TestFolderBackendEnvDoesNotSetPath` | `tests/parity/folder/folder_backend_darwin_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T17:26 | `TestHdiutilFolderBackendRejectsSymlinkedImagePath` | `tests/parity/folder/folder_backend_darwin_test.odin`, same ID (I62) | 65 | folder-archive | folder | V |
| T17:74 | `TestHdiutilFolderBackendRejectsSymlinkedStorageDirectory` | `tests/parity/folder/folder_backend_darwin_test.odin`, same ID (I62) | 110 | folder-archive | folder | V |
| T17:119 | `TestHdiutilFolderBackendRejectsNonDirectoryImagePath` | `tests/parity/folder/folder_backend_darwin_test.odin`, same ID (I62) | 158 | folder-archive | folder | V |
| T17:167 | `TestHdiutilFolderBackendMountRequiresExistingImagePath` | `tests/parity/folder/folder_backend_darwin_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T17:187 | `TestHdiutilFolderBackendRejectsInvalidFolderStorageID` | `tests/parity/folder/folder_backend_darwin_test.odin`, same ID (I62) | 216 | folder-archive | folder | V |
| T17:225 | `TestParseHdiutilInfoMountedRequiresExactMountpoint` | `tests/parity/folder/folder_backend_darwin_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T17:232 | `TestParseHdiutilInfoPlistMountedAcceptsExactMountpoint` | `tests/parity/folder/folder_backend_darwin_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T17:259 | `TestParseHdiutilInfoPlistMountedRejectsDifferentMountpoint` | `tests/parity/folder/folder_backend_darwin_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T17:270 | `TestParseHdiutilInfoPlistMountedRejectsMalformedPlist` | `tests/parity/folder/folder_backend_darwin_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T17:277 | `TestParseHdiutilInfoMountedAcceptsExactMountpoint` | `tests/parity/folder/folder_backend_darwin_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T17:284 | `TestParseHdiutilInfoMountedAcceptsLabeledMountpoint` | `tests/parity/folder/folder_backend_darwin_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T17:291 | `TestParseHdiutilInfoMountedAcceptsLabeledMountpointWithColon` | `tests/parity/folder/folder_backend_darwin_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T17:306 | `TestParseHdiutilInfoPlistMountedResolvesSymlinkedMountpoint` | `tests/parity/folder/folder_backend_darwin_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T17:346 | `TestParseHdiutilInfoPlistMountedFallsBackToCleanPathWhenUnresolvable` | `tests/parity/folder/folder_backend_darwin_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T17:361 | `TestCanonicalizeMountpointForComparisonResolvesSymlinks` | `tests/parity/folder/folder_backend_darwin_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T17:377 | `TestCanonicalizeMountpointForComparisonFallsBackWhenMissing` | `tests/parity/folder/folder_backend_darwin_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T18:11 | `TestLinuxFolderBackendUnavailable` | `tests/parity/folder/folder_backend_linux_test.odin`, same ID (I62). The generic backend passed on Darwin. Native Linux remains open. | – | folder-archive | folder | I |
| T19:17 | `TestRunFolderRemove_DeletesConfigAndStorageByDefault` | `tests/parity/folder/folder_lifecycle_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T19:41 | `TestRunFolderRemove_PreservesStorageWithKeepStorage` | `tests/parity/folder/folder_lifecycle_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T19:61 | `TestRunFolderRemove_ConfirmsStorageDeletion` | `tests/parity/folder/folder_lifecycle_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T19:88 | `TestRunFolderRemove_RefusesMountedFolder` | `tests/parity/folder/folder_lifecycle_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T19:114 | `TestRunFolderRemove_ReportsLeftoverStorageWhenStorageDeletionFails` | `tests/parity/folder/folder_lifecycle_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T19:167 | `TestRunFolderRemove_BlocksConcurrentFolderAdd` | `tests/parity/folder/folder_lifecycle_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T19:266 | `TestRunFolderUnlock_SerializesMountTransition` | `tests/parity/folder/folder_lifecycle_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T19:398 | `TestRegisterFolderOwnerExitSignalsIncludesSighup` | `tests/parity/folder/folder_lifecycle_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T19:434 | `TestRunFolderUnlockRegistersSignalHandlerBeforeMount` | `tests/parity/folder/folder_lifecycle_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T19:523 | `TestRunFolderUnlockSkipsUnmountWhenAlreadyUnmountedOnHoldExit` | `tests/parity/folder/folder_lifecycle_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T19:576 | `TestEnsureFolderGitignoreEntryHandlesConcurrentCreateRace` | `tests/parity/folder/folder_lifecycle_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T19:624 | `TestEnsureFolderGitignoreEntryUsesDefaultModeWhenCreatedConcurrently` | `tests/parity/folder/folder_lifecycle_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T20:14 | `TestFolderStorageRejectsInvalidFolderIDBeforeCreatingRoot` | `tests/parity/folder/folder_storage_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T20:32 | `TestFolderUnlockRejectsInvalidStorageIDBeforeBackendAccess` | `tests/parity/folder/folder_storage_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T20:69 | `TestFolderUnlockRejectsMissingStorageBeforeBackendAccess` | `tests/parity/folder/folder_storage_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T20:102 | `TestFolderStorageMetadataRejectsSymlinkedMetadataFile` | `tests/parity/folder/folder_storage_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T21:139 | `TestFolderAddRegistersEncryptedConfigAndGitignore` | `tests/parity/folder/folder_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T21:228 | `TestFolderAddDoesNotPersistRecordWhenGitignoreUpdateFails` | `tests/parity/folder/folder_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T21:271 | `TestFolderAddRestoresGitignoreWhenConfigSaveFails` | `tests/parity/folder/folder_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T21:322 | `TestFolderAddPreservesExistingGitignoreMode` | `tests/parity/folder/folder_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T21:342 | `TestFolderAddRemovesNewGitignoreWhenConfigSaveFails` | `tests/parity/folder/folder_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T21:357 | `TestFolderAddPreservesPreexistingStorageWhenRegistrationFails` | `tests/parity/folder/folder_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T21:381 | `TestFolderAddRejectsSymlinkedStorageDirectory` | `tests/parity/folder/folder_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T21:409 | `TestFolderAddRejectsSymlinkedStorageRoot` | `tests/parity/folder/folder_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T21:429 | `TestCleanupFolderStorageDoesNotFollowSymlinkedStorageRoot` | `tests/parity/folder/folder_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T21:458 | `TestFolderStorageMetadataRejectsSymlinkedStorageDirectory` | `tests/parity/folder/folder_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T21:485 | `TestFolderAddRejectsSymlinkedGitignoreWithoutWritingTarget` | `tests/parity/folder/folder_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T21:521 | `TestFolderGitignoreEscapesPatternNames` | `tests/parity/folder/folder_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T21:540 | `TestFolderGitignoreDoesNotTreatCommentsOrNegationsAsIgnored` | `tests/parity/folder/folder_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T21:558 | `TestFolderBackendCommandRedactsSecretStdinFromErrors` | `tests/parity/folder/folder_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T21:574 | `TestFolderRejectsUnsafeNames` | `tests/parity/folder/folder_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T21:583 | `TestFolderUnlockPathStatusAndLockUseBackend` | `tests/parity/folder/folder_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T21:650 | `TestFolderUnlockSoftUnmountsOnOwnerExitByDefault` | `tests/parity/folder/folder_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T21:675 | `TestFolderUnlockDoesNotEnsureBackendStorage` | `tests/parity/folder/folder_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T21:700 | `TestFolderUnlockPreservesPreexistingEmptyMountpoint` | `tests/parity/folder/folder_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T21:724 | `TestFolderLockPreservesMountpointDirectory` | `tests/parity/folder/folder_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T21:748 | `TestFolderLockReportsUnmountGuidance` | `tests/parity/folder/folder_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T21:772 | `TestFolderUnlockHoldAcceptedAsCompatibilityNoOp` | `tests/parity/cli/wiring_test.odin` `folder_hold_and_admin_mount_guard` (I102, I103) | – | folder-archive | cli | V |
| T21:793 | `TestFolderUnlockRejectsSymlinkedStorageBeforeBackendAccess` | `tests/parity/folder/folder_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T21:830 | `TestFolderUnlockRequiresUnlockedSession` | `tests/parity/folder/folder_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T21:851 | `TestFolderLockRequiresUnlockedSessionBeforeUnmount` | `tests/parity/folder/folder_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T21:872 | `TestFolderUnlockKeepsMountAfterKinkoLockUntilOwnerExit` | `tests/parity/folder/folder_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T21:918 | `TestFolderUnlockRejectsNonEmptyMountpoint` | `tests/parity/folder/folder_test.odin`, same ID (I62) | – | folder-archive | folder | V |
| T21:942 | `TestFolderCobraWiring` | `tests/parity/cli/wiring_test.odin` `folder_hold_and_admin_mount_guard` (I102, I103) | – | folder-archive | cli | V |
| T22:12 | `TestRunHookEnterWithOptions_RendersTrackingBeforeEscapedExports` | `tests/parity/secrets-shell/direnv_hook_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T22:60 | `TestRunHookEnterWithOptions_TracksOverlappingScopeKeyOnce` | `tests/parity/secrets-shell/direnv_hook_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T22:79 | `TestRunHookLeaveWithOptions_RendersValidatedCleanup` | `tests/parity/secrets-shell/direnv_hook_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T22:91 | `TestRunHookLeaveWithOptions_MissingStateOnlyUnsetsTracker` | `tests/parity/secrets-shell/direnv_hook_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T22:103 | `TestRunHookLeaveWithOptions_RejectsManipulatedTrackingBeforeOutput` | `tests/parity/secrets-shell/direnv_hook_test.odin`, same ID (I62) | 109 | secrets-shell | secrets-shell | V |
| T22:126 | `TestHookCommands_RejectUnsupportedShells` | `tests/parity/secrets-shell/direnv_hook_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T22:145 | `TestRunHookEnterWithOptions_LockedSessionFailsButLeaveNeedsNoVault` | `tests/parity/secrets-shell/direnv_hook_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T22:178 | `TestNewHookCommand_PreflightBoundary` | `tests/parity/cli/dispatch_test.odin` `preflight_order` (I102, I103) | – | secrets-shell | cli | V |
| T22:224 | `TestRun_HookCobraWiring` | `tests/parity/cli/wiring_test.odin` `shell_and_child_dispatch` (I102, I103) | – | secrets-shell | cli | V |
| T22:256 | `TestRun_HookLeaveIgnoresInvalidBootstrapFile` | `tests/parity/cli/dispatch_test.odin` `preflight_order` (I102, I103) | – | secrets-shell | cli | V |
| T23:17 | `TestRunInit_OverInitializedVault_PipedSuccessRotatesPassword` | `tests/parity/admin/init_reinit_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T23:54 | `TestRunInit_OverInitializedVault_WrongOldPasswordFailsAndVaultIntact` | `tests/parity/admin/init_reinit_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T23:81 | `TestRunInit_OverInitializedVault_DeclineConfirmationAbortsWithVaultIntact` | `tests/parity/admin/init_reinit_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T23:110 | `TestRunInit_OverInitializedVault_WrongConfirmationTokenAbortsWithVaultIntact` | `tests/parity/admin/init_reinit_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T23:142 | `TestRunInit_PartialVaultArtifact_StillRefusedWithoutExplosionFlow` | `tests/parity/admin/init_reinit_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T24:5 | `TestNewMachineIDIsValid` | `tests/parity/vault/machine_id_test.odin`, same ID (I18) | – | vault | vault | V |
| T24:22 | `TestMachineIDValidation` | `tests/parity/vault/machine_id_test.odin`, same ID (I18) | 34 | vault | vault | V |
| T24:42 | `TestInitVaultPopulatesMachineIDAndLegacyMetaLoads` | `tests/parity/vault/machine_id_test.odin`, same ID (I18) | – | vault | vault | V |
| T25:11 | `TestMigrationPreviewApplyIdempotenceAndDoctorLifecycle` | `tests/parity/admin/migration_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T25:70 | `TestMigrationJSONAndCobraFlags` | `tests/parity/cli/wiring_test.odin` `admin_password_migration_and_doctor` (I102, I103) | – | session-admin | cli | V |
| T25:97 | `TestMigrationHelpDocumentsFlags` | `tests/parity/cli/wiring_test.odin` `admin_password_migration_and_doctor` (I102, I103) | – | session-admin | cli | V |
| T25:110 | `TestMigrationErrorClassification` | `tests/parity/cli/wiring_test.odin` `admin_password_migration_and_doctor` (I102, I103) | 111, 118, 126, 134, 150, 166, 182, 195 | session-admin | cli | V |
| T25:212 | `TestMigrationAuthenticatesAgainstLockedMetadataSnapshot` | `tests/parity/admin/migration_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T26:13 | `TestMoveLocalToSharedSuccess` | `tests/parity/secrets-shell/move_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T26:37 | `TestMoveSharedToLocalSuccess` | `tests/parity/secrets-shell/move_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T26:61 | `TestMoveRequiresOverwriteForDestinationConflict` | `tests/parity/secrets-shell/move_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T26:91 | `TestMoveOverwriteReplacesDestinationAndDeletesSource` | `tests/parity/secrets-shell/move_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T26:114 | `TestMoveMissingSourceDoesNotCreateDestinationScope` | `tests/parity/secrets-shell/move_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T26:141 | `TestMoveConfirmationDeclineLeavesVaultUnchanged` | `tests/parity/secrets-shell/move_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T26:168 | `TestMoveYesBypassesPromptOnly` | `tests/parity/secrets-shell/move_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T26:188 | `TestMoveDoesNotPrintSecretValues` | `tests/parity/secrets-shell/move_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T26:207 | `TestMovePreservesUnrelatedScopes` | `tests/parity/secrets-shell/move_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T26:234 | `TestMovePersistenceFailureLeavesVaultUnchanged` | `tests/parity/secrets-shell/move_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T26:274 | `TestMoveRejectsInvalidArguments` | `tests/parity/cli/wiring_test.odin` `command_tree_and_arity` (I102, I103) | 288 | secrets-shell | cli | V |
| T26:322 | `TestRunMove_LockNotHeldDuringPrompt` | `tests/parity/secrets-shell/move_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T26:381 | `TestRunMove_RevalidatesUnderLockAfterConcurrentDeletion` | `tests/parity/secrets-shell/move_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T27:20 | `TestReadPasswordBytesFromFD_DoesNotLeaveOriginalFDNonblocking` | `tests/parity/input/password_change_fd_unix_test.odin`, same ID (I18, I24) | – | session-admin | input | V |
| T27:59 | `TestReadPasswordBytesFromFD_RestoresBlockingModeOnTimeout` | `tests/parity/input/password_change_fd_unix_test.odin`, same ID (I18, I24) | – | session-admin | input | V |
| T28:33 | `TestRunPasswordChange_Success` | `tests/parity/admin/password_change_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T28:58 | `TestRunPasswordChange_RemovesOldSessionWrapKeyAccount` | `tests/parity/admin/password_change_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T28:103 | `TestRunPasswordChange_TrimsWhitespace` | `tests/parity/admin/password_change_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T28:122 | `TestRunPasswordChange_AllowsShortNewPassword` | `tests/parity/admin/password_change_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T28:138 | `TestRunPasswordChange_RejectsSamePasswordWithSpecificMessage` | `tests/parity/admin/password_change_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T28:159 | `TestRunPasswordChange_RejectsWhitespaceOnlyPasswordChange` | `tests/parity/admin/password_change_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T28:180 | `TestRunPasswordChange_PrioritizesCurrentPasswordAuthOverSamePasswordPolicy` | `tests/parity/admin/password_change_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T28:201 | `TestNormalizeConfirmedPassword_TrimsBeforeComparison` | `tests/parity/input/password_change_test.odin`, same ID (I18, I24) | – | session-admin | input | V |
| T28:211 | `TestRunPasswordChange_AuthFailureExitCode` | `tests/parity/admin/password_change_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T28:225 | `TestRunPasswordChange_MetadataSafetyValidationExitCode` | `tests/parity/admin/password_change_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T28:254 | `TestRunPasswordChange_KeyLenValidationExitCode` | `tests/parity/admin/password_change_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T28:283 | `TestRunPasswordChange_RevocationFailureDoesNotCommitPasswordChange` | `tests/parity/admin/password_change_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T28:316 | `TestRunPasswordChange_LegacyVaultUpgradesSessionKeyMetadata` | `tests/parity/admin/password_change_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T28:357 | `TestRunPasswordChange_MutationLockConflict` | `tests/parity/admin/password_change_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T28:388 | `TestAcquireMutationLock_WritesMetadataAndReleases` | `tests/parity/admin/password_change_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T28:413 | `TestAcquireMutationLock_TakesOverStaleSameHostLock` | `tests/parity/admin/password_change_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T28:447 | `TestAcquireMutationLock_CorruptLockBlocks` | `tests/parity/admin/password_change_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T28:473 | `TestAcquireMutationLock_ConcurrentStaleTakeoverOnlyOneWinner` | `tests/parity/admin/password_change_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T28:558 | `TestReadPasswordFromFD_RejectsOversizedInput` | `tests/parity/input/password_change_test.odin`, same ID (I18, I24) | – | session-admin | input | V |
| T28:575 | `TestReadPasswordFromFD_TimesOutOnNonEOFStream` | `tests/parity/input/password_change_test.odin`, same ID (I18, I24) | – | session-admin | input | V |
| T28:590 | `TestPasswordFDReadTimeout_InvalidEnvFallsBackToDefault` | `tests/parity/input/password_change_test.odin`, same ID (I18, I24) | – | session-admin | input | V |
| T29:12 | `TestRunPathPruneMissingPreviewRequiresPasswordBeforeOutput` | `tests/parity/secrets-shell/prune_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T29:37 | `TestRunPathPruneMissingPreviewReportsOnlyMissingPathScopes` | `tests/parity/secrets-shell/prune_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T29:84 | `TestRunPathPruneMissingYesDeletesOnlyStalePathScopes` | `tests/parity/secrets-shell/prune_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T29:115 | `TestRunPathPruneMissingDoesNotDeleteSharedScope` | `tests/parity/secrets-shell/prune_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T29:133 | `TestRunPathPruneMissingAllProfiles` | `tests/parity/secrets-shell/prune_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T29:163 | `TestRunPathPruneMissingSkipsAmbiguousPaths` | `tests/parity/secrets-shell/prune_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T29:195 | `TestRunPathPruneMissingJSONOutput` | `tests/parity/secrets-shell/prune_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T30:28 | `TestPermanentSessionUsesExplicitSignedMarker` | `tests/parity/admin/permanent_unlock_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T30:64 | `TestLegacyZeroExpiryDoesNotBecomePermanent` | `tests/parity/admin/permanent_unlock_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T30:99 | `TestRunUnlockPermanentOutputRefreshAndMutualExclusion` | `tests/parity/admin/permanent_unlock_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T30:157 | `TestRunCobraPermanentUnlockRefreshStatusAndLock` | `tests/parity/cli/dispatch_test.odin` `session_lifecycle_and_refresh` (I102, I103) | – | session-admin | cli | V |
| T30:195 | `TestRunCobraPermanentAndTimeoutFailsBeforePreflight` | `tests/parity/cli/dispatch_test.odin` `preflight_order` (I102, I103) | – | session-admin | cli | V |
| T30:205 | `TestPasswordChangeInvalidatesPermanentSession` | `tests/parity/admin/password_change_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T30:222 | `TestDoctorTreatsPermanentSessionAsActive` | `tests/parity/admin/permanent_unlock_test.odin`, same ID (I86, I87) | – | session-admin | admin | V |
| T31:15 | `TestGoFileLineLimits` | `tests/repository_policy.py` checks the 1,000-line limit on Odin files, I5 and I12 | – | cli-delivery | foundation | V |
| T31:53 | `TestDefaultBuildHasNoBWSSDKDependency` | `tests/repository_policy.py` rejects Go sources and unapproved Bitwarden SDK imports, I5 and I12 | – | cli-delivery | foundation | V |
| T32:59 | `TestRestoreE2E_RoundTrip` | same ID (I41, I52) | – | folder-archive | archive | V |
| T32:114 | `TestRestoreE2E_WrongPassword` | same ID (I41, I52) | – | folder-archive | archive | V |
| T32:136 | `TestRestoreE2E_ExistingVaultAtTarget` | same ID (I41, I52) | – | folder-archive | archive | V |
| T32:178 | `TestRestoreE2E_TamperedArchive` | same ID (I41, I52) | – | folder-archive | archive | V |
| T32:219 | `TestRestoreE2E_HostileArchives` | same ID (I41, I52) | 230, 253, 278 | folder-archive | archive | V |
| T32:316 | `TestRestoreE2E_IncludeBootstrap` | same ID (I41, I52) | 317, 343 | folder-archive | archive | V |
| T32:367 | `TestRestoreE2E_ExistingBootstrapConfigAtTarget` | same ID (I41, I52) | – | folder-archive | archive | V |
| T32:405 | `TestRestoreE2E_MutationLockConflict` | same ID (I41, I52) | – | folder-archive | archive | V |
| T33:72 | `TestValidateRestoreArchiveEntries_ValidArchiveWithoutBootstrap` | same ID (I41, I52) | – | folder-archive | archive | V |
| T33:100 | `TestValidateRestoreArchiveEntries_ValidArchiveWithBootstrap` | same ID (I41, I52) | – | folder-archive | archive | V |
| T33:116 | `TestValidateRestoreArchiveEntries_MissingRequiredEntry` | same ID (I41, I52) | – | folder-archive | archive | V |
| T33:134 | `TestValidateRestoreArchiveEntries_ExtraUnexpectedEntry` | same ID (I41, I52) | – | folder-archive | archive | V |
| T33:147 | `TestValidateRestoreArchiveEntries_DuplicateBootstrapEntries` | same ID (I41, I52) | – | folder-archive | archive | V |
| T33:160 | `TestValidateRestoreArchiveEntries_ManifestVersionMismatch` | same ID (I41, I52) | – | folder-archive | archive | V |
| T33:183 | `TestValidateRestoreArchiveEntries_ManifestFilesListMismatch` | same ID (I41, I52) | – | folder-archive | archive | V |
| T33:206 | `TestValidateRestoreArchiveEntries_BootstrapPresentTrueButAbsent` | same ID (I41, I52) | – | folder-archive | archive | V |
| T33:229 | `TestValidateRestoreArchiveEntries_BootstrapPresentFalseButPresent` | same ID (I41, I52) | – | folder-archive | archive | V |
| T34:10 | `TestRestoreStagingDoesNotFollowPreexistingSymlink` | same ID (I41, I52) | – | folder-archive | archive | V |
| T34:47 | `TestRestoreStagingDoesNotReusePermissiveFile` | same ID (I41, I52) | – | folder-archive | archive | V |
| T34:73 | `TestRestoreStagingFailurePreservesPreexistingStagingPath` | same ID (I41, I52) | – | folder-archive | archive | V |
| T35:12 | `TestRestoreParseOptions` | `tests/parity/cli/dispatch_test.odin` `archive_dispatch`, `tests/parity/cli/restore_test.odin` `restore_password_flag_defaults_and_values` (I102, I103) | 13, 23, 33, 55, 83 | folder-archive | cli | V |
| T35:94 | `TestRestoreCheckTargetStatePolicy` | same ID (I41, I52) | 95, 109 | folder-archive | archive | V |
| T35:127 | `TestRestoreCheckBootstrapPolicy` | same ID (I41, I52) | 128, 138, 145 | folder-archive | archive | V |
| T35:171 | `TestRestoreStageAndCommitFiles_Success` | same ID (I41, I52) | – | folder-archive | archive | V |
| T35:220 | `TestRestoreStageAndCommitFiles_FailureCleansUp` | same ID (I41, I52) | – | folder-archive | archive | V |
| T35:314 | `TestRestoreVerifyVaultUsable` | same ID (I41, I52) | 315, 324 | folder-archive | archive | V |
| T35:341 | `TestRestoreWriteBootstrapConfig` | same ID (I41, I52) | 342, 366 | folder-archive | archive | V |
| T35:392 | `TestRestoreZipReadErrorExitCode` | same ID (I41, I52) | 404 | folder-archive | archive | V |
| T35:414 | `TestRestoreParseVaultMetaBytes` | same ID (I41, I52) | 415, 440, 447 | folder-archive | archive | V |
| T36:29 | `TestReadPasswordLockedZip_ValidArchiveRoundTrip` | same ID (I41, I52) | – | folder-archive | archive | V |
| T36:59 | `TestRestoreZipArchive_EntryMissingReturnsPolicyError` | same ID (I41, I52) | – | folder-archive | archive | V |
| T36:82 | `TestReadPasswordLockedZip_WrongPasswordIsAuthError` | same ID (I41, I52) | – | folder-archive | archive | V |
| T36:99 | `TestReadPasswordLockedZip_TruncatedEOCDIsPolicyError` | same ID (I41, I52) | – | folder-archive | archive | V |
| T36:117 | `TestReadPasswordLockedZip_GarbageEOCDIsPolicyError` | same ID (I41, I52) | – | folder-archive | archive | V |
| T36:137 | `TestReadPasswordLockedZip_WrongCompressionMethodIsPolicyError` | same ID (I41, I52) | – | folder-archive | archive | V |
| T36:167 | `TestReadPasswordLockedZip_ZIP64FieldsRejected` | same ID (I41, I52) | – | folder-archive | archive | V |
| T36:191 | `TestReadPasswordLockedZip_ZIP64CentralDirSizeSentinelRejected` | same ID (I41, I52) | – | folder-archive | archive | V |
| T36:212 | `TestReadPasswordLockedZip_DuplicateEntryNamesRejected` | same ID (I41, I52) | – | folder-archive | archive | V |
| T36:226 | `TestReadPasswordLockedZip_TamperedCiphertextByteIsPolicyNotAuth` | same ID (I41, I52) | – | folder-archive | archive | V |
| T36:274 | `TestMaxRestoreZipEntrySize_ConstantValue` | same ID (I41, I52) | – | folder-archive | archive | V |
| T36:281 | `TestReadPasswordLockedZip_OversizedDeclaredUncompressedSizeRejected` | same ID (I41, I52) | – | folder-archive | archive | V |
| T37:10 | `TestNormalizeShell` | `tests/parity/secrets-shell/import_export_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T37:30 | `TestMaskValue` | `tests/parity/secrets-shell/display_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T37:39 | `TestParseGetArgs_AllowsFlagsAfterKey` | `tests/parity/cli/dispatch_test.odin` `secrets_and_config_dispatch` (I102, I103) | – | secrets-shell | cli | V |
| T37:55 | `TestRunGet_RevealAndForceAfterKeyWorks` | `tests/parity/cli/dispatch_test.odin` `secrets_and_config_dispatch` (I102, I103) | – | secrets-shell | cli | V |
| T37:73 | `TestRunGet_SameKeyAcrossDirectoriesResolvesBySelectedPath` | `tests/parity/secrets-shell/display_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T37:111 | `TestRunGet_PrefersDirectoryLocalOverSharedForSameKey` | `tests/parity/secrets-shell/display_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T37:132 | `TestRenderPosix` | `tests/parity/secrets-shell/import_export_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T37:143 | `TestSelectExecSecrets` | `tests/parity/secrets-shell/exec_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T37:163 | `TestSelectExecSecrets_RequiresSelection` | `tests/parity/secrets-shell/exec_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T37:170 | `TestRunProfile_ListSortedStoredProfiles` | `tests/parity/secrets-shell/display_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T37:204 | `TestRunProfile_ListEmptyWhenOnlySharedKeysExist` | `tests/parity/secrets-shell/display_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T37:230 | `TestRunProfile_RejectsExtraArgs` | `tests/parity/cli/wiring_test.odin` `command_tree_and_arity` (I102, I103) | – | secrets-shell | cli | V |
| T37:242 | `TestRunProfile_RejectsUnknownSubcommand` | `tests/parity/cli/wiring_test.odin` `command_tree_and_arity` (I102, I103) | – | secrets-shell | cli | V |
| T38:11 | `TestParseImportAssignments_PosixRoundTrip` | `tests/parity/shell-codec/runtime_import_export_test.odin`, same ID (I18) | – | secrets-shell | shell-codec | V |
| T38:25 | `TestParseImportAssignments_FishRoundTrip` | `tests/parity/shell-codec/runtime_import_export_test.odin`, same ID (I18) | – | secrets-shell | shell-codec | V |
| T38:39 | `TestParseImportAssignments_FishEscapes` | `tests/parity/shell-codec/runtime_import_export_test.odin`, same ID (I18) | 49 | secrets-shell | shell-codec | V |
| T38:65 | `TestParseImportAssignments_FishRejectsInvalidEscapes` | `tests/parity/shell-codec/runtime_import_export_test.odin`, same ID (I18) | 84 | secrets-shell | shell-codec | V |
| T38:96 | `TestParseImportAssignments_NuRoundTrip` | `tests/parity/shell-codec/runtime_import_export_test.odin`, same ID (I18) | – | secrets-shell | shell-codec | V |
| T38:110 | `TestParseImportAssignments_RedactsRawInput` | `tests/parity/shell-codec/runtime_import_export_test.odin`, same ID (I18) | – | secrets-shell | shell-codec | V |
| T38:128 | `TestParseImportAssignments_PosixCommonFormats` | `tests/parity/shell-codec/runtime_import_export_test.odin`, same ID (I18) | 167 | secrets-shell | shell-codec | V |
| T38:179 | `TestParseImportAssignments_PreservesQuotedWhitespace` | `tests/parity/shell-codec/runtime_import_export_test.odin`, same ID (I18) | – | secrets-shell | shell-codec | V |
| T38:189 | `TestParseImportAssignments_LongLine` | `tests/parity/shell-codec/runtime_import_export_test.odin`, same ID (I18) | – | secrets-shell | shell-codec | V |
| T38:207 | `TestParseImportAssignments_IgnoresCommentLines` | `tests/parity/shell-codec/runtime_import_export_test.odin`, same ID (I18) | – | secrets-shell | shell-codec | V |
| T38:218 | `TestParseImportScopes_OnlyExplicitMarkersSwitchScope` | `tests/parity/shell-codec/runtime_import_export_test.odin`, same ID (I18) | – | secrets-shell | shell-codec | V |
| T38:232 | `TestRunImport_YesSkipsSummaryAndPromptsAndImports` | `tests/parity/secrets-shell/import_export_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T38:257 | `TestRunImport_YesConfirmWithValuesWithoutForceSkipsPrompts` | `tests/parity/secrets-shell/import_export_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T38:288 | `TestImportPromptPolicy` | `tests/parity/secrets-shell/import_export_test.odin`, same ID (I62) | 332 | secrets-shell | secrets-shell | V |
| T38:343 | `TestRunExport_EmitsSharedAndRepoSpecificBlocksWithCommentsAndOverride` | `tests/parity/secrets-shell/import_export_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T38:386 | `TestRunExport_WithScopeCommentsEmitsMarkers` | `tests/parity/secrets-shell/import_export_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T38:413 | `TestRunExport_SharedOnlyOmitsRepoSpecificBlock` | `tests/parity/secrets-shell/import_export_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T38:449 | `TestRunExport_ExcludeFiltersSharedAndRepoScopes` | `tests/parity/secrets-shell/import_export_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T38:482 | `TestRunExport_ExcludeRepeatableAndWhitespaceAndUnknownKey` | `tests/parity/secrets-shell/import_export_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T38:509 | `TestRunExport_ExcludeRejectsInvalidKey` | `tests/parity/secrets-shell/import_export_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T38:528 | `TestRunExport_LockedSessionExitCode` | `tests/parity/secrets-shell/import_export_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T38:555 | `TestRunExport_ExcludeScopeCommentBehaviorWhenBlocksBecomeEmpty` | `tests/parity/secrets-shell/import_export_test.odin`, same ID (I62) | 556, 586 | secrets-shell | secrets-shell | V |
| T38:610 | `TestRunImport_ExportRoundTripWithExcludeImportsOnlyNonExcludedAssignments` | `tests/parity/secrets-shell/import_export_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T38:670 | `TestRunImport_ExportRoundTripPreservesSharedAndRepoSpecificScopesByDefault` | `tests/parity/secrets-shell/import_export_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T38:711 | `TestRunImport_SharedOnlyDoesNotCreateRepoScope` | `tests/parity/secrets-shell/import_export_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T38:737 | `TestRunImport_AcceptsSharedScopeMarkersWithoutAllowShared` | `tests/parity/secrets-shell/import_export_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T38:752 | `TestRunImport_RejectsFileAndNonEmptyStdin` | `tests/parity/secrets-shell/import_export_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T38:774 | `TestRunImport_MissingFileExitCode` | `tests/parity/secrets-shell/import_export_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T38:792 | `TestRunImport_FileInputAllowsEmptyRedirectedStdin` | `tests/parity/secrets-shell/import_export_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T38:809 | `TestRunImport_RejectsInvalidScopeMarker` | `tests/parity/secrets-shell/import_export_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T38:827 | `TestRunImport_MutationLockConflictExitCode` | `tests/parity/secrets-shell/import_export_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T39:28 | `TestParseImportAssignments_MultilineQuotedValueRoundTrip` | `tests/parity/shell-codec/runtime_import_multiline_test.odin`, same ID (I18) | 42 | secrets-shell | shell-codec | V |
| T39:59 | `TestParseImportAssignments_MultilineQuotedValueRoundTrip_MultiKeyDocument` | `tests/parity/shell-codec/runtime_import_multiline_test.odin`, same ID (I18) | 62 | secrets-shell | shell-codec | V |
| T39:107 | `TestParseImportAssignments_CRLFInsideQuotesUnchanged` | `tests/parity/shell-codec/runtime_import_multiline_test.odin`, same ID (I18) | 119 | secrets-shell | shell-codec | V |
| T39:133 | `TestParseImportScopes_UnterminatedMultilineValueCitesOriginalStartLine` | `tests/parity/shell-codec/runtime_import_multiline_test.odin`, same ID (I18) | 156 | secrets-shell | shell-codec | V |
| T39:174 | `TestParseImportAssignments_PosixDoubleQuoteEscapes` | `tests/parity/shell-codec/runtime_import_multiline_test.odin`, same ID (I18) | – | secrets-shell | shell-codec | V |
| T39:185 | `TestParseImportAssignments_PosixDoubleQuoteTrailingContentIsParseError` | `tests/parity/shell-codec/runtime_import_multiline_test.odin`, same ID (I18) | – | secrets-shell | shell-codec | V |
| T39:199 | `TestParseImportAssignments_PosixDoubleQuoteEscapedTrailingQuoteIsUnterminated` | `tests/parity/shell-codec/runtime_import_multiline_test.odin`, same ID (I18) | – | secrets-shell | shell-codec | V |
| T39:215 | `TestRunImport_FileInputAllowsLargeWhitespaceStdinUnderBound` | `tests/parity/secrets-shell/import_export_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T39:233 | `TestRunImport_FileInputDetectsConflictWithinBoundedRead` | `tests/parity/secrets-shell/import_export_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T40:11 | `TestRunGetMissingSecretExitStatus` | `tests/parity/cli/wiring_test.odin` `shell_and_child_dispatch` (I102, I103) | 20 | secrets-shell | cli | V |
| T40:40 | `TestRunExecMissingSecretDoesNotStartChild` | `tests/parity/cli/wiring_test.odin` `shell_and_child_dispatch` (I102, I103) | 58 | secrets-shell | cli | V |
| T40:79 | `TestRunRegisteredEmptyAndSharedSecretsSucceed` | `tests/parity/cli/wiring_test.odin` `shell_and_child_dispatch` (I102, I103) | 102 | secrets-shell | cli | V |
| T40:129 | `TestMissingSecretChild` | `tests/parity/process/runtime_missing_secret_test.odin`, same ID (I18, I23) | – | secrets-shell | process | V |
| T41:12 | `TestExportCommentMetadataCannotExecuteShellCommands` | `tests/parity/secrets-shell/security_test.odin`, same ID (I62) | 18 | secrets-shell | secrets-shell | V |
| T41:50 | `TestExportCommentMetadataEscapesControlCharacters` | `tests/parity/secrets-shell/security_test.odin`, same ID (I62) | 52 | secrets-shell | secrets-shell | V |
| T41:65 | `TestSetMalformedInputDoesNotDisclosePlaintext` | `tests/parity/secrets-shell/set_test.odin`, same ID (I62) | 68 | secrets-shell | secrets-shell | V |
| T42:12 | `TestShowSecrets_MergesSharedAndRepoSpecific` | `tests/parity/secrets-shell/display_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T42:36 | `TestRunShow_DefaultViewGroupsSharedAndResolvedPathScopes` | `tests/parity/secrets-shell/display_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T42:80 | `TestPasswordVerificationInputForUsesTerminalSecretReader` | `tests/parity/secrets-shell/tty_unix_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T42:94 | `TestPasswordVerificationInputForBuffersNonTerminalInput` | `tests/parity/secrets-shell/display_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T42:123 | `TestRunShow_AllScopes_RequiresPasswordBeforeOutput` | `tests/parity/secrets-shell/display_test.odin`, same ID (I62) | 145 | secrets-shell | secrets-shell | V |
| T42:165 | `TestRunShow_CurrentScopeDoesNotRequirePasswordPrompt` | `tests/parity/secrets-shell/display_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T42:186 | `TestRunShow_AllScopesUsesPasswordWhenSessionLocked` | `tests/parity/secrets-shell/display_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T42:206 | `TestRunShow_AllScopesRevealVerifiesPasswordBeforeRedirectGuard` | `tests/parity/secrets-shell/display_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T42:233 | `TestRunShow_AllScopes_MaskedAndSortedByPathAndKey` | `tests/parity/secrets-shell/display_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T42:287 | `TestRunShow_AllScopes_RevealShowsPlaintext` | `tests/parity/secrets-shell/display_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T42:317 | `TestRunShow_AllScopes_RevealBlockedWithoutForceOnRedirectedOutput` | `tests/parity/secrets-shell/display_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T42:335 | `TestRunShow_AllScopes_EmptyProfileStillPrintsProfileAndSharedHeaders` | `tests/parity/secrets-shell/display_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T42:355 | `TestRunShow_AllScopes_OmitsEmptyPathSections` | `tests/parity/secrets-shell/display_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T42:392 | `TestRunShow_AllScopes_NormalizesPathHeadersAndSortOrder` | `tests/parity/secrets-shell/display_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T42:432 | `TestRunShow_AllScopes_IgnoresPathOption` | `tests/parity/secrets-shell/display_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T42:463 | `TestRunShow_AllScopes_RejectsRelativeStoredPaths` | `tests/parity/secrets-shell/display_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T42:502 | `TestRunShow_IgnoresPositionalArgs` | `tests/parity/cli/dispatch_test.odin` `secrets_and_config_dispatch` (I102, I103) | – | secrets-shell | cli | V |
| T42:519 | `TestRunShow_AllScopes_IgnoresPositionalArgs` | `tests/parity/cli/dispatch_test.odin` `secrets_and_config_dispatch` (I102, I103) | – | secrets-shell | cli | V |
| T42:547 | `TestRunShow_AllScopes_RejectsCollidingNormalizedStoredPaths` | `tests/parity/secrets-shell/display_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T42:583 | `TestRunShow_AllScopes_AllowsCaseVariantPathsAsDistinctScopes` | `tests/parity/secrets-shell/display_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T42:617 | `TestRunShow_AllScopes_AllowsCaseVariantNonExistentPathsAsDistinctScopes` | `tests/parity/secrets-shell/display_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T42:651 | `TestRunShow_AllScopes_UsesSelectedProfileOnly` | `tests/parity/secrets-shell/display_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T43:17 | `TestMain` | `tests/parity/session/session_test.odin` per-test `setup` and `teardown` with `stores.fake_store` (I41, I131) | – | session-admin | session | V |
| T43:68 | `TestUnlockSession_TokenDoesNotStoreRawDEK` | same ID (I41) | – | session-admin | session | V |
| T43:129 | `TestLoadUnlockedDEK_FailsWhenWrapKeyMismatches` | same ID (I41) | – | session-admin | session | V |
| T43:156 | `TestLockSession_RemovesWrapKeyFromStore` | same ID (I41) | – | session-admin | session | V |
| T43:184 | `TestDeleteSessionWrapKey_MetaCorruptReturnsError` | same ID (I41) | – | session-admin | session | V |
| T43:198 | `TestLockSession_SucceedsWhenMetaCorruptIfTokenRemoved` | same ID (I41) | – | session-admin | session | V |
| T43:218 | `TestLockSessionWithWarning_ReportsCleanupFailure` | same ID (I41) | – | session-admin | session | V |
| T43:239 | `TestUnlockSession_MigratesLegacyPasswordDerivedSessionKey` | same ID (I41) | – | session-admin | session | V |
| T43:299 | `TestUnlockSession_MigrationContendsForMutationLock` | same ID (I41) | – | session-admin | session | V |
| T43:376 | `TestUnlockSession_NormalUnlockDoesNotBlockOnMutationLock` | same ID (I41) | – | session-admin | session | V |
| T44:72 | `TestRunSet_AssignmentArg` | `tests/parity/secrets-shell/set_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T44:86 | `TestRunSet_MultiAssignmentsArg` | `tests/parity/secrets-shell/set_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T44:103 | `TestRunSet_AssignmentsFromStdin` | `tests/parity/secrets-shell/set_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T44:121 | `TestRunSet_RejectsValueFlagAndSuggestsSetKey` | `tests/parity/cli/wiring_test.odin` `command_tree_and_arity` (I102, I103) | – | secrets-shell | cli | V |
| T44:133 | `TestRunSetKey_ValueFlagWorks` | `tests/parity/secrets-shell/set_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T44:147 | `TestRunSetKey_ExplicitEmptyValueFlagWorks` | `tests/parity/secrets-shell/set_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T44:161 | `TestRunSetKey_ValueFlagPreservesWhitespace` | `tests/parity/secrets-shell/set_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T44:172 | `TestRunSetKey_StdinValueTrimsWhitespace` | `tests/parity/secrets-shell/set_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T44:183 | `TestRunSetKey_KeyFirstValueFlagWorks` | `tests/parity/cli/dispatch_test.odin` `secrets_and_config_dispatch` (I102, I103) | – | secrets-shell | cli | V |
| T44:197 | `TestRunSet_AssignmentArgShared` | `tests/parity/secrets-shell/set_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T44:211 | `TestRunSet_SharedFlagAfterAssignmentWorks` | `tests/parity/cli/dispatch_test.odin` `secrets_and_config_dispatch` (I102, I103) | – | secrets-shell | cli | V |
| T44:225 | `TestRunSet_SharedDoesNotCreateRepoScope` | `tests/parity/secrets-shell/set_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T44:244 | `TestRunSetKey_ValueFlagWorksShared` | `tests/parity/secrets-shell/set_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T44:258 | `TestRunDelete_SharedKey` | `tests/parity/secrets-shell/delete_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T44:292 | `TestRunDelete_SharedAll` | `tests/parity/secrets-shell/delete_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T44:326 | `TestRunDelete_AllWrongPasswordLeavesDataUnchanged` | `tests/parity/secrets-shell/delete_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T44:363 | `TestRunDelete_MutationLockConflictExitCode` | `tests/parity/secrets-shell/delete_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T44:385 | `TestRunDelete_AllDeclineSkipsPasswordPromptAndLeavesDataUnchanged` | `tests/parity/secrets-shell/delete_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T44:418 | `TestRunDelete_AllWrongPasswordAfterConfirmationLeavesDataUnchanged` | `tests/parity/secrets-shell/delete_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T44:447 | `TestRunDelete_SharedAllWrongPasswordLeavesDataUnchanged` | `tests/parity/secrets-shell/delete_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T44:487 | `TestRunDelete_SharedAllDeclineSkipsPasswordPromptAndLeavesDataUnchanged` | `tests/parity/secrets-shell/delete_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T44:526 | `TestRunDelete_SharedAllWrongPasswordAfterConfirmationLeavesDataUnchanged` | `tests/parity/secrets-shell/delete_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T44:561 | `TestRunDelete_AllShowsTargetKeysBeforeConfirm` | `tests/parity/secrets-shell/delete_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T44:589 | `TestRunDelete_SharedAllShowsTargetKeysBeforeConfirm` | `tests/parity/secrets-shell/delete_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T44:617 | `TestRunDelete_SharedKeyWithoutSharedFlagReturnsHint` | `tests/parity/secrets-shell/delete_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T44:642 | `TestRunDelete_LockNotHeldDuringPrompt` | `tests/parity/secrets-shell/delete_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T44:696 | `TestRunDelete_AllLockNotHeldDuringPrompt` | `tests/parity/secrets-shell/delete_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T44:752 | `TestRunDelete_RevalidatesUnderLockAfterConcurrentDeletion` | `tests/parity/secrets-shell/delete_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T44:817 | `TestRunSet_MutationLockConflictExitCode` | `tests/parity/secrets-shell/set_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T44:841 | `TestParseSetAssignmentsFromReader_LargeValueSucceeds` | `tests/parity/secrets-shell/set_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T44:864 | `TestRunSet_LargeValueFromStdinRoundTrips` | `tests/parity/secrets-shell/set_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T44:882 | `TestParseSetAssignmentsFromReader_OverLimitValueFailsWithClearError` | `tests/parity/secrets-shell/set_test.odin`, same ID (I62) | – | secrets-shell | secrets-shell | V |
| T45:14 | `TestBootstrapStubBWSEndToEndIsAtomicReadOnlyAndIdentityIsolated` | `tests/parity/sync-run/sync_bootstrap_e2e_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T45:113 | `TestRunSyncBootstrapPreviewsThenAppliesThroughReadOnlyStub` | `tests/parity/sync-run/sync_bootstrap_e2e_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T45:187 | `TestBootstrapOutputAndProvenanceAreValueFree` | `tests/parity/sync-run/sync_bootstrap_e2e_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T46:62 | `TestBuildBootstrapPlanPinsSelectionMapsAndIdentitiesWithoutValues` | `tests/parity/sync-run/sync_bootstrap_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T46:104 | `TestBuildBootstrapPlanEnforcesEmptyTargetMergeAndExactConflicts` | `tests/parity/sync-run/sync_bootstrap_test.odin`, same ID (I62) | 122 | sync-run | sync-run | V |
| T46:143 | `TestApplyBootstrapPlanRegetsAllSourcesAndPublishesAtomically` | `tests/parity/sync-run/sync_bootstrap_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T46:170 | `TestBootstrapSourceDriftTargetDriftAndUnresolvedConflictFailClosed` | `tests/parity/sync-run/sync_bootstrap_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T46:196 | `TestBootstrapLaterPushCreatesTargetMachineRecords` | `tests/parity/sync-run/sync_bootstrap_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T47:99 | `TestSyncCheckpointCodecIsValueFreeAndFailsClosed` | `tests/parity/sync-run/sync_checkpoint_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T47:134 | `TestReconcileAmbiguousMutationsUsesExactRules` | `tests/parity/sync-run/sync_checkpoint_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T48:11 | `TestCobraSyncHelpAndFlagSurface` | `tests/parity/cli/sync_dispatch_test.odin` `sync_help_and_preflight` (I102, I103) | – | cli-delivery | cli | V |
| T48:49 | `TestCobraSyncCompletionValidationPrecedesVaultAccess` | `tests/parity/cli/sync_dispatch_test.odin` `sync_help_and_preflight` (I102, I103). Provider selection follows authentication under contract decision 9. | – | cli-delivery | cli | V |
| T48:67 | `TestCobraSyncPushAndPullRejectPrune` | `tests/parity/cli/sync_dispatch_test.odin` `sync_help_and_preflight` (I102, I103) | 69 | cli-delivery | cli | V |
| T48:78 | `TestCobraSyncPushAcceptsCLILegacyWithArgvAcknowledgement` | `tests/parity/cli/sync_dispatch_test.odin` `direction_forwarding` (I102, I103) | – | cli-delivery | cli | V |
| T48:107 | `TestCobraSyncDirectionDefaultsUseSecureTransport` | `tests/parity/cli/sync_dispatch_test.odin` `direction_forwarding` (I102, I103) | 111 | cli-delivery | cli | V |
| T48:133 | `TestCobraSyncDirectionPreservesExplicitSelectorOptions` | `tests/parity/cli/sync_dispatch_test.odin` `direction_forwarding` (I102, I103) | – | cli-delivery | cli | V |
| T49:8 | `TestApplySyncConflictRulesValidationAndDirection` | `tests/parity/sync-plan/sync_conflict_test.odin`, same ID (I18, I27) | 24 | sync-plan | sync-plan | V |
| T49:44 | `TestApplySyncConflictRulesRejectsAbsentSideDeletion` | `tests/parity/sync-plan/sync_conflict_test.odin`, same ID (I18, I27) | 54 | sync-plan | sync-plan | V |
| T50:11 | `TestDefaultSyncPushRejectsArgvMutation` | `tests/parity/sync-run/sync_default_security_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T50:44 | `TestDefaultSyncValidatesConfiguredEndpointBeforeProvider` | `tests/parity/sync-run/sync_default_security_test.odin`, same ID (I62) | 46 | sync-run | sync-run | V |
| T50:60 | `TestSyncCLIExplicitLegacyAcknowledgementPushesThroughV2` | `tests/parity/sync-run/sync_default_security_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T51:10 | `TestLegacySyncEnginePushPartialDeletePersistsExactAppliedPrefix` | `tests/parity/sync-run/sync_delete_e2e_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T52:8 | `TestApplySyncDeletionPolicy` | `tests/parity/sync-plan/sync_delete_policy_test.odin`, same ID (I18, I27) | 23 | sync-plan | sync-plan | V |
| T53:10 | `TestExecuteSyncDirectionV2DryRunUsesPlannerWithoutSecretLeakage` | `tests/parity/sync-run/sync_direction_v2_run_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T53:49 | `TestExecuteSyncDirectionV2PushPersistsCheckpointAndFormat2State` | `tests/parity/sync-run/sync_direction_v2_run_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T53:99 | `TestExecuteSyncDirectionV2CompletedCheckpointFromDifferentPlanDoesNotBlockNextRun` | `tests/parity/sync-run/sync_direction_v2_run_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T53:175 | `TestExecuteSyncDirectionV2PushCreatesThroughCLILegacyTransport` | `tests/parity/sync-run/sync_direction_v2_run_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T53:217 | `TestPrintSyncV2PreviewConflictExitDataIsValueFree` | `tests/parity/sync-run/sync_direction_v2_run_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T53:232 | `TestExecuteSyncDirectionV2PullMaterializesLogicalPathMap` | `tests/parity/sync-run/sync_direction_v2_run_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T55:15 | `TestLegacySyncEnginePushStubBWSEndToEnd` | `tests/parity/sync-run/sync_e2e_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T55:157 | `TestSyncCLIValidation` | `tests/parity/cli/sync_dispatch_test.odin` `sync_help_and_preflight` (I102, I103) | 161, 167, 173, 179 | sync-run | cli | V |
| T55:187 | `TestLegacySyncEngineProviderFailures` | `tests/parity/sync-run/sync_e2e_test.odin`, same ID (I62) | 193, 201, 208, 219, 229, 290, 317, 357, 388, 405 | sync-run | sync-run | V |
| T55:426 | `TestLegacySyncEnginePullStubBWSCreatesAndDeletesWithSharedToken` | `tests/parity/sync-run/sync_e2e_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T55:484 | `TestLegacySyncEngineProjectMismatchWarningAndPartialPushPersistence` | `tests/parity/sync-run/sync_e2e_test.odin`, same ID (I62) | 485, 518, 577 | sync-run | sync-run | V |
| T55:611 | `TestLegacySyncEngineWrongPasswordStopsBeforeProviderAndLeavesFilesUnchanged` | `tests/parity/sync-run/sync_e2e_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T55:641 | `TestLegacySyncEngineMachineMismatchStateWarnsAndUsesNeverSyncedBaseline` | `tests/parity/sync-run/sync_e2e_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T55:688 | `TestLegacySyncEnginePushPersistStateFailureReportsSummary` | `tests/parity/sync-run/sync_e2e_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T56:13 | `TestApplyPushPlanPartialStateTracksOnlySuccessfulPrefix` | `tests/parity/sync-run/sync_exec_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T56:59 | `TestApplyPushPlanFirstProviderFailureIsNotPartial` | `tests/parity/sync-run/sync_exec_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T56:82 | `TestApplyPushPlanDoesNotPersistMismatchedMutationResponses` | `tests/parity/sync-run/sync_exec_test.odin`, same ID (I62) | 120 | sync-run | sync-run | V |
| T56:156 | `TestApplyPushPlanConflictMakesNoProviderOrStateMutation` | `tests/parity/sync-run/sync_exec_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T56:186 | `TestApplyPushPlanReportsEveryConflictDeterministicallyWithoutMutation` | `tests/parity/sync-run/sync_exec_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T56:231 | `TestApplyPullPlanCreatesContainersAndPropagatesDeletion` | `tests/parity/sync-run/sync_exec_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T56:265 | `TestApplyPullPlanConflictIsAtomicAndForceResolves` | `tests/parity/sync-run/sync_exec_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T56:289 | `TestApplyPushPlanDeletesIndividuallyAndDropsState` | `tests/parity/sync-run/sync_exec_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T56:328 | `TestApplyPushPlanDeleteFailuresTrackExactAppliedPrefix` | `tests/parity/sync-run/sync_exec_test.odin`, same ID (I62) | 339 | sync-run | sync-run | V |
| T56:400 | `TestApplyPushPlanInvalidMutationResponseHealsThroughAdopt` | `tests/parity/sync-run/sync_exec_test.odin`, same ID (I62) | 411, 434 | sync-run | sync-run | V |
| T57:50 | `TestExecuteSyncPlanV2PersistsBeforeMutationAndResumesCrashAfterAction` | `tests/parity/sync-run/sync_executor_resume_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T57:84 | `TestExecuteSyncPlanV2PersistenceFailureBeforeMutationFailsClosed` | `tests/parity/sync-run/sync_executor_resume_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T57:94 | `TestExecuteSyncPlanV2PullDeletionsRemainAtomicInMemory` | `tests/parity/sync-run/sync_executor_resume_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T57:118 | `TestExecuteSyncPlanV2ResumeReloadsLocalValuesAndRemotePreconditions` | `tests/parity/sync-run/sync_executor_resume_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T57:133 | `TestExecuteSyncPlanV2AmbiguousMutationsAllowAtMostOneConditionalRetry` | `tests/parity/sync-run/sync_executor_resume_test.odin`, same ID (I62) | 134, 143, 152 | sync-run | sync-run | V |
| T57:162 | `TestPersistSyncCheckpointEncryptsAndDoesNotMutateConfigOnFailure` | `tests/parity/sync-run/sync_executor_resume_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T57:211 | `TestSelectExecutionCheckpointCompletedDifferentPlanResumeAutoStartsFresh` | `tests/parity/sync-run/sync_executor_resume_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T57:229 | `TestSelectExecutionCheckpointCompletedDifferentPlanResumeNeverStartsFresh` | `tests/parity/sync-run/sync_executor_resume_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T57:238 | `TestSelectExecutionCheckpointCompletedDifferentPlanResumeRequireErrors` | `tests/parity/sync-run/sync_executor_resume_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T57:246 | `TestSelectExecutionCheckpointCompletedSamePlanResumes` | `tests/parity/sync-run/sync_executor_resume_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T57:260 | `TestSelectExecutionCheckpointInFlightDifferentPlanRefusesResume` | `tests/parity/sync-run/sync_executor_resume_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T58:12 | `TestExecuteSyncPlanV2AdoptsAmbiguousCreateWithoutBlindRetry` | `tests/parity/sync-run/sync_executor_v2_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T58:41 | `TestExecuteSyncPlanV2CreateRecordsRemoteOrganizationWithoutPreconditionOrContext` | `tests/parity/sync-run/sync_executor_v2_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T58:66 | `TestUpdateV2StateForConfirmedActionCreateFallsBackToRemoteOrganization` | `tests/parity/sync-run/sync_executor_v2_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T58:87 | `TestExecuteSyncPlanV2PullPreflightFailureLeavesVaultByteEquivalent` | `tests/parity/sync-run/sync_executor_v2_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T59:57 | `TestSyncResetPreviewAndApplyPreserveUnselectedRawStateAndOwnership` | `tests/parity/sync-run/sync_maintenance_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T59:106 | `TestSyncResetCheckpointDigestGate` | `tests/parity/sync-run/sync_maintenance_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T59:121 | `TestSyncResetUnscopedCheckpointApplyAcceptsAnyCheckpointSelector` | `tests/parity/sync-run/sync_maintenance_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T59:156 | `TestSyncStatusOfflineDoesNotRequireProviderSnapshot` | `tests/parity/sync-run/sync_maintenance_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T59:178 | `TestSyncStatusOnlineReportsPinnedProviderDrift` | `tests/parity/sync-run/sync_maintenance_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T59:199 | `TestSyncReconcileAdoptsOnlyExactMatchAndRevalidates` | `tests/parity/sync-run/sync_maintenance_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T59:234 | `TestSyncMetadataUpgradeResumesExactCreatedAndStateReplacedPair` | `tests/parity/sync-run/sync_maintenance_test.odin`, same ID (I62) | 236 | sync-run | sync-run | V |
| T59:283 | `TestSyncMetadataUpgradeCreatesReadsBackReplacesStateAndDeletesOld` | `tests/parity/sync-run/sync_maintenance_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T59:307 | `TestSyncMetadataUpgradePersistsEveryIrreversiblePhase` | `tests/parity/sync-run/sync_maintenance_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T59:337 | `TestDoctorBWSWriteCanaryReportsCleanupIDWithoutValue` | `tests/parity/bws/doctor_test.odin`, same ID (I41) | – | sync-run | bws | V |
| T59:356 | `TestSyncPruneOwnershipRevisionAndMalformedGates` | `tests/parity/sync-run/sync_maintenance_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T59:398 | `TestSyncPruneDuplicateRecordsRequireEveryExactIDAndPreflightBeforeDelete` | `tests/parity/sync-run/sync_maintenance_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T59:429 | `TestSyncPruneAutomaticallyUsesOwnershipOnlyAfterLocalRemoval` | `tests/parity/sync-run/sync_maintenance_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T59:450 | `TestSyncPruneDoesNotDeleteLiveOwnedEntryWithoutExactID` | `tests/parity/sync-run/sync_maintenance_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T59:468 | `TestSyncPruneUsesLocalMaterializationForLogicalOwnedEntry` | `tests/parity/sync-run/sync_maintenance_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T59:492 | `TestSyncPruneExactIDCannotCrossProjectOrSelectorBoundary` | `tests/parity/sync-run/sync_maintenance_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T59:512 | `TestSyncPruneRetiredMachineRequiresExactAcknowledgement` | `tests/parity/sync-run/sync_maintenance_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T59:535 | `TestSyncPruneRemovesOnlySelectedEmptySyncScope` | `tests/parity/sync-run/sync_maintenance_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T60:11 | `TestParseAndValidateSyncPathMaps` | `tests/parity/sync-plan/sync_path_map_test.odin`, same ID (I18, I27) | 31 | sync-plan | sync-plan | V |
| T60:39 | `TestValidateSyncPathMapsAliasesAndLongestPrefix` | `tests/parity/sync-plan/sync_path_map_test.odin`, same ID (I18, I27) | – | sync-plan | sync-plan | V |
| T60:64 | `TestSyncPathMapRoundTripContainmentAndNoFilesystemCreation` | `tests/parity/sync-plan/sync_path_map_test.odin`, same ID (I18, I27) | – | sync-plan | sync-plan | V |
| T60:97 | `TestEncryptedSyncPathMapsAndInvocationOverride` | `tests/parity/sync-plan/sync_path_map_test.odin`, same ID (I18, I27) | – | sync-plan | sync-plan | V |
| T61:12 | `TestBuildPushPlanDecisionTable` | `tests/parity/sync-plan/sync_plan_test.odin`, same ID (I18, I27) | 44 | sync-plan | sync-plan | V |
| T61:71 | `TestBuildPullPlanDecisionTable` | `tests/parity/sync-plan/sync_plan_test.odin`, same ID (I18, I27) | 104 | sync-plan | sync-plan | V |
| T61:139 | `TestBuildPlansRemoteValidationAndReservedKey` | `tests/parity/sync-plan/sync_plan_test.odin`, same ID (I18, I27) | 144, 150, 158, 167, 175, 184, 196, 204, 212 | sync-plan | sync-plan | V |
| T61:222 | `TestBuildPlansRejectDuplicateNormalizedLocalNames` | `tests/parity/sync-plan/sync_plan_test.odin`, same ID (I18, I27) | 235 | sync-plan | sync-plan | V |
| T61:244 | `TestBuildPlansRejectRemoteScopeHashCollision` | `tests/parity/sync-plan/sync_plan_test.odin`, same ID (I18, I27) | 261 | sync-plan | sync-plan | V |
| T61:286 | `TestCollectSyncEntriesExcludesReservedKeyAndSorts` | `tests/parity/sync-run/sync_plan_test.odin`, same ID (I62) | – | sync-plan | sync-run | V |
| T62:9 | `TestBuildSyncPlanV2OwnershipProofRequiresExactRevision` | `tests/parity/sync-plan/sync_plan_v2_policy_test.odin`, same ID (I18, I27) | 19 | sync-plan | sync-plan | V |
| T62:32 | `TestBuildSyncPlanV2RejectsOwnershipAcrossPinnedBoundary` | `tests/parity/sync-plan/sync_plan_v2_policy_test.odin`, same ID (I18, I27) | – | sync-plan | sync-plan | V |
| T62:41 | `TestBuildSyncPlanV2SelectorFenceAndEmptyMutation` | `tests/parity/sync-plan/sync_plan_v2_policy_test.odin`, same ID (I18, I27) | – | sync-plan | sync-plan | V |
| T62:61 | `TestCapabilitiesForPlannedActionSeparatesDeleteFromValueMutation` | `tests/parity/sync-plan/sync_plan_v2_policy_test.odin`, same ID (I18, I27) | – | sync-plan | sync-plan | V |
| T62:72 | `TestValidatePinnedSyncPlanDeleteNeedsDeleteCapabilityOnly` | `tests/parity/sync-run/sync_plan_v2_policy_test.odin`, same ID (I62) | – | sync-plan | sync-run | V |
| T62:98 | `TestValidatePinnedSyncPlanCapabilityFailurePrecedesProviderRead` | `tests/parity/sync-run/sync_plan_v2_policy_test.odin`, same ID (I62) | – | sync-plan | sync-run | V |
| T62:111 | `TestApplySyncPruneAcknowledgementsExactAndAtomic` | `tests/parity/sync-run/sync_plan_v2_policy_test.odin`, same ID (I62) | – | sync-plan | sync-run | V |
| T63:11 | `TestBuildSyncPlanV2DeterministicValueFreeAndPinned` | `tests/parity/sync-plan/sync_plan_v2_test.odin`, same ID (I18, I27) | – | sync-plan | sync-plan | V |
| T63:47 | `TestBuildSyncPlanV2RejectsMalformedBeforeSelectorExclusion` | `tests/parity/sync-plan/sync_plan_v2_test.odin`, same ID (I18, I27) | – | sync-plan | sync-plan | V |
| T63:56 | `TestBuildSyncPlanV2PinsRemoteContentHashes` | `tests/parity/sync-plan/sync_plan_v2_test.odin`, same ID (I18, I27) | – | sync-plan | sync-plan | V |
| T63:78 | `TestValidatePinnedSyncPlanDetectsRevisionAndMembershipChanges` | `tests/parity/sync-run/sync_plan_v2_test.odin`, same ID (I62) | – | sync-plan | sync-run | V |
| T63:101 | `TestPreconditionForSecretPinsObservedOrganizationWhenUnconfigured` | `tests/parity/sync-plan/sync_plan_v2_test.odin`, same ID (I18, I27) | – | sync-plan | sync-plan | V |
| T63:117 | `TestPreconditionForSecretPinsConfiguredOrganizationVerbatim` | `tests/parity/sync-plan/sync_plan_v2_test.odin`, same ID (I18, I27) | – | sync-plan | sync-plan | V |
| T63:133 | `TestInferSyncPlanContextCoalescesEmptyAndNonEmptyOrganization` | `tests/parity/sync-plan/sync_plan_v2_test.odin`, same ID (I18, I27) | – | sync-plan | sync-plan | V |
| T63:150 | `TestInferSyncPlanContextTwoDifferentNonEmptyOrganizationsStillErrors` | `tests/parity/sync-plan/sync_plan_v2_test.odin`, same ID (I18, I27) | – | sync-plan | sync-plan | V |
| T64:9 | `TestValidateSyncPayloadAllowsOnlySecretEntryV1` | same ID (I41) | – | bws | bws | V |
| T64:20 | `TestValidateBWSMutationRequestLimit` | same ID (I41) | – | bws | bws | V |
| T64:35 | `TestRequireSyncCapabilitiesFailsClosed` | same ID (I41) | – | bws | bws | V |
| T65:8 | `TestInferMaintenanceContextCoalescesEmptyAndNonEmptyOrganization` | `tests/parity/sync-run/sync_reconcile_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T65:25 | `TestInferMaintenanceContextTwoDifferentNonEmptyOrganizationsStillErrors` | `tests/parity/sync-run/sync_reconcile_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T65:47 | `TestBuildSyncReconcilePlanTracksMixedOrganizationStateFromCreateThenUpdate` | `tests/parity/sync-run/sync_reconcile_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T66:12 | `TestLegacySyncEngineRejectsDuplicateReservedRemoteNames` | `tests/parity/sync-run/sync_reserved_e2e_test.odin`, same ID (I62) | 51 | sync-run | sync-run | V |
| T67:30 | `TestWithSyncReadRetryUsesFakeClockJitterRetryAfterAndBounds` | `tests/parity/sync-run/sync_retry_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T67:70 | `TestSyncRetryPolicyRejectsExcessiveLimits` | `tests/parity/sync-run/sync_retry_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T68:16 | `TestResolveBWSProjectIDPrecedenceAndFallback` | `tests/parity/bws/project_test.odin`, same ID (I41) | – | sync-run | bws | V |
| T68:46 | `TestResolveBWSProjectIDUnresolvedAndProviderFailure` | `tests/parity/bws/project_test.odin`, same ID (I41) | – | sync-run | bws | V |
| T68:69 | `TestSyncPasswordClassificationPreservesMetadataErrors` | `tests/parity/sync-run/sync_run_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T68:96 | `TestSyncLocalDataErrorClassification` | `tests/parity/sync-run/sync_run_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T68:106 | `TestLoadSyncMetadataClassifiesReadAndContentFailures` | `tests/parity/sync-run/sync_run_test.odin`, same ID (I62) | 109, 128 | sync-run | sync-run | V |
| T68:143 | `TestRunSyncClassifiesEncryptedFileReadAndMetadataFailures` | `tests/parity/sync-run/sync_run_test.odin`, same ID (I62) | 174 | sync-run | sync-run | V |
| T68:197 | `TestPrintSyncSummaryJSONContainsNoValueFields` | `tests/parity/sync-run/sync_run_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T68:219 | `TestPrintSyncSummaryHumanIsStableAndContainsNoValues` | `tests/parity/sync-run/sync_run_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T68:237 | `TestProviderCLIErrorSurfacesRedactedDiagnostic` | `tests/parity/sync-run/sync_run_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T68:251 | `TestRunSyncMissingMachineIDFailsBeforePasswordOrProvider` | `tests/parity/sync-run/sync_run_test.odin`, same ID (I62) | – | sync-run | sync-run | V |
| T69:10 | `TestDeriveScopeHashFixedVectorsAndSeparation` | `tests/parity/sync-plan/sync_scope_test.odin`, same ID (I18, I27) | 21 | sync-plan | sync-plan | V |
| T69:29 | `TestDeriveScopeHashNormalizesTrailingSlash` | `tests/parity/sync-plan/sync_scope_test.odin`, same ID (I18, I27) | – | sync-plan | sync-plan | V |
| T69:38 | `TestBWSSecretNameRoundTrip` | `tests/parity/sync-plan/sync_scope_test.odin`, same ID (I18, I27) | – | sync-plan | sync-plan | V |
| T69:55 | `TestDetectScopeHashCollisions` | `tests/parity/sync-plan/sync_scope_test.odin`, same ID (I18, I27) | – | sync-plan | sync-plan | V |
| T69:69 | `TestBWSNoteEncodeParseAndVerify` | `tests/parity/sync-plan/sync_scope_test.odin`, same ID (I18, I27) | 105 | sync-plan | sync-plan | V |
| T69:115 | `TestBWSSharedNoteOmitsPathAndProfile` | `tests/parity/sync-plan/sync_scope_test.odin`, same ID (I18, I27) | – | sync-plan | sync-plan | V |
| T69:141 | `TestParseBWSNoteRejectsMissingNote` | `tests/parity/sync-plan/sync_scope_test.odin`, same ID (I18, I27) | – | sync-plan | sync-plan | V |
| T70:9 | `TestDeriveScopeHashV2DistinctDomainAndStable` | `tests/parity/sync-plan/sync_scope_v2_test.odin`, same ID (I18, I27) | – | sync-plan | sync-plan | V |
| T70:21 | `TestBWSFormatTwoNoteContainsLogicalPathOnly` | `tests/parity/sync-plan/sync_scope_v2_test.odin`, same ID (I18, I27) | – | sync-plan | sync-plan | V |
| T70:54 | `TestBWSFormatTwoSharedNoteOmitsPortablePathFields` | `tests/parity/sync-plan/sync_scope_v2_test.odin`, same ID (I18, I27) | – | sync-plan | sync-plan | V |
| T71:8 | `TestNormalizeSyncSelectorDeterministicAndRejectsMalformedInput` | `tests/parity/sync-plan/sync_selector_test.odin`, same ID (I18, I27) | – | sync-plan | sync-plan | V |
| T71:36 | `TestSelectSyncIdentitiesUnionIntersectionExclusionAndReservedKey` | `tests/parity/sync-plan/sync_selector_test.odin`, same ID (I18, I27) | – | sync-plan | sync-plan | V |
| T71:69 | `TestSelectSyncIdentitiesSharedModesAndCaseSensitiveGlob` | `tests/parity/sync-plan/sync_selector_test.odin`, same ID (I18, I27) | 84 | sync-plan | sync-plan | V |
| T71:101 | `TestSelectSyncIdentitiesValidatesBeforeReservedExclusion` | `tests/parity/sync-plan/sync_selector_test.odin`, same ID (I18, I27) | – | sync-plan | sync-plan | V |
| T72:9 | `TestBWSSyncStateAbsentAndMalformed` | `tests/parity/sync-plan/sync_state_test.odin`, same ID (I18, I27) | – | sync-plan | sync-plan | V |
| T72:29 | `TestBWSSyncStateRealEncryptedConfigRoundTripAndCoexistence` | `tests/parity/sync-run/sync_state_test.odin`, same ID (I62) | – | sync-plan | sync-run | V |
| T72:91 | `TestSaveBWSSyncStateInitializesFormatAndEntries` | `tests/parity/sync-run/sync_state_test.odin`, same ID (I62) | – | sync-plan | sync-run | V |
| T72:102 | `TestLoadBWSSyncStateRejectsSemanticallyInvalidEntries` | `tests/parity/sync-plan/sync_state_test.odin`, same ID (I18, I27) | 169 | sync-plan | sync-plan | V |
| T72:185 | `TestLoadBWSSyncStateRejectsScopeHashCollision` | `tests/parity/sync-plan/sync_state_test.odin`, same ID (I18, I27) | – | sync-plan | sync-plan | V |
| T73:12 | `TestDecodeBWSSyncStateFormatCompatibility` | `tests/parity/sync-plan/sync_state_v2_test.odin`, same ID (I18, I27) | 22 | sync-plan | sync-plan | V |
| T73:30 | `TestLegacyDecoderRejectsFormatTwo` | `tests/parity/sync-plan/sync_state_v2_test.odin`, same ID (I18, I27) | – | sync-plan | sync-plan | V |
| T73:41 | `TestMergeSelectedBWSSyncStatePreservesRawUnselectedDataAndOwnership` | `tests/parity/sync-plan/sync_state_v2_test.odin`, same ID (I18, I27) | – | sync-plan | sync-plan | V |
| T73:98 | `TestMergeSelectedBWSSyncStateResetDoesNotEraseOwnership` | `tests/parity/sync-plan/sync_state_v2_test.odin`, same ID (I18, I27) | – | sync-plan | sync-plan | V |
| T73:129 | `TestSyncStateEntryV2UnknownFieldRoundTrip` | `tests/parity/sync-plan/sync_state_v2_test.odin`, same ID (I18, I27) | – | sync-plan | sync-plan | V |
| T73:170 | `TestSyncStateV2RetainsOwnershipOnlyProviderContext` | `tests/parity/sync-plan/sync_state_v2_test.odin`, same ID (I18, I27) | – | sync-plan | sync-plan | V |
| T74:11 | `TestDecryptBlobRejectsInvalidNonceLengths` | `tests/parity/vault/vault_nonce_security_test.odin`, same ID (I18) | 19 | vault | vault | V |
| T75:23 | `TestEncryptDecryptBlob` | `tests/parity/vault/vault_test.odin`, same ID (I18) | – | vault | vault | V |
| T75:38 | `TestEncryptDecryptBlob_WithInjectedMockKeyResolver` | `tests/parity/vault/vault_test.odin`, same ID (I18) | – | vault | vault | V |
| T75:59 | `TestEncryptDecryptBlob_WithAADContext` | `tests/parity/vault/vault_test.odin`, same ID (I18) | – | vault | vault | V |
| T75:79 | `TestDecryptBlobWithAAD_AcceptsLegacyNilAADBlob` | `tests/parity/vault/vault_test.odin`, same ID (I18) | – | vault | vault | V |
| T75:95 | `TestDeriveSessionKeyPairFromPassword_Deterministic` | `tests/parity/vault/vault_test.odin`, same ID (I18) | – | vault | vault | V |
| T75:112 | `TestNewVaultUsesRandomSessionKeyMaterial` | `tests/parity/vault/vault_test.odin`, same ID (I18) | – | vault | vault | V |
| T75:141 | `TestWrite0600Atomically_ConcurrentWritersNeverCorruptFile` | `tests/parity/vault/vault_test.odin`, same ID (I18) | – | vault | vault | V |

## Evidence register

P1 and P2 are retained from the initial survey. The planning checks ran in the foreground on Darwin arm64 at `a577416` against the pinned main revision. I1 onward ran on the Darwin arm64 integration working tree based on `a577416`. Log paths are relative to the checkout.

| ID | Check | Final exit | Complete log |
|---|---|---|---|
| P1 | Isolated Go oracle help and completion probes. The unsupported visible completion command returned the expected 1 | 0 | `.raven/plan-oracle.Mt4Rse` |
| P2 | Python inventory comparison against Git objects and isolated oracle help. Matched 145 files, 608 tests, TestMain, 150 subtest sites, 69 declared long flags, 55 visible command paths plus root and two hidden requests | 0 | `.raven/plan-inventory.94Fa8b` |
| P3 | Python 3 inventory and ownership check against Git and P2. The checker excluded root from its expected set but included it in observed help paths. C02 was already present. | 1 | `.raven/plan-ownership.ekgn07` |
| P4 | Corrected P3 to compare root on both sides. Matched root, 55 visible paths, two hidden requests, 69 flag names, 145 Go files, 608 tests, TestMain and 150 subtest sites. All 874 pending IDs have exactly one owner across eight designs. | 0 | `.raven/plan-ownership.HVMqW3` |
| P5 | Contract step: manifest and matrix check. The workflow's own `route` accepts the manifest and yields six waves. No write path overlaps between packages without a dependency. 893 rows with unique IDs, each with one known package; all 145 Go files, 608 tests and TestMain present; all 210 source and suite targets lie in a write path | 0 | `.raven/plan-contract.35QVtA` |
| P6 | Contract revision after its review: the checks of P5 again, and also that each case target lies in a write path of its own package, that the case lists of the package table equal this matrix, and that all links and anchors of the designs, plan and matrix resolve. Six waves, no overlap, 893 rows, 609 cases, no problem | 0 | `.raven/plan-contract-rev.173947` |
| P7 | Second contract revision: the checks of P6 again. Also that the import table has a row for each package, no cycle and only imports that the manifest dependencies allow, that no area document names an import outside it, and that the JSON examples parse. Six waves, 72 independent pairs without overlap, 893 rows, 609 cases, 34 import rows, no problem | 0 | `.raven/plan-contract-rev2.175835` |
| P8 | Third contract revision: the checks of P7 again. Also that package names are unique in the repository and differ from every package of `core` and `base`, and that the closure has rows for `slap`. Six waves, 73 independent pairs without overlap, 893 rows, 609 cases, 35 import rows, 35 names, no problem | 0 | `.raven/plan-contract-rev3.181546` |
| P9 | Fourth contract revision: the checks of P8 again. Also that `acceptance` lists exactly the eight tracked traces of the scaffold in `tests/regression` and none of another package, and that no kept Python test imports a removed one. Six waves, 73 independent pairs without overlap, 893 rows, 609 cases, 35 import rows, 8 traces, no problem | 0 | `.raven/plan-contract-rev4.iTCokx` |
| I1 | `mise run build` reported `unknown program kinko`. The contract requires this diagnostic until `cli` registers the program | 1 | `.raven/odin-integration-foundation.q8Tvvd/verified/build-kinko.log` |
| I2 | Built `vendor/raven/cli` with `odin build -o:none` inside `raven builds run` and built `foundation_streams` through `package_checks.py program` | 0, 0 | `.raven/odin-integration-foundation.q8Tvvd/verified/build-raven-native.log`, `.raven/odin-integration-foundation.q8Tvvd/verified/build-foundation.log` |
| I3 | `mise run verify:packages`. Direct imports, transitive closure, package names, Darwin imports and scaffold rules | 0 | `.raven/odin-integration-foundation.q8Tvvd/verified/packages.log` |
| I4 | `mise run verify:safety`. Odin safety and vet, native safety examples, Linux amd64 and Windows amd64 type checks | 0 | `.raven/odin-integration-foundation.q8Tvvd/final/safety.log` |
| I5 | `mise run test`. Lint, normal and ASan tests for slap and foundation, Go vectors, POSIX stream tests, repository and runner self-tests, EnvKey extraction and proof with four named-theorem mutants, scaffold proofs, model, replay and negative checks | 0 | `.raven/odin-integration-foundation.q8Tvvd/final/test.log` |
| I6 | `ODIN_CHECK_RELEASE=1 mise run verify:safety`. Optimized safety examples, slap tests, foundation program and parity tests in the release output tree | 0 | `.raven/odin-integration-foundation.q8Tvvd/final/release.log` |
| I7 | `mise run test:itf`. 30 Odin tests, eight real traces and rejection fixtures | 0 | `.raven/odin-integration-foundation.q8Tvvd/verified/itf.log` |
| I8 | `mise run test:quint`. Counter and lease TLC models, 90 replay traces, code generation, rejected mutants and trace shrinking | 0 | `.raven/odin-integration-foundation.q8Tvvd/verified/quint.log` |
| I9 | Foundation parity package under ThreadSanitizer, 17 tests | 0 | `.raven/odin-integration-foundation.q8Tvvd/verified/tsan.log` |
| I10 | Integration audit of package ownership, dispatch, matrix IDs, moved example, vendored slap bytes and index state | 0 | `.raven/odin-integration-foundation.q8Tvvd/final/audit.log` |
| I11 | Counter model probe through `package_checks.verify_model`. The original passed, and TLC rejected the private mutant with `[violation]` | 0 | `.raven/odin-integration-foundation.q8Tvvd/final/model-probe.log` |
| I12 | `package_checks.py run foundation`. Package checks and policy self-tests on the integrated tree | 0 | `.raven/odin-integration-foundation.q8Tvvd/final/foundation.log` |
| I13 | `mise run build`. Expected `unknown program kinko` until the `cli` package registers the executable | 1 | `.raven/integrate-wave2.oj90syPd/evidence/setup-and-build.log` |
| I14 | `mise exec -- python3 -B scripts/package_checks.py run --all --only programs`. Ten registered programs built at `-o:none` | 0 | `.raven/integrate-wave2.oj90syPd/evidence/programs.log` |
| I15 | `mise run verify:packages`. Direct imports, compiler closure, package names and Darwin imports | 0 | `.raven/integrate-wave2.oj90syPd/evidence/packages-verified.log` |
| I16 | `mise run verify:safety`. Safety checks, native examples and vet for Darwin arm64, Linux amd64 and Windows amd64 | 0 | `.raven/integrate-wave2.oj90syPd/evidence/safety-verified.log` |
| I17 | `ODIN_CHECK_RELEASE=1 mise run verify:safety`. Release programs, parity, slap and safety examples at `-o:speed` | 0 | `.raven/integrate-wave2.oj90syPd/evidence/release-verified.log` |
| I18 | `mise run -j 1 test`. All eight check files, normal and sanitizer tests, five Lean proofs with 19 rejected mutants, four Quint models with nine witnesses and 11 rejected mutants, 3,028 trace files with six replay mutants, live Go parser and vault peer comparisons, three Go reference scenarios, and scaffold checks | 0 | `.raven/integrate-wave2.oj90syPd/evidence/test-verified.log` |
| I19 | Fresh pinned Raven CLI build at `-o:none` inside `raven builds run` | 0 | `.raven/integrate-wave2.oj90syPd/evidence/native-raven.log` |
| I20 | `mise run test:itf`. Scaffold decoder, replay and rejection fixtures | 0 | `.raven/integrate-wave2.oj90syPd/evidence/scaffold-itf.log` |
| I21 | `mise run test:quint`. Scaffold models, typed replay, code generation, mutants and trace shrinking | 0 | `.raven/integrate-wave2.oj90syPd/evidence/scaffold-quint.log` |
| I22 | Foundation parity under ThreadSanitizer | 0 | `.raven/integrate-wave2.oj90syPd/evidence/foundation-tsan.log` |
| I23 | `python3 -B tests/parity/process/test_oracle.py`. Eight process diagnostics matched the Go oracle | 0 | `.raven/integrate-wave2.oj90syPd/evidence/process-oracle.log` |
| I24 | `python3 -B tests/parity/input/test_input.py --oracle`. Sixteen oracle vectors, two fallback cases, eight private PTY cases and three redirected-stdin confirmations passed | 0 | `.raven/integrate-wave2.oj90syPd/evidence/input-oracle.log` |
| I25 | `python3 -B tests/cli_differential.py --seed 42 --cases 1000`. Second parser differential with zero mismatches | 0 | `.raven/integrate-wave2.oj90syPd/evidence/more-cli-oracle.log` |
| I26 | `scripts/bench.py --reference-only` for harness and vault command cases | 0 | `.raven/integrate-wave2.oj90syPd/evidence/go-benchmarks.log` |
| I27 | `scripts/bench.py` with the sync planner case and recorded Go timings. Odin medians were 0.160 ms, 9.92 ms and 189.75 ms for 10, 1,000 and 10,000 entries | 0 | `.raven/integrate-wave2.oj90syPd/evidence/sync-benchmarks.log` |
| I28 | `scripts/bench.py` with the vault in-process case and recorded Go timings. Loads of 1,000 and 100,000 entries were 5.07× and 5.92× the recorded Go medians. Saving 100,000 entries was 3.13× | 0 | `.raven/integrate-wave2.oj90syPd/evidence/vault-benchmarks.log` |
| I29 | Integration audit of manifest ownership, executable registrations, matrix case paths and dispatch, followed by repository policy | 0 | `.raven/integrate-wave2.oj90syPd/evidence/audit.log` |
| I30 | Initial full test and release runs found an array-literal syntax error in the new descriptor test | 1, 1 | `.raven/integrate-wave2.oj90syPd/evidence/test.log`, `.raven/integrate-wave2.oj90syPd/evidence/release.log` |
| I31 | Process vet on all three targets, then 19 normal, ASan and TSan tests after fixing I30 | 0, 0 | `.raven/integrate-wave2.oj90syPd/evidence/process-recheck.log`, `.raven/integrate-wave2.oj90syPd/evidence/process-tests.log` |
| I32 | Second full test run passed the corrected process tests but Apalache reported a startup port collision before a vault witness could run | 1 | `.raven/integrate-wave2.oj90syPd/evidence/test-final.log` |
| I33 | Runner self-test and targeted `package_checks.py run vault --only quint`. Retried startup collisions still require the real model outcome | 0, 0 | `.raven/integrate-wave2.oj90syPd/evidence/runner-retry-selftest.log`, `.raven/integrate-wave2.oj90syPd/evidence/vault-quint-rerun.log` |
| I34 | Instrumented scratch builds of `bench_vault`. For 100,000 entries the second probe measured roughly 30 ms for Base64 decoding, 34 ms for both JSON parses combined and 12 ms for constructing vault maps. File reading and AES-GCM each took less than 1 ms | 0, 0 | `.raven/integrate-wave2.oj90syPd/evidence/vault-profile.log`, `.raven/integrate-wave2.oj90syPd/evidence/vault-phases.log` |
| I35 | Application build. The production command is still unregistered and returned `unknown program kinko` | 1 | `.raven/integration-wave-3/build.log` |
| I36 | Pinned Raven build task and `package_checks.py run --all --only programs`. All 17 registered programs built at `-o:none` | 0, 0, 0 | `.raven/integration-wave-3/build-cli.log`, `.raven/integration-wave-3/programs.log`, `.raven/integration-wave-3/fresh-raven-verified.log` |
| I37 | `mise run -j 1 verify:packages`. Direct imports, compiler closure and package names passed | 0 | `.raven/integration-wave-3/packages.log` |
| I38 | `mise run -j 1 verify:safety`. Repository safety, native examples and vet for Darwin arm64, Linux amd64 and Windows amd64 | 0 | `.raven/integration-wave-3/safety.log` |
| I39 | Initial archive gate and optimized gate. The archive sweep caught a marker-order regression but the runner misread the test report. The first revision to the sweep introduced Odin compile errors | 1, 1, 1, 1, 1, 1, 1 | `.raven/integration-wave-3/archive-initial.log`, `.raven/integration-wave-3/archive-mutants.log`, `.raven/integration-wave-3/archive-mutants-final.log`, `.raven/integration-wave-3/archive-mutants-verified.log`, `.raven/integration-wave-3/archive-destinations.log`, `.raven/integration-wave-3/archive-destinations-verified.log`, `.raven/integration-wave-3/release.log` |
| I40 | `ODIN_CHECK_RELEASE=1 mise run -j 1 verify:safety` after fixing the archive test compilation. Optimized programs, Odin tests, slap and safety examples | 0 | `.raven/integration-wave-3/release-verified.log` |
| I41 | `mise run -j 1 test`. Twelve check files, normal and sanitizer builds, eight Lean kernels, five Quint models with replay, mutants, nine Go-reference scenarios, 2,897 parser oracle comparisons, repository policy and scaffold checks | 0 | `.raven/integration-wave-3/test.log` |
| I42 | Archive destination regressions and restore fault sweep after the fix. Both marker-order mutants produced their expected invariant failures | 0, 0 | `.raven/integration-wave-3/archive-destinations-final.log`, `.raven/integration-wave-3/archive-mutants-closed.log` |
| I43 | Archive Go-reference scenarios and quick archive and BWS Go-reference command benchmarks. The benchmark harness skipped the in-process cases in reference mode | 0, 0, 0 | `.raven/integration-wave-3/archive-reference.log`, `.raven/integration-wave-3/archive-reference-bench.log`, `.raven/integration-wave-3/bws-reference-bench.log` |
| I44 | Standalone process and input oracle comparisons | 0, 0 | `.raven/integration-wave-3/process-oracle.log`, `.raven/integration-wave-3/input-oracle.log` |
| I45 | Built and verified five release archives using the errno fixture. The extracted Darwin arm64 fixture matched the Go errno vectors and native storage errors | 0, 0, 0 | `.raven/integration-wave-3/delivery-release.log`, `.raven/integration-wave-3/delivery-release-check.log`, `.raven/integration-wave-3/delivery-release-native.log` |
| I46 | Built and verified four Homebrew fixture archives, their sidecars and formula. Ruby accepted the formula syntax | 0, 0, 0, 0 | `.raven/integration-wave-3/delivery-homebrew.log`, `.raven/integration-wave-3/delivery-formula.log`, `.raven/integration-wave-3/delivery-homebrew-check.log`, `.raven/integration-wave-3/formula-syntax.log` |
| I47 | Simulated a clean hosted runner without the Go oracle. The session oracle check exited 1 with `session oracle is unavailable` before starting a program | 1 | `.raven/integration-wave-3/hosted-oracle-requirement.log` |
| I48 | Go baseline and in-process archive, session and BWS benchmarks. The archive case uses 20 measurements. The session and BWS checks use one sample each | 0, 0 | `.raven/integration-wave-3/archive-go-baseline.log`, `.raven/integration-wave-3/in-process-bench.log` |
| I49 | Wave-three ownership, case inventory, registration and final dispatch audits. The tests' temporary volume was case-insensitive. Repository policy found a disposable Raven binary in the checkout root. Moved it below Raven output and repeated the build with an explicit run directory. The final audit passed and the Git index was unchanged | 0, 1, 0 | `.raven/integration-wave-3/ownership-verified.log`, `.raven/integration-wave-3/final-audit.log`, `.raven/integration-wave-3/final-audit-verified.log` |
| I50 | Scaffold ITF decoder and Quint integration checks | 0, 0, 0 | `.raven/integration-wave-3/scaffold-itf.log`, `.raven/integration-wave-3/scaffold-quint.log`, `.raven/integration-wave-3/scaffold-lean.log` |
| I51 | Strict archive scan found one unchecked backup-source allocation. The corrected allocation passed the strict scan | 1, 0 | `.raven/integration-wave-3/archive-strict.log`, `.raven/integration-wave-3/archive-strict-verified.log` |
| I52 | Full archive and optimized archive gates after the allocation fix. The archive parity sources passed Linux and Windows vet. The final combined import and safety checks also passed | 0, 0, 0, 0, 0 | `.raven/integration-wave-3/archive-final.log`, `.raven/integration-wave-3/archive-release-final.log`, `.raven/integration-wave-3/archive-parity-cross-vet.log`, `.raven/integration-wave-3/final-packages.log`, `.raven/integration-wave-3/final-safety.log` |
| I53 | Archive ownership regressions before the fix. Backup and restore tests failed on diagnostic ownership and backing allocation leaks | 1 | `.raven/integration-wave-3-revision/archive-regression-before.log` |
| I54 | `mise exec -- python -B scripts/package_checks.py run archive --only tests` after the ownership fix. The first run exposed a test fixture returning a static ZIP diagnostic. A malformed local header exercised the allocated diagnostic in the rerun. All 69 tests passed in normal, AddressSanitizer and ThreadSanitizer builds | 1, 0 | `.raven/integration-wave-3-revision/archive-tests.log`, `.raven/integration-wave-3-revision/archive-tests-final.log` |
| I55 | Serial integration ownership audit, `mise run -j 1 build`, all registered program builds, `mise run -j 1 verify:packages` and `mise run -j 1 verify:safety`. All 17 registered programs built with unique names. The production build reported `unknown program kinko` pending the dispatcher | 0, 1, 0, 0, 0 | `.raven/integration-wave-3-revision/ownership-audit.log`, `.raven/integration-wave-3-revision/build.log`, `.raven/integration-wave-3-revision/programs.log`, `.raven/integration-wave-3-revision/verify-packages.log`, `.raven/integration-wave-3-revision/verify-safety.log` |
| I56 | Archive ownership regressions caught four independent reversions of the fix. The archive test sources passed cross-target vet for Darwin amd64, Linux amd64 and arm64, and Windows amd64 | 0, 0 | `.raven/integration-wave-3-revision/archive-ownership-mutations.log`, `.raven/integration-wave-3-revision/archive-cross-vet.log` |
| I57 | `mise run -j 1 test` passed in 816.74 s on Darwin arm64. Twelve package check files, normal and sanitizer tests, eight Lean kernels, five Quint models with replay, mutants, nine Go scenarios, 2,897 parser comparisons and 60,000 archive reads against 3,159 distinct Go oracle outcomes | 0 | `.raven/integration-wave-3-revision/all-tests.log` |
| I58 | `ODIN_CHECK_RELEASE=1 mise run -j 1 verify:safety` passed in 317.53 s. Optimized programs, parity suites, slap and safety examples | 0 | `.raven/integration-wave-3-revision/release.log` |
| I59 | All nine Go-reference scenarios, with zero skips or failures, plus standalone ITF, Quint and Lean scaffold checks | 0, 0, 0, 0 | `.raven/integration-wave-3-revision/diff-reference.log`, `.raven/integration-wave-3-revision/itf.log`, `.raven/integration-wave-3-revision/quint.log`, `.raven/integration-wave-3-revision/lean.log` |
| I60 | Normal build, import and safety verification, and ownership audit. The production registration is absent; `mise run -j 1 build` returned `unknown program kinko`. All 21 registered programs built. `verify:packages`, `verify:safety` and ownership checks passed | 1, 0, 0, 0, 0 | `.raven/kinko-integrate-wave4.YdwjIS/build.log`, `.raven/kinko-integrate-wave4.YdwjIS/programs.log`, `.raven/kinko-integrate-wave4.YdwjIS/verify-packages.log`, `.raven/kinko-integrate-wave4.YdwjIS/verify-safety.log`, `.raven/kinko-integrate-wave4.YdwjIS/ownership-audit.log` |
| I61 | `mise exec -- python -B scripts/package_checks.py run admin`. 89 tests in each normal and sanitizer build. TLC passed, four witnesses and four model mutants produced counterexamples, and 13 production traces replayed with full coverage. Four code mutants rejected. Three Go reference scenarios passed | 0 | `.raven/kinko-integrate-wave4.YdwjIS/admin.log` |
| I62 | `mise run -j 1 test` on the combined tree with the immutable Go oracle passed in 2,134.94 seconds. Sixteen check files, normal and sanitizer tests, nine Lean kernels, eight package models and real replay, mutants, Go oracle comparisons, temporary image tests and scaffold tests | 0 | `.raven/kinko-integrate-wave4.YdwjIS/full-live.log` |
| I63 | `ODIN_CHECK_RELEASE=1 mise run -j 1 verify:safety` passed in 359.29 seconds. Optimized slap and safety examples, all registered programs and optimized parity suites without sanitizers | 0 | `.raven/kinko-integrate-wave4.YdwjIS/release.log` |
| I64 | `KINKO_CI_ORACLE_MODE=vectors mise run -j 1 test` with both Go files inaccessible. The first run exposed two foundation self-tests that inspected the oracle before checking vector mode. After the fix, the full rerun passed in 1,567.89 seconds with recorded parser and archive outcomes and named omissions | 1, 0 | `.raven/kinko-integrate-wave4.YdwjIS/full-vectors.log`, `.raven/kinko-integrate-wave4.YdwjIS/full-vectors-final.log` |
| I65 | The sandbox denied both Go files. Default reference-only differential failed. Targeted vector runs passed, including the rerun of the shell output checks after allowing repeated matching commands in a scenario | 1, 1, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 1, 0 | `.raven/kinko-integrate-wave4.YdwjIS/oracle-denied.log`, `.raven/kinko-integrate-wave4.YdwjIS/vector-parser.log`, `.raven/kinko-integrate-wave4.YdwjIS/vector-archive-final.log`, `.raven/kinko-integrate-wave4.YdwjIS/vector-session.log`, `.raven/kinko-integrate-wave4.YdwjIS/vector-vault-final.log`, `.raven/kinko-integrate-wave4.YdwjIS/vector-process-final.log`, `.raven/kinko-integrate-wave4.YdwjIS/vector-secrets-shell.log`, `.raven/kinko-integrate-wave4.YdwjIS/vector-secrets-shell-final.log`, `.raven/kinko-integrate-wave4.YdwjIS/vector-oracle-selftest.log`, `.raven/kinko-integrate-wave4.YdwjIS/live-oracle-selftest.log`, `.raven/kinko-integrate-wave4.YdwjIS/oracle-selftest-default-denied.log`, `.raven/kinko-integrate-wave4.YdwjIS/vector-foundation-scaffold.log` |
| I66 | Go-reference run over `tests/scenarios` passed all 23 scenarios across 230 steps with zero skips. The process oracle matched all eight cases and the input oracle matched all 16 vectors | 0, 0, 0 | `.raven/kinko-integrate-wave4.YdwjIS/reference-scenarios.log`, `.raven/kinko-integrate-wave4.YdwjIS/process-oracle.log`, `.raven/kinko-integrate-wave4.YdwjIS/input-oracle.log` |
| I67 | Standalone `mise run -j 1 test:itf`, `test:quint` and `verify:lean` passed on Darwin arm64. Repository policy, record consistency and whitespace checks also passed | 0, 0, 0, 0 | `.raven/kinko-integrate-wave4.YdwjIS/test-itf.log`, `.raven/kinko-integrate-wave4.YdwjIS/test-quint.log`, `.raven/kinko-integrate-wave4.YdwjIS/verify-lean.log`, `.raven/kinko-integrate-wave4.YdwjIS/final-audit.log` |
| I68 | `TestSyncOfflineMaintenanceIgnoresFlagsWithoutProvider` failed on both offline handlers before the fix and passed after it. The test also checks explicit-provider rejection and the persisted checkpoint reset | 1, 0 | `.raven/integration-wave-4-revision.vc31nNVn/sync-regression-before.log`, `.raven/integration-wave-4-revision.vc31nNVn/sync-regression-after.log` |
| I69 | `python -B tests/test_oracle.py` passed all eight live-mode self-tests. An OS sandbox denied both Go oracle files, default mode failed on both live checks, and vector mode passed while reporting one omitted version check and one omitted completion check | 0, 0, 1, 0 | `.raven/integration-wave-4-revision.vc31nNVn/oracle-live.log`, `.raven/integration-wave-4-revision.vc31nNVn/oracle-access-denied.log`, `.raven/integration-wave-4-revision.vc31nNVn/oracle-default-denied.log`, `.raven/integration-wave-4-revision.vc31nNVn/oracle-vector-denied.log` |
| I70 | `mise run -j 1 build` reported `unknown program kinko` because CLI dispatch is pending. All 21 registered programs, `verify:packages` and `verify:safety` passed | 1, 0, 0, 0 | `.raven/integration-wave-4-revision.vc31nNVn/build.log`, `.raven/integration-wave-4-revision.vc31nNVn/programs.log`, `.raven/integration-wave-4-revision.vc31nNVn/verify-packages.log`, `.raven/integration-wave-4-revision.vc31nNVn/verify-safety.log` |
| I71 | Standalone `test:itf`, `test:quint`, `verify:lean` and the live process and input oracle suites passed on Darwin arm64 | 0, 0, 0, 0, 0 | `.raven/integration-wave-4-revision.vc31nNVn/test-itf.log`, `.raven/integration-wave-4-revision.vc31nNVn/test-quint.log`, `.raven/integration-wave-4-revision.vc31nNVn/verify-lean.log`, `.raven/integration-wave-4-revision.vc31nNVn/process-oracle.log`, `.raven/integration-wave-4-revision.vc31nNVn/input-oracle.log` |
| I72 | `ODIN_CHECK_RELEASE=1 mise run -j 1 verify:safety` passed on Darwin arm64 in 264.99 seconds. Optimized examples, slap, all registered programs and parity suites, including 122 sync-run tests | 0 | `.raven/integration-wave-4-revision.vc31nNVn/release-safety.log` |
| I73 | `mise run -j 1 test` passed with the live oracle on Darwin arm64 in 1,908.19 seconds. The gate covered 16 check files, normal and sanitizer suites, Lean proofs, Quint models, production replay, mutants, temporary image tests and the scaffold. The CLI parser matched 2,897 comparisons and archive matched 60,000 reads against 3,159 distinct Go outcomes | 0 | `.raven/integration-wave-4-revision.vc31nNVn/full-live.log` |
| I74 | The standalone Go-reference differential sweep passed all 23 scenarios with zero skips or failures | 0 | `.raven/integration-wave-4-revision.vc31nNVn/diff-reference.log` |
| I75 | Final record and ownership audit. Manifest, plan and matrix agree. All 102 admin rows are partial. The 16 check files register 21 distinct programs. Package ownership, the documented Go test replacements, repository policy and whitespace checks passed. HEAD and index remained unchanged | 0 | `.raven/integration-wave-4-revision.vc31nNVn/records-audit.log` |
| I76 | Darwin arm64 harness self-tests and release fake lookup probe. The 35 self-tests passed. Over 24 reads per mode, the 10,000-row fixture returned identical bytes with 28.279 ms median for full-array decoding and 7.942 ms for single-row decoding. Standalone startup measured 4.529 ms median over 20 samples | 0, 0 | `.raven/integration-benchmark.pFBfls/harness-tests.log`, `.raven/integration-benchmark.pFBfls/fake-lookup-final.log` |
| I77 | With both Go oracle files inaccessible, the quick sync benchmark in vector mode measured fake startup and named all 13 omitted reference runs. Default mode failed for the 13 unavailable reference runs and still measured fake startup | 0, 1 | `.raven/integration-benchmark.pFBfls/bench-vector-denied.log`, `.raven/integration-benchmark.pFBfls/bench-default-denied.log` |
| I78 | `python -B scripts/bench.py --reference-only --quick --cases tests/bench/sync-run.json` on Darwin arm64 passed all 13 Go cases and the fake startup case, with zero skips and failures. The three 10,000-entry run times were 69.26 s for unchanged push, 78.65 s for unchanged pull and 0.83 s for online status. These are single measurements, and exclude each case's setup. The first run was stopped after a probe identified a lookup fallback. The second was stopped after a concurrent build replaced its fixture binary. The successful run used an isolated Odin build directory | 143, 143, 0 | `.raven/integration-benchmark.pFBfls/bench-sync-reference.log`, `.raven/integration-benchmark.pFBfls/bench-sync-reference-final.log`, `.raven/integration-benchmark.pFBfls/bench-sync-reference-isolated.log` |
| I79 | Strict Odin safety checks on the fake and BWS parity suite reported zero findings. The fake passed compiler vet on all five release targets. Repository policy and whitespace checks passed | 0 | `.raven/integration-benchmark.pFBfls/fake-cross-safety.log` |
| I80 | On Darwin arm64, `mise run -j 1 build` returned `unknown program kinko` pending CLI registration. All 21 registered programs built. `verify:packages` and `verify:safety` passed | 1, 0, 0, 0 | `.raven/integration-benchmark.pFBfls/build.log`, `.raven/integration-benchmark.pFBfls/programs-final.log`, `.raven/integration-benchmark.pFBfls/verify-packages.log`, `.raven/integration-benchmark.pFBfls/verify-safety-final.log` |
| I81 | `mise run -j 1 test` with the live Go oracle passed on Darwin arm64 in 2,019.78 seconds. It ran all 16 package check files, normal and sanitizer suites, nine Lean kernels, eight Quint models and their production replays and mutants, Go oracle exchanges and scaffold checks. The fixture lookup regression passed in all three BWS test builds | 0 | `.raven/integration-benchmark.pFBfls/full-live.log` |
| I82 | `ODIN_CHECK_RELEASE=1 mise run -j 1 verify:safety` passed in 287.34 seconds. It built all registered programs and ran optimized safety, slap and parity tests. The standalone live Go reference sweep passed 23 scenarios with zero skips or failures | 0, 0 | `.raven/integration-benchmark.pFBfls/release-safety.log`, `.raven/integration-benchmark.pFBfls/diff-reference.log` |
| I83 | Standalone ITF, Quint and Lean scaffold checks and the live process and password-input oracle checks passed on Darwin arm64 | 0, 0, 0, 0, 0 | `.raven/integration-benchmark.pFBfls/test-itf.log`, `.raven/integration-benchmark.pFBfls/test-quint.log`, `.raven/integration-benchmark.pFBfls/verify-lean.log`, `.raven/integration-benchmark.pFBfls/process-oracle.log`, `.raven/integration-benchmark.pFBfls/input-oracle.log` |
| I84 | Final records and ownership audit. The three records agree on 15 accepted packages and three pending. The 16 check files register 21 distinct programs. All 102 admin rows remain partial. The pinned slap sources, repository policy, whitespace, Git index and complete gate logs were checked | 0 | `.raven/integration-benchmark.pFBfls/records-audit-final.log` |
| I85 | Checkpoint build, compiler imports and safety on Darwin arm64. Raven placement was verified, and all 21 registered programs built. Both the production build and the four-role test entry point found the missing `kinko` registration. | 0, 1, 0, 0, 0, 1 | `.raven/serial-integration.NRu9kA/placement.log`, `.raven/serial-integration.NRu9kA/build.log`, `.raven/serial-integration.NRu9kA/programs.log`, `.raven/serial-integration.NRu9kA/packages.log`, `.raven/serial-integration.NRu9kA/safety.log`, `.raven/serial-integration.NRu9kA/candidate-differential.log` |
| I86 | Live `mise run -j 1 test` and the optimized safety gate on Darwin arm64. The live gate took 3,974.90 s. It ran all 16 package check files, normal and sanitizer suites, nine Lean kernels, eight Quint models, production replays, witnesses, mutants, oracle exchanges and scaffold checks. Optimized builds and tests passed in 782.88 s. | 0, 0 | `.raven/serial-integration.NRu9kA/full-test.log`, `.raven/serial-integration.NRu9kA/release-safety.log` |
| I87 | Focused admin, session and sync suites, including session publication versus purge, unlock versus replacement, destination collisions, and sync replay. The initial sync test compile caught a shadowed variable. The corrected run and Windows amd64 archive vet passed. | 0, 0, 1, 0, 0, 0 | `.raven/serial-integration.NRu9kA/targeted-admin.log`, `.raven/serial-integration.NRu9kA/targeted-session.log`, `.raven/serial-integration.NRu9kA/targeted-sync-run.log`, `.raven/serial-integration.NRu9kA/targeted-sync-run-final.log`, `.raven/serial-integration.NRu9kA/targeted-replay.log`, `.raven/serial-integration.NRu9kA/compile-archive-windows.log` |
| I88 | Optimized process benchmarks. Median merge for 10,000 selected keys was 0.398 ms unique, 0.524 ms with inherited keys and 0.811 ms with case folding, all below 2.14 times the 5,000-key medians. Capture peak RSS was 59.52 MiB. Combined capture and decode peaked at 78.31 MiB against 78.36 MiB for direct decode. | 0 | `.raven/serial-integration.NRu9kA/process-benchmark.log` |
| I89 | All 23 live Go-reference scenarios and all 13 quick Go sync benchmarks plus standalone fake startup passed. Live process and password input comparisons passed. | 0, 0, 0, 0 | `.raven/serial-integration.NRu9kA/differential-reference.log`, `.raven/serial-integration.NRu9kA/reference-sync-bench.log`, `.raven/serial-integration.NRu9kA/process-oracle.log`, `.raven/serial-integration.NRu9kA/input-oracle.log` |
| I90 | Standalone scaffold ITF, Quint and Lean checks passed. | 0, 0, 0 | `.raven/serial-integration.NRu9kA/test-itf.log`, `.raven/serial-integration.NRu9kA/test-quint.log`, `.raven/serial-integration.NRu9kA/verify-lean.log` |
| I91 | Oracle access denied on Darwin arm64. Vector mode reported the omitted oracle checks and 13 omitted benchmark cases by name, and measured fake startup. The default oracle tests failed with missing-oracle errors. | 0, 1, 0 | `.raven/serial-integration.NRu9kA/vectors-oracle-denied.log`, `.raven/serial-integration.NRu9kA/default-oracle-denied.log`, `.raven/serial-integration.NRu9kA/vectors-bench-denied.log` |
| I92 | Final ownership, records and whitespace audit on `a577416` with the uncommitted checkpoint changes. The first audit expected Odin procedure names for two policy checks. The corrected audit checked all 893 rows, the documented replacements, 21 unique programs, package ownership and pinned slap bytes. Repository policy and whitespace passed. HEAD, the index and `dist/` matched the input state. | 1, 0, 0 | `.raven/serial-integration.NRu9kA/records-audit.log`, `.raven/serial-integration.NRu9kA/records-audit-final.log`, `.raven/serial-integration.NRu9kA/diff-check-final.log` |
| I93 | Darwin arm64 integration. Raven placement, package imports and safety checks passed. Vet checked the native target plus Linux amd64 and arm64. The production build and four-role scenario entry point reported the missing `kinko` registration. | 0, 0, 0, 1, 1 | `.raven/integration-platform-pf/placement.log`, `.raven/integration-platform-pf/packages.log`, `.raven/integration-platform-pf/safety.log`, `.raven/integration-platform-pf/build.log`, `.raven/integration-platform-pf/diff-candidate.log` |
| I94 | Dedicated PF-01–PF-05 reviews. The shared-codec and BWS gates passed. The foundation review measured canonical Base64 at 0.774 times Go's minimum and 0.454 times its median. Borrowed BWS decoding requested 20.76 MiB from the arena. The BWS review measured 51.94 MiB peak RSS in fresh processes and 7.314 ms median with wiping in steady state. Exact-name mapping reached a 0.854 ms minimum and a 1.730 ms median under concurrent host load. | 0, 0, 0, 0, 0 | `.raven/integration-platform-pf/review-foundation.log`, `.raven/integration-platform-pf/review-foundation-bench.log`, `.raven/integration-platform-pf/review-bws.log`, `.raven/integration-platform-pf/review-bws-phase.log`, `.raven/integration-platform-pf/review-bws-memory.log` |
| I95 | Built and verified the four supported errno fixture release tarballs, including the checksum manifest, archive member, target architecture and linkage. The Darwin arm64 fixture ran and matched the Go errno vectors and native storage errors. The CI job and pin audit and ShellCheck passed. | 0, 0, 0 | `.raven/integration-platform-pf/fixture-release.log`, `.raven/integration-platform-pf/workflow.log`, `.raven/integration-platform-pf/shellcheck.log` |
| I96 | Optimized safety verification passed on Darwin arm64, including programs and parity suites. All 23 standalone live Go-reference scenarios and the live password-input comparisons passed. | 0, 0, 0 | `.raven/integration-platform-pf/release-safety.log`, `.raven/integration-platform-pf/diff-reference.log`, `.raven/integration-platform-pf/input-oracle.log` |
| I97 | The quick live Go-reference sync benchmark completed all 13 command cases and the fake startup measurement. No cases skipped or failed. The 10,000-entry unchanged push, unchanged pull and online status measurements took 125.35 s, 170.09 s and 1.64 s respectively. Setup times are excluded. The single startup sample was 2.92 ms. | 0 | `.raven/integration-platform-pf/sync-bench.log` |
| I98 | Staged the four Homebrew errno fixture archives and rendered the formula. Member bytes, permissions, architectures, checksum sidecars and formula entries verified. Ruby syntax passed. | 0 | `.raven/integration-platform-pf/homebrew-fixture.log` |
| I99 | Standalone ITF, Quint and Lean scaffold checks passed. With both oracle files blocked by an OS sandbox, the oracle self-test passed in vector mode and named both omitted live comparisons. Default mode failed with access-denied errors. | 0, 0, 0, 0, 1 | `.raven/integration-platform-pf/test-itf.log`, `.raven/integration-platform-pf/test-quint.log`, `.raven/integration-platform-pf/verify-lean.log`, `.raven/integration-platform-pf/vector-oracle.log`, `.raven/integration-platform-pf/default-oracle-denied.log` |
| I100 | `mise run -j 1 test` on Darwin arm64 passed in 3,510.24 seconds. All 16 check files ran their configured compilation, normal and sanitizer tests, nine Lean kernels, eight Quint models and production replays with witnesses and mutants, live oracle comparisons and scaffold checks. The initial invocation was interrupted while correcting its shell status wrapper. | 1, 0 | `.raven/integration-platform-pf/full-test.log`, `.raven/integration-platform-pf/full-test-final.log` |
| I101 | Final audit checked all 893 parity rows, 21 unique registered programs, source ownership and the pinned slap bytes. The manifest agrees with the plan and the dispatch logic selects CLI next. Repository policy and whitespace checks passed. HEAD, index and historical release archives match the input state. | 0, 0 | `.raven/integration-platform-pf/records-audit.log`, `.raven/integration-platform-pf/final-policy.log` |
| I102 | Darwin arm64 at `a577416` with the integrated working tree. Raven placement, `mise run -j 1 build`, `mise run -j 1 verify:packages`, `mise run -j 1 verify:safety` and `mise run -j 1 smoke` passed. The smoke command reported version 0.1.11 from the production executable in a temporary root. | 0, 0, 0, 0, 0 | `.raven/tmp/cli-serial-integration/placement.log`, `.raven/tmp/cli-serial-integration/build.log`, `.raven/tmp/cli-serial-integration/packages.log`, `.raven/tmp/cli-serial-integration/safety.log`, `.raven/tmp/cli-serial-integration/smoke.log` |
| I103 | `python -B tests/differential.py --scenarios tests/scenarios` and the CLI differential gate passed on Darwin arm64. All 24 scenarios ran in four role combinations with zero skips or failures and 17 documented deviation uses. The folder scenarios checked image structure and stable contents within each run. The archive scenario observed V7 through production dispatch. Seed 11 matched 2,888 Go parser outcomes with zero mismatches. | 0, 0 | `.raven/tmp/cli-serial-integration/all-scenarios.log`, `.raven/tmp/cli-serial-integration/cli-parser-seed11.log` |
| I104 | Focused BWS and vault replay checks. The initial BWS run exposed a missing coverage report. The next run exposed that one production version-probe mutant was classified as an infrastructure error. The corrected run rejected all eight BWS mutants. Both vault entries passed, including their normal coverage and mutants. A direct BWS probe returned 0 on a valid trace and 2 on malformed traces, missing traces and unavailable temporary storage. | 1, 1, 0, 0, 0 | `.raven/tmp/cli-serial-integration/bws-targeted.log`, `.raven/tmp/cli-serial-integration/bws-replay.log`, `.raven/tmp/cli-serial-integration/bws-replay-final.log`, `.raven/tmp/cli-serial-integration/vault-replay.log`, `.raven/tmp/cli-serial-integration/replay-exits.log` |
| I105 | The first live `mise run -j 1 test` finished in 1,528.57 seconds on Darwin arm64. Its only failure was the admin coverage diagnostic assertion. After restoring the expected diagnostic, the complete live suite passed in 2036.30 seconds. All 17 check files, normal and sanitizer builds, nine Lean kernels with 43 proof mutants, eight Quint models, eight production replays with 41 code mutants, live oracle checks and scaffold tests passed. | 1, 0 | `.raven/tmp/cli-serial-integration/full-test.log`, `.raven/tmp/cli-serial-integration/full-test-final.log` |
| I106 | Darwin OS sandbox denied both live oracle files. `tests/parity/cli/differential_gate.py` in vector mode named and counted all omitted scenario commands and 2,889 parser launches and matched 2,888 recorded parser outcomes. The default `tests/test_oracle.py` failed with access denied as expected. | 0, 1 | `.raven/tmp/cli-serial-integration/cli-vectors-denied.log`, `.raven/tmp/cli-serial-integration/oracle-default-denied.log` |
| I107 | The 27 runner self-tests passed. All eight replay adapters passed vet for Darwin amd64, Linux amd64 and Linux arm64. Cross-vet retries corrected an unsupported option and removed an unused import. The BWS and vault replays also passed with `KINKO_CHECK_JOBS=1`. The first direct admin regression invocation lacked the Raven run directory. Both admin and sync infrastructure and mismatch regressions passed through the documented Raven runner after the shared reporter preserved their coverage failure diagnostics. | 0, 1, 1, 0, 0, 0, 1, 0 | `.raven/tmp/cli-serial-integration/runner-tests.log`, `.raven/tmp/cli-serial-integration/replay-cross-vet.log`, `.raven/tmp/cli-serial-integration/replay-cross-vet-final.log`, `.raven/tmp/cli-serial-integration/replay-cross-vet-clean.log`, `.raven/tmp/cli-serial-integration/bws-replay-serial.log`, `.raven/tmp/cli-serial-integration/vault-replay-serial.log`, `.raven/tmp/cli-serial-integration/replay-regressions.log`, `.raven/tmp/cli-serial-integration/replay-regressions-final.log` |
| I108 | `ODIN_CHECK_RELEASE=1 KINKO_CHECK_JOBS=2 mise run -j 1 verify:safety` passed on Darwin arm64 in 528.24 seconds. It built the production executable and ran the optimized sample, slap and parity suites. The standalone ITF, Quint and Lean scaffold targets also passed. | 0, 0, 0, 0 | `.raven/tmp/cli-serial-integration/release-safety.log`, `.raven/tmp/cli-serial-integration/test-itf.log`, `.raven/tmp/cli-serial-integration/test-quint.log`, `.raven/tmp/cli-serial-integration/verify-lean.log` |
| I109 | Final audit checked all 893 parity rows, 22 unique registered programs, eight sharded replays, implementation ownership and the pinned slap copy. Repository policy and whitespace checks passed. HEAD, the Git index and historical release archives matched their input state. | 0 | `.raven/tmp/cli-serial-integration/records-final.log` |
| I110 | The complete replay suite also passed with one worker in 687.15 seconds. All eight adapters required their full serial coverage, and all 41 production mutants diverged. Final cross-vet passed for all eight adapters on Darwin amd64, Linux amd64 and Linux arm64. | 0, 0 | `.raven/tmp/cli-serial-integration/all-replay-serial.log`, `.raven/tmp/cli-serial-integration/replay-cross-vet-verified.log` |
| I111 | On Darwin arm64 at `d474250`, the CI Gitleaks directory command reproduced 173 findings. The default rules with exact fixture-value and path exceptions passed the directory scan and Git scan of the migration commit. The regression detected a planted generic API key in each of the 17 allowlisted files. The delivery package gate passed and now includes the real directory scan. | 1, 0, 0, 0, 0 | `.raven/tmp/integration-revision-ut8hgKTE/gitleaks-before.log`, `.raven/tmp/integration-revision-ut8hgKTE/gitleaks.log`, `.raven/tmp/integration-revision-ut8hgKTE/gitleaks-git.log`, `.raven/tmp/integration-revision-ut8hgKTE/gitleaks-planted-final.log`, `.raven/tmp/integration-revision-ut8hgKTE/delivery.log` |
| I112 | All 37 differential harness self-tests passed. The new four-role scenario covers leading separated and inline global flags before `folder add`. Reinstating the old snapshot check reproduced a band-byte mismatch. | 0, 1 | `.raven/tmp/integration-revision-ut8hgKTE/harness.log`, `.raven/tmp/integration-revision-ut8hgKTE/folder-prefix-mutant.log` |
| I113 | The production build, package verification and safety gate passed on Darwin arm64. The safety gate now checks `replay/bws_call` and `replay/coverage` directly on native Darwin arm64 and both Linux compiler targets. | 0, 0, 0 | `.raven/tmp/integration-revision-ut8hgKTE/build.log`, `.raven/tmp/integration-revision-ut8hgKTE/verify-packages.log`, `.raven/tmp/integration-revision-ut8hgKTE/verify-safety.log` |
| I114 | Both replay packages passed strict Darwin amd64 cross-vet. With the oracle files blocked, the CLI vector gate validated 24 scenario definitions and matched 2,888 parser outcomes. Default mode failed with access denied as expected. | 0, 0, 0, 1 | `.raven/tmp/integration-revision-ut8hgKTE/replay-bws-darwin-amd64.log`, `.raven/tmp/integration-revision-ut8hgKTE/replay-coverage-darwin-amd64.log`, `.raven/tmp/integration-revision-ut8hgKTE/cli-vectors-denied.log`, `.raven/tmp/integration-revision-ut8hgKTE/oracle-default-denied.log` |
| I115 | `KINKO_CHECK_JOBS=6 mise run -j 1 test` passed in 2,105.98 seconds on Darwin arm64. The 17 check files ran 44 normal and sanitizer test commands, 104 Lean commands, 100 Quint commands, 239 replay commands and 38 scripts. The live CLI gate passed all 24 four-role scenarios with 17 documented deviation uses, and matched 2,888 parser outcomes. | 0 | `.raven/tmp/integration-revision-ut8hgKTE/full-test.log` |
| I116 | `ODIN_CHECK_RELEASE=1 KINKO_CHECK_JOBS=2 mise run -j 1 verify:safety` passed in 948.55 seconds. It covered seven safety examples, 77 slap tests, 22 optimized programs and 15 optimized parity suites. Standalone ITF, Quint and Lean verification passed. Isolated production smoke reported version 0.1.11. | 0, 0, 0, 0, 0 | `.raven/tmp/integration-revision-ut8hgKTE/release-safety.log`, `.raven/tmp/integration-revision-ut8hgKTE/test-itf.log`, `.raven/tmp/integration-revision-ut8hgKTE/test-quint.log`, `.raven/tmp/integration-revision-ut8hgKTE/verify-lean.log`, `.raven/tmp/integration-revision-ut8hgKTE/smoke.log` |
| I117 | The record audit verified unique program registrations and replay adapters, change ownership, exact Gitleaks exception scopes, the Git index, the pinned slap copy and historical archives. The final repository policy and Gitleaks scans passed. | 0, 0, 0 | `.raven/tmp/integration-revision-ut8hgKTE/records-audit-final.log`, `.raven/tmp/integration-revision-ut8hgKTE/repository-policy-final.log`, `.raven/tmp/integration-revision-ut8hgKTE/gitleaks-final.log` |
| I118 | The reviewed acceptance suite passed its isolated development tasks, all 15 end-to-end scenarios and the production metadata-upgrade preview/apply scenario. The unpacked Darwin arm64 binary passed the same scenarios. | 0, 0 | `.raven/tmp/acceptance-review.ix6yW3/acceptance.log`, `.raven/tmp/acceptance-review.ix6yW3/packaged-dev-e2e.log` |
| I119 | The active-workflow policy cases, repository policy, workflow pin audit and dedicated replay vet checks passed on Darwin arm64. Both vault adapters also passed Raven codegen freshness. | 0, 0, 0, 0 | `.raven/tmp/integration-final.UgnFWmai/repository-policy.log`, `.raven/tmp/integration-final.UgnFWmai/workflow-audit.log`, `.raven/tmp/integration-final.UgnFWmai/vault-cross-vet.log`, `.raven/tmp/integration-final.UgnFWmai/vault-codegen.log` |
| I120 | The archived TLC run and reviewed Rust/Veil run agreed on all eight holding model properties and 69 expected violations, with all 34 source mutants. Three sync witness controls passed exhaustive Veil after porting the obsolete TLC invocation. The timing log records the wall and aggregate checker time separately. | 0, 0, 0 | `.raven/tmp/integration-final.UgnFWmai/model-verdict-comparison.log`, `.raven/tmp/integration-final.UgnFWmai/witness-controls.log`, `.raven/tmp/integration-final.UgnFWmai/model-timing.log` |
| I121 | The acceptance benchmark audit found all 50 registered cases in successful completed runs. The 10,000-record sync cases measured provider calls, mutations and encrypted config replacements. The startup probe measured the packaged Odin binary with and without the unused framework linkage against the same Go executable. | 0, 0, 0 | `.raven/tmp/acceptance-revision.fnRwI1nG/bench-coverage.log`, `.raven/tmp/acceptance-odin/sync-count.log`, `.raven/tmp/acceptance-odin/startup-link-probe.log` |
| I122 | `KINKO_CHECK_JOBS=6 mise run -j 1 test` passed in 2,106.52 s on Darwin arm64. All 18 check files ran 44 normal and sanitizer test commands, 104 Lean commands, 199 Quint commands and 254 replay commands. The live gate passed all 24 four-role scenarios with 17 documented deviations and matched 2,897 seed-7 and 2,888 seed-11 Go parser outcomes. | 0 | `.raven/tmp/integration-final.UgnFWmai/full-test.log` |
| I123 | The production build, package and safety gates, lint, isolated smoke and focused folder regressions passed. The CI Gitleaks command found zero leaks. With both oracle binaries denied, the CLI vector gate passed and the default oracle test returned its expected failure. | 0, 0, 0, 0, 0, 0, 0, 0, 1 | `.raven/tmp/integration-final.UgnFWmai/final-build.log`, `.raven/tmp/integration-final.UgnFWmai/final-verify-packages.log`, `.raven/tmp/integration-final.UgnFWmai/final-verify-safety.log`, `.raven/tmp/integration-final.UgnFWmai/final-lint.log`, `.raven/tmp/integration-final.UgnFWmai/final-smoke.log`, `.raven/tmp/integration-final.UgnFWmai/folder-focused.log`, `.raven/tmp/integration-final.UgnFWmai/gitleaks-ci-mode.log`, `.raven/tmp/integration-final.UgnFWmai/cli-vectors-denied.log`, `.raven/tmp/integration-final.UgnFWmai/oracle-default-denied.log` |
| I124 | Bidirectional CLI exchange on Darwin arm64 verified encrypted path maps through `config set`, `config show` and a fake-provider push preview. The stored map selected the expected logical path, and the invocation map overrode it. Both previews preserved the encrypted config and performed zero remote mutations. | 0 | `.raven/tmp/integration-final.UgnFWmai/stored-path-map.log` |
| I125 | Built four production release and four Homebrew archives in separate staging directories. Architecture, minimum macOS version, static musl linkage, checksums and formula syntax passed. All eight archives repacked byte for byte, and independent release and Homebrew builds agreed for all four targets. Both unpacked Darwin arm64 binaries reported 0.1.11. The native release binary passed code-signature verification and links only libSystem. | 0 | `.raven/tmp/integration-final.UgnFWmai/final-archives.log` |
| I126 | `ODIN_CHECK_RELEASE=1 KINKO_CHECK_JOBS=2 mise run -j 1 verify:safety` passed in 609.29 s on Darwin arm64. It ran seven safety examples, 77 slap tests, 22 program builds and 15 parity suites with release optimization. | 0 | `.raven/tmp/integration-final.UgnFWmai/final-release-safety.log` |
| I127 | The unpacked final Darwin arm64 binary passed the 15 development scenarios and the F30 metadata upgrade. In alternating startup measurements, median time was 4.75 ms for the packaged Odin binary, 5.99 ms before removing unused Foundation linkage and 5.57 ms for Go. The minimal Foundation-linked probe took 5.31 ms versus 3.86 ms for the minimal Odin probe. | 0, 0 | `.raven/tmp/integration-final.UgnFWmai/packaged-dev-e2e.log`, `.raven/tmp/integration-final.UgnFWmai/startup-matched.log` |
| I128 | `mise run bench -- --quick` measured all 50 cases on the final candidate, with zero skips or failures. Single runs of the 10,000-entry unchanged push, unchanged pull and online status took 0.697 s, 0.557 s and 0.523 s in Odin versus 79.224 s, 78.490 s and 0.993 s in Go. | 0 | `.raven/tmp/integration-final.UgnFWmai/bench-quick.log` |
| I129 | Across 60 samples, the median Odin version and help commands were 0.815 and 0.649 times the respective Go medians. In fresh alternating BWS samples, decoding 20,000 records took 8.80 ms in Odin and 33.14 ms in Go, with peak RSS of 52.72 and 76.14 MiB. The identity medians were 13.01 and 11.24 ms respectively. | 0, 0 | `.raven/tmp/integration-final.UgnFWmai/bench-cli.log`, `.raven/tmp/integration-final.UgnFWmai/bws-matched.log` |
| I130 | The closing integration audit verified all 18 package records, 893 parity rows, 22 unique programs and eight replay adapters. The repository policy and Gitleaks passed. HEAD stayed at `d474250`, and the index and historical archives remained untouched. | 0, 0, 0 | `.raven/tmp/integration-final.UgnFWmai/final-records-audit.log`, `.raven/tmp/integration-final.UgnFWmai/final-repository-policy.log`, `.raven/tmp/integration-final.UgnFWmai/final-gitleaks.log` |
| I131 | Darwin arm64 audit of the iteration on d474250 against main at 0e4fdef. The inventory script compared 70 production files, 75 test files, 608 tests, TestMain, 150 subtest sites and 143 JSON tag names. T08 uses a fake service, T11 groups the command cases and T31 uses the policy script. Inspection of a tag name alone does not prove wire parity. | 0, 0 | `.raven/tmp/audit4.wt4d0X4F/inventory-closed.log`, `.raven/tmp/audit4.wt4d0X4F/structural.log` |
| I132 | The production build and parser helper built successfully. The first audit script omitted the help command from its expected set and exited 1. The corrected comparison included it. The packaged CLI and Go matched on 56 help paths including help itself and 336 completion pairs after normalizing the documented provider text. The reflected flags matched the matrix, including hidden hold. | 0, 0, 1, 0 | `.raven/tmp/audit4.wt4d0X4F/build.log`, `.raven/tmp/audit4.wt4d0X4F/parser.log`, `.raven/tmp/audit4.wt4d0X4F/cli.log`, `.raven/tmp/audit4.wt4d0X4F/tree.log` |
| I133 | Private copies on Darwin arm64, CR-01 through CR-12. Every original exited 0. Each corresponding mutation exited 1 with the named assertion failure. The initial summary reader exited 1 because it expected different test summary wording. A separate verifier confirmed both statuses and each test name from the complete output. | 1, 0 | `.raven/tmp/audit4.wt4d0X4F/high.log`, `.raven/tmp/audit4.wt4d0X4F/verdict.log` |
| I134 | The production folder status probe completed 16 malformed or null element comparisons on a temporary encrypted configuration. Eleven diagnostics differed, including the array element prefix and the spelling of FOLDERS. Both programs returned 13 for the type errors. Exit 0 means the probe ran to completion. | 0 | `.raven/tmp/audit4.wt4d0X4F/records.log` |
| I135 | Built four release and four Homebrew archives with separate invocations of the packaging scripts. Verified checksums, architectures, formula syntax and matching executable bytes on every target. Both native arm64 macOS binaries printed 0.1.11. The Linux difference described in notes.md is obsolete. | 0 | `.raven/tmp/audit4.wt4d0X4F/release.log` |
| I136 | KINKO_CHECK_JOBS=6 mise run -j 1 test completed in 2,107.15 s including 24 four-role scenarios, both parser seeds, eight Veil checks, 69 expected model violations, 41 replay mutants and 43 Lean mutants. Timing analysis identified 20 exclusive scripts and 15 exclusive test variants. | 0, 0 | `.raven/tmp/audit4.wt4d0X4F/suite.log`, `.raven/tmp/audit4.wt4d0X4F/timing.log` |
| I137 | Darwin arm64 release benchmarks against kinko-go.bin. The 21 workloads and six repeated cases ran successfully. Large backup peaked at 173.2 MiB versus 136.2 MiB in Go on both runs. See the plan for timings and test conditions. | 0, 0, 0, 0, 0 | `.raven/tmp/audit4.wt4d0X4F/fake.log`, `.raven/tmp/audit4.wt4d0X4F/benchmark.log`, `.raven/tmp/audit4.wt4d0X4F/repeat.log`, `.raven/tmp/audit4.wt4d0X4F/samples.log`, `.raven/tmp/audit4.wt4d0X4F/repeat-table.log` |
| I138 | ODIN_CHECK_RELEASE=1 KINKO_CHECK_JOBS=4 mise run -j 1 verify:safety passed in 279.62 s on Darwin arm64 with seven safety examples, 77 slap tests, 22 optimized program builds and 15 optimized parity suites. | 0 | `.raven/tmp/audit4.wt4d0X4F/optimized.log` |

Native Darwin amd64 and Linux runtime checks and the first hosted run remain open. Production smoke and all four-role CLI scenarios passed on Darwin arm64. The CLI vector gate passed locally with both oracle files inaccessible.

For each implemented group add its actual target, command, revision, platform, final exit status and complete sanitized log path. Keep unresolved cases pending.
