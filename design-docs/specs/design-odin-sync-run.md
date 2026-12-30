# Sync Execution and Recovery in Odin

How the seven `sync` commands run, survive a crash and continue in Odin, and how one batch goes to another device.

## Overview

Shared names, owners, signatures, errors and test paths are fixed by the [migration contract](design-odin-migration.md). It wins where this document differs.

This area turns a plan into changes. It owns the handlers of `sync push`, `pull`, `bootstrap`, `status`, `reset`, `reconcile` and `prune`, the locked snapshot of the vault, the executor with its checkpoint, retries of reads, progress, and all result output (C58-C64, F29-F31, F34, G44-G46, G49-G53, G57, G59-G63). It also owns the provider-neutral [one-shot transfers](#one-shot-transfers-x21) (X21) and the reconciliation of the deviations X07 and X08.

- Plans, policies, selection and state JSON come from the [sync-plan design](design-odin-sync-plan.md).
- Providers, their faults and the provider table come from the [bws design](design-odin-bws.md).
- The first one-shot provider, its peers, tickets and network come from the [sync-iroh design](design-odin-sync-iroh.md).
- Vault files, lock and encryption come from the [vault design](design-odin-vault.md).

The Go files on `main` (`git show main:internal/kinko/FILE`) stay the reference for all behaviour that this document does not mention.

The engine and the one-shot transfers exist and passed their checks. The third iteration works on rows X23 and X25. It changes no byte on disk, message, exit code, provider call or decision:

| Row | Change | Section |
|---|---|---|
| X23, A8 | The BWS state is decoded entry by entry in memory that is released at once | [Memory of the state decoder](#memory-of-the-state-decoder-x23) |
| X23, A10 | A check counts the config publications of all 13 store fixtures | [Config publications](#config-publications) |
| X25 | A one-shot push does not hash every value a second time. The benchmark measures the durable lock apart from the work | [Time under the lock](#time-under-the-lock-x25) |

### Terms

| Term | Meaning |
|---|---|
| other side | What the provider reads and changes: a BWS project, or for a one-shot provider the other device |
| store, one-shot | The two kinds of provider, see [One-shot transfers](#one-shot-transfers-x21) |
| release | The decision that content may leave. After it a send is used up |
| change | An action that alters the vault or the other side. Adopt, unchanged and ignore are not changes |
| remote change, local effect | A change of the other side, a change of the vault. `kernel.effect` decides which one an action is |
| pin | What the plan saw of a record: ID, name, revision, hashes |
| state | Baselines, ownership and checkpoint, stored as text in the encrypted config |
| unclear result | A change was sent and no usable answer came back. It may or may not have been applied |

### What changes for the user

Go's resume does not work once something was applied (**confirmed**, see [Go defects](#go-defects-not-ported)): the next `push` fails until the user runs `sync reset`. In Odin the next `push` simply goes on. A `pull` before that is still refused with the checkpoint text, on purpose: it would replace the record of what the push did. Everything else that differs is in [Decisions and deviations](#decisions-and-deviations).

## Packages

| Package | Imports | Content |
|---|---|---|
| `src/sync/run/durable` | none | Decisions on enums, booleans and integers, extracted to Lean and Quint |
| `src/sync/run/one_shot` | none | The same for one-shot transfers |
| `src/sync/run` | `durable`, `one_shot`, `sync`, `sync/model`, `sync/kernel`, `provider`, `process`, `session`, `input`, `vault`, `storage`, `app`, `secret`, `fault`, `gostd` | Everything else |

Import rules. `verify:packages` checks direct imports against the [import table](design-odin-migration.md#import-rules) of the contract:

- `src/sync/run` never imports `src/bws`, `src/bws/format` or another provider. It reaches them through `provider.Descriptor`.
- `src/sync`, `src/sync/model` and `src/provider` never import `src/sync/run`.
- Only `src/cli` and tests import `src/sync/run`.

So the planner does not depend on the executor. The structure of a stored checkpoint is checked by `Format.read_state`; what a checkpoint allows is decided here.

| Go | Odin, in `src/sync/run` |
|---|---|
| `sync_run.go` | `errors.odin`, `output.odin`. `resolveBWSProjectID` is `src/bws/project.odin` of the bws area. `runSyncWithOptions` is the first engine, not ported |
| `collectSyncEntries` of `sync_plan.go` | `collect.odin`: `collect_local(data: ^vault.Vault_Data, f: ^model.Format, a: mem.Allocator) -> ([]sync.Local, fault.Error)`, rules in [sync-plan](design-odin-sync-plan.md#local-entries) |
| `sync_maintenance_run.go` | `snapshot.odin`, `handlers.odin`, `output.odin` |
| `sync_maintenance_plan.go` | `maintenance_plan.odin` |
| `sync_direction_v2_run.go` | `direction.odin` |
| `sync_executor_v2.go` | `executor.odin`, `resume.odin`, `baseline.odin` |
| `sync_checkpoint.go` | `resume.odin`, `durable` |
| `sync_exec.go` | `result.odin`. The two `apply...Plan` procedures belong to the first engine |
| `sync_retry.go` | `retry.odin`, `durable`. The classifier is `provider.classify_text` |
| `sync_progress.go` | `progress.odin` |
| `sync_reset.go`, `sync_prune.go` | `reset.odin`, `prune.odin` |
| `sync_reconcile.go` | `reconcile.odin`, `upgrade.odin` |
| `sync_bootstrap.go`, `sync_bootstrap_output.go` | `bootstrap.odin`, `bootstrap_output.odin` |
| none | `batch.odin`, `batch_send.odin`, `batch_receive.odin`: [one-shot transfers](#one-shot-transfers-x21) |

**Not ported**, because nothing in production calls them: `runSyncWithOptions`, `applyPushPlan`, `applyPullPlan`, `encryptedSyncCheckpointStore`. Their tests run on the one engine, see [Tests](#tests).

## Types

```odin
package run

Host :: struct {
	rt:        ^app.Runtime,
	env:       ^session.Env,            // env.sys: files, random bytes, pause
	providers: []provider.Descriptor,
	runner:    process.Runner,
	backing:   mem.Allocator,           // blocks of secret arenas, not the run arena
	hook:      Hook,                    // zero in production
}
Hook :: struct { data: rawptr, before: proc(data: rawptr, step: durable.Do) -> bool }
```

`hook.before` runs before each step of the executor. `false` ends the run there like a killed process: no further read, write or output. Only tests and the replay adapter set it.

```odin
Common :: struct {
	provider: string,             // "" means: not given
	args:     []provider.Option,  // provider flags in definition order
	selector: sync.Selector,
	json:     bool,
}
```

```odin
Direction_Options :: struct {
	using common: Common,
	operation:    model.Operation, // Push or Pull
	force, dry_run, yes: bool,
	path_maps:    []model.Path_Map,
	policy:       sync.Conflict_Policy,
	rules:        []sync.Rule,
	delete_mode:  kernel.Delete_Mode,
	retry:        durable.Policy,
	resume:       durable.Resume,
	progress:     Progress_Mode,
	given:        bit_set[Given; u8], // read only for one-shot providers
}
```

```odin
Bootstrap_Options :: struct {
	using common: Common,
	from_machine: string, merge, yes: bool,
	path_maps: []model.Path_Map, policy: sync.Conflict_Policy, rules: []sync.Rule,
}
Status_Options    :: struct { using common: Common, online: bool }
Reset_Options     :: struct { using common: Common, baseline, checkpoint, yes: bool }
Reconcile_Options :: struct { using common: Common, upgrade_metadata, yes: bool }
Prune_Options     :: struct {
	using common: Common,
	machine, ack_retired_machine: string, secret_ids: []string,
	ack_malformed, empty_scopes, yes: bool,
}
```

cli-delivery fills these structs from its parsed values. They are plain structs that slap never sees, so `using` is allowed.

```odin
sync_direction :: proc(h: ^Host, o: Direction_Options) -> fault.Error // push and pull
sync_bootstrap :: proc(h: ^Host, o: Bootstrap_Options) -> fault.Error
sync_status    :: proc(h: ^Host, o: Status_Options)    -> fault.Error
sync_reset     :: proc(h: ^Host, o: Reset_Options)     -> fault.Error
sync_reconcile :: proc(h: ^Host, o: Reconcile_Options) -> fault.Error
sync_prune     :: proc(h: ^Host, o: Prune_Options)     -> fault.Error
doctor_host    :: proc(h: ^Host, d: ^provider.Descriptor, a: mem.Allocator) -> provider.Doctor_Host

parse_retry    :: proc(max_retries, max_delay_ns: i64) -> (durable.Policy, fault.Error)
parse_resume   :: proc(s: string, a: mem.Allocator) -> (durable.Resume, fault.Error)
parse_progress :: proc(s: string, a: mem.Allocator) -> (Progress_Mode, fault.Error)
```

`parse_retry` checks the signed values before it converts them. Texts: `sync max retries must be between 0 and 10`, `sync retry delays are invalid or exceed the 60 second maximum`, `sync retry total budget is invalid or exceeds five minutes`, `unsupported sync resume mode "x"`, `unsupported sync progress mode "x"`. An empty mode is unsupported too. The CLI hides them behind `Invalid sync options.`

## Memory

| Data | Where it lives | Freed |
|---|---|---|
| Plan, state, checkpoint, results, messages | Command arena, `context.allocator` | With the command. No destroy procedures |
| `Vault_Data`, `Config` of the snapshot | As the vault area allocates them | `close_snapshot` wipes them |
| DEK | `Snapshot`, fixed size; `Access` during a one-shot transfer | `close_snapshot` and `drop_access` zero it with `mem.zero_explicit` |
| Items of a one-shot push | Array in the command arena, values borrowed from the snapshot | Values with `done` |
| Batch of a one-shot pull | `provider.Batch` on `backing` | `destroy_batch` after `execute` |
| Record values | `provider.Batch` on `backing` | `destroy_batch` as early as possible, see below |
| New state text, map of `save_entry` | Command arena; the map borrows from `Snapshot.config` | With the command |

- No secret value ever enters the command arena. Code that needs a value borrows it from the vault or from a batch and hashes it or passes it on.
- Every `Batch` gets a `defer provider.destroy_batch(&batch)` directly after the call that made it. The exceptions are the batches that the [preflight](#preflight) keeps, for staged local effects and for confirmed changes. The executor owns them in one list and destroys all of them on every path.
- The list of the planning step is destroyed right after the plan is finished. For a provider without `Reread` the handler keeps it until `execute` has returned, because it is the only source of values. The executor borrows it as `Work.records` and never destroys it.
- A record ID or revision that outlives its batch is cloned first.
- `close_snapshot` works on a zero value and twice. Handlers write `defer close_snapshot(&s)` before `open_snapshot`.
- A failed allocation returns the static `Out_Of_Memory` error. Inside the executor it counts as any other failure: nothing that was not saved is reported as saved.

The memory in which the BWS format decodes state and notes is described in the [next section](#memory-of-the-state-decoder-x23).

There are no threads and no callbacks from foreign code here. A signal ends the process. The [checkpoint](#durable-execution) makes that safe, so no signal handler is needed. The lock file stays behind and is taken over as the vault design describes.

## Memory of the state decoder (X23)

`cli.run` sets one growing arena as `context.allocator` and `context.temp_allocator`. A `delete` there does nothing. With 10,000 entries the parsed state took about 66 MB of it, the typed decode 35 MB and the notes 18 MB, all until the command ended. Now only what the engine needs stays there. The `Format` table, `model.Stored`, `model.State` and all signatures that the engine uses stay as they are.

### Outline of a JSON text

```odin
package gostd // json_parse.odin
// Like json_parse_borrowed, but only the outer levels of containers keep their children.
// Deeper ones are checked completely and keep kind and raw.
json_outline :: proc(doc: ^Json_Document, input: []byte, allocator: mem.Allocator, levels: int, prefix := false) -> Json_Error
```

- The root container is level 1. `levels` below 1 is a programming error and asserts.
- It is the same parser, with `levels` and `depth` in `Json_Parser`. `depth` is the number of open frames. `json_parse` and `json_parse_borrowed` pass `max(int)`, so nothing changes for them.
- A container keeps its children only if `depth <= levels` while it is open. Below that, `parse_document` **appends nothing** to `items` or `members`, and `close_frame` allocates no slice and sets only kind and raw text. Cutting the stacks back on close is not enough: they live in `doc.allocator`, and an arena never gets their old blocks back.
- Below the kept levels `json_string` runs `decode_string` once with a counting `Json_Out` and returns `""`. So keys and strings there are checked and not decoded.
- What still grows with the input is one stack entry per child of a kept container, and `frames` with the depth.
- The whole text is still checked, in the same order. Errors, offsets and the depth limit are those of `json_parse`.

### Two kinds of memory

```odin
package format // src/bws/format/scratch.odin, all private
Work      :: struct { scratch, a: mem.Allocator }
work_for  :: proc(a: mem.Allocator) -> Work // {runtime.heap_allocator(), a}
open_node :: proc(doc: ^gostd.Json_Document, node: gostd.Json_Value, scratch: mem.Allocator, levels := max(int)) -> fault.Error
keep      :: proc(source: string, a: mem.Allocator, texts: ..^string) -> fault.Error
```

- `open_node` parses the raw text of an `.Array` or `.Object` node into `scratch`, with `json_outline` and so with borrowed strings. Any other node becomes the root as it is. The text was checked before, so only lack of memory can fail; anything else asserts.
- So the kind of a node must be true. `set_raw(fields, key, value, kind: gostd.Json_Kind)` gets the kind as a parameter without a default and stores `{kind = kind, raw = value}`: `.Object` for entries, owners, context, checkpoint, upgrade and the two maps, `.String` for the members of an entry, `.Number` for `format`. Until now it left `.Null`, and only a special case in `set_baseline` knew that. That case goes away. Without the kind, a second `.Record` for one entry in the same `write_state` would lose the unknown members and the `local_path` of a logical entry.
- `source` of `keep` is always `Stored.text`, or the note text. Raw text of an outline is a part of it, so strings of an opened node lie in it as well.
- `keep` promotes strings. One that lies inside `source` (compare the addresses) stays borrowed. Every other one was decoded from an escape or from invalid UTF-8 and is cloned into `a`. An empty one becomes `""`.
- `json_destroy` wipes a document with `zero_explicit` and frees it. Each document gets its `defer` before the next one is opened.

| Data | Lives in | Until |
|---|---|---|
| State text | `Snapshot.config` | `close_snapshot` |
| `Stored.doc`: outline with `levels = 2`, so the members of the root and those of `entries` and `ownership`, with raw text | `a` | End of the command |
| Strings of `State` without an escape | Borrowed from the state text | `close_snapshot` |
| Strings of `State` with an escape, arrays of baselines, owners and actions, digests | `a` | End of the command |
| Attributes of a `Boundary` | `a`, one array for consecutive entries with equal values | End of the command |
| Document of one entry, owner, action, confirmed row or note; paths for messages | `scratch` | Before the next one, and on every error path |
| Sorted keys, field maps, maps and lists that only find duplicates, the outline of a checkpoint, texts that are only a part of the written state | `scratch` | End of the procedure that made them |
| Error text | Always its own copy in `a` | The caller |
| Text that `write_state` returns | `a` of the caller: the arena in `save_edit` | After the save |

So `State` borrows from `Stored` and `Stored` from the config text. Neither may outlive the snapshot. That already holds for every caller: `direction.odin`, `reconcile.odin`, `prune.odin`, `reset.odin` and `plan.odin` read the state of an open snapshot, and `save_entry` never changes `Snapshot.config.values`. A one-shot transfer has no state.

### Procedures

| Procedure | Change |
|---|---|
| `parse_json` | `parse_json(text: string, w: Work, levels := max(int))`: `json_outline` on `w.scratch`, error text in `w.a`. The search for a second value stays |
| `open_state` | `parse_json` with `Work{a, a}` and `levels = 2`, because `Stored.doc` stays. Its checks and the text it keeps are the same |
| `read_baselines`, `read_owners`, `read_legacy` | One scratch document per entry. Sorted keys and the field map on `scratch`. `keep` before the document is destroyed. The path for a message is a concatenation on `scratch` and not `fmt.tprintf`, which ran for every valid entry |
| Context, `read_upgrade` | One scratch document, then `keep` for each string of context, `old` and `new` |
| `read_checkpoint` | See [Reading a checkpoint](#reading-a-checkpoint) |
| `make_boundary` callers | `share_boundary(b: ^model.Boundary, provider, url, org, project: string, a)` keeps `b` if all four are equal and calls `make_boundary` otherwise. The four strings have gone through `keep` before |
| `set_baseline`, `encode_baseline` | `open_node` opens the old entry on `scratch`, also one that `set_raw` stored earlier in the same call. Rendered fields, map and keys are on `scratch`; only the finished entry text is in `a`. Unknown members and their raw spelling pass through as before |
| `write_state`, `forget` | Maps and keys on `scratch`. The texts of `entries`, `ownership`, `context`, `checkpoint` and `metadata_upgrade` too; they are freed after the root text is finished. Only that one, and each finished entry or owner text, is in `a`. The conversion from format 1 calls `read_state_with_scope_hash(s, e.ctx, a, scope_hash, scratch)` and not `read_state`, so it uses the scratch allocator it was given |
| `read_legacy` | Also on `scratch`: `scopes` and `seen_ids`. Profile and path of a scope go through `keep`, because the second loop reads them. `validate_legacy_entry` gets `Work`; the cleaned path of `normalize_scope` and the expected name are on `scratch` and freed there |
| `check_scopes_with_hash` | New last parameter `scratch: mem.Allocator`; `check_scopes` passes `runtime.heap_allocator()`. `sorted`, `seen` and the cleaned paths are on `scratch`. A cleaned path is freed at once if its hash is there already, else with the map at the end. The call of `hasher` stands in its own block with `context.temp_allocator = scratch`, because `scope_hash` cleans a path there and frees it. Message texts stay outside this block and in `a` |
| `duplicate_record_ids`, `observe`, `survey` | On `scratch`: `seen`, `duplicates`, `names`, `ids`, `malformed` and the joined lists. In `a`: the result array, identities, pins and error texts |
| `parse_note` | Same signature and result: scratch document, then `keep` against the note text |
| `identity_for_record` | `open_note`, compare, clone the identity into `a`, `close_note`. `Open_Note :: struct { note: Note, doc: gostd.Json_Document, clean: string, scratch: mem.Allocator }`; `clean` is the normalized path of a format 1 note |
| `normalize_note` | Returns the cleaned path as second result, which the caller frees |
| `check_name` | Uses `Work{a, a}`, so its test for lack of memory keeps its meaning |

Tests need a scratch allocator of their own. `read_state_with_scope_hash` gets a last parameter `scratch: mem.Allocator`; `read_state` passes `runtime.heap_allocator()`. `observe_with`, `survey_with`, `write_state_with` and `forget_with` are the same for `observe`, `survey`, `write_state` and `forget`. Production uses only the forms in the `Format` table.

`scratch` must release single blocks. An arena is not allowed there. A helper that needs both kinds gets `Work`: `raw_object`, for example, puts its map on `scratch` and its error text in `a`.

One small temporary stays in `a`: `model.check_local` cleans a path there to compare it, one copy per entry with a local path. It belongs to `src/sync/model`, which does not change.

### Reading a checkpoint

```odin
read_checkpoint  :: proc(v: gostd.Json_Value, source: string, w: Work) -> (model.Checkpoint, fault.Error)
decode_confirmed :: proc(v: gostd.Json_Value, a: mem.Allocator) -> (Wire_Confirmed, fault.Error)
```

`Stored.doc` has the checkpoint object on level 2. It keeps the direct members, but `actions` and `confirmed` on level 3 have no children there. `actions` and `confirmed` can hold 10,000 items each. Go decodes the whole checkpoint, with types and unknown members, before it looks at any meaning (`main:internal/kinko/sync_checkpoint.go:83-96`). Two passes keep that order without an array of decoded items:

1. `open_node(&outline, v, w.scratch, levels = 2)`. This gives the members of the checkpoint and one node with raw text for each item of **both** arrays. It lives until the procedure returns.
2. Decode the members of the checkpoint. Check that `actions` is an array or `null`, then `confirmed`.
3. **Pass 1, types.** For each item of `actions`, then for each item of `confirmed`: open it on `scratch`, run `decode_action` or `decode_confirmed`, destroy the document. Nothing is kept.
4. Check the header: format, operation, digests, phase. Then `keep` for `provider_identity`.
5. **Pass 2, `actions`.** Open and decode the item again, `keep` its strings, `materialize_action` with `share_boundary` for the pin, then look for a duplicate. The map of IDs is on `scratch`.
6. Compare the two lengths.
7. **Pass 2, `confirmed`.** Open and decode the item again. Check that the ID is known and is that of the action with the same index. Then `keep` for `record_id` and `revision`.
8. Check phase against length.

Texts and their order are those of today's code. `decode_action` and `decode_confirmed` cannot fail in pass 2, because pass 1 accepted the same text; a failure there asserts. With 10,000 items in each array the highest use of `scratch` was 2.7 MB: 72 bytes per node, the stack that collects them, and the map of IDs.

### What else the peak needs

The decoder alone is not enough for `sync status --online`. Peak memory with 10,000 entries, in MB (10^6 bytes), all prototypes with equal output, call count and config size:

| Build | Status | Pull | Push |
|---|---:|---:|---:|
| Go | 199 to 234 | 480 (I171) | 507 (earlier run) |
| Odin at `ae1971b` | 338 to 340 | 539 to 540 | 554 |
| With the decoder above and the derivation on the heap | 245 to 248 | 337 to 409 | 345 to 364 |
| Also with the sized read and the borrowed envelope of sync-iroh | 212 to 215 | 403 to 404 | 421 to 422 |
| Also with the derivation memory **returned to the system** | 145 to 147 | 336 | 354 |

Pull and push of the third row come from an earlier batch, in which the current build also showed less, 442 to 534. Probably macOS had compressed pages. Compare the last two rows with each other.

These runs are from before the review of this section. The outline of `actions` and `confirmed`, the maps on `scratch` and the skipped stacks were then checked with the [programs](#what-was-confirmed) for the decoder alone, not with whole commands. The acceptance run of X23 measures the final form.

**The 64 MiB of the key derivation must go back to the system, not only to the heap.** macOS keeps a large freed heap block resident and does not use it for smaller ones: after `free` of 64 MB the process still had 65 MB, and 21 MB more after the next allocation of 21 MB. A `virtual.Arena` that is destroyed gives the pages back at once. So `verify_password` must pass a growing `virtual.Arena` of its own to `verify_password_in` and destroy it before it returns. `argon2id.derive` and `unwrap_dek` have wiped their blocks by then. [Sync-iroh](design-odin-sync-iroh.md#password-check) does this. Without it status stays at Go's level and X23 cannot close.

## Locked snapshot

```odin
Snapshot :: struct {
	meta: vault.Meta, data: vault.Vault_Data, config: vault.Config, dek: vault.Dek,
	lock: storage.Lock, stored: model.Stored, state_key: string,
}
Texts :: struct { data, config: string }
open_snapshot  :: proc(h: ^Host, t: Texts, s: ^Snapshot) -> fault.Error
open_state     :: proc(s: ^Snapshot, d: ^provider.Descriptor, key: string) -> fault.Error
save_entry     :: proc(h: ^Host, s: ^Snapshot, key, text: string, a: mem.Allocator) -> fault.Error
close_snapshot :: proc(s: ^Snapshot) // releases the lock last
```

Steps and errors, in this order:

| Step | Error |
|---|---|
| Prompt `Re-enter password: ` on stderr, `session.verify_password` | 10 `password verification failed`; 14 `vault password metadata is invalid`; else 13 `Could not read or verify the vault password.` |
| `acquire_mutation_lock` | 12 `Vault mutation is already in progress.` for every failure |
| Load the metadata again | `Vault metadata could not be loaded for sync.` |
| Load the vault | `Vault data could not be loaded for sync maintenance.` |
| Load the config | `Encrypted config could not be loaded for sync maintenance.` |
| Choose the provider, if `--provider` was not given | Texts of the [bws design](design-odin-bws.md#provider-choice) |
| `open_state`: decode the text under `state_key` | 14 `Encrypted BWS sync state is invalid.` |

- A wrong password and invalid metadata keep code and text of `verify_password`. Go's own text `Vault password verification failed.` in `syncPasswordError` can never be printed, because the error already has code 10.
- The three load errors have code 13 if `fault.is_path_error` holds, else 14. The storage error becomes `cause`.
- An empty state text counts as absent. White space alone is an error, as in Go.
- If `Descriptor.state_key` is empty, the key comes from the opened provider and `open_state` runs after `open`.
- If both keys are empty, the provider keeps [no state](#providers-without-state-or-reread). `open_state` then reads nothing, `state_key` stays empty and `stored` has format 0.
- `bootstrap` uses its own two texts and reads no state.
- `BWS` in a text is always `Descriptor.label`.

**Saving one config key.** `save_entry` is the only writer of the config in this area: run state, reset, reconcile, upgrade, prune and provenance use it.

1. Reserve a new map in the command arena and fill it with the pairs of `s.config`. Keys and values are borrowed, not copied. Set `key` to `text`.
2. Call `save_config` with a `vault.Config` around this map. Never destroy this value: it owns nothing.
3. `Not_Replaced` and `Replaced_Unsynced` are both errors.

`s.config` is never changed, neither after a failure nor after a success. So a failed save leaves the memory as it was (T57:162), and no roll back is needed that could fail itself. Nothing reads the key again in the same command: each version of the state is made from `Stored`. An empty `key` is a programming error (assertion).

**Provider choice.** With `--provider`, `provider.choose` and `check_foreign_args` run before the password prompt. Without it they run at the place shown above, and `choose` prints the notice if the source is `Only_Configured`, as the last thing it does. `reset` and offline `status` never choose: they use the named provider, or the first row of the table that supports the leaf.

**Early check for push and pull.** Before the prompt, both load the metadata once and check the machine ID: 11 `Vault machine id is missing or invalid; run 'kinko migration --yes'.` The check is repeated under the lock. Go's public path finds this only after the password and a network call, and then says `Could not build the completion sync plan.` T68:251 and T68:109 ask for the early check.

**Doctor.** `doctor_host.open` is `open_snapshot` with the texts above plus `open_state`. `path_map_count` is the length of `sync.resolve_path_maps(config, nil)`.

## Push and pull

`sync_direction` runs these steps. The first error ends it.

| No. | Step | Error |
|---|---|---|
| 1 | Provider choice, early check, snapshot | See above |
| 2 | `Descriptor.open(.Transfer)` | Text of the provider |
| 3 | `resolve_path_maps`, `path_map_digest` | Own text, 1 |
| 4 | Build `Context`: boundary of the provider, machine ID, maps, digest | |
| 5 | `collect_local` | Own text, 11 |
| 6 | `list`, without retry as in Go | 16 `Could not list BWS secrets. <err>` |
| 7 | `read_state` if something is stored; print its notice; `build_plan` | 11 `Could not build the completion sync plan.` |
| 8 | Drop [settled rules](#settled-rules), `resolve_conflicts` | 11 `Invalid sync conflict resolution.` |
| 9 | `limit_deletions` | 11 `Invalid sync deletion policy.` |
| 10 | `--dry-run` or conflicts left: print the preview | 13 `Could not write completion sync preview.` |
| 11 | Conflicts left | 15 `Synchronization has unresolved conflicts.` |
| 12 | [Execute](#durable-execution) | Table below |
| 13 | Print the summary | Text of the write error, 1 |

| Execution failed at | Summary printed first | Error |
|---|---|---|
| Any check, read, remote change, checkpoint or progress event | yes | 16 `BWS completion sync did not complete. <err>` |
| Saving the vault | [only in two cases](#what-a-failed-run-reports) | 13 `Could not save the synchronized vault.` |
| The final state | yes | 13 `Could not save encrypted completion sync state.` |

`Replaced_Unsynced` counts as a failure. The new file may be there; a rerun finds equal values and adopts them. The handler prints the summary if `Outcome.show` is true.

### State of another machine or project

Format 1 state names a machine and a project. If one of them differs from the current one, the state says nothing about this vault, and all its entries must be ignored. Go's second engine takes them as baselines: `pull` from an empty new project then deletes the local secrets (**confirmed**). The first engine and T55:485, 518, 641 do it right.

`read_state` therefore returns no baselines and a notice. The handler prints it to stderr:

```
WARNING: encrypted BWS sync state belongs to another machine id; treating this vault as never synced.
WARNING: BWS project changed from OLD to NEW; treating this project as never synced.
```

Format 2 state of another project stays an error in step 7, because its ownership crosses the pinned boundary.

### Settled rules

A user repeats the same command after an interruption, with the same `--resolve` arguments. Some of these conflicts are solved by now, and `resolve_conflicts` would refuse their rules because they match no current conflict. So `sync_direction` drops the settled rules first.

```odin
drop_settled :: proc(rules: []sync.Rule, p: ^model.Plan, stored: Maybe(model.Checkpoint), a: mem.Allocator) -> ([]sync.Rule, fault.Error) // direction.odin; fails only without memory
```

`p` is the new plan before `resolve_conflicts`. A rule for an entry with a conflict in `p` always stays. Any other rule is dropped if one of these holds:

| No. | Condition | Example |
|---|---|---|
| 1 | The rule is `local` or `remote`, and the new action is `adopt` or `unchanged`. Both sides agree already | The vault was saved, but no state yet |
| 2 | The rule is not `skip`, and the new action has neither side (`local` and `remote` are false) | `delete-local` was done, but the state still has the baseline |
| 3 | An unfinished checkpoint is stored, and `p` has no action for the entry | `remote` deleted the vault entry, and the state dropped the baseline |
| 4 | An unfinished checkpoint is stored, and its action for the entry is what this rule makes: `kernel.resolve(rule.by, s.local, s.remote, s.remote_delete_allowed)` has no refusal and its `resolution` equals `s.resolution`, where `s` is the stored action | `delete-remote` was done, and the vault still has the entry |

"Unfinished" means a phase other than `complete`, with the operation, provider identity and selector digest of the new plan.

- Do not compare `s.resolution` with `rule.by`. `kernel.resolve` stores `delete-local` for a `remote` rule if the record is gone, and `delete-remote` for a `local` rule if the vault entry is gone.
- Rows 1 and 2 must not ask for a checkpoint. `Save_Vault` comes before the first `Save_State`, and a `pull` writes no state before `Finish`. A crash in between leaves a changed vault and no trace of the run.
- Rows 1 and 2 also hold after a run that finished. Then `--resolve ID=remote` for an entry that is equal on both sides does nothing, where Go ends with 11. The two cases cannot be told apart. Nothing is overwritten, because a rule acts only on a conflict.
- With row 3 a misspelled ID is ignored while a run is unfinished. The conflict that it was meant for is still there and ends the command with 15.
- All other rules are passed on and refused as in Go.

**Limit.** `delete-local` and `delete-remote` for an entry that exists on both sides leave the other side alone. After a crash the new plan may see this as a new conflict, as an ignored entry, or as an entry to create again. The repeated command then either goes on or stops before any change, with 11 (`Invalid sync conflict resolution.`) or, if the checkpoint no longer fits, with 16. The user then decides again without this rule, and in the second case first runs `sync reset --checkpoint`. No other rule has this problem, see [What was confirmed](#what-was-confirmed).

## Durable execution

### Promises

1. Nothing is sent before the state on disk names the plan as executing.
2. A record is changed only while it looks exactly as the plan saw it.
3. After a crash at any point, at most one applied change is unknown to the state. The next run finds it by reading.
4. The vault is saved before any state that relies on it.
5. The same command continues an interrupted run without `reset`, unless something else changed in between. Then it stops and says so. The one exception is the [limit](#settled-rules) of `delete-local` and `delete-remote` rules.

The [Quint model](#quint-model) checks these for every crash point, and [Lean](#lean-theorems) proves the decisions.

### Interface

```odin
Work :: struct {
	host: ^Host, provider: ^provider.Provider, format: ^model.Format,
	ctx:  ^model.Context, plan: ^model.Plan, snapshot: ^Snapshot,
	state: ^model.State,
	records: []model.Record, // the planning batch, only without Reread; the handler owns it
	retry: durable.Policy, resume: durable.Resume, progress: Progress,
}
Failed  :: enum u8 { None, Run, Vault, State }
Outcome :: struct { result: Result, show: bool, failed: Failed, err: fault.Error } // show: print the summary
execute :: proc(w: ^Work, a: mem.Allocator) -> Outcome
```

`execute` saves the vault and the state itself. Go leaves the last save to the caller, which is why its summary is missing when that save fails.

### Order

1. `check_plan`, prefix `validate executable sync plan: `. Then `sync executor refuses a plan containing unresolved conflicts`.
2. Capabilities, one call of `provider.require` each, in the order `Delete`, `Read`, `Write` (Go sorts them by text). This is before any read.
3. Event `preflight started`.
4. [Start](#start) with `choose_start`.
5. [Preflight](#preflight).
6. The loop below.
7. Event `complete confirmed`.

### The loop

Each round fills `durable.Run`, asks `next_do` and does exactly one step:

| Step | What happens |
|---|---|
| `Save_State` | [Write the state](#writing-the-state) with phase `executing` |
| `Save_Vault` | Apply all staged local effects to `Vault_Data`, `save_vault` |
| `Take` | Confirm an action without remote change, record its baseline in memory |
| `Send` | [One remote change](#one-remote-change) |
| `Finish` | Write the state with phase `complete` |

`next_do` gives this order:

- **Only local effects** (a normal `pull`): take all, save the vault, finish. One vault write and one config write.
- **Remote changes** (a normal `push`): save the state, then send and save the state in turn, finish.
- **Both** (a conflict was resolved against the direction): save the vault with all local effects first, then as a push.

Go also writes the state after every action that changes nothing. Odin does not, so a push with one new entry among 10,000 writes the config three times. Go writes it 10,003 times (counted in the source).

### Start

```odin
choose_start(stored, mode, same, continues) -> Start // package durable
```

- `same`: operation, provider identity, selector digest, plan digest and the JSON of all actions are equal (`validateSyncCheckpoint`).
- `continues`: operation, provider identity and selector digest are equal, and the ID of every action of the new plan that is a change occurs among the unconfirmed actions of the stored plan. An action ID is a hash over the entry, the kind, the pin and the intended content, so an equal ID means the very same change.

| Stored | Condition | Result |
|---|---|---|
| none | `require` | `sync resume was required but no checkpoint exists` |
| none | else | Fresh |
| complete | not `same`, `require` | `sync resume was required but the existing checkpoint belongs to a completed run that does not match the current pinned plan` |
| complete | not `same` | Fresh |
| any | `never` | `an existing sync checkpoint must be reset before --resume=never` |
| any | `same` | Go on after the confirmed prefix |
| unfinished | `continues` | Take the new plan, with nothing confirmed. **New** |
| unfinished | else | `validate sync resume checkpoint: sync checkpoint does not match the current pinned plan` |

**Why `continues` is needed.** Each confirmed change is stored with its baseline. The next run therefore builds a smaller plan with another digest, and Go's rule of equal digests can never match after progress. The new plan is safe to run because it is made from fresh reads and contains no change that the first run did not have.

This also continues runs that Go left behind: a record that Go created is found equal and adopted.

**The confirmed prefix.** On a `same` run the first `len(checkpoint.confirmed)` actions are *confirmed*, all others *unconfirmed*. On every other run all actions are unconfirmed. A `complete` checkpoint has no unconfirmed action.

- Mostly the prefix holds only adopted, unchanged and ignored entries. The usual case is a `push` that is repeated when nothing is left to do: its plan is the `same` as the one of the `complete` checkpoint.
- It can also hold a remote change, in an unfinished or in a `complete` checkpoint, written by Go or by Odin. Then the list of this command does not show the change, although it was confirmed. Either the list is behind, and the preflight finds the record by its ID. Or somebody undid the change, for example deleted a record that a `local` rule had created. Then the preflight stops the run, as in Go, and `sync reset --checkpoint` clears the way.

The [preflight](#preflight) checks the confirmed changes. Only after all of it has succeeded, walk through the prefix in plan order. For each action:

1. Add its change to `changes`, as [Writing the state](#writing-the-state) describes, with the confirmed ID and revision and the record that the preflight kept. The state that is written later is made from the original text, so a baseline that is left out here would be missing for good.
2. Emit `resume confirmed`.

Then destroy the batches of the confirmed remote changes and start the loop at the first unconfirmed action. If there is none, the loop only saves a staged vault and finishes.

### Preflight

Everything that can be checked is checked before the first change:

Without `Reread`, records come from the planning batch instead, see [No `Reread`](#providers-without-state-or-reread).

| Step | For these actions | Check |
|---|---|---|
| 1 | Confirmed remote changes | [Table below](#confirmed-remote-changes). Keep the batch until the prefix is walked |
| 2 | Only if there is an unconfirmed remote change | One `list`, prefix `preflight create list: `. Index the raw records by name and by ID |
| 3 | Unconfirmed remote changes | Compute [`look`](#what-a-read-shows) from this list. Accept only the untouched state: `Absent` for a create, `Pinned` for an update or delete |
| 4 | All creates and updates of the other side, confirmed ones too | The vault holds a value with the intended hash. Else `local value changed after planning`, on a `same` run `local value changed since the checkpoint was created`. With `format.has_metadata` also call `format.intended`: name and metadata hash must match, else `intended remote metadata changed after planning` |
| 5 | All `Write_Local`, confirmed ones too | `reread` the record, prefix `preflight secret "ID": `, then `check_pin`, and keep the batch. Resolve the place with `local_scope_of`. The staged effect is place, key and borrowed value |
| 6 | All `Delete_Local`, confirmed ones too | Resolve the place in the same way. The staged effect is place and key. Nothing is read, because often no record exists |

- **Never apply step 3 to a confirmed change.** Its record has the intended content, or is gone after a delete, so step 3 would refuse what is right.
- Step 3 has one exception. For the *first unconfirmed* remote change of a `same` run the intended result is accepted too, because this change may have been sent before.
- Do not run `format.observe` on the list of step 2. It stops at any broken or duplicate record of the project, also at one that this plan does not touch, and it leaves out a record that lost our name prefix. A changed record would then look like a deleted one.
- Confirmed local effects are staged again. This changes nothing if they are still there.
- Confirmed actions without an effect are not read: a `same` plan has their pins from the list that this command just made.

#### Confirmed remote changes

As `validateConfirmedResumeAction`. Read with `read_one` and the ID of the `Confirmed` entry, not with the pin: a create has none.

| Change | Finding | Result |
|---|---|---|
| Create, update | The read failed, also with `Not_Found` | `reload confirmed mutated secret: <err>` |
| | `is_intended` does not hold | `remote mutation result does not match the pinned intended content` |
| | Update, and the ID is not the pinned one | `remote update result changed immutable identity` |
| | The revision is not the confirmed one | `confirmed secret revision changed during resume` |
| | Else | Good. The record supplies the attributes of the baseline |
| Delete | `Not_Found` | Good |
| | A record | `confirmed deleted secret is present during resume` |
| | Any other fault | `reload confirmed deleted secret: <err>`. With `bws` always, because its adapter never returns `Not_Found` |

#### Failures of step 3

| Failure | Text |
|---|---|
| The plan has a create and a listed record is outside the boundary | `preflight create list crossed the pinned project boundary` |
| A record with the name exists | `preflight create name is no longer absent` |
| The record is gone | `preflight secret "ID": secret is absent` |
| The record changed | Text of `check_pin` |

For the exception of step 3 the texts are those for an unclear result under [One remote change](#one-remote-change), with the prefix `reconcile unconfirmed resume action: `.

The vault data in memory stays untouched until `Save_Vault`. A failure before that leaves nothing half done, on disk or in memory (T57:94, T58:87).

Look up local values with `local_scope_of(identity, maps)`, never with the identity path itself. Go does the latter, so every push with a path map fails (**confirmed**).

### One remote change

```odin
next_move(change, look, sent) -> Move // package durable
```

`sent` counts the calls for the current action whose outcome is not known:

| When | `sent` |
|---|---|
| Fresh or continued run, first action | 0 |
| `same` run, up to and including the first unconfirmed remote change | 1. It may have been sent before the crash. So it is sent at most once more |
| After an unclear answer | plus 1 |
| After a remote change was confirmed | 0, on every kind of run |

Only one change can have been sent before the crash, because the state is saved after each confirmed change and before the next call. Go saves in the same order. Every later change therefore gets both calls. `Take` leaves `sent` alone.

One `Send` step does this:

1. Read the current state of the record, with [retries](#retry-of-reads), and compute `look`.
2. Ask `next_move`.
3. `Confirm`: the change is already there. Take ID and revision from the record just read. A delete has no such record: the confirmed ID is `action.pin.id` and the revision is empty, the same as after a delete that was answered.
4. `Stop`: end the run with the text below.
5. `Send`: call `create`, `update` or `remove` once. Never retry this call by itself. `remove` gets `action.pin.id`, the others get this `provider.Mutation`:

| Field | Value |
|---|---|
| `identity` | `action.identity`, for every provider |
| `id` | `action.pin.id` for an update, empty for a create |
| `name`, `metadata` | From `format.intended`. Without `has_metadata` that procedure is nil, and both stay empty |
| `value` | From `Vault_Data` at the place of `local_scope_of`, checked again against the intended hash |

All fields are borrowed for the call. Without metadata the identity is the only thing that tells the provider which entry it creates. It needs it for the record in its answer too, because `is_intended` runs `format.observe` on that record. An update needs it if the provider has no record IDs. `bws` ignores the field: its name and note already say the same.

What `look` depends on:

| Change | Read | `look` |
|---|---|---|
| Create | `list` | `look_create` on the raw records |
| Update, delete | `reread` by pinned ID | `look_pinned`; without a record for class `Not_Found` |
| any | The read failed | `Unknown` |

After the call:

| Answer | Result |
|---|---|
| Success, and the record is the intended one | Confirmed, the baseline is recorded, `unsaved` is set |
| Success with another record | Stop: `remote mutation result does not match the pinned intended content`, for an update with another ID `remote update result changed immutable identity` |
| Fault with `outcome_unknown` | `sent += 1`, next round of the loop |
| Any other fault | Stop with its text |

"The intended one" means that `is_intended` holds, and for an update that the ID is the pinned one.

#### What a read shows

```odin
is_intended :: proc(w: ^Work, action: ^model.Action, r: ^model.Record) -> bool
look_create :: proc(w: ^Work, action: ^model.Action, records: []model.Record) -> (look: durable.Look, found: ^model.Record, exact: int)
look_pinned :: proc(w: ^Work, action: ^model.Action, r: ^model.Record) -> durable.Look // r is nil if the record is gone
```

`is_intended` works on one raw record. All of these must hold:

- `format.in_boundary` holds.
- ID and revision are not empty, if the provider has `Reread`.
- With `has_metadata`: name, SHA-256 of the metadata and SHA-256 of the value are the intended ones.
- Without: `format.observe` on the slice of this one record gives exactly one entry with the ID `action.entry_id`, and the value has the intended hash.

`look_create` first collects the candidates, which are records in the boundary. With `has_metadata` they have the intended name, however broken their metadata is. Without it `observe` on the single record gives this entry ID; a record that it refuses is no candidate. Never compare names without metadata: `intended_name` is empty then and would match every record.

| Candidates | `look` |
|---|---|
| None | `Absent` |
| One, and it is the intended one | `Intended` |
| Anything else | `Other`; `exact` counts the intended ones |

A record outside the boundary is no candidate. But as long as `sent` is 0, the caller first checks the whole list, and one such record makes the result `Other`, as in Go. After an unclear call it is only skipped.

An exact record next to a foreign one of the same name is `Other` too. Go adopts it, and then the next plan fails because of the duplicate name.

`look_pinned`: nil is `Absent`. `check_pin` holds: `Pinned`. An update that finds the pinned ID with the intended content: `Intended`. Else `Other`. If the list of the preflight has the pinned ID twice, that is `Other` as well.

#### Texts

| `Stop` | Text |
|---|---|
| Not sent, create | `create target is no longer absent`; a listed record outside the boundary: `create recheck crossed the pinned project boundary`; read failed: `recheck create target: <err>` |
| Not sent, update or delete | Text of `check_pin`; read failed or absent: `recheck remote mutation target: <err>` |
| Unclear, still untouched after two calls | `mutation outcome remained ambiguous after one conditional retry` |
| Unclear create, `exact` above 1 | `ambiguous create reconciliation found multiple exact matches` |
| Unclear create, any other candidate | `ambiguous create reconciliation found changed remote content` (**new**: Go sends again, which makes a duplicate) |
| Unclear update, delete | `ambiguous update reconciliation found changed remote content`, `ambiguous delete ...` |
| Unclear, read failed | `list secrets while reconciling create: <err>`, `get secret while reconciling update: <err>`, `... delete: <err>` |

After an unclear result the text is the error of the call, LF, and the text of the table. All texts of a stopped action get the prefix `execute sync action ACTION_ID: `. If the result is unclear only because a `same` run began with `sent = 1`, there is no call error and no LF.

**BWS.** Its adapter never returns `Not_Found`. An unclear delete therefore stops, and the next run sees in its list that the record is gone.

### Providers without state or `Reread`

| Provider | Before the first remote change | After each one | At the end |
|---|---|---|---|
| State key and `Reread`, for example `bws` | Checkpoint | Baselines and checkpoint | Baselines and checkpoint |
| State key, no `Reread` | nothing | Baselines | Baselines |
| No state key | nothing | nothing | nothing |

In the last two rows the loop starts with `opened = true`, and a checkpoint is never written. `--resume=require` fails because there is none. A stored one is treated as none.

A [one-shot](#one-shot-transfers-x21) `pull` takes the last row too, with only `Read`. A one-shot `push` never reaches `execute`, and such a provider has no `create`.

**No state key.** `Descriptor.state_key` and `Provider.state_key` are both empty.

- Nothing under any key of the config is read or written for the run: no `read_state`, `write_state` (both may be nil), `put_config` or `save_config`. The config file keeps its bytes.
- `Save_State` only clears `unsaved` and emits `confirmed`. `Finish` only ends the loop. `complete confirmed` follows as usual, and `Outcome.failed` is never `State`.
- `Save_Vault` does not change. A pull is one write of the vault, and nothing after it has to reach the disk.
- Without baselines the planner finds no deletions, and different values on both sides are always a conflict. This is what such a provider wants.
- The commands `status`, `reset`, `reconcile` and `prune` need a state. A provider without one must not list them in `Descriptor.leaves`; a test on the provider table checks this.

**No `Reread`.** The other side may be out of reach after the list.

- The preflight uses the planning batch, `Work.records`, in place of `list` and `reread`. Staged values are borrowed from it.
- **Finding a record.** Such a provider may leave `Record.id` and `Record.name` empty, for example a peer. So never search this batch by `pin.id` or by name. Call `format.observe(w.ctx, w.records, a)` once at the start of the preflight and make a `map[model.Digest]^model.Record` from `Observed.id` to `Observed.record`. The record of an action is the one under `action.entry_id`. This is the lookup that `build_plan` used, and `observe` refuses two records of one entry, so it gives exactly the pinned record. `observe` accepted the same batch before; an error now is returned with the prefix `preflight records: `.
- `Write_Local`: take this record, `check_pin`, and stage its `value`. No record under the entry ID: `preflight record for action ACTION_ID is absent`.
- `Send`: for the first call `look` is `Absent` if the map has no record for the entry, `Pinned` if it has one and `check_pin` holds, else `Other`. After a call it is `Unknown`. So an unclear result stops: `the result is unknown and this provider cannot be read again`.

### Writing the state

```odin
write_run_state :: proc(w: ^Work, changes: []model.Change, phase: model.Phase, confirmed: []model.Confirmed) -> fault.Error
```

Without a state key it returns at once.

1. Build a `model.Checkpoint` from the plan, the phase and the confirmed prefix. Without `Reread` there is none.
2. Call `format.write_state` with the `Stored` of the snapshot, the context, **all** changes confirmed so far and the checkpoint. Always start from the original text. So one writer makes every version, and entries that no action names keep their bytes.
3. Pass the stored `metadata_upgrade` along, because `write_state` drops it otherwise.
4. [`save_entry`](#locked-snapshot) with the state key.

Prefixes: `persist checkpoint before remote mutation: ` for the first save, `persist checkpoint after confirmed action: ` for the others, `persist completed checkpoint: ` as the hidden cause of the final one.

A change follows `kernel.baseline_after`. Only `Record` needs a baseline. Its fields depend on `kernel.effect`:

| Field | Effect `Write_Remote` | `Write_Local`, and `None` for adopt and unchanged |
|---|---|---|
| `record_id`, `revision` | Of the answer, or of the record that was found after an unclear call | `pin.id`, `pin.revision` |
| `name` | `action.intended_name` | `pin.name` |
| `value_sha256` | `action.intended_value_sha256` | `pin.value_sha256` |
| Attributes of the boundary, each the first nonempty of | pin, record, context (T58:41, T58:66) | pin, context |
| `local_path` | From the maps, see sync-plan | the same |

- The right column needs no record. The action is always pinned, because one of these kinds with `Record` has a record on the other side. For `Write_Local`, `check_pin` has just shown that the staged record equals the pin. For adopt and unchanged no record is in memory any more: the planning batch is gone, and [nothing is read again](#decisions-and-deviations).
- Never take `intended_name` in the right column. `build_plan` leaves it empty in a `pull`, and Go refuses a state with an empty name (`name is required`). In a `push` with a `remote` rule it is filled, but it describes the local side that lost.
- Without `has_metadata` the names are empty on both sides. The format of such a provider must accept that.

The `Confirmed` entry of an action:

| Action | `record_id`, `revision` |
|---|---|
| `Write_Remote` | As in the table above |
| `Delete_Remote` | `pin.id`, empty |
| All others | `pin.id`, `pin.revision` if the action is pinned, else both empty |

Ownership is written if ID and revision are not empty.

## Retry of reads

```odin
Retry_Budget :: struct { waited_all: u64 } // one per command
read_list :: proc(r: ^Reader, a: mem.Allocator) -> (provider.Batch, provider.Fault)
read_one  :: proc(r: ^Reader, id: string, a: mem.Allocator) -> (provider.Batch, provider.Fault)
Reader    :: struct { provider: ^provider.Provider, sys: ^storage.System, policy: durable.Policy, budget: Retry_Budget }
```

| Limit | Default | Maximum |
|---|---|---|
| Retries of one read | 5 | 10 |
| First delay cap | 500 ms | |
| Largest delay | 30 s | 60 s |
| Total wait of one read | 2 min | 5 min |
| Total wait of the command | | 5 min |

- Retry only if `provider.retryable(fault)`. Changes are never retried here.
- `durable.next_retry` decides. The clock starts with `cap = initial`; the cap doubles up to the largest delay, which equals Go's loop.
- **Jitter:** 8 random bytes, little-endian, modulo `cap + 1`. A failing random source ends the read: `calculate sync retry delay: <err>`.
- A retry-after value raises the delay, and the largest delay caps it. Clamp `retry_after_s` to 0..60 while it is still an `i64`, then convert to `u64` and multiply by 1,000,000,000. A negative value counts as none.
- Wait with `sys.pause`. Go cannot be interrupted there either.
- `Exhausted` gives `sync retry delay budget exhausted after DURATION: <err>`. DURATION is the wait of the whole command in Go's format (`gostd.format_duration`), for example `1m52s`.
- `Give_Up` returns the fault unchanged.

Retried are all reads of the executor and, with the default policy, those of `bootstrap`. The first list of `push` and `pull` and all reads of `status`, `reconcile` and `prune` are not, as in Go.

## Results and progress

### Summary (F34)

```odin
Result :: struct {
	created, updated, deleted, unchanged, adopted: int,
	conflicts: []string,        // entry IDs
	actions:   [dynamic]sync.Item,
	partial:   bool,
}
put_summary   :: proc(out: ^gostd.Json_Out, r: ^Result)
print_summary :: proc(out: ^app.Output, r: ^Result, json: bool, a: mem.Allocator) -> fault.Error
```

- JSON fields in order: `created`, `updated`, `deleted`, `unchanged`, `adopted`, `conflicts`, `actions`, `partial`. No HTML escaping, LF at the end, empty lists are `[]`.
- An item has `action`, `profile`o, `scope`, `path`o, `key`, `reason`o ("o": left out when empty). `path` has no `local:` or `logical:` prefix.
- Text, with `%q` for profile and path, and `: REASON` only if there is a reason:

```
create shared / KEY
update profile="p" path="/x" / KEY: conflict resolved by local
created=1 updated=1 deleted=0 adopted=0 unchanged=0 conflicts=0 partial=false
```

- Items appear in plan order. The kind decides the counter, not the side. `ignore` and `conflict` have an item but no counter.
- A preview and a finished run list all actions.
- Build the whole text and write it with one `app.write`.

#### What a failed run reports

`Take` confirms local effects before the vault is saved. Counting them right there would report secrets as created that exist nowhere. So the result is not collected during the run. `execute` makes it once at the end:

```odin
result_after :: proc(w: ^Work, confirmed: int, vault_replaced: bool, a: mem.Allocator) -> Result
```

It goes through the plan. Action number `i` is listed and counted if this holds:

| Effect | Condition |
|---|---|
| `Write_Local`, `Delete_Local` | `vault_replaced`: `save_vault` returned `Replaced` or `Replaced_Unsynced` in this run. Then all of them are listed, also those that were not taken yet |
| Any other | `i < confirmed`. The confirmed prefix of a `same` run counts |

**`partial`** is true if the run failed and one of these holds: an action is listed; the last call had an unclear result or an unusable answer; a delete was called and failed. The last two rules come from the first engine and its tests (T56:82, 328, 400). Go's second engine knows only the first one.

**`Outcome.show`** is true, except if `save_vault` returned `Not_Replaced`. Then it is true only if the confirmed prefix of a `same` run holds a remote change. Nothing else can have been changed at that point: `send_is_prepared` puts `Save_Vault` before the first `Send`. A normal `pull` therefore prints nothing on stdout and ends with 13, as in Go. Do not test the length of `result.actions`: adopted and unchanged entries are listed although nothing was saved.

### Progress

```odin
Progress_Mode :: enum u8 { Auto, Plain, None, Jsonl } // Auto is Plain
Progress      :: struct { mode: Progress_Mode, out: ^app.Output }
emit :: proc(p: ^Progress, operation, phase: string, action, entry: model.Digest, status: string) -> fault.Error
```

| When | `phase`, `status` | IDs |
|---|---|---|
| Before the preflight | `preflight`, `started` | none |
| Each action of the confirmed prefix | `resume`, `confirmed` | both |
| Before and after each other action | `execute`, `started` or `confirmed` | both |
| Around a [one-shot](#output) transfer, before the preflight | `transfer`, `started` or `confirmed` | none |
| After the last save | `complete`, `confirmed` | none |

- Plain: `push execute action=ID entry=ID status=started`, LF. Empty IDs print nothing after `=`.
- JSONL: `operation`, `phase`, `action_id`o, `entry_id`o, `status`, with HTML escaping, LF.
- Progress goes to stderr, results to stdout. Only `push` and `pull` have progress.
- A failed write ends the run with its text, as in Go. For a remote change, `confirmed` follows the save of the state, so emit it in the `Save_State` step. For all other actions emit it in `Take`; the vault is saved later, as in Go.
- `complete` comes after the last save. Go emits it before the vault is saved.

## One-shot transfers (X21)

BWS is a store: kinko lists it, changes it record by record and remembers what it did. A device is not. It gets one batch, once, and nobody can list it afterwards. A provider with `Descriptor.exchange` is such a one-shot provider. `iroh` is the first, see [sync-iroh](design-odin-sync-iroh.md).

| | Store, for example `bws` | One-shot, for example `iroh` |
|---|---|---|
| Steps | [Push and pull](#push-and-pull), unchanged | This section |
| Mutation lock | Held for the whole command, as in Go | Free while waiting for the other device |
| `push` | Plans against the records of the store | Sends the selection. What the receiver has is unknown |
| `pull` | Lists, then plans | Receives one batch, then plans against the vault as it is then |
| Deletions | By policy | Never |
| Baselines, checkpoint, state key, resume | Yes | None. The config is read and never written |
| Repetition | Reads are retried, a run continues | Nothing is repeated. The user starts a new send |
| Leaves | All seven | `push` and `pull` |

`sync_direction` shares choice, early check and snapshot between both kinds. It branches on `Descriptor.exchange` before `open_state`. The code of store providers does not change.

### Neutral interface

New in `src/provider`. The names follow the proposal of [sync-iroh](design-odin-sync-iroh.md#needed). What differs from it is [listed below](#differences-from-the-proposal-of-sync-iroh).

```odin
package provider // exchange.odin

// Reads a config value that is sealed with the DEK. An absent key and an empty value both give empty text.
Private :: struct { data: rawptr, read: proc(data: rawptr, key: string, out: ^secret.Secret) -> fault.Error }
// Send only. Is the receiver still allowed by this config? With an error, allowed means nothing.
Approve :: struct { data: rawptr, run: proc(data: rawptr, config: Private) -> (allowed: bool, err: fault.Error) }
Vault_Check :: enum u8 { Same, Revoked, Changed, Failed }

// The engine's side of a send. All calls come from inside `send`, on its thread.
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

| Addition to | Field | Meaning |
|---|---|---|
| `Provider` | `exchange: Exchange` | All three procedures set for a one-shot provider, all nil for a store |
| `Descriptor` | `exchange: bool` | Known before `open`, so options can be refused before the password |
| `Descriptor` | `check_leaf: proc(leaf: Leaf, args: []Option, a: mem.Allocator) -> fault.Error` | May be nil. Called only for the chosen row, by run's `choose` after `check_foreign_args` and `check_args`, and [before the notice](#order-of-the-choice). Here `--to` can be required |
| `Settings` | `leaf: Leaf`, `private: Private` | `private` is valid only during `open` |

**`Private.read`.** If the key is missing or its value is `""`, `out` stays empty, there is no error, and `vault.open_value` is not called. Test the value and not the presence of the key: `kinko config set sync.iroh.v1 ""` stores an empty value, and that is the way out of an unreadable state. Every other value goes to `vault.open_value`, also white space alone, and its error is returned unchanged. `open_state` treats an empty state text in the same way.

**Rules for a row with `exchange`.** A test on the provider table checks the first four.

1. `leaves` is `{.Push, .Pull}`, both state keys are empty, `doctor` may be nil.
2. `capabilities` is `{.Read}` and `transfer_policy` is empty. `list`, `reread`, `create`, `update` and `remove` are nil.
3. `Format` has no metadata and no state procedures.
4. `configured` does no I/O.
5. `open` starts no process and uses no network. It copies all it needs from `Settings`, because the snapshot is closed before `send` and `receive`.
6. `boundary.identity` names the other device and is the same for each send, so entry IDs and `--resolve` arguments stay valid for the next ticket. `realm` and `attributes` are empty.

**Rules for the calls.**

| Call | Contract |
|---|---|
| `check` | Once, before the preview, with all items. Refuses a selection that the provider can never send, for example one that is too large. Keeps nothing |
| `invite` | At most once, before `commit`. Prints the ticket. If it fails, `send` returns the error, and nothing was sent |
| `commit` | Only after the other device is authenticated. `Same` means: released, and this send is used up. Every other answer ends the send, and `send` returns the error of `commit`, or its own text for `Revoked`. After `Same`, every further call gets `Failed`, also before `done` |
| `approve.run` | Called by `commit` with the lock held. `allowed = false` without an error means revoked. Whatever keeps it from deciding, such as an unreadable state or no memory, is an error and never `false` |
| `items` | Borrowed from the open snapshot until `done`. Only `identity` and `value` are set |
| `done` | As soon as the first content was handed over or that failed. Gives the lock back. Without effect the second time. It never changes whether the send is used up. The engine calls it too when `send` has returned |
| `send` | Fault `None` means that the other device confirmed. After `Same`, any failure has class `Bad_Response` or `Timeout`. Before it, `Rejected` or `Refused`, also if the wait timed out |
| `receive` | Returns the whole batch after it was authenticated and checked, or a fault and no batch. The engine destroys the batch |

Both transfer calls return only when no child process is left. The engine never calls them a second time.

### Kernel

`src/sync/run/one_shot` holds the decisions without any import ([draft](#one-shot-kernel), checked).

| Procedure | Decides |
|---|---|
| `answer(spent, fresh)` | Whether content may leave after the second look at the vault, and if not, the first reason |
| `settle(spent, reported)` | What the user is told. A wrong report of the provider cannot turn an unclear send into "nothing was sent" |
| `next_turn(got)` | Whether a received batch is refused, stops at conflicts, is only shown, or is applied |

### Between the two looks at the vault

```odin
package run // batch.odin
Access :: struct { dek: vault.Dek, machine, wrapped: string } // wrapped: Meta.wrapped_dek_pass_b64
keep_access :: proc(s: ^Snapshot, out: ^Access, a: mem.Allocator) -> fault.Error
drop_access :: proc(k: ^Access) // zeroes dek; works on a zero value and twice

Reopened :: enum u8 { Open, Busy, Other_Access, Failed }
reopen_snapshot :: proc(h: ^Host, k: ^Access, tries: int, s: ^Snapshot) -> (Reopened, fault.Error)
SEND_TRIES    :: 50  // about 5 seconds
RECEIVE_TRIES :: 300 // about 30 seconds
```

- `reopen_snapshot` asks for no password. It takes the mutation lock, loads the metadata, compares, and only then loads vault and config with the kept DEK.
- Only `Lock_Conflict` is tried again, after `sys.pause` of 100 ms. The number of tries is the limit, so no clock is needed.
- A password change wraps the same DEK again. So compare `wrapped`: after a change the old password must not release anything. A restored or new vault differs in `machine` or `wrapped` too.
- After any answer except `Open`, `s` is closed again.
- While waiting, the process holds the DEK and what the provider keeps, but no entry value and no lock. Nothing that borrows from the closed snapshot may be used, and that includes the plan. Of the plan keep only `Plan.digest`, which is a value.

### Push

`push_batch` in `batch_send.odin`:

| No. | Step | Error |
|---|---|---|
| 1 | [Provider choice](#order-of-the-choice) with `check_leaf` and [refused options](#options) | 11. With `--provider` before the password |
| 2 | Early check, snapshot, `open(.Transfer)` | As for a store. An error of `open` is returned unchanged |
| 3 | `context_for`, `collect_local`, `build_plan_from_state(.Push)` with no records and an empty state | As for a store. All actions are `Create` |
| 4 | `make_mutation` for each action, `exchange.check` | Error of the provider, unchanged |
| 5 | Preview | 13 `Could not write completion sync preview.` |
| 6 | `--dry-run` ends here with 0: no ticket, no process, no network | |
| 7 | `keep_access`, `close_snapshot` | |
| 8 | Event `transfer started` | 16 with the text of the write error. `send` is not called |
| 9 | `exchange.send` | Below |
| 10 | `settle`, then `done`, `drop_access`, result | Below |

`settle` comes before the engine's own `done`, so what the user is told depends only on `commit`. `drop_access` also runs if step 8 fails.

`commit` runs these steps. The first that fails decides, and a later one is then not done:

| No. | Step | Answer and error if it fails |
|---|---|---|
| 1 | Nothing was released before. This looks only at `spent`, not at lock, disk or open snapshot | `Failed`, 16 `This send was already used.` |
| 2 | `reopen_snapshot` gets the lock | `Failed`, 12 `The vault is busy. Nothing was sent.` |
| 3 | Same machine ID and wrapped key | `Failed`, 10 `The vault password or identity changed while waiting. Nothing was sent.` |
| 4 | Vault and config can be loaded | `Failed`, 13 or 14 by the rule of [the snapshot](#locked-snapshot), `The vault could not be read again. Nothing was sent.` |
| 5 | `approve.run` with a `Private` over the new config | Error: `Failed` with this error, unchanged, for example 14 for an unreadable peer list. `allowed` false: `Revoked`, no error. The provider has the text, 11 |
| 6 | Plan again as in step 3 of the push. The digest equals the kept one | `Changed`, 11 `The selected secrets changed while waiting. Nothing was sent.` |
| 7 | Build `items`, [without a second hash of the values](#time-under-the-lock-x25) | `Failed`, error unchanged |

The digest covers provider, selector, path maps, every identity and the hash of every value. An empty selection counts as changed. Changes outside the selection do not matter. All of steps 1 to 6 go into `one_shot.answer`. If a step ends with an error, as in 4, 5 and 7 or without memory, `commit` returns `Failed` with this error. The remaining fields of `Fresh` stay false then, so `answer` cannot release, and its reason is not used. Only after `Release` and step 7 `spent` becomes true, still inside `commit`, and the snapshot stays open until `done`. Every other end of `commit` closes the reopened snapshot, except step 1, which leaves the open one and its `items` alone.

**Why the lock is kept until `done`.** `peer revoke` needs the same lock. So a revoke that has returned came either before `commit`, which then sees it, or after the first content was already handed over. If `commit` gave the lock back, a revoke could return in between, and content would still leave after it.

| `settle` | The provider said | Result |
|---|---|---|
| `Delivered` | No fault | `delivered=true`, 0 |
| `Unclear` | Fault with `outcome_unknown` | The provider's error, unchanged |
| `Unclear` | Any other fault | 16 `The result of the transfer is unknown. The other device may have the secrets.` |
| `Not_Started` | Fault without `outcome_unknown` | The provider's error, unchanged |
| `Not_Started` | No fault, or `outcome_unknown` | 16 `The transfer failed. Nothing was sent.` |

`reported` is `Delivered` without a fault, `Unclear` for `outcome_unknown`, else `Not_Started`.

After an unclear result the user simply runs the command again. Equal values are adopted by the receiver, so a second delivery changes nothing.

### Time under the lock (X25)

`commit` blocks other commands. The first target was 1.2 times one load plus one plan. I171 missed it at 10 entries (10.743) and at 1,000 (1.492). Medians from batches of 16 to 20 processes each at load averages from 34 to 50. A range is the spread of these medians:

| Phase, in ms | 10 entries | 1,000 | 10,000 | Avoidable |
|---|---:|---:|---:|---|
| Take the lock | 0.8 to 0.9 | 0.8 to 1.1 | 0.9 to 1.8 | No. Create, write, `F_FULLFSYNC` |
| Compare machine and wrapped key | 0.05 | 0.06 | 0.08 | No |
| Load vault and config | 0.09 | 3.5 to 3.8 | 43 to 146 | No, the second look is required |
| `approve.run` with the fixture | 0 | 0 | 0 | No |
| Plan and digest | 0.05 | 3.6 to 4.8 | 50 to 155 | No |
| Build the items, before | 0.007 | 1.1 to 1.2 | 6 to 14 | **Yes** |
| Build the items, after | 0.002 | 0.1 to 0.2 | 1.1 to 1.2 | |

**What is removed.** `make_mutation` hashes each value again and compares it with `intended_value_sha256`. In `commit_batch` the plan has just hashed the same borrowed strings, in the same open snapshot, under the same lock, and nothing runs in between. So:

```odin
make_mutation :: proc(w: ^Work, action: ^model.Action, same: bool, a: mem.Allocator, just_planned := false) -> (provider.Mutation, fault.Error)
```

Only `send_items` sets `just_planned`. It is right for its other call too, before the preview, where the plan was also just built. `executor.odin` and `preflight.odin` keep the default: there time, network calls and saves lie between plan and change, and a continued checkpoint can come from another process. The checks for a missing value and for the metadata stay in both forms.

**What stays.** Both loads, the durable lock, the comparison of the access, `approve.run`, the new plan and the comparison of the digest, all in this order.

**The lock itself has nothing to remove.** Creating, writing and flushing a plain file of the same size in the same directory took 0.699 ms (median of 40, 95th percentile 1.051), `acquire_mutation_lock` 0.712 (0.918). Without the flush it is 0.039 ms. Without the flush a power failure could leave the lock without its metadata, so the flush stays.

**Replaced bound.** For 10 and 1,000 entries a ratio to 0.15 or 8 ms of work cannot hold a fixed cost of one hardware flush. These bounds replace it and are enforced by the [benchmark](#one-shot-commit):

| Bound | Entries | Meaning |
|---|---|---|
| Commit without lock and access check: at most 1.2 times the load plus plan inside it | 10, 1,000, 10,000 | No avoidable work. Measured 1.02, 1.03, 1.01. Stricter than the first target |
| Lock: at most 1.5 times a plain durable file | 10 | Exactly one flush. Measured 1.01; with a second flush 2.03 |
| Commit: at most 1.2 times load plus plan, plus 2 ms | 10, 1,000 | The delay for the user. 2 ms is about twice the 95th percentile of one flush |
| The first target, unchanged | 10,000 | Large inputs |

A delay of 2 ms is not noticeable. A command that starts in this time and needs the lock ends with 12 at once, as it does during any other command. The one place that waits for the lock, `reopen_snapshot`, waits in steps of 100 ms. The lock is held longer anyway while the first content is sent.

The ratio of the first target is still measured and printed for all sizes.

### Pull

`pull_batch` in `batch_receive.odin`:

| No. | Step | Error |
|---|---|---|
| 1 | Steps 1 and 2 of the push | |
| 2 | `keep_access`, `close_snapshot`, event `transfer started` | 16 with the text of the write error. `receive` is not called, no hint |
| 3 | `exchange.receive`, once | Error of the provider, unchanged. The vault was not touched |
| 4 | `defer destroy_batch`, event `transfer confirmed` | 16 with the text of the write error |
| 5 | `reopen_snapshot` | `Busy`: 12 `The vault is busy. Nothing was changed.` `Other_Access`: 10 `The vault password or identity changed while waiting. Nothing was changed.` `Failed`: as for a store |
| 6 | `context_for`, `collect_local` and `build_plan_from_state(.Pull)` with the **new** snapshot and an empty state | 11 `Could not build the completion sync plan.` |
| 7 | Drop every action without a received record, then `model.finish_plan` | None left, or `Empty_Selection` in step 6: 11 `None of the received secrets is selected. Nothing was changed.` |
| 8 | `drop_settled(rules, plan, nil)`, `resolve_conflicts` | 11 `Invalid sync conflict resolution.` |
| 9 | `local_scope_of` for each `Write_Local` | For a `logical:` path 11 `The sender uses path anchors. Add --map-path ANCHOR=ROOT.`, else 11 with its own text |
| 10 | `one_shot.next_turn` | `Refuse`: 16 `The received secrets cannot be applied. Nothing was changed.` |
| 11 | `Conflict` or `Preview`: print the preview | Conflicts: 15 `Synchronization has unresolved conflicts.` |
| 12 | `Apply`: `execute` with `Work.records` | As for a store |
| 13 | Summary | As for a store |

- Step 7 comes after planning and not before it, because `check_destinations` must see all local entries. Without step 7 each selected local entry that was not sent would be listed as `ignore`.
- Step 9 runs before the preview, so a dry run finds a missing map too.
- `deletes` and `writes_back` of `next_turn` come from `action_effect` over all actions. Without baselines and with the [refused rules](#options) both are always false. The kernel refuses them all the same, and `check_transfer_policy` in `execute` is a third check.
- `execute` needs no change. It saves the vault once, atomically, or not at all if every entry is adopted. It writes no config and no checkpoint.
- The lock is held from step 5 to the end. An edit made while waiting is therefore seen by the plan and never overwritten without the policy.
- **Hint.** After step 3 the ticket is used up. stderr then says `The send is used up. Ask for a new ticket to pull again.` if a new ticket is needed to get the values:

| End of the command after a complete batch | Hint |
|---|---|
| Dry run, conflicts, or any error in steps 4 to 11 | yes |
| `execute` failed and the vault was not replaced | yes |
| `execute` failed, but the vault was replaced | no |
| `execute` succeeded, also if every entry was adopted or skipped and nothing was saved | no, also if the summary cannot be written |

The vault was replaced if `created + updated` of `Outcome.result` is not 0, because `result_after` lists local writes only then. If memory runs out while the result is made, the hint may appear although the vault was replaced. It is still true.
- The sender's "delivered" means that the batch arrived whole. It says nothing about this plan, and the receiver does not report it.

### Options

`Direction_Options` gets a field that the CLI fills with `flag_changed`:

```odin
Given :: enum u8 { Force, On_Conflict, Resolve, Delete, Yes, Resume, Max_Retries, Retry_Max_Delay }
given: bit_set[Given; u8] // the option is on the command line, whatever its value
```

A store provider ignores `given`. For a one-shot provider the first refused option in the order of the enum gives 11 and `--OPTION does not apply to --provider=NAME.`

| Option | `push` | `pull` |
|---|---|---|
| `--dry-run`, `--json`, `--progress`, selectors, `--map-path` | yes | yes |
| `--on-conflict` | refused | `fail`, `remote`, `skip` |
| `--resolve ID=RULE` | refused | `remote`, `skip` |
| `--force` | refused | as `remote` |
| `--delete`, `--yes`, `--resume`, `--max-retries`, `--retry-max-delay` | refused | refused |

`local` would write to the sender. `delete-local` and `delete-remote` would delete. On `pull` they give 11 and `RULE does not apply to --provider=NAME. Use skip to keep the local value.` They must not be read as `skip`, because `local` promises that both sides are equal afterwards.

### Choice of the provider

The rules and their texts are in [cli-delivery](design-odin-cli-delivery.md#sync-providers). For execution this follows:

- `--provider`, then `sync.provider`, then the only configured one, which is named on stderr. Otherwise the command fails and lists the choices. kinko never decides between two configured providers.
- With `--provider=bws` nothing about a one-shot provider is read, and its `configured` is not called. All bytes, calls, texts and codes stay as they are.
- With two rows, an unknown name gives `Completion sync requires --provider=bws or --provider=iroh.` Go's text names only `bws`. This is [deviation 20](#decisions-and-deviations).
- If a one-shot provider is chosen from the config, the choice runs after the password. Refused options are then reported at that point, still before `open` and without the notice.

#### Order of the choice

A command that is refused uses no provider, so it must not say that it uses one. `choose` in `host.odin` prints the notice today right before it returns. A check in `sync_direction` after `choose` would come too late. So the check goes into `choose`, which gets one more parameter:

```odin
choose :: proc(h: ^Host, o: Common, leaf: provider.Leaf, s: ^Snapshot, offline := false, direction: ^Direction_Options = nil) -> (^provider.Descriptor, fault.Error)
refused_options :: proc(d: ^provider.Descriptor, o: ^Direction_Options, a: mem.Allocator) -> fault.Error // batch.odin
```

1. `provider.choose`
2. `check_foreign_args`
3. `Descriptor.check_args`
4. `Descriptor.check_leaf`, if set
5. `refused_options`, if `direction` is not nil
6. The notice for `Only_Configured`

The first error ends the choice. Both calls in `sync_direction` pass `direction`, the maintenance commands do not. `refused_options` returns no error for a store. For a one-shot provider it checks `given`, then on `pull` the policy, then the rules in their order, with the texts of [Options](#options). Errors of `open`, for example an unknown peer name, come after the notice, as for a store.

### Output

| Moment | Text mode | `--json`, one object per line |
|---|---|---|
| Push, preview | `send shared / TOKEN` or `send profile="p" path="/x" / KEY` per entry, then `entries=2` | `{"entries":2,"actions":[...]}`, items as in [the summary](#summary-f34) with `"action":"send"` |
| `invite` | `ticket=TICKET` | `{"ticket":"TICKET"}` |
| Delivered | `delivered=true` | `{"delivered":true}` |
| Pull, preview and result | [Summary](#summary-f34) | same |

- An unclear or failed send prints nothing more on stdout. Error text and code say it.
- `invite` that cannot write: 13 `Could not write the ticket. Nothing was sent.`
- If only the last line of a push cannot be written: 13 `The secrets were delivered, but the result could not be written.`
- [Progress](#progress) has the new phase `transfer` without IDs. `confirmed` follows a delivery or a complete batch. A failed write of `confirmed` after a delivery is ignored, because the send cannot be taken back.
- The provider writes its own notes, for example the wait, to `Settings.stderr`.

### Differences from the proposal of sync-iroh

The [contract](design-odin-migration.md#providers) confirmed all nine on 2026-12-29, and sync-iroh follows them.

| No. | Here | In the proposal | Reason |
|---|---|---|---|
| 1 | `commit` returns with the lock held, and `done` gives it back | `commit` unlocks | No revoke can return between decision and content |
| 2 | `items: ^[]Mutation`, borrowed until `done` | `Items` with its own arena | No second copy of the values. The provider encodes its payload before the first write |
| 3 | `approve` runs before the comparison | After it | A revoked device is reported as revoked even if the selection changed too |
| 4 | `Changed` compares `Plan.digest` | SHA-256 of the payload | The engine does not know the payload |
| 5 | `Exchange.check` | None | "The selection is too large" must come before the ticket, not after the release |
| 6 | `Descriptor.exchange`, `Settings.leaf` | None | Options are refused before the password; `open` knows the direction |
| 7 | 10 if the password changed while waiting | Not named | See [above](#between-the-two-looks-at-the-vault) |
| 8 | A wait that ends in a timeout has class `Rejected` | Same intent | `Timeout` counts as unclear |
| 9 | `Approve.run` returns `(allowed, err)` | `bool` only | `Private.read` can fail. A damaged peer list must give 14 and missing memory must be reported, not "no longer allowed" |

## Maintenance commands

All of them use the [locked snapshot](#locked-snapshot) and `Descriptor.open(.Maintain)` where they need the provider. Their own errors have code 1 unless noted. Plans without `--yes` are previews with exit 0.

### Plan output

A maintenance plan is a `model.Plan` whose `maintenance` text has these fields, all left out when false or empty:

`reset_baseline`, `reset_checkpoint`, `reset_checkpoint_unscoped`, `upgrade_metadata`, `empty_scopes` (identities), `prune_candidates`, `warnings`.

A candidate has `secret_id`, `reason`, `precondition` (the pin), `malformed`o. Identities and pins are written by `format.put_identity` and `put_pin`. The text is part of the plan digest, so write it with HTML escaping before `finish_plan`. If no field is set, it is `{}`, not empty.

```odin
print_plan :: proc(out: ^app.Output, p: ^model.Plan, f: ^model.Format, applied, json: bool, a: mem.Allocator) -> fault.Error
```

JSON is the plan object with `"applied":true` or `false` as last member, HTML escaped, LF. Text: `reset=preview actions=2 conflicts=0 plan=DIGEST`, or `=applied`.

Before applying, check operation and shape: `validate maintenance plan: <err>`.

**Known answer** from Go, for `tests/vectors/sync-run/plan.json`: operation reset, provider identity 64 times `a`, selector digest 64 times `c`, no actions, no conflicts, and this maintenance text give the plan digest `718afd8dc7349525b733213b13a95619c5c2af1958648abdec757f1f87928de1`. The empty pin is unusual but fixes the order and the left-out fields. The text is one line:

```json
{"reset_baseline":true,"reset_checkpoint":true,"reset_checkpoint_unscoped":true,
"empty_scopes":[{"provider":"x","profile":"p","path":"local:/a","key":"K","scope":"path"}],
"prune_candidates":[{"secret_id":"s","reason":"r","precondition":{"provider_identity":"","endpoint":"","project_id":"","machine_id":""},"malformed":true}],
"warnings":["a\u003cb"]}
```

### Status (C58)

`collect_local`, `resolve_path_maps`, then with `--online` open and list (16 `Could not list BWS secrets for status. <err>`), then `sync.build_status`. Text:

```
status online=true formats=[2] baseline=healthy checkpoint=complete drift=0 selector=DIGEST
```

`formats` prints like Go's `%v`: `[]`, `[1]`, `[2]`. The path maps are part of the context, so mapped entries are not reported as drift. Go leaves them out.

### Reset (C62)

Follow `buildSyncResetPlan` and `applySyncReset`. No provider is opened; the format comes from the descriptor.

- `read_state` gets nil as context. Then format 1 entries have an empty provider in their identity, as in Go, and no state counts as foreign.
- Neither flag means both. A default selector (`Selector.is_default`) may reset a checkpoint of any selector.
- `intended_name` of an action holds the stored member name. `provider_identity` is that of the first baseline by stored key, else of the first owner, else the SHA-256 of `kinko.sync.maintenance.local`. Format 1 always uses the last one.
- Apply with `format.forget(entries, checkpoint)`, then `save_entry`, prefix `persist encrypted sync reset: `.
- Without state: `BWS sync state is unavailable for reset`. The other texts are in `sync_reset.go`.

The lock is held from planning to saving, so the second digest check of `applySyncReset` cannot fail. Use an assertion.

### Reconcile (C63)

1. Open, `list` (its error unchanged, code 1), `collect_local`.
2. Format 2 is required: `BWS sync state format 0 is not format 2`, or `1`.
3. Check the context, before any plan is built:
   - The runtime context has the boundary of the provider, the machine ID, the maps of `resolve_path_maps(snapshot.config, nil)` and their digest.
   - `format.infer_context(&runtime, records, &stored)` compares it with every stored baseline and every record. An empty organization takes that of the baselines (T65:47). Another provider, project, machine or organization is an error: `format-2 state contains more than one provider context`, `remote snapshot spans provider projects or organizations`.
   - Its result is the context for the plan and all checks of records. `write_state` gets the runtime context, as in Go. `build_plan` alone does not make this check.
4. `build_plan(.Reconcile)` with this context. Then change the plan as `buildSyncReconcilePlan`: adopt and unchanged become adopt with the reason `adopt exact local and remote match` and only `Read`; everything else becomes a conflict, with `local and remote do not match exactly` if it has no reason. Then `finish_plan`.
5. Print the preview without `--yes`, and also with conflicts. Exit 0 in both cases, as in Go.
6. Apply: `reread` every record, prefix `revalidate reconcile secret: `, `check_pin`. Then one `write_state` with a `Record` change per action.

Equality does not prove that kinko created the record. So ownership is never added here: `Change.owner` is nil, which means "leave ownership alone". A stored checkpoint and an unfinished upgrade are kept.

### Metadata upgrade (C63, F30)

`--upgrade-metadata` replaces records that are named after a local path by records that are named after the logical path. For each selected baseline with both paths: create the new record, read it back, store it, delete the old one.

Go cannot continue after most crashes (**confirmed**). The planning rows marked "new" fail there. So the plan and the order of steps are Go's, but the apply part below replaces `applySyncMetadataUpgradeDurable`.

**Context.** Set `state.ctx` to the runtime context of [Reconcile](#reconcile-c63), step 3, and `state.known` to true, then call `format.state_context(&state)`. Its error for foreign baselines is `maintenance state spans more than one provider context`. The result is for planning and checking; the state is written with the runtime context, as in Go. Prune does the same.

```odin
Upgrade_Mode :: enum u8 { Create, Adopt, Resume, Clear }
Upgrade_Work :: struct {
	action:   ^model.Action,
	baseline: ^model.Baseline,
	mode:     Upgrade_Mode,
	new_id:   string, // the replacement; "" for Create
}
plan_upgrade  :: proc(records: []model.Record, state: ^model.State, c: ^model.Context, o: ^Reconcile_Options, /* ... */ a: mem.Allocator) -> (model.Plan, []Upgrade_Work, fault.Error)
apply_upgrade :: proc(/* ... */ plan: ^model.Plan, work: []Upgrade_Work, a: mem.Allocator) -> fault.Error
```

`Upgrade_Work` exists only in memory. It is in no JSON and no digest, so plan bytes stay Go's.

**Planning.** `u` is the stored `metadata_upgrade`, `b` the baseline of the entry. Look at the listed records that are `in_boundary`; a repeated ID is an error as in Go. The first row that fits decides:

| No. | Found | Mode |
|---|---|---|
| 1 | `u.new.id` is `b.record_id`, and the list has no record `u.old.id` | **New:** `Clear` |
| 2 | `u.new.id` or `u.old.id` is `b.record_id` | `Resume` at the phase of `u` |
| 3 | The record of `b` has the intended name and metadata already | **New:** leave the entry out. If nothing is left: the text for an empty selection |
| 4 | No record has the intended name | `Create` |
| 5 | Exactly one record has it, and it is the intended one ([`is_intended`](#what-a-read-shows)) | **New:** `Adopt`. It was created just before the crash |
| 6 | Anything else | `metadata-upgrade collision on remote name "NAME"` |

| Mode | Further checks while planning | Pin of the action |
|---|---|---|
| `Create`, `Adopt`, `Resume` | As Go: the old record exists, `observe` on it alone gives the identity with the local path of `b`, and local value, old value and baseline hash are equal | The old record |
| `Resume` also | `u.old` equals this pin. The only record with the intended name is `u.new.id`, `check_pin(u.new)` holds, and its name and hashes are the intended ones. A missing one: `resume exact metadata replacement: secret is absent`. Otherwise the text of row 6 | |
| `Clear` | There is no old value to compare with. The record `b.record_id` has the ID, revision and value hash of `b` and the intended name and metadata, and the local value has the same hash. Otherwise `metadata-upgrade value mismatch for secret "ID"` | `u.old`, so that the plan can still name the deleted record |

`Clear` compares with the baseline and not with `u.new`. Both are equal right after the crash. If the user has changed and pushed the value since, only the baseline is current, and the finished upgrade can still be cleared.

**Order.** Actions stay sorted by entry ID, because the digest needs it. `work` starts with the action in mode `Resume` or `Clear`, if there is one, and goes on by entry ID. The state holds one pair only, so the unfinished one must be completed before another begins. Go takes the first action by ID and fails if the stored pair belongs to a later one.

If `u` is stored and no action has the mode `Resume` or `Clear`, applying fails before any change with `metadata-upgrade checkpoint belongs to a different old/new pair`. The preview works, as in Go.

**Before the first change** check all actions:

1. `require` for `Read`, `Delete` and `Write`, as Go.
2. One `list`.
3. For each action:

| Mode | Old record | Intended name in the list |
|---|---|---|
| `Create` | `reread`, `check_pin` | No record |
| `Adopt` | `reread`, `check_pin` | Only the record `new_id`, and it is the intended one |
| `Resume` | `reread`, `check_pin` | Only the record `new_id`, and `check_pin(u.new)` holds |
| `Clear` | Must not be in the list, else `metadata-upgrade old secret "ID" is present again`. Never call `reread` or `remove` for it | `reread` of `new_id`, then the check of the planning step |

The error of the third column is the collision text.

**Each action**, in the order of `work`:

| Step | `Create` | `Adopt` | `Resume`, created | `Resume`, state-replaced | `Clear` |
|---|---|---|---|---|---|
| 1. `reread` and `check_pin` of the old record | yes | yes | yes | yes | no |
| 2. Get the replacement | `create` once, then `reread` it | `reread` | `reread`, `check_pin(u.new)` | as before | no |
| 3. Save phase `created` | yes | yes | no | no | no |
| 4. Save baseline and ownership of the new record with phase `state-replaced` | yes | yes | yes | no | no |
| 5. `reread` and `check_pin` of the old record, then [`delete_once`](#prune-c64) | yes | yes | yes | yes | no |
| 6. Save without `metadata_upgrade` | yes | yes | yes | yes | yes |

- Step 2 of `Create` first calls `format.intended`: `metadata-upgrade intended metadata changed`. The value comes from the batch of step 1. Prefixes: `create metadata replacement: `, `read back metadata replacement: `, `resume exact metadata replacement: `. For `Create` and `Adopt` the record must be the intended one and have another ID than the old one: `metadata replacement read-back does not match the exact intended record`. The pin of the new record is the one that `observe` gives for this record alone.
- An unclear answer to `create` ends the run. The next run finds the record and adopts it, or creates it.
- Prefix in step 5: `immediate old metadata recheck: `.
- Each save is one `write_state` and one `save_entry`. It starts from the original text and has all changes so far, so the baselines of finished pairs stay. The local path comes from `b`. Prefixes of steps 3, 4 and 6: `persist created metadata replacement checkpoint: `, `persist replaced metadata baseline: `, `persist completed metadata upgrade: `.
- If a save fails after a create, nothing is deleted.
- An unclear delete with `bws` stops, because `bws` cannot say that a record is gone. The next run sees it in the list: `Clear`.
- `validateSyncMetadataUpgradeCheckpoint` runs while decoding. Loop over old, then new; Go picks a random order.

### Prune (C64)

Follow `buildSyncPrunePlan`. The context comes from `state_context` as in the [upgrade](#metadata-upgrade-c63-f30); then its machine becomes the target machine. The remote records are sorted into good, malformed and duplicate ones by `format.survey`, see [Needed](#needed). It also makes the pin of each record, so nothing here knows what a pin of `bws` consists of.

A good record is a candidate if it is selected and one of these holds:

- its exact ID was given with `--secret-id`;
- a proof exists, the target is the machine of this vault, and no owner names another revision.

Proofs, the later one wins: an ownership record without local entry, a completed checkpoint without local entry, a baseline without local entry. A logical entry without known local path never has a proof. Malformed and duplicate records need the exact ID and `--ack-malformed`. An ID that matches nothing is refused.

Sort what Go prints in map order: candidates by record ID within the groups good, malformed, duplicate, and errors by ID. The current machine is that of the first baseline by stored key, else of the first owner.

Apply:

1. Require `Delete` if there are candidates.
2. `reread` all candidates before the first deletion, prefix `preflight prune secret "ID": `, and call `format.check_prune_pin(&candidate.pin, malformed, &record)` for each. `malformed` is true for malformed and for duplicate records. `check_pin` alone would refuse every record with a broken note.
3. Delete one by one with `delete_once`, prefix `delete prune secret "ID": `. After each one, save the state without the baselines and owners that name this record.
4. Remove the selected empty scopes: `find_scope`, and if it exists and is still empty, `remove_scope`. If its profile has no scope left then, call `vault.remove_profile`, because `remove_scope` keeps it (T59:535). Skip shared scopes and paths with `logical:`. Save the vault if any scope was removed, then save the state.

Each save is a `write_state` with the stored `metadata_upgrade`. A baseline that names the record gets a change with `Drop`, which leaves the ownership alone. An owner that names it goes into `Edit.disown`, which leaves the baseline alone, see [Needed](#needed). Never use `Drop_Owned` here. The two can name different records: `reconcile` may have stored a replacement as baseline and kept the older owner. Pruning the old record must not remove the baseline of the new one (`removeConfirmedPruneState`). The edit names no checkpoint, so `write_state` keeps the stored one. `prune` therefore never discards an interrupted `push` or upgrade, the same as [Reconcile](#reconcile-c63) and Go's `persistFullSyncState`.

Go saves the state only at the end. If the second deletion fails, it still lists the first record as owned.

The pin of a malformed or duplicate record has the organization of the record if the context has none, as for good records. Go leaves it empty there and then always refuses the deletion, see R9.

```odin
delete_once :: proc(r: ^Reader, id: string, a: mem.Allocator) -> fault.Error
```

`delete_once` never sends twice. After an unclear result it reads once: not found is success. Otherwise the texts of `deleteOnceAndConfirm`, joined with LF.

## Bootstrap (C61)

`bootstrap` copies the records of another machine into this vault. It never changes the other side and never touches the sync state.

| No. | Step | Error |
|---|---|---|
| 1 | With `--provider`: `provider.choose` and `check_foreign_args`. Then metadata; remember the machine ID | Texts of the [bws design](design-odin-bws.md#provider-choice); `Vault metadata could not be loaded for sync.` |
| 2 | Password, lock, metadata again | As the snapshot. Changed or invalid ID: 11 `Vault machine identity changed before bootstrap planning.` |
| 3 | Vault, config | `Vault data could not be loaded for bootstrap.`, `Encrypted config could not be loaded for bootstrap.` |
| 3a | Without `--provider`: `choose` with the loaded config and shared values, `check_foreign_args`, notice for `Only_Configured` on stderr | Texts of the bws design |
| 4 | `Descriptor.open(.Bootstrap)`, `resolve_path_maps` | Own text |
| 5 | `read_list` with the default policy | 16 `Could not list BWS secrets for bootstrap. <err>` |
| 6 | Build the plan | Own text, 1 |
| 7 | Without `--yes` or with conflicts: print | 13 `Could not write bootstrap preview.`; conflicts 11 `Bootstrap has unresolved conflicts.` |
| 8 | Apply in memory | Own text, 1 |
| 9 | `save_vault` | 13 `Could not atomically save the bootstrapped vault.` |
| 10 | Save the provenance with `save_entry` | 13 `Vault was bootstrapped but provenance could not be saved.` |
| 11 | Print the result | Text of the write error, 1 |

The choice without the flag needs `sync.provider` and the configured providers, which are readable only after step 3. A wrong `--provider` still fails before the password prompt.

**Plan.** As `buildBootstrapPlan`, with `format.observe` in the context of the source machine. The target identity has this machine's ID and the local path from `to_local`. Bytes, hashed with `"plan_digest":""` in place:

`format` (1), `source_machine_id`, `target_machine_id`, `provider_identity`, `selector_digest`, `path_map_digest`, `plan_digest`, `read_set` (pins by record ID), `target_read_set` (by entry ID: `entry_id`, `present`, `value_sha256`o), `actions` and `conflicts` (by entry ID).

- Actions use `put_action`. Reasons: `missing from bootstrap target`, `source and target hashes match`, `source and target hashes differ`.
- **Sort the actions by target entry ID before resolving conflicts.** Go searches a list in the order of the source IDs with a binary search and crashes, see below.
- Rules allow `local`, `remote` and `skip`. Texts are in `resolveBootstrapConflicts`; check rules in sorted order.

**Apply.** Check the plan (`validateBootstrapPlan`), then all target pins against the vault, then `read_one` and `check_pin` for every selected record, also for unchanged ones. Only then change the vault data. The batches live until `save_vault` is done. There is one retry layer; Go nests two.

**Provenance (F31).** Config key `sync.bootstrap.provenance.v1`, HTML escaped: `format` (1), `plan_digest`, `provider_identity`, `source_machine_id`, `target_machine_id`, `selector_digest`, `path_map_digest`, `selected` (number of actions).

A second provider needs no new key. The provenance names the provider by its identity, and nothing reads it back.

**Output.** JSON without HTML escaping: `created`, `unchanged`, `conflicts`, `applied`, `plan_digest`, `guidance`, `actions`. Create and update count as `created`, unchanged and ignore as `unchanged`. Text always has a reason part:

```
create shared / KEY: missing from bootstrap target
bootstrap=preview created=1 unchanged=0 conflicts=0 plan=DIGEST
The source namespace is only an orphan candidate; pruning requires an explicit retired-machine acknowledgement.
```

A vault that was saved without provenance is safe: a second `bootstrap --merge` finds equal values and only writes the provenance.

## Bytes on disk

| Artifact | Bytes | Written here |
|---|---|---|
| Checkpoint (F29) | [sync-plan, Bytes](design-odin-sync-plan.md#bytes) | `push`, `pull`; phase `executing` or `complete` |
| Upgrade (F30) | Same place | `reconcile --upgrade-metadata` |
| Provenance (F31) | [Bootstrap](#bootstrap-c61) | `bootstrap` |
| Results, plans, progress (F34) | [Results](#results-and-progress), [Plan output](#plan-output) | stdout, stderr |

- `confirmed` is always an exact prefix of `actions`. Go writes `null` for an empty list in its first checkpoint, Odin writes `[]`. Both must read both.
- `prepared` is never written, neither by Go nor by Odin. It is still read.
- Go must be able to read every state that Odin writes, also in the middle of a run. The oracle scenarios check this. By its rule of equal digests it then refuses to resume, as after its own interrupted runs, until `sync reset --checkpoint --yes`.
- Every write is one atomic replacement of the encrypted config or vault, mode 0600, with fsync.

## slap types

None. cli-delivery owns `Sync_Common` and the seven leaf structs and fills the option structs above, with `given` from `flag_changed`. The options of a one-shot provider (`--to`, `--from`, `--timeout`) are provider arguments that this area only passes on. It calls `parse_retry`, `parse_resume` and `parse_progress` in `common_options`, after the parsers of sync-plan. No `slap` or `core:flags` type appears in this area.

## Go defects not ported

Reproduced with Go 1.27.3, with an in-memory provider or a fake `bws`, and temporary vaults:

| No. | Go does | Odin does |
|---|---|---|
| R1 | After a push that failed in the middle, `push` and `pull` fail with `sync checkpoint does not match the current pinned plan`. Baselines of confirmed changes are missing in the state | Saves baselines with each change. The next `push` [continues](#start). A `pull` is still refused, see [above](#what-changes-for-the-user) |
| R2 | A push with a path map always fails with `local value changed after planning` | Looks at the mapped local path |
| R3 | `bootstrap` with several conflicts and `--on-conflict=remote` crashes with a nil pointer, in 60 of 60 runs with five conflicts | Sorts first |
| R4 | Format 1 state of another project or machine counts as baseline. `pull` from an empty new project deletes the local secrets | Treats the vault as never synced and says so |
| R5 | A metadata upgrade that stopped after the create, after the delete, or between two entries cannot go on | [Continues](#metadata-upgrade-c63-f30) |
| R9 | `prune` of a malformed or duplicate record always fails with `pinned prune precondition changed for secret "ID"` if no organization is configured and the state names none | Pins the organization of the record, as Go does for good records |

Seen in the source, not run:

| No. | Go does | Odin does |
|---|---|---|
| R6 | After an unclear create, a record with the same name and another value counts as absent. Go creates a second one | Stops |
| R7 | A `prune` that fails in the middle does not save which records are gone | Saves after each deletion |
| R8 | `bootstrap --yes` wraps its reads in two retry layers, so one read can be tried up to 36 times | One layer |

The defects D1 to D5 of the [sync-plan design](design-odin-sync-plan.md#go-defects-not-ported) are fixed here too, because the executor follows `effect` and `baseline_after`.

## Decisions and deviations

| No. | Decision | Difference to Go |
|---|---|---|
| 1 | Defects R1 to R9 fixed | See above. For R9 the plan digest of such a prune differs too |
| 2 | The engine knows only `provider` and `Format`; [without `Reread` no checkpoint](#providers-without-state-or-reread) | Extension by user decision. None for `bws` |
| 3 | The state is saved before the first remote change, after each one and at the end | Fewer writes. The states between two remote changes are the same except for the baselines |
| 4 | One list in the preflight for all remote changes; no second read of adopted, unchanged and ignored records in `push` and `pull` | Fewer calls. Go reads each of them again. Every record that is changed, or whose value is copied, is still read right before |
| 5 | `partial` also after an unclear result, a failed delete and a saved vault | Go's second engine prints `false`, or no summary, there. Its first engine and the tests say `true` |
| 6 | The summary is printed when the final state cannot be saved | Go prints only the error (T55:688) |
| 7 | Machine ID and metadata are checked before the password in `push` and `pull` | Clearer text, same code 11 for the ID. For broken metadata the text names the metadata, codes 13 and 14 |
| 8 | `complete confirmed` after the last save | Go emits it before the vault and the final state are saved |
| 9 | Path maps are used in `status` and `reconcile` | Go reports mapped entries as drift or conflict |
| 10 | [Settled rules](#settled-rules) are dropped. This includes `local` and `remote` for an entry that is equal on both sides, also after a run that finished | Go ends with 11, so the same command cannot continue after a crash. The [BWS sync design](design-bws-sync.md) calls every rule without a conflict an error; that still holds for all others |
| 11 | The first engine is not ported | None, no command reaches it |
| 12 | Sorted order instead of map order in prune, reset and errors | Go's output varies between runs |
| 13 | `prune` saves the vault only if it removed a scope | Go rewrites an equal vault |
| 14 | A provider without a state key never writes the config and keeps no state there. Provider choice and path maps are still read from it | Extension by user decision. None for `bws` |
| 15 | An intended record next to another one of the same name stops an unclear create | Go adopts it; its next plan then fails with `duplicate machine-owned BWS secret name` |
| 16 | On a `same` run only the first unconfirmed remote change may be found applied already, and it is sent once at most | Go adopts any of them and sends each up to twice. A later one cannot have been sent; if it is there, somebody else made it, and the next run adopts it |
| 17 | A failed run lists local effects only if the vault was replaced | Go counts them in memory: a `pull` that fails at a progress event prints `created=1` although nothing was saved |
| 18 | Automatic prune uses checkpoint confirmations only for actions that establish a record's synchronization or ownership. | Observing an ignored, skipped or retained record must not authorize a later deletion. |
| 19 | Push and pull check the provider's transfer deletion policy after resolution and deletion filtering, before preview and again at execution preflight. | Providers can permit additions and updates while refusing deletion on either side. BWS retains both deletion effects. |
| 20 | An unknown provider in `push` and `pull` gets a text with both names | Go's text names only `bws`. Code 11 stays |
| 21 | [One-shot transfers](#one-shot-transfers-x21) release the lock while they wait and check password, permission and selection again | Extension by user decision of 2026-12-27. None for `bws` |

| 22 | The state is decoded entry by entry. A type error in one entry is found when this entry is read, as before, and the syntax of the whole text first | None. Memory only |
| 23 | A one-shot push does not hash values again that were hashed in the same locked snapshot | None, Go has no one-shot transfer |
| 24 | [Other bounds](#time-under-the-lock-x25) for the time under the lock at 10 and 1,000 entries | None. Operator requirement X25 |

Rows 2, 7, 9, 10, 14, 16, 17, 20, 21 and R1 to R9 need entries in the parity matrix. Matrix targets G44-G46, G49-G53, G57 and G59-G63 move from `src/sync/` to `src/sync/run/`.

## Security

- No plan, checkpoint, progress event, summary or error text contains a secret value. They do contain names, IDs, paths and hashes, as in Go.
- A value reaches the provider only through `provider.Mutation`. Whether it may appear in argv is decided by the bws adapter with its two flags, warning and version gate.
- For a store the mutation lock is held during the whole command, also during network calls and waits. A one-shot transfer holds it for each look at the vault and [until the first content is handed over](#push), but not while waiting.
- A one-shot push hands out values only after the second look has found the same password, a device that is still allowed and the content of the preview. A refused device never causes a look at the vault.
- A received batch is input from outside. The provider checks its form and sender, the plan checks each identity and destination, and the user's policy decides. It can add and update, never delete.
- The executor deletes one record per call and never deletes in bulk.
- Notes and state hold names, paths and hashes, no values. Their scratch documents are wiped before they are freed all the same, because `json_destroy` does it for every document.
- Hashes protect against mistakes, not against an attacker with write access to the project. Such an attacker can change values anyway.

## Platform notes

There is no platform code in this area. Files, lock, random bytes and waiting come from `storage.System`, child processes from `process`. Darwin arm64 is what is tested now. Windows is not supported.

## What was confirmed

With Go 1.27.3 in an exported copy of `main`, outside the repository. All tests exited 0. No keychain, no real `bws`, no user data.

| Question | Result |
|---|---|
| Resume after a partial push | Broken (R1). Exit 16, one confirmed action, `entries` and `ownership` empty. `push` and `pull` then fail with 16, and `--resume=never` asks for a reset |
| First saved checkpoint | Has `"confirmed":null` |
| Path maps, bootstrap conflicts, foreign format 1 state, interrupted upgrade | R2 to R5 |
| Upgrade with an exact replacement but nothing stored; upgrade in phase `state-replaced` with the old record gone | Planning fails: `metadata-upgrade collision on remote name "NAME"`; `metadata-upgrade old secret "ID" is absent` |
| Prune of a malformed record without a configured organization | Fails (R9). A duplicate one takes the same path in the source |
| `inferMaintenanceContext` with a baseline of another project | `maintenance state spans more than one provider context` |
| Format 2 state of another project | Fails with 11, nothing changed |
| Default retry policy with 10 retries, jitter always at its cap, retry-after 7 s | Waits 7, 7, 7, 7, 8, 16, 30, 30 s. Exhausted after 1m52s, 3m44s, 4m36s and 4m57s |
| Calls of a push | Two entries that need no change: 1 list, 2 gets. Two creates: 5 lists |
| Texts and exit codes | `status`, `reset`, `reconcile`, `prune`, `push`, `bootstrap` through the command line with a fake `bws` |
| Bytes and digest of a maintenance plan | See [Plan output](#plan-output) |

With Odin dev-2026-12, Quint 0.35 and Lean 4.36:

| Question | Result |
|---|---|
| Kernel accepted by `raven-ir check`, both extractions | Yes, exit 0 |
| Model with both extracted kernels against all promises, with TLC, which the project no longer uses | Exit 0. No violation in 961,220 distinct states, depth 26, queue empty, 22 seconds |
| Eight witnesses, also with TLC | All reached. `never_dropped_later` cannot be reached if `sent` stays 1 after the first change of a `same` run: no violation in the full search |
| Seven mutants of the `durable` kernel and one of the planner kernel in the model | All rejected, each by the promise in the [table](#quint-model) |
| Planning in the model against Go | Equal. Go's `buildSyncPlanV2WithContext` with the rule `remote` and the Odin kernel give the same kind and resolution for all 64 combinations of local, remote and stored value 0 to 3. Go refuses the rule in every case without a conflict |
| Theorems | `raven-lean prove` exit 0, only the standard axioms |
| Thirteen mutants of the kernel against the theorems | Twelve rejected. The other one is equivalent, see [Lean](#lean-theorems) |
| Can an executor that runs to completion be replayed step by step, with crashes and foreign edits in between? | Yes, with `Hook.before`. A prototype with both real kernels, raw records, the `sent` rule and an earlier form of the rule handling (rule passed only for a conflict or with a checkpoint) followed 800 traces, 11,710 states, 2,382 starts and 874 sends without a difference. They hold 291 applied creates, 213 updates, 28 deletes, 187 adopted results, 687 local writes, 39 local deletions, 203 continued and 53 same runs, and 186 dropped settled rules. The eight kernel mutants and two executor mutants all diverged. The third one, `sent` stays 1, did not in these 800, but did in one of 6,000. The correct prototype followed those too |
| Does the same command with the same rules always go on after a crash? | Yes for `local`, `remote` and `skip`. A program with both real kernels ran two entries, push and pull, all 64 combinations of vault, record and baseline (values 0 to 3) and each of the five rules or none for each entry. It stopped each run at every step, also with a change that was applied but not answered, stopped the repetition once more at every step, and then let it finish: 7,684,404 cases. Each one with these three rules finished and had the end state of a run without a crash. `delete-*` failed only for entries that existed on both sides, always before a change |
| The same with other conditions for [settled rules](#settled-rules) | Equal resolution in the checkpoint: 956,808 failures without any `delete-*` rule. Also accepting `delete-local` for `remote` and `delete-remote` for `local`: 512,886. Without row 3: 12,231 |
| A new map with borrowed strings for `save_entry` | Changing it leaves the source map as it is; no text is copied; a failed allocation of the map is reported by `make` |
| `do` as an identifier | It is a keyword. Name the variable `todo` or `step` |
| Two `quint verify` runs at once | Both use port 8822; one failed with `Address already in use` and exit 1 |
| `quint run --mbt` with the reader in `quint-odin` | Refused: the file lists the `mbt::` variables twice. Export without `--mbt`; the model has its input in `last` |

These rows are from the design before the implementation. The replay prototype held vault, state and records in memory. The production adapter in `replay/sync_run` has replaced it.

For one-shot transfers, on Darwin arm64 with the drafts in the [appendix](#one-shot-kernel), in a directory outside the repository:

| Question | Result |
|---|---|
| Kernel accepted by `raven-ir check`, both extractions | Yes, exit 0, no open obligation |
| Six theorems | Proved, only the standard axioms |
| Twelve kernel mutants against the theorems | All rejected, each by the theorem in the [table](#one-shot-theorems) |
| `safe` of both models, exhaustive with Veil | Holds, 14 s and 16 s. No partial operator, so no definedness review |
| Thirteen witnesses, Rust simulator, seed 42 | All reached |
| Do 400 random traces with 40 steps cover what the [replay](#one-shot-models) asks for? | Yes, in both models: every action, `Answer`, `Sent` and `Ended`, 270 calls of `ask` in `held`, and edits in each stage without the lock |
| Nine kernel mutants against `safe`, Rust simulator | All rejected |
| New types and fields of [the interface](#neutral-interface), `Access`, `Reopened` and `Given` in a copy of `src`, procedures without a body's logic | `odin check src/cli -vet` exit 0. No existing `Descriptor`, `Provider` or `Settings` literal in `src` needs a change |
| [Order of the choice](#order-of-the-choice) in a copy of `src`, with `refused_options`, `given` from the CLI and a one-shot row as the only configured provider | Four refused calls end with 11 and only the password prompt on stderr. An accepted one prints the notice. The two existing dispatch tests that cover choice and help pass unchanged |

**Not run then:** the one-shot engine and its replay adapters, which did not exist yet; anything on Linux; Go's R6 to R8.

For the third iteration, on 2026-12-30 with prototypes in a directory outside the repository, on Darwin arm64 at load averages from 28 to 50:

| Question | Result |
|---|---|
| Does the decoder keep the behaviour? | `tests/parity/sync-run`: 160 of 160 tests passed. `tests/parity/sync-plan`: 74 of 76. The other two read a member **inside** an entry from `Stored.doc`, see [Tests](#tests-of-the-third-iteration). The bytes of the written state were right |
| Output and calls with 10,000 entries | Same hash of stdout and 10,004 calls (setup and command together) for Go and all prototypes in status, and for all prototypes in push and pull. With 10 entries push also had the output of Go |
| Peak memory | See the [table](#what-else-the-peak-needs). At least three runs per value; nine for Go's status |
| Time | Odin 1 to 2.5 s in all three cases. Status in the same rounds: Go 1.6 and 2.3 s, prototypes 1.3 and 1.9 s (medians) |
| Freed heap memory | A program that allocates, touches and frees blocks and reads `task_info`: resident size and footprint both keep the 64 MB of the heap, and lose those of a destroyed `virtual.Arena` |
| Work inside `commit` | One open each of metadata, vault and config, and 2n calls of `put_identity`, both in `commit` and in a separate load plus plan |
| Is the new order of `read_checkpoint` that of today? | Yes. A program with old and new code read 11,700 checkpoints: 10 forms of `actions` and 13 of `confirmed`, with wrong types, unknown members, duplicates, unknown and misplaced IDs, combined with good and bad format, operation, digest and phase. No difference in text, code or kind, nor in the bytes that `write_state` makes from the accepted ones. `format` 2 together with a number as `action_id` in `confirmed` gives the type error |
| Memory of `read_checkpoint` | Highest `scratch` 2.0 MB with 10,000 actions, 2.7 MB with 10,000 confirmed rows as well, 0.44 MB with 1,000 of each. No live block afterwards |
| Do containers below the kept levels cost arena memory? | Not if nothing is appended: 320 bytes for an array of 10,000 objects on the third level with `levels` 1 or 2. If the stacks are only cut back on close, 1,770,608 bytes |
| Two `.Record` changes for one entry with an unknown member and a logical path | Both are kept if `set_raw` stores `.Object`. With `.Null` and without the special case both are lost, and all existing tests still give the same result. So the new case is needed |
| `context.temp_allocator` set in a block | The old value is back after the block |
| Is a separate control reliable? | No. Load plus plan before the commit took up to twice as long as after it in the same process, and this changed from run to run. The load plus plan **inside** the commit is stable |
| Do the bounds tell good from bad? | With the verdict rule of [folder-archive](design-odin-folder-archive.md#statistics): the new build is `within` each new bound with 20 blocks. With the plan time added once more the first bound is `above` at every size, with a second flush the second one is |
| First target at 10,000 | Wall time 1.129, `inconclusive` even with 64 blocks. CPU time 1.090 [1.029, 1.131], `within` with 20 blocks; 1.5 times as much CPU time is `above` |
| Counting publications without a changed source | Yes, see [Config publications](#config-publications). 1, 1, 0 for unchanged push, pull and status with 10 and 1,000 entries, 0 for status with 10,000, 1 for new pulls with 10 and 1,000, 12 and 102 for new pushes. The build with a duplicate save gave exactly one more in each case |

**Not run:** Go's push and pull with 10,000 entries, which take 105 to 114 s per command; the publication count of unchanged push and pull with 10,000 entries; the final form of the check, the benchmark cases and the memory tests; address and thread checks of the prototype; Linux.

## Tests

Files are `tests/parity/sync-run/<suite>_test.odin`. Three levels are used:

- **Direct:** calls one procedure of `run` or `durable`.
- **Engine:** calls `execute` with an in-memory provider and a temporary vault with a fixed key.
- **Command:** calls the handler (`sync_direction`, `sync_status` and so on) with a `Host` whose provider table is `bws.DESCRIPTOR` with the fake `bws`, a temporary vault and the in-memory key store. A push needs the provider arguments `bws-transport` = `cli-legacy` and `allow-secret-argv`. What `cli.run` adds is tested by the `cli` package and by the differential scenarios.

`bws.DESCRIPTOR` is the only thing that tests here take from `src/bws`. The check file lists the program `fake_bws` under `uses`.

This package also has seven tests of the planning suites, in files with the names of these suites: T61:286 (`collect_local`), T62:72 and T62:98 (preflight), T62:111 (prune plan with exact IDs), T63:78 (fresh read), and T72:29 and T72:91 (saved state). They need a vault, a provider or the engine. In return `bws` has T59:337, T68:16 and T68:46, which test only that package, and `cli` has T55:157, which tests the parsing of the command line.

"First engine" marks tests that Go runs on `runSyncWithOptions`. They run on the one engine here. Where the exact message differs, they check code and `cause`.

### Parity suites

| Suite | Test | Level and notes |
|---|---|---|
| T45 | 14, 113, 187 | Command: atomic copy, read-only calls, values nowhere in output and provenance |
| T46 | 62, 104 with 122, 143, 170, 196 | Direct on plan and apply. 143 counts one `reread` per selected record. 196 builds a push plan after the copy |
| T47 | 99 | `put_checkpoint` and `read_state`: no value, unknown member, broken prefix |
| | 134 | Direct on `look_create`, `look_pinned` and `next_move`. Two exact records give `Other` with `exact` 2 and the text for multiple matches |
| T50 | 11, 44 with 46, 60 | Command: no mutation without both flags, endpoint checked before the child starts, both flags push |
| T51 | 10 | First engine, command. Fix the machine ID so that the unchanged entry sorts before the second deletion. The state then lacks exactly the deleted entry, and the next push converges |
| T53 | 10, 49, 99, 175, 217, 232 | Engine and command: preview without values, format 2 state, complete checkpoint does not block, legacy transport, exit data, pull with a path map |
| T55 | 15, 426 | First engine, command, complete round trips |
| | 157: 161, 167, 173, 179 | In `tests/parity/cli`, because 173 and 179 are errors of the parser. 161 supplies the password, because the provider is now chosen after it |
| | 187: 193, 201, 208, 219, 229, 290, 317, 357, 388, 405 | First engine. Plan errors are in `cause` behind `Could not build the completion sync plan.` 219 uses a short client timeout |
| | 484: 485, 518, 577 | Notices of [foreign state](#state-of-another-machine-or-project). After 518 the state has format 2, the new project in its context and no entries. 577 finds one baseline and phase `executing` |
| | 611 | Wrong password: no call, files unchanged |
| | 641 | Notice for another machine, dry run writes nothing |
| | 688 | First engine. Fail the rename of the **last** config write. The summary shows three creates with `partial` true. The file holds the previous state: three confirmed, `executing`. Another push changes nothing |
| T56 | 13, 59, 82 with 120, 156, 186 | First engine, engine level: exact prefix, `partial`, unusable answers, conflicts without calls |
| | 231, 265, 289 | Pull creates scopes and deletes, `force`, single deletions |
| | 328 with 339 | A failed first deletion is `partial` with no action |
| | 400: 411, 434 | Unusable answer: failure with `partial`, then the next plan adopts |
| T57 | 50, 84, 94, 118 | Engine. Fail the second or first config write, or the fourth progress event. 118 changes the local value |
| | 133: 134, 143, 152 | At most two creates, lost answers of update and delete are adopted |
| | 162 | `write_run_state`: no value in file or state. Fail the rename of a second save: the file is unchanged, and `snapshot.config` has the same pairs as before, compared with a deep copy |
| | 211, 229, 238, 246, 260 | `choose_start` with real plans and checkpoints |
| T58 | 12, 41, 66, 87 | One create after a lost answer, organization in the baseline, failed preflight |
| T59 | 57, 106, 121 | Reset: untouched bytes, digest gate, unscoped |
| | 156, 178, 199 | Status and reconcile |
| | 234 with 236, 283, 307 | Upgrade: both phases, order of calls, a save after each phase |
| | 337 | In `tests/parity/bws`: `run_write_canary` with an injected provider |
| | 356, 398, 429, 450, 468, 492, 512, 535 | Prune gates |
| T65 | 8, 25 | `format.state_context` |
| | 47 | `infer_context` and the reconcile plan, two adopts |
| T66 | 12: 51 | First engine, command: two records with the reserved name |
| T67 | 30, 70 | `Reader` with a fake `pause` and scripted random bytes; `valid_policy` and `parse_retry`. Script jitter `limit / 2` by returning that number as bytes |
| T68 | 16, 46 | In `tests/parity/bws`: `src/bws/project.odin` |
| | 69, 96, 106: 109, 128 | Error classes of [the snapshot](#locked-snapshot) |
| | 143: 174 | A directory in place of the vault file gives 13, garbage 14. Both rows, before any provider call |
| | 197, 219, 237 | Exact summary bytes, provider text with redaction |
| | 251 | Missing machine ID: 11, `migration` in the text, password input not read |

These are 87 tests: 3, 5, 2, 3, 1, 6, 8, 10, 11, 4, 18, 3, 1, 2 and 10. This package writes 83 of them and the seven planning tests. The rows below belong to it:

| Suite | Test | Level and notes |
|---|---|---|
| T61 | 286 | Direct on `collect_local` |
| T62 | 72, 98 | Engine: the preflight accepts a deletion with `Delete` alone, and a missing `Write` is reported before the first call of the provider |
| | 111 | Direct on the prune plan: an unknown or repeated ID leaves the plan and its digest unchanged |
| T63 | 78 | Engine: a changed revision and a record of another project stop the preflight |
| T72 | 29, 91 | Direct on `save_entry` and `open_state` with a temporary vault |

### One-shot tests

The fake one-shot provider is `tests/fixture/sync_engine/exchange.odin`. It uses `PEER_FORMAT` of the sync-plan fixture without its state procedures, holds a scripted batch or records the items of `commit`, and has a callback `during(data)` that runs while `send` or `receive` waits. The callback changes the vault through the production lock with zero waiting time. So a lock that is wrongly held while waiting fails the test. Two rows, `bws.DESCRIPTOR` with the fake `bws` and the fake one-shot row, form the provider table.

New files `tests/parity/sync-run/batch_send_test.odin` and `batch_receive_test.odin`. The five tests of `peer_test.odin` stay: they show that `execute` works for a store without state.

| Case | Expected |
|---|---|
| Push of shared, path and mapped path entries | Items equal the preview, one `commit`, `delivered=true` |
| Push `--dry-run` | Preview only. `invite`, `send` and `commit` are not called, no line with a ticket |
| Push of an empty selection | 11, `send` not called |
| Selection with the reserved token key in the vault | It is in neither preview nor items |
| `check` refuses | Its error, no ticket |
| `invite` cannot write | 13, nothing sent |
| While waiting: an unselected secret changes | Delivered |
| While waiting: a selected secret is changed, removed or added, or the stored path map changes | 11 `The selected secrets changed`, no items |
| While waiting: revoked | Text of the provider, 11, no items |
| While waiting: revoked and changed | Revoked wins |
| While waiting: password changed | 10, no items. The new password works in the next push |
| While waiting: vault file removed, or garbage | 13 and 14, no items |
| Another live process keeps the lock at `commit` | 12 after 50 pauses, with a fake `pause` |
| A lock file of a dead process at `commit` | Taken over, delivered |
| `approve` finds a peer list that is garbage since the preview, or runs out of memory | 14 of the provider, or `Out_Of_Memory`, never `Revoked`. No items, lock free |
| `Private.read`: key missing, value `""`, value of one space, garbage | Empty without an error twice, then the error of `open_value` twice |
| `commit` twice, before and after `done` | The second is `Failed` with 16 `This send was already used.`, without a pause and without an attempt to lock. The items of the first stay valid until `done` |
| `send` returns with a fault directly after `commit`, without `done` | `Unclear`, as in the `settle` table for each fault class. Never "Nothing was sent" |
| Event `transfer started` cannot be written, push and pull | 16, `send` and `receive` not called, no hint, DEK wiped |
| A vault change from another `storage.System` between `commit` and `done`, then after `done` | Refused with 12, then possible |
| `send` returns without `done` | The lock is free afterwards |
| Every row of the `settle` table | Code, text and stdout as in the table |
| Delivered, last line or last event cannot be written | 13 with the text that names the delivery; the event is ignored |
| Pull with new, equal and different entries, policies `fail`, `remote`, `skip`, one `--resolve` and `--force` | 15 or the summary. One vault write, or none if all are adopted |
| Pull: a local entry changes while waiting | The plan sees it: conflict with `fail`, kept with `skip` |
| Pull: password changed, or lock taken for 300 tries | 10, 12, file bytes unchanged |
| Each row of the [hint table](#pull) | Hint or none as in the table. In the rows with a hint the file bytes are unchanged |
| Pull: fault from `receive` | Its error, no hint, `receive` called once also for class `Transient` |
| Pull: nothing received is selected | 11 with the text above |
| Pull: `logical:` path without a map, with a map, with a map for another anchor | 11 before the preview, applied, 11 |
| Pull: two received identities for one local key | 11, nothing changed |
| Pull: save fails before the rename, and at the directory sync | As for a store |
| Each refused option on each leaf, also with its default value given | 11, password input not read when `--provider` is given |
| `local` as policy, and `local`, `delete-local` and `delete-remote` as rule, on pull | 11 with the advice to use `skip` |
| The last two rows and a missing `--to`, without `--provider`, with the one-shot row as the only configured one and from `sync.provider` | 11 after the password. stderr has the prompt and nothing else, so no notice |
| Choice: neither, one, the other, both configured; flag, config, notice | [Table](design-odin-cli-delivery.md#sync-providers). With both and no selection neither provider is opened |
| `--provider=bws` with a configured one-shot row | Calls, stdout, stderr and files equal those with `bws` as the only row |
| Every maintenance leaf with the one-shot row | Text of the leaf, 11 |
| Config file in all cases above | Same bytes. `save_config` is never called |
| Allocator that fails at each allocation of push and pull | No leak, no lock left, vault old or complete |
| `drop_access`, `close_snapshot`, batch and items after each case | DEK zeroed, arenas wiped. No fixture value in stdout, stderr or errors |

### Evidence for each deviation

X07 and X08 ask for a test per deviation, not for a green suite. The tables come from reading the assertions of the tests on 2026-12-28. No test was run for them. "Missing" and "partly" are work for the work package `sync-evidence`, in `extra_test.odin` unless another file is named.

**Executor (X08).** The rows are those of [Go defects](#go-defects-not-ported) and [Decisions](#decisions-and-deviations).

- R2 to R6, R9, 2, 3, 5, 6, 7, 10 and 16 to 19 have a direct assertion.
- R1 has one for `push`, and R7 one for failing saves. The table names what is missing for both.
- Row 1 only sums up R1 to R9.
- Rows 20 and 21 are new. Their tests are the [one-shot tests](#one-shot-tests) and the dispatch tests of cli-delivery.

| Row | State | Test to add |
|---|---|---|
| R1, `pull` after an interrupted push | Behaviour was described wrongly | `pull` fails with 16 and the checkpoint text, changes nothing, and the repeated `push` finishes |
| R7 | Partly: failures are injected in saves | Second of three `remove` calls fails: the state lacks exactly the first record |
| R8 | Missing | `bootstrap` with a transient fault of each read: at most 1 + 5 calls per read |
| 4 | Partly: only `push` has a call log | `pull` with new, adopted and unchanged entries: exact call log, `reread` only for the new one |
| 8 | Missing | Failing vault save: no `complete`. Success: `complete confirmed` after the last file write |
| 9 | Partly | `status --online` and `reconcile` with stored maps show no drift for a mapped entry. A stored `logical:` entry without a map gives the error of sync-plan |
| 11 | Nothing to test | No command reaches the first engine. `verify:packages` and the parity suites cover it |
| 12 | Partly | Three scopes and records inserted in reverse: byte order in `reset` and `prune`, and the error for two missing IDs names the smaller one |
| 13 | Missing | `prune` without an empty scope writes the vault zero times, with one it writes once |
| 14 | Partly: writes are checked | Path maps from the config are used without a state key, and the file keeps its bytes |
| 15 | Partly | An intended record and a different one of the same name after an unclear create: stop, no second `create` |

**Planner (X07).** D1, D2, D4 and rows 1, 2, 3, 8, 12 and 15 of [sync-plan](design-odin-sync-plan.md#decisions-and-deviations) have a direct assertion, row 11 has nothing to test. The rest needs `tests/parity/sync-plan`:

| Row | State | Test to add |
|---|---|---|
| D3 | Missing at command level | Here: `push` with a `skip` rule, then a plain `push`: the conflict is back |
| D5 | Partly | Here: `pull --on-conflict=local` from start to end: the record gets the local value |
| 4, 5, 6, 10, 14 | Missing | One test per row that fails with Go's behaviour. For row 10 a tampered plan: changed action, changed digest |
| 7 | Partly | Unknown kind, operation, capability and resolution, and a wrong action digest |
| 9 | Partly | `status` and `reset` with the state of that row |
| 13 | Partly | As row 9 above |

If a test shows that the code does not do what the row says, the code is wrong, not the row.

### Additional tests

In `tests/parity/sync-run/extra_test.odin` unless noted:

- **Crash at every step.** Run a push, a pull and a mixed plan. For each n let `hook.before` end the run at step n, then run the same command again. It must finish with exit 0, without a duplicate, and a third run changes nothing. Repeat with a fault at the n-th step of `storage.System` and with an unclear answer at the n-th call, applied and not applied.
- The same for the metadata upgrade with two entries, and for `prune` with two records and an empty scope. For the upgrade count the calls of each mode: `Adopt` never creates, `Clear` never calls `reread` or `remove` with the old ID.
- Upgrade with an unfinished pair that sorts last: upgrade only the entry with the larger ID through `--select-key`, stop after each save, then run without a selector. It must finish both. Also `Clear` after a push has changed the new record, and a stored pair that is not selected.
- `prune` between an interrupted `push` and its repetition: checkpoint and `metadata_upgrade` are still in the state.
- Records that must not disturb a push of another entry: a broken note, two records with one name, a foreign name. A pinned record that was renamed out of our prefix after the plan gives the text of `check_pin` and not "absent".
- An unclear create with, in the next list: nothing, the exact record, two exact ones, a broken one, an exact and a broken one.
- A provider without a state key, with the peer format and nil `read_state` and `write_state`: `pull` and `push` finish (the fake provider with `Write` builds its records from `Mutation.identity`), a second pull adopts, `--resume=require` fails, the config file has the same bytes and `save_config` is never called. A vault without a config file still has none.
- `save_entry` for each caller with a failing rename and with a failing directory sync: `snapshot.config` is unchanged.
- `bootstrap` without `--provider`: provider from the config, the only configured one with its notice, none. With an unknown name: no prompt.
- Reconcile with a baseline of another project, and with two organizations: error before any preview.
- A `pull` with one new, one adopted and one unchanged entry whose vault save fails before the rename: exit 13, nothing on stdout, files unchanged. The same with a failing directory sync: the summary lists all three with `partial` true. The same with a failing progress event during `Take`: the new entry is not listed.
- A `pull` with only adopted and unchanged entries, and a `push` with a `remote` rule: each baseline has name, revision and value hash of the record, and Go reads the state.
- A `same` run with two unconfirmed creates and a dropped answer: for the first one it stops after one call, for the second one it sends twice and finishes. If somebody creates the second record after the preflight, it stops with `create target is no longer absent`.
- Without `Reread`: a `pull` of three records with empty ID and name writes each value under its own key.
- `prune` of a record that only an old owner names, while the baseline of the same entry names another one: the baseline stays. The reverse too.
- Continue a checkpoint that Go wrote after a partial push (fixture from the oracle). For a `same` plan with a confirmed prefix the final state has the baselines of the prefix, and the summary counts them.
- An edit on either side between crash and rerun: the affected entry gives a conflict or the refusal, and nothing is overwritten.
- `--resolve` with the same rule before and after a crash, for each step and each rule, for push and pull. Among them: `remote` for an entry whose record is gone, stopped directly after `Save_Vault` (no checkpoint yet), after the next `Save_State`, and once more in the repetition; `local` for an entry that is gone from the vault, stopped after the record was deleted. All finish.
- Each row of [settled rules](#settled-rules). Still refused: a rule for an entry that is to be created or updated without a conflict, an unknown ID without an unfinished checkpoint, and `delete-local` for an entry that is equal on both sides. A `push` with `delete-local` for an entry on both sides without a baseline, stopped directly after `Save_Vault`: the repetition ends with 11 and changes nothing.
- A `same` run with a confirmed prefix, on the engine with a fixed plan and a `complete` or `executing` checkpoint, for a create, an update and a delete: it finishes without a call that changes something, and the baselines have the attributes of the records. With all remote changes confirmed there is no `list`. With a confirmed create before an unconfirmed one, step 3 looks only at the second. Each text of [confirmed remote changes](#confirmed-remote-changes); after such a failure no `resume` event was written.
- `push` twice with nothing to do: the second run is `same`, reads nothing after the first list and finishes.
- `create` and `update` get `Mutation.identity` equal to `action.identity` with both formats. With the peer format `name` and `metadata` are empty.
- Each row of the tables under [Start](#start) and [One remote change](#one-remote-change), with the exact text.
- A mixed plan: `push --on-conflict=remote` saves the vault once, before the first remote change.
- R2, R3 and R4 as regression tests, R6 with a foreign record that appears after an unclear create.
- A provider with a state key and only `Read`, and one with `Read` and `Write` but without `Reread`: baselines but no checkpoint, one call per change, clear text after an unclear result.
- Push with 1,000 unchanged entries and one new one: three config writes, three lists.
- A failing allocator at each allocation of `execute`: no leak, all batches wiped, and the state on disk is one of the states that a crash can leave.
- A scan of stdout, stderr, state text and file bytes for the fixture values in every test of this area.
- `retry_after_s` of 61, -1, and the `i64` minimum and maximum.
- Oracle scenarios in `tests/scenarios/sync-run/`: each command with text and JSON output, state written by one program and read by the other. Expected differences are the rows of [Decisions](#decisions-and-deviations), written into the scenarios as [`differs`](design-odin-cli-delivery.md#documented-deviations) with their number. A `machine_id` step after `init` makes IDs, order and digests equal in all runs.

### Tests of the third iteration

All existing cases stay, T05 to T09, T47, T53, T55, T57, T58, T72 and T73 among them. Two tests in `tests/parity/sync-plan/sync_state_v2_test.odin` read inside an entry: `TestMergeSelectedBWSSyncStatePreservesRawUnselectedDataAndOwnership` and `TestSyncStateEntryV2UnknownFieldRoundTrip`. They parse the raw text of the entry with `gostd.json_parse` first. Their expected values do not change.

| File | Cases |
|---|---|
| `tests/parity/foundation/json_outline_test.odin` | For levels 1, 2, 3 and `max(int)`: the kept nodes have kind, raw text and names of `json_parse`, deeper ones have no children. For every malformed text of the existing parser tests, at the top and four levels down: the same kind, text and offset. Escapes, invalid UTF-8, repeated names, the depth limit, `prefix`. Failure of each allocation leaves nothing. **Below the levels:** an array and an object with 10,000 children on level 3, with escaped names and strings, `levels = 2`: the document asks its allocator for less than 4 KiB in total |
| `tests/parity/sync-plan/state_memory_test.odin` | See below |
| `tests/parity/sync-run/batch_send_test.odin` | A push with values of 0 bytes, 1 byte and 1 MiB hands out exactly the vault's values. An edit between preview and `commit` still gives `Changed` |
| `tests/parity/sync-run/sync_executor_resume_test.odin` | The existing case for `local value changed after planning` stays. It edits the vault before `execute`, so it ends in `preflight.odin`. New: an edit after the preflight, in `hook.before` of `.Send`, which only the check in `executor.odin` can see, and a `same` run with `local value changed since the checkpoint was created` |

`state_memory_test.odin` uses a tracking allocator as `scratch` and a growing arena as `a`:

- States of format 1 and 2, with and without a context, checkpoint with confirmed actions, metadata upgrade, unknown members at each level. Every string once plain, once with `\u0061`, `\/` and a surrogate pair, once with invalid UTF-8.
- After each call `scratch` has no live block, and each freed document block is all zero.
- **Lifetime.** `scratch` overwrites a block with `#` when it is freed. After `read_state`, `observe` and `write_state` every string of the result is compared with the expected one. Then a round trip: `write_state` with an empty edit gives the bytes of before.
- **Errors.** Each malformed entry, owner, action, note and context has the text and code of before, also if a later entry has a syntax error (syntax first) or a later action has a wrong type (type first). The text is compared after `scratch` is gone.
- **Order in a checkpoint.** A wrong type and an unknown member in the last `confirmed` row, each together with a bad format, operation, digest or phase, a duplicate action, an invalid action ID and an unknown capability: the text is always that of `confirmed`. With a wrong type in an action too, that one comes first. A confirmed prefix of two in three actions, and a `complete` checkpoint with all of them, come back with ID, record and revision.
- **Two updates of one entry** in one `write_state`: an entry with an unknown member and a logical path gets two `.Record` changes without `local_path`. Unknown member, its spelling and `local_path` stay, and the second revision wins. The same after the conversion from format 1, with a change of a converted entry.
- **Lack of memory.** Failure of each allocation in `scratch`, and separately in `a`, gives `Out_Of_Memory` and leaves no live scratch block.
- **Size.** `open_state` and `read_state` of 1,000 entries use at most 2,500 bytes of the arena per entry; the old code used about 10,000. The highest use of `scratch` with 1,000 entries is at most 1 MiB, for the keys, the field map and one document. If the documents of all entries stayed, it would be over 5 MiB. A checkpoint with 1,000 actions and 1,000 confirmed rows also stays below 1 MiB of `scratch`.
- **Nothing temporary in `a`.** On success no block of `a` is freed, seen by an allocator that counts: `observe_with` and `survey_with` with 1,000 records of shared and logical scope, `read_state` of format 1 with 1,000 path entries, `write_state_with` and `forget_with` with 1,000 shared entries. A map, a key list or a cleaned path in `a` would be freed there.
- **Conversion uses the given scratch.** The sizes that `read_state_with_scope_hash` alone asks `scratch` for on a format 1 state also appear, in the same order and without a gap, when `write_state_with` converts this state.
- Two entries of one project share the attribute array, two of different organizations do not.

`tests/parity/sync-plan/test_memory_mutants.py`, built like `tests/parity/archive/test_read_mutants.py`, requires the named test to fail for each change:

| Mutant | Failing test |
|---|---|
| `keep` returns without cloning | Lifetime |
| `open_state` with `levels = max(int)` | Size |
| `read_baselines` opens its documents in `a` | Size |
| `read_checkpoint` without the first pass over `actions` | Errors, wrong type in a later action |
| `read_checkpoint` without the first pass over `confirmed` | Order in a checkpoint |
| `set_raw` stores `.Null` | Two updates of one entry |
| `write_state_with` converts format 1 with `read_state` | Conversion uses the given scratch |
| `observe_with` keeps `ids` in `a` | Nothing temporary in `a` |
| `parse_document` appends below the levels and cuts back on close | Below the levels |
| `share_boundary` ignores the organization | Different organizations |
| `open_node` reports lack of memory as success | Lack of memory |

`sync-plan` and `sync-run` run normally and with `address` and `thread`, `foundation` normally and with `address`, as registered.

## Quint model

`specs/sync_run.qnt` ([draft](#quint-draft)) follows three entries through up to three runs with crashes and up to two edits on either side. Every run is a push. A conflict of entry 2 is resolved with `remote`, so its record goes into the vault, or the vault entry is deleted if the record is gone. A conflict of entry 0 or 1 blocks the start. The first start pushes two creates from a vault that was never synchronized, or an update and a delete from a synchronized one.

The model imports two modules that `raven-ir extract-quint` makes from the Odin kernels: `specs/extracted/sync_durable.qnt` for the executor and `specs/extracted/sync_kernel.qnt` of the [sync-plan design](design-odin-sync-plan.md#quint-model) for planning. Kind, resolution, effect and new baseline of each action come from `classify`, `resolve`, `effect` and `baseline_after`. So the model checks the code and not a copy, and it plans what `build_plan` plans. Entry 2 can also become a create, an update, a delete or an ignored entry on the other side, if an edit leaves no conflict.

An answer of the provider is `ok`, `refused`, `lost` (applied, no answer) or `dropped` (not applied, no answer).

| Promise | Meaning |
|---|---|
| `unsaved_send` | Nothing is sent before the state on disk names it |
| `unapproved` | Only changes of the plan of the last fresh start are sent |
| `duplicate` | No second record with the same name |
| `unseen` | A record is changed only as pinned |
| `two_open` | At most one applied change is unknown to the disk |
| `false_base` | A new baseline has the value that is in the saved vault |
| `stuck` | Without edits, an interrupted run can always go on |
| `again` | After a finished run without edits, a new run changes nothing |

Witnesses that must be violated: `never_finished`, `never_continued`, `never_adopted`, `never_updated`, `never_deleted`, `never_deleted_here`, `never_pushed_2`, `never_dropped_later`. The last one is a later change of a `same` run that gets its second call. Random runs can miss one: with a start that had only creates, no trace ever reached an update.

All models of this area are registered in `tests/checks/sync-run.json` and run through the check runner of the [contract](design-odin-migration.md#checks): `safe` exhaustively with Veil, witnesses and mutants with the Rust simulator. TLC is not used any more. A mutant or witness counts only with a reported violation, never by exit 1 alone.

| Mutant of the kernel | Promise that fails |
|---|---|
| Send without saving the state first | `unsaved_send` |
| Do not save after a confirmation | `two_open` |
| Finish before the vault is saved | `false_base` |
| Second send without looking (blind retry) | `unseen` |
| Second send before adopting the result | `duplicate`, `unseen` |
| Continue with any plan | `unapproved` |
| Never continue, which is Go's rule | `stuck` |
| Planner: `effect` ignores a `remote` rule | `unseen` |

Values stand for revisions. So a value that changes and changes back within one run is not modelled; the real pin holds the revision and detects it. Also not modelled: malformed records, the retry of reads, two processes (the lock model of the vault area), and the metadata upgrade, which has the crash tests above.

**Replay adapter**, `replay/sync_run/main.odin`. It drives the real `execute` on a temporary vault with a fixed key and an in-memory provider:

| Model | Implementation |
|---|---|
| `start(mode)` | Read the snapshot, build the push plan with the production planner, call `execute` with `--resume=mode`. Pass the rule `remote` for entry 2 as described below |
| `tick` | `hook.before` returns true. `reply` tells the provider what to do with the next change |
| `crash` | `hook.before` returns false |
| `edit_there` during a run | Applied inside `hook.before`, before it returns |
| `edit_here`, `edit_there`, `reset` between runs | Change vault or records; `sync_reset` for the checkpoint |

The adapter passes the rule as a user would who repeats a command. It keeps one flag, `rule_used`:

- Pass the rule for entry 2 if `build_plan` has a conflict for entry 2 or `rule_used` is set. Otherwise pass no rule.
- Set the flag when the rule was passed for a conflict and the run started. Clear it when a run finishes, after `reset` and after an edit of entry 2.

If the flag is set and there is no conflict, the production code must drop the rule as [settled](#settled-rules), with or without a checkpoint. This covers a crash directly after `Save_Vault` and a `remote` rule that deleted the vault entry (`never_deleted_here`). Do not ask `drop_settled` whether to pass the rule; then the test could not fail.

In all other cases a rule without a conflict is refused or ignored. That has its own tests and is no step of the model.

The hook holds the position in the trace: it compares, applies all `edit_there` steps, then takes one `tick` or `crash`. If the trace ends or shows another operation while the executor still runs, the replay fails. Compare `here`, `base`, `there`, `copies` and phase, actions (kind, resolution, both values) and confirmed count of `check` before each step and after each run. Read vault and state back from the files, not from memory.

Choose keys so that the order of the entry IDs is 0, 2, 1. Values 1 to 3 are three texts, 0 is absent. A record gets a new revision with each change, except that an edit back to an old value restores its revision. That is the abstraction of the model. The model has no start with an unresolved conflict; such a trace step does not occur.

Use traces of 40 steps from `quint run --max-samples 10000 --n-traces 800 --out-itf`. In the check file these are `samples` 10000, `traces` 800 and `steps` 40. With `KINKO_REPLAY_COVERAGE` set, the adapter must count applied creates, updates and deletes, local writes and deletions, dropped settled rules with and without a checkpoint and after a local deletion, continued and same runs, and fail if one of them is zero. A crash directly after `Save_Vault` that deleted entry 2, followed by a new start, may be missing in random traces: keep a fixed trace of it in `tests/regression` and replay it with the others. The kernel mutants above are `quint.mutants` with `kernel`. Run them also as `replay.mutants`, together with these in the executor: ignore `look` for the second create, leave the baseline out of the state after a confirmation, leave `sent` at 1 for all changes of a `same` run, and drop a rule only if its name equals the stored resolution. All must diverge. Three of them are rare in random traces: "finish before the vault is saved" showed up in 4 of 800, the blind retry in 2 of 800, and `sent` in 1 of 6,000. Keep a minimized trace for each of the three in `tests/regression` and replay them with the others.

### One-shot models

`specs/sync_send.qnt` and `specs/sync_receive.qnt` ([drafts](#one-shot-models-draft)) use the extracted kernel `specs/extracted/sync_one_shot.qnt`. The receiving one also plans with `specs/extracted/sync_kernel.qnt`. Other kinko processes edit the vault, revoke and change the password whenever the lock is free. A run can crash at every point. Each model has three entries, and one of them is not selected.

| Model | Promise | Meaning |
|---|---|---|
| send | `revoked`, `access` | At the first content the device is allowed and the password is the one that was entered |
| | `stale` | The content is the previewed one and is in the vault at that moment |
| | `outside` | An entry that was not selected never leaves |
| | `twice` | One run hands content over once at most |
| | `false_report` | "Nothing was sent" and "delivered" are true |
| receive | `dry`, `access` | No write in a dry run or after a password change |
| | `lost_edit` | The vault that is replaced is the one that was planned with |
| | `outside`, `deleted`, `invented` | Unselected entries stay, nothing is deleted, each new value was received |
| | `overwrite`, `partial` | A local value is replaced only with `remote`; the batch is applied as a whole |
| both | Lock | Held only from `commit` to `done`, or from the plan to the save |

Witnesses, each must be violated: `never_delivered`, `never_unclear`, `never_revoked`, `never_changed`, `never_unselected_edit`, `never_after`, `never_asked_twice` for send; `never_created`, `never_updated`, `never_skipped`, `never_edited_first`, `never_nothing`, `never_empty` for receive.

Three points where the models follow the code closely, because the replay compares each step:

- `ask` is possible in `held`, between `commit` and `done`. The answer there is always `Spent`. While the send holds the lock, no other process can, so `free` is true.
- `plan` keeps the lock and goes to `ready` only if the vault will change. Without a selected entry, with a conflict, in a dry run, and if everything is adopted or skipped, the run ends inside `plan`, because `execute` then has no `Save_Vault` step.
- `ended` says how a receiving run ended. A run that changes nothing still has to show that the vault holds what was received (`partial`).

| Mutant of the kernel | Model |
|---|---|
| `answer` without `spent`, `same_access`, `allowed` or `same_plan` (four) | send |
| `settle` believes any report without a release; believes "not started" after one | send |
| `next_turn` without `same_access`, `conflicts` or `dry_run` (three) | receive |

All nine break `safe`. `answer` without `locked`, and `next_turn` without `complete`, `deletes` or `writes_back`, were not tried here, because the models do not show their effect. Lean rejects them.

**Not modelled:** who may connect ([sync-iroh](design-odin-sync-iroh.md#quint-model-x20)), a send that waits while another send of the same vault runs, failed loads, and an `approve` that fails.

**Replay.** `replay/sync_send` and `replay/sync_receive` call the real `sync_direction` with the fake one-shot provider and a temporary vault. `replay/iroh_send` of sync-iroh does the same with the row of `iroh`, so all three test the same `commit` and `done`. The adapter walks the trace inside the callback of `send` or `receive`:

| Model | Real code |
|---|---|
| `start` | Call of `sync_direction` with the selector for entries 0 and 1, `--on-conflict` from `rule`, `--dry-run` from `dry` |
| `edit`, `password` | Vault or metadata changed on disk through the real lock and save procedures, from a second `storage.System` |
| `permit` | The key that the fake `approve` reads, changed in the config on disk in the same way |
| `ask(free)` | `offer.commit`. With `free = false` the adapter holds the lock through the second system. Compare the result with `last.got` by the table below, and `items` with `content` after `Release` |
| `first` | `offer.done`. Before it an edit must fail with 12 |
| `finish(reported)` | `send` returns this report as a fault class. Compare exit code and stdout with `told` |
| `lose` | `receive` returns a fault |
| `arrive` | The batch is ready inside `receive`, which has not returned yet. `edit`, `password` and `crash` steps that follow in stage `arrived` run there |
| `plan` | `receive` returns the batch. If the model goes to `ready`, the command must reach `Hook.before(.Save_Vault)`, and an edit must fail there with 12. If not, the command must end without this call |
| `save(saved)` | The hook returns true. For `saved = false` the rename of the vault fails |
| `crash` | `send` or `receive` returns a fault, output is ignored, and the adapter writes the lock file of a dead process if the model holds the lock. In `ready`, `Hook.before(.Save_Vault)` returns false |

`Hook.before` is also called for `Take` and `Finish`. The adapter returns true there and takes no trace step. After each step it compares vault and metadata on disk with the model.

| `last.got` | `Vault_Check`, code |
|---|---|
| `Release` | `Same`, none |
| `Spent` | `Failed`, 16 |
| `No_Lock` | `Failed`, 12 |
| `Other_Access` | `Failed`, 10 |
| `Revoked` | `Revoked`, none |
| `Changed` | `Changed`, 11 |

| `ended` | Exit code, output |
|---|---|
| `Lost` | Of the fault, no hint |
| `Refused` | 10, hint |
| `Empty` | 11 `None of the received secrets is selected. Nothing was changed.`, hint |
| `Conflict` | 15, preview, hint |
| `Shown` | 0, preview, hint |
| `Same` | 0, summary without a write, no hint |
| `Saved` | 0, summary, no hint |
| `Unsaved` | 13, no summary, hint |
| `Crashed` | Not compared |

The next trace step after an action that the adapter cannot take is an error, not a skip. Each adapter: 10,000 samples, 400 traces, 40 steps, seed 42. Coverage must show every action, every `Answer`, every `Sent`, every `Ended`, a second `ask` in `held` and in `started`, and an edit in each stage without the lock.

| Mutant of production code | Found by |
|---|---|
| `commit` ignores the result of `approve` | send |
| `commit` does not compare the digest | send |
| `push_batch` keeps the first snapshot open while waiting | send, the edit fails |
| `spent` is set in `done` and not in `commit` | send: a second `ask` in `held` gives 12 for the lock of its own process instead of 16, and `finish` in `held` says "Nothing was sent" |
| `done` leaves the snapshot open until `send` returns | send, the edit after `first` fails |
| `pull_batch` plans with the first snapshot | receive, `lost_edit` |
| `pull_batch` applies in a dry run | receive |
| `pull_batch` keeps actions without a received record | receive, `Empty` ends with 0 |

These adapters exist now and run with the mutants of `tests/checks/sync-run.json`.

The third iteration changes no model, kernel, adapter or theorem. The decoder gives the same `State`, the skipped hash compares a value with itself, and the benchmark and the count only observe. Memory, allocators and time are not part of the models; the tests above cover them. The replays `sync_plan`, `sync_run`, `sync_send` and `sync_receive` run the changed production code, so all four run again with their mutants, as do the proofs of `durable` and `one_shot` through the registered checks.

## Lean theorems

`proofs/SyncDurable.lean` imports `proofs/extracted/SyncDurable.lean`, made by `raven-ir extract-lean` ([draft](#lean-draft), checked).

| Theorem | Says |
|---|---|
| `send_needs_untouched` | A change is sent only if the record looks untouched, and at most twice |
| `doubt_stops` | A foreign or unreadable record always stops |
| `confirm_needs_result` | Adopting needs the intended result in a fresh read, and an earlier call |
| `send_is_prepared` | Before a send: the state names the plan, nothing is unsaved, the vault is saved |
| `finish_is_last` | The final state comes after all actions, all confirmations and the vault |
| `local_run_saves_once` | A run without remote change writes no intermediate checkpoint |
| `unfinished_is_protected` | An unfinished checkpoint is never replaced by an unrelated plan |
| `require_resumes` | `--resume=require` never starts a fresh run |
| `wait_is_bounded` | Each wait keeps delay, both budgets and attempts in their limits, with exact sums |
| `no_wait_keeps_clock`, `only_transient_waits`, `first_clock` | Nothing is counted that was not waited, permanent faults never wait, the start is valid |

`send_is_prepared` treats `opened` as given. For a provider without `Reread` the executor sets it at the start.

Mutants, each run against the proof file:

| Mutant | Rejected by |
|---|---|
| No cap on the delay; no command budget; no attempt limit; cap doubles without limit | `wait_is_bounded` |
| Retry permanent faults | `wait_is_bounded`, `only_transient_waits` |
| No limit on sends | `send_needs_untouched` |
| Confirm without a call | `confirm_needs_result` |
| Treat an unreadable record as untouched | `send_needs_untouched`, `doubt_stops` |
| Send before the state is saved | `send_is_prepared` |
| Finish before the vault is saved | `send_is_prepared`, `finish_is_last` |
| Ignore `never`; fresh start over an unfinished run | `unfinished_is_protected`, `require_resumes` |
| Budget test as `waited + delay > total` | Survives, because it is equivalent: with a valid policy the sum cannot wrap |

The tests also compare `next_retry` with Go's loop for the caps 500 ms to 60 s, all attempts, and the four sums above.

### One-shot theorems

`proofs/SyncOneShot.lean` imports `proofs/extracted/SyncOneShot.lean` ([draft](#one-shot-lean-draft), checked).

| Theorem | Says |
|---|---|
| `release_needs_all` | Content is released exactly if the send is unused and lock, access, permission and content all hold |
| `spent_is_final` | A used send is never released again |
| `not_started_is_true` | "Nothing was sent" is said exactly if nothing was released |
| `delivered_is_true` | "Delivered" needs a release and a confirmation |
| `apply_needs_all` | A batch is applied exactly if it is complete, the vault is locked and the same, and there is no deletion, no write back, no conflict and no dry run |
| `conflict_wins_over_preview` | A preview without conflicts comes only from a complete batch in a dry run |

| Mutant | Rejected by |
|---|---|
| `answer` without `spent` | `release_needs_all`, `spent_is_final` |
| `answer` without `locked`, `same_access`, `allowed` or `same_plan` | `release_needs_all` |
| `settle` believes a report without a release | `not_started_is_true`, `delivered_is_true` |
| `settle` believes "not started" after a release | `not_started_is_true` |
| `next_turn` without `writes_back`, `deletes` or `dry_run` | `apply_needs_all` |
| `next_turn` without `complete` | `apply_needs_all`, `conflict_wins_over_preview` |
| `next_turn` without `conflicts` | `conflict_wins_over_preview` |

## Benchmarks

Against `kinko-go.bin`, both with `-o:speed` or Go's release build, the same fake `bws` and the same temporary vault. One warm-up, 20 runs, median and peak memory:

| Case | Entries |
|---|---|
| `sync push`, nothing changed | 10, 1,000, 10,000 |
| `sync pull`, nothing changed | 10, 1,000, 10,000 |
| `sync pull`, all entries new | 10, 1,000 |
| `sync push`, all entries new | 10, 100 |
| `sync status --online --json` | 10, 1,000, 10,000 |

Measure the start of the fake alone and report it, because it dominates every case with many calls. Target: not slower than Go in any row, and less peak memory.

The fixture startup row measures the same release fake executable with `--version`. The 10,000-entry rows allow up to 1,800 seconds per command because the reference invokes the fake sequentially for setup and unchanged runs.

A push of n new entries saves the whole config n + 2 times, so its own work grows with the square of n. Go has the same growth. Each save costs a flush, which is far less than one `bws` call. Do not batch saves, because promise 3 depends on them.

### Limits of the store cases

In the [case format](design-odin-folder-archive.md#case-format) of folder-archive all 13 store cases get `peak_limit` 1.0. The three with 10,000 entries also get `limit` 1.0. The others keep their report without a limit. `lines` keeps counting calls and mutations.

```bash
mise run bench -- --cases tests/bench/sync-run.json --only sync-status-online-10000 --samples "$TMPDIR/status.json" --require-limits
mise run bench -- --cases tests/bench/sync-run.json --only sync-pull-unchanged-10000 --runs 10 --samples "$TMPDIR/pull.json" --require-limits
mise run bench -- --cases tests/bench/sync-run.json --only sync-push-unchanged-10000 --runs 10 --samples "$TMPDIR/push.json" --require-limits
```

One after the other. Push and pull take about 20 minutes each, nearly all of it in Go; ten rounds are the least that gives a verdict. Status takes one to two minutes. Run the remaining cases once with their 20 rounds. An `inconclusive` time is repeated once by name with `--runs 60`, or 20 for push and pull. If it stays so, X23 stays open.

### Config publications

A publication is a successful rename onto `config.v1.bin`. This check is separate and has no times. The release program contains nothing of it.

**Counting program.** `tests/fixture/counted_kinko/main.odin` wires the program like `src/main.odin`, with one difference: `sys.data` and `sys.fault` are an observer.

```odin
Seen :: struct { pending, refuse: bool, config: int } // refuse: only for the control below

observe :: proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
	s := cast(^Seen)data
	if s.pending && step == .Open_Dir do s.config += 1
	s.pending = step == .Rename && strings.has_suffix(path, "/" + storage.CONFIG_FILE)
	return 5 if s.pending && s.refuse else 0 // EIO
}
```

`Rename` alone would count attempts, because the hook runs before the call. `replace_step` opens the directory only after the rename has succeeded; after a failure the next step is another one. At the end the program prints `config publications N` as the last line on stderr, also after an error, and exits with the code of the command.

**Check.** `tests/parity/sync-run/check_publications.py --group small|large` takes the cases from `tests/bench/sync-run.json`, does their setup, restores `reset`, runs the command with the counting program and compares. The setup is not counted, because each process has its own counter. A vault write renames another file. `large` has the three cases with 10,000 entries, `small` the other ten. The three unchanged cases of one size have equal files and setup and share one root. The script fails if a store case has no row here, or a row no case:

| Cases | Odin, exact | Go, from the source |
|---|---:|---:|
| `sync-push-unchanged-{10,1000,10000}` | 1 | 1 |
| `sync-pull-unchanged-{10,1000,10000}` | 1 | 1 |
| `sync-pull-new-{10,1000}` | 1 | 1 |
| `sync-status-online-{10,1000,10000}` | 0 | 0 |
| `sync-push-new-10` | 12 | 13 |
| `sync-push-new-100` | 102 | 103 |

Both columns are in the script and in its output. The Go column is labelled `source-derived`: `executeSyncPlanV2` (`sync_executor_v2.go`, lines 84 to 134) saves before the first remote change, after each one and at the end, and `persistFullSyncState` (`sync_direction_v2_run.go`, line 185) once more. Nobody has measured it. The count must equal the first column and must not exceed the second.

**Negative control.** The script makes a `private_tree`, changes two places with `change`, builds the counting program there and requires that **every** case then fails with exactly one publication more:

| File | Change |
|---|---|
| `src/sync/run/executor.odin`, `case .Finish` | `if err.kind == .None do err = write_run_state(w, x.changes[:x.at], .Complete, x.confirmed[:x.at])` after the same call |
| `src/sync/run/handlers.odin`, `sync_status` | `if err = save_entry(h, &s, s.state_key, s.stored.text, a); err.kind != .None do return err` after the check of `status_err` |

**Building the mutant.** The two groups may run at the same time, and the runner gives both the same `ODIN_BUILD_ROOT`. `oracle.Root.run` accepts only programs below `oracle.output_root()`, and the private tree is not there. So each process makes its own directory below the output root and passes it to the build alone:

```python
signal.signal(signal.SIGTERM, terminated)  # SystemExit, so that both directories are removed
top = oracle.output_root()
top.mkdir(parents=True, exist_ok=True)
with private_tree(ROOT) as private, \
        tempfile.TemporaryDirectory(dir=top, prefix="counted-kinko-mutant-") as out:
    for mutant in MUTANTS:
        change(private, [private / mutant["file"]], mutant)
    program = build_program({"package": "tests/fixture/counted_kinko"}, private,
                            env=dict(os.environ, ODIN_BUILD_ROOT=out))
    run_cases(program)
```

`os.environ` keeps its `ODIN_BUILD_ROOT`; otherwise `output_root()` would move and `fake_bws` would be refused. `private_tree` copies `src` and `tests/fixture`, so the relative imports of the counting program reach the changed `src`. The unchanged program comes from `oracle.build("counted_kinko")`. The roots of the cases are temporary directories too.

This was tried with `src/main.odin` in the place of the fixture and one change in `executor.odin`: two processes at once built in about 3 s each into different directories, `_program` accepted both and both ran. After SIGTERM during a third one nothing was left.

The script starts no Go program, prints no omission line and does the same in vector mode.

New pushes then have 13 and 103, equal to Go. They must fail all the same, so a check of the ceiling alone is not enough.

A second control sets `KINKO_TEST_FAIL_RENAME=1` for the command of `sync-push-unchanged-10`. The counting program then sets `refuse`. Required: exit code not 0 and count 0, although the rename was attempted. The number and place of saves before a change, after each action and at the end are checked by the existing crash and fault tests, which stay.

### One-shot commit

One-shot transfers have no Go value to compare with. The program `tests/bench/sync-run` (`bench_sync_run`) measures them inside one process with the fake one-shot provider, so without network and password derivation. Values have 1 KiB:

| Case | Entries | Report |
|---|---|---|
| Push: login done until `send` is called | 10, 1,000, 10,000 | median, peak memory |
| Push: start of `commit` until it returns | 10, 1,000, 10,000 | the phases and [bounds](#time-under-the-lock-x25) below |
| Pull: end of `receive` until exit, all new | 10, 1,000, 10,000 | median, peak memory, vault writes (1) |

`push-commit` finds the phases without a change in `src`:

| Phase ends | Seen by |
|---|---|
| Lock taken | First `Open` of `meta.v1.json` in `sys.fault` |
| Access compared | First `Open` of `vault.v1.bin` |
| Loaded, approved | Entry and return of the `approve` callback |
| Plan and digest done | Last call of `put_identity`, through a copy of the `Format` table that notes the time and calls the original |
| Items built | Return of `commit` |

Labels, each for N = 10, 1,000 and 10,000, in nanoseconds and at least 1:

| Label | Value |
|---|---|
| `push-commit-N`, `load-plan-N` | As before. `load-plan-N` stays the separate load plus plan after the commit |
| `commit-lock-N`, `commit-access-N`, `commit-load-N`, `commit-approve-N`, `commit-plan-N`, `commit-items-N` | The phases |
| `commit-fixed-N` | Lock and access |
| `commit-work-N` | Load and plan inside the commit |
| `lock-held-N` | From `Create` of the lock file until `done` has returned |
| `durable-file-N` | A plain file with the bytes of the lock file: create exclusively in the same directory, write, `F_FULLFSYNC` (Linux `fsync`), before close and removal |
| `commit-cpu-N`, `load-plan-cpu-N` | `posix.clock_gettime(.THREAD_CPUTIME_ID)` around the first two |

The program also counts, and exits 1 on a difference: `commit` and the separate load plus plan each open metadata, vault and config exactly once and call `put_identity` equally often. So work that is done twice inside load or plan cannot hide in `commit-work-N`.

```json
{"name": "sync-one-shot-push-commit", "program": "bench_sync_run",
 "compare": [
  {"name": "work-10", "of": "push-commit-10", "minus": "commit-fixed-10", "to": "commit-work-10", "limit": 1.2},
  {"name": "delay-10", "of": "push-commit-10", "to": "commit-work-10", "limit": 1.2,
   "allowance_ns": 2000000, "allowance_reason": "One durable lock and the access check; about two hardware flushes"},
  {"name": "lock-10", "of": "commit-lock-10", "to": "durable-file-10", "limit": 1.5},
  {"name": "first-10", "of": "push-commit-10", "to": "load-plan-10",
   "no_limit": "First target. One hardware flush is longer than this load and plan"},
  {"name": "first-10000", "of": "push-commit-10000", "to": "load-plan-10000", "limit": 1.2, "advisory": true},
  {"name": "first-cpu-10000", "of": "commit-cpu-10000", "to": "load-plan-cpu-10000", "limit": 1.2}]}
```

Shortened: `labels`, `no_reference` and the other fields of a program case stay. 1,000 entries have `work`, `delay` and `first` like 10. 10,000 have `work` and the two shown. `lock` has a limit only at 10; at 1,000 and 10,000 it is `no_limit`, because writeback of other data makes single flushes long.

**The gate for large inputs.** The first target stays for 10,000 entries with its old definition. In wall time it fails if it is `above`. On a host that swaps, wall time alone is often `inconclusive` for any number of blocks, so the same comparison in CPU time must be `within`. CPU time does not see waiting, but after the lock `commit` waits only for reads of cached files, and `work-10000` measures those in wall time.

Run 20 processes, about 30 s:

```bash
mise run bench -- --cases tests/bench/sync-run.json --only sync-one-shot-push-commit --samples "$TMPDIR/commit.json" --require-limits
```

An `inconclusive` one is repeated once with `--runs 60`. X25 closes when the command exits 0. Record load, medians, intervals, `lock-held-N` and the first ratios for all three sizes in the matrix, next to 10.743 and 1.492 of I171.

## Shared interfaces

### Offered

| To | Interface |
|---|---|
| cli-delivery | `Host`, the handlers of the seven commands (push and pull share one), option structs, `parse_retry`, `parse_resume`, `parse_progress`. `Services.sync_direction` has the type of `sync_direction` |
| bws | `doctor_host` with `Doctor_Host`; `random` and `random_data` are those of `env.sys`. `run_legacy_engine` is not needed |
| sync-iroh | `Exchange`, `Offer`, `Approve`, `Private`, `Vault_Check` with [their rules](#neutral-interface), the [errors of `commit`](#push), refusal of [options](#options), all [output](#output) except the provider's own notes on stderr. sync-iroh calls neither `build_plan` nor `execute`. The engine's `Offer` is private to `src/sync/run`; there is no constructor for it. [`replay/iroh_send`](design-odin-sync-iroh.md#replay) gets the real one by a call of `sync_direction` with its own provider table, and finds its trace through `Host.runner.data`, which `settings_of` copies into `Settings.runner` |
| cli-delivery | `Given`, `Descriptor.exchange` |
| sync-plan | [Lifetimes](#two-kinds-of-memory) of `Stored` and `State`; the `_with` forms for tests. This section replaces what the sync-plan design says about the memory of `open_state` and `read_state` |
| foundation, all areas | `gostd.json_outline` |
| verification | Consent to replace `tests/parity/sync-run/check_witnesses.py` by `holds` entries, as its document proposes. The three properties and their guards must stay, each still checked exhaustively |
| all sync tests | In-memory provider with scripted answers in `tests/fixture/sync_engine`, crash hook, `tests/vectors/sync-run/` |

### Needed

| From | Need |
|---|---|
| sync-plan | `Format` as in the [contract](design-odin-migration.md#sync-planning-and-execution): `State.notice`, `in_boundary`, `survey`, `check_prune_pin`, `infer_context` with a context, `Edit.disown`, `observe` for one record, `intended_*` for every `Write_Remote`. All of these are now in that design |
| sync-plan | `tests/fixture/sync_plan/peer_format.odin` with `peer_record(id: model.Identity, value: string, a: mem.Allocator) -> model.Record`. `observe` finds the identity in such a record. Where it is stored is private to the format and its providers. The fake provider with `Write` uses it in `create` and `update` |
| sync-iroh | **`verify_password` passes a growing `virtual.Arena` of its own to `verify_password_in` and destroys it before it returns.** Settled, its [document](design-odin-sync-iroh.md#password-check) now says so. Reason and numbers under [What else the peak needs](#what-else-the-peak-needs). A failed `arena_init_growing` is `Unreadable` with `fault.out_of_memory()`. Its tests of `verify_password_in` stay as they are. The `peak_limit` of `sync-status-online-10000` guards the return to the system: with the heap Odin's peak is about that of Go |
| sync-iroh | The sized read and the borrowed envelope, before X23 and X25 are measured. The two loads and the order in `prepare_send`, `push_batch`, `commit_batch` and `done_batch` stay as its document asks |
| folder-archive | In the case format: `minus` is subtracted from `of` only, not from `to`. `no_limit` is allowed together with `to`. `allowance_ns`, `advisory`, `peak_limit`, `limit`, `--only`, `--runs`, `--samples`, `--require-limits` as designed there. Without them the bounds here cannot be enforced |
| verification | The registrations under [Work packages](#work-packages-of-the-third-iteration). The two groups of `check_publications.py` are light scripts that need `counted_kinko` and `fake_bws` and may run side by side, each with its [own directory](#config-publications) for the mutant. `build_program`, `change` and `private_tree` stay importable from `package_checks` |
| sync-iroh | A row with `exchange`, `Format` without state, stable `boundary.identity`, an `approve` that returns the error of `Private.read` and of its decoder, fault classes and the use of `done` as in [the rules](#neutral-interface), and the [differences](#differences-from-the-proposal-of-sync-iroh). `vault.open_value(dek, key, sealed, out)` in `src/vault/sealed.odin`, which `Private.read` calls only for a value that is not empty |
| cli-delivery | `Direction_Options.given`, filled with `flag_changed`. `PROVIDERS` with both rows. T48 and the dispatch tests expect the text of deviation 20 |
| verification | Import row for `src/sync/run/one_shot` and `one_shot` for `src/sync/run`; both one-shot models, proofs and adapters in `tests/checks/sync-run.json`; the vendor term `iroh` for `src/sync` in `tests/repository_policy.py` |
| bws | `Mutation.identity`; empty state keys; `Descriptor.exchange` false and `Provider.exchange` empty, so the row needs no edit |
| bws | `Provider`, `Fault.class`, `retryable`, `outcome_unknown`, `retry_after_s`, `require`, `choose`, `check_foreign_args`, `Descriptor.open`. `create` and `update` return exactly one record |
| vault | Lock, load and save with `Replace_Outcome`, `put_secret`, `remove_secret`, `find_scope`, `remove_scope`, `remove_profile`, `System` with faults. From foundation: `fault.is_path_error`, `gostd`. `save_config` only reads its `Config`, so a value that borrows its strings is allowed |
| session-admin | `verify_password`, `input.Line_Reader`, `secret.Secret`, the in-memory store |
| cli-delivery | Option structs filled as in its forwarding table; `app.write`; `gostd.format_duration` |

### Work packages of the third iteration

| Package | Writes | After |
|---|---|---|
| `state-memory` (A8) | `src/gostd/json_parse.odin`, `src/bws/format/{scratch,state_v1,state_v2,checkpoint,note,name,format}.odin`, `tests/parity/foundation/json_outline_test.odin`, `tests/parity/sync-plan/{state_memory_test.odin,sync_state_v2_test.odin,sync_state_test.odin,sync_scope_test.odin,sync_plan_test.odin,test_memory_mutants.py}`, `tests/checks/sync-plan.json` | contract |
| `sync-evidence-3` (A10, X25) | `src/sync/run/{remote,batch_send}.odin`, `tests/fixture/counted_kinko/main.odin`, `tests/parity/sync-run/{check_publications.py,batch_send_test.odin,sync_executor_resume_test.odin}`, `tests/bench/sync-run/main.odin`, `tests/bench/sync-run.json`, `tests/checks/sync-run.json` | `archive-timing`, which writes `scripts/bench.py`, and `state-memory` |
| `final-evidence` | The measurements of X23 and X25 on the final tree, see the [contract](design-odin-migration.md#work-packages-of-iteration-3) | both, and `vault-memory` of sync-iroh |

- The test for the [order of the reads](design-odin-sync-iroh.md#order-of-the-reads) belongs to `peer-memory` of sync-iroh, in `tests/parity/iroh-transfer/read_order_test.odin`. No package here writes it.
- `tests/checks/sync-run.json` gets the program `counted_kinko` with package `tests/fixture/counted_kinko`, the same package under `check` and in the arguments of `.agents/odin-safety/check.py`, and the script once for each group. `tests/checks/sync-plan.json` gets `test_memory_mutants.py`.
- `sync_scope_test.odin` and `sync_plan_test.odin` only pass the new `scratch` argument of `check_scopes_with_hash`. Their cases stay as they are.
- No import between packages under `src` changes. `tests/import_rules.json` has no rows for fixtures and stays as it is.
- Changing an existing signature or a file outside this list goes through the contract step.

## Usage Examples

```sh
# Temporary vault, real HOME, fake bws.
dir=$(mktemp -d)
k="kinko --kinko-dir $dir/data --config $dir/bootstrap.toml"

$k sync push --provider=bws --project-id P --dry-run --json
$k sync push --provider=bws --project-id P --bws-transport=cli-legacy --allow-secret-argv

# After an interruption: the same command goes on.
$k sync push --provider=bws --project-id P --bws-transport=cli-legacy --allow-secret-argv

# Insist on going on, or give the unfinished run up.
$k sync push --provider=bws --project-id P --resume=require
$k sync reset --checkpoint --yes
```

## References

- [Migration constraints](../../.riela/workflows/kinko-odin-migration/CONSTRAINTS.md), [parity matrix](../../impl-plans/completed/odin-migration-parity.md)
- [sync-plan](design-odin-sync-plan.md), [bws](design-odin-bws.md), [cli-delivery](design-odin-cli-delivery.md), [vault](design-odin-vault.md), [session-admin](design-odin-session-admin.md)
- [Go design of BWS sync](design-bws-sync.md), "Operational Completion Contract"
- `.agents/skills/odin-coding/SKILL.md`, `.agents/odin-safety/GUIDE.md`, `.agents/skills/raven-ir/SKILL.md`

## Appendix: checked drafts

These files were checked together, as described under [What was confirmed](#what-was-confirmed). Copy them, then change them only with their checks.

### Kernel

`src/sync/run/durable/durable.odin`

```odin
package durable

// Pure decisions of the sync executor. No imports, no strings, no pointers.

// ---- Start of a run ----

Stored  :: enum u8 { None, Prepared, Executing, Complete } // checkpoint found in the state
Resume  :: enum u8 { Auto, Require, Never }
Start   :: enum u8 { Fresh, Same_Plan, Continue, No_Checkpoint, Superseded, Must_Reset, Other_Plan }

// same: the stored plan is the plan just built. continues: every change that the new plan
// makes is an unconfirmed action of the stored plan.
choose_start :: proc(stored: Stored, mode: Resume, same, continues: bool) -> Start {
	if stored == .None {
		if mode == .Require { return .No_Checkpoint }
		return .Fresh
	}
	if stored == .Complete && !same {
		if mode == .Require { return .Superseded }
		return .Fresh
	}
	if mode == .Never { return .Must_Reset }
	if same { return .Same_Plan }
	if continues { return .Continue }
	return .Other_Plan
}

// ---- One change on the other side ----

Change :: enum u8 { Create, Update, Delete }
Look   :: enum u8 { Absent, Pinned, Intended, Other, Unknown } // what a fresh read shows
Move   :: enum u8 { Send, Confirm, Stop }

// sent: how often the change was sent, or may have been sent, without a clear answer.
next_move :: proc(change: Change, look: Look, sent: u8) -> Move {
	untouched := look == .Pinned
	applied := look == .Intended
	if change == .Create { untouched = look == .Absent }
	if change == .Delete { applied = look == .Absent }
	if sent > 0 && applied { return .Confirm }
	if sent < 2 && untouched { return .Send }
	return .Stop
}

// ---- Order of durable steps ----

Do :: enum u8 { Save_Vault, Save_State, Send, Take, Finish }

Run :: struct {
	left:         bool, // actions remain
	remote_next:  bool, // the next action changes the other side
	local_staged: bool, // the working vault has changes
	vault_saved:  bool,
	opened:       bool, // the state on disk names this plan as executing
	unsaved:      bool, // a confirmed change on the other side is not on disk yet
}

next_do :: proc(r: Run) -> Do {
	if r.unsaved { return .Save_State }
	if r.left && !r.remote_next { return .Take }
	if r.local_staged && !r.vault_saved { return .Save_Vault }
	if !r.left { return .Finish }
	if !r.opened { return .Save_State }
	return .Send
}

// ---- Retry of reads. Times are nanoseconds. ----

MAX_RETRIES   :: u32(10)
MAX_DELAY     :: u64(60_000_000_000)
GLOBAL_BUDGET :: u64(300_000_000_000)

Policy  :: struct { retries: u32, initial, max_delay, total: u64 }
Clock   :: struct { attempt: u32, cap, waited, waited_all: u64 }
Verdict :: enum u8 { Wait, Give_Up, Exhausted }
Retry   :: struct { verdict: Verdict, delay: u64, clock: Clock }

valid_policy :: proc(p: Policy) -> bool {
	return p.retries <= MAX_RETRIES && p.initial > 0 && p.initial <= p.max_delay &&
		p.max_delay <= MAX_DELAY && p.total > 0 && p.total <= GLOBAL_BUDGET
}

// jitter is drawn from 0..=c.cap. waited_all is shared by all reads of a command.
next_retry :: proc(p: Policy, c: Clock, transient: bool, jitter, retry_after: u64) -> Retry {
	r := Retry{.Give_Up, 0, c}
	if !transient || c.attempt >= p.retries { return r }
	delay := jitter
	if retry_after > delay { delay = retry_after }
	if delay > p.max_delay { delay = p.max_delay }
	if c.waited > p.total || delay > p.total - c.waited ||
	   c.waited_all > GLOBAL_BUDGET || delay > GLOBAL_BUDGET - c.waited_all {
		r.verdict = .Exhausted
		return r
	}
	r.verdict = .Wait
	r.delay = delay
	r.clock.attempt = c.attempt + 1
	r.clock.waited = c.waited + delay
	r.clock.waited_all = c.waited_all + delay
	r.clock.cap = p.max_delay
	if c.cap <= p.max_delay / 2 { r.clock.cap = c.cap * 2 }
	return r
}
```

### Lean draft

`proofs/SyncDurable.lean`

```lean
import proofs.extracted.SyncDurable
open Durable

/-- A change is sent only while the record still looks as planned, and never a third time. -/
theorem send_needs_untouched (c : Change) (l : Look) (n : UInt8) (h : next_move c l n = .Send) :
    n < 2 ∧ ((c = .Create ∧ l = .Absent) ∨ (c ≠ .Create ∧ l = .Pinned)) := by
  revert h
  cases c <;> cases l <;> simp only [next_move, Id.run, pure] <;> repeat' split
  all_goals simp_all

/-- An unknown or foreign record always stops the run. -/
theorem doubt_stops (c : Change) (l : Look) (n : UInt8) (h : l = .Other ∨ l = .Unknown) :
    next_move c l n = .Stop := by
  rcases h with rfl | rfl <;> cases c <;> simp [next_move, Id.run, pure]

/-- A confirmation without an answer needs the intended result in a fresh read, after a send. -/
theorem confirm_needs_result (c : Change) (l : Look) (n : UInt8) (h : next_move c l n = .Confirm) :
    n > 0 ∧ ((c = .Delete ∧ l = .Absent) ∨ (c ≠ .Delete ∧ l = .Intended)) := by
  revert h
  cases c <;> cases l <;> simp only [next_move, Id.run, pure] <;> repeat' split
  all_goals simp_all

/-- Before a send, the state on disk names the plan, every earlier change is on disk, and the vault is saved. -/
theorem send_is_prepared (r : Run) (h : next_do r = .Send) :
    r.opened = true ∧ r.unsaved = false ∧ (r.local_staged = true → r.vault_saved = true) ∧ r.left = true ∧ r.remote_next = true := by
  rcases r with ⟨a, b, c, d, e, f⟩
  revert h
  cases a <;> cases b <;> cases c <;> cases d <;> cases e <;> cases f <;> decide

/-- The final state is written only after the vault, and only when no action is left. -/
theorem finish_is_last (r : Run) (h : next_do r = .Finish) :
    r.left = false ∧ r.unsaved = false ∧ (r.local_staged = true → r.vault_saved = true) := by
  rcases r with ⟨a, b, c, d, e, f⟩
  revert h
  cases a <;> cases b <;> cases c <;> cases d <;> cases e <;> cases f <;> decide

/-- A run that changes nothing on the other side never writes a checkpoint in between. -/
theorem local_run_saves_once (r : Run) (h : r.unsaved = false) (l : r.left = true → r.remote_next = false) :
    next_do r ≠ .Save_State ∧ next_do r ≠ .Send := by
  rcases r with ⟨a, b, c, d, e, f⟩
  revert h l
  cases a <;> cases b <;> cases c <;> cases d <;> cases e <;> cases f <;> decide

/-- An unfinished checkpoint is never replaced silently: the run is the same plan, a part of it, or refused. -/
theorem unfinished_is_protected (s : Stored) (m : Resume) (same cont : Bool)
    (h : s = .Prepared ∨ s = .Executing) :
    choose_start s m same cont ≠ .Fresh ∧ (choose_start s m same cont = .Same_Plan → same = true) ∧
    (choose_start s m same cont = .Continue → cont = true) ∧
    (m = .Never → choose_start s m same cont = .Must_Reset) := by
  rcases h with rfl | rfl <;> cases m <;> cases same <;> cases cont <;> decide

/-- `require` never starts a fresh run. -/
theorem require_resumes (s : Stored) (same cont : Bool) : choose_start s .Require same cont ≠ .Fresh := by
  cases s <;> cases same <;> cases cont <;> decide

/-- What the retry clock keeps: all waiting is inside both budgets and the attempts are bounded. -/
def InBudget (p : Policy) (c : Clock) : Prop :=
  c.attempt ≤ p.retries ∧ c.cap ≤ p.max_delay ∧ c.waited ≤ p.total ∧ c.waited_all ≤ GLOBAL_BUDGET

/-- One wait: exact sums, no wrap around, delay inside its limits. -/
theorem wait_is_bounded (p : Policy) (c : Clock) (t : Bool) (j a : UInt64)
    (v : valid_policy p = true) (i : InBudget p c) (h : (next_retry p c t j a).verdict = .Wait) :
    let r := next_retry p c t j a
    t = true ∧ InBudget p r.clock ∧ r.delay ≤ p.max_delay ∧ r.delay ≤ MAX_DELAY ∧
    r.clock.attempt.toNat = c.attempt.toNat + 1 ∧
    r.clock.waited.toNat = c.waited.toNat + r.delay.toNat ∧
    r.clock.waited_all.toNat = c.waited_all.toNat + r.delay.toNat := by
  rcases p with ⟨retries, initial, max_delay, total⟩
  rcases c with ⟨attempt, cap, waited, waited_all⟩
  simp only [valid_policy, Id.run, pure, Bool.and_eq_true, decide_eq_true_eq] at v
  simp only [InBudget, GLOBAL_BUDGET] at i
  revert h
  simp only [next_retry, Id.run, pure, InBudget, GLOBAL_BUDGET, MAX_DELAY]
  repeat' split
  all_goals simp_all [UInt64.le_iff_toNat_le, UInt64.lt_iff_toNat_lt, UInt32.le_iff_toNat_le,
    UInt64.toNat_add, UInt64.toNat_mul, UInt64.toNat_div, UInt32.toNat_add]
  all_goals omega

/-- Without a wait nothing changes, so an error can report the time that was really waited. -/
theorem no_wait_keeps_clock (p : Policy) (c : Clock) (t : Bool) (j a : UInt64)
    (h : (next_retry p c t j a).verdict ≠ .Wait) : (next_retry p c t j a).clock = c := by
  revert h
  simp only [next_retry, Id.run, pure]
  repeat' split
  all_goals simp_all

/-- Only a transient failure of a read waits, at most `retries` times. -/
theorem only_transient_waits (p : Policy) (c : Clock) (j a : UInt64) :
    (next_retry p c false j a).verdict = .Give_Up := by
  simp [next_retry, Id.run, pure]

/-- The first clock of a read satisfies the invariant. -/
theorem first_clock (p : Policy) (w : UInt64) (v : valid_policy p = true) (g : w ≤ GLOBAL_BUDGET) :
    InBudget p ⟨0, p.initial, 0, w⟩ := by
  rcases p with ⟨retries, initial, max_delay, total⟩
  simp only [valid_policy, Id.run, pure, Bool.and_eq_true, decide_eq_true_eq] at v
  simp_all [InBudget, UInt64.le_iff_toNat_le, UInt32.le_iff_toNat_le]
```

### Quint draft

`specs/sync_run.qnt`

```quint
// A sync run that can crash after every step. Decisions come from the two extracted Odin kernels.
module sync_run {
  import durable.* from "./extracted/sync_durable" // module name = Odin package
  import sync_kernel as K from "./extracted/sync_kernel"

  // Every run is a push. A conflict of entry 2 is resolved with `remote`, a conflict of another entry blocks the start.
  // An action is identified by its entry, its kind, its resolution and both values seen while planning.
  type Act = { e: int, kind: K::Kind, by: K::Resolution, here: int, there: int }
  type Check = { phase: Stored, acts: List[Act], done: int }
  type Mem = {
    on: bool, acts: List[Act], at: int, sent: int, first: int,
    staged: bool, vault: int -> int, base: int -> int,
    vault_saved: bool, opened: bool, unsaved: bool,
  }
  type Step = { op: str, e: int, v: int, mode: Resume, reply: str }

  val E = Set(0, 1, 2)
  val ZERO = Map(0 -> 0, 1 -> 0, 2 -> 0)
  val NO_CHECK: Check = { phase: Stored_None, acts: [], done: 0 }
  val OFF: Mem = { on: false, acts: [], at: 0, sent: 0, first: 0, staged: false, vault: ZERO, base: ZERO,
    vault_saved: false, opened: false, unsaved: false }
  val INIT: Step = { op: "init", e: 0, v: 0, mode: Resume_Auto, reply: "" }
  val MAX_EDITS = 2
  val MAX_RUNS = 3

  // Disk
  var here: int -> int     // vault, 0 = absent
  var base: int -> int     // stored baseline, 0 = none
  var check: Check
  // Other side
  var there: int -> int
  var copies: int -> int   // records with this name
  // Process
  var mem: Mem
  // Bounds, ghosts, replay input
  var edits: int
  var runs: int
  var approved: Set[Act]   // plan of the last fresh start
  var quiet: bool          // nobody edited since the last fresh start
  var settled: bool        // the last run finished and nobody edited since it started
  var open: Set[int]       // applied changes that the disk does not know as confirmed
  var bad: Set[str]
  var last: Step

  // Never synchronized: two creates. Synchronized before: an update and a delete.
  action init = {
    nondet synced = Set(false, true).oneOf()
    val t = if (synced) Map(0 -> 1, 1 -> 1, 2 -> 2) else Map(0 -> 0, 1 -> 0, 2 -> 2)
    all {
      here' = if (synced) Map(0 -> 2, 1 -> 0, 2 -> 1) else Map(0 -> 1, 1 -> 1, 2 -> 1), there' = t,
      base' = if (synced) Map(0 -> 1, 1 -> 1, 2 -> 1) else ZERO,
      copies' = E.mapBy(e => if (t.get(e) == 0) 0 else 1), check' = NO_CHECK, mem' = OFF, edits' = 0, runs' = 0,
      approved' = Set(), quiet' = false, settled' = false, open' = Set(), bad' = Set(), last' = INIT,
    }
  }

  // What build_plan and resolve_conflicts do. A value stands for its revision.
  def plan(e: int): Act = {
    val h = here.get(e)
    val t = there.get(e)
    val b = base.get(e)
    val k = K::classify(K::Side_Remote, { has_local: h != 0, has_remote: t != 0, has_base: b != 0,
      same_value: h == t, local_as_base: h == b, same_revision: t == b }).ret.kind
    val r = K::resolve(K::Resolution_Remote, h != 0, t != 0, b != 0).ret
    if (k == K::Kind_Conflict and e == 2) { e: e, kind: r.kind, by: r.resolution, here: h, there: t }
    else { e: e, kind: k, by: K::Resolution_None, here: h, there: t }
  }
  def effect_of(a: Act): K::Effect = K::effect(K::Side_Remote, a.kind, a.by).ret
  def remote_change(a: Act): bool = effect_of(a).in(Set(K::Effect_Write_Remote, K::Effect_Delete_Remote))
  def local_change(a: Act): bool = effect_of(a).in(Set(K::Effect_Write_Local, K::Effect_Delete_Local))
  def changes(a: Act): bool = remote_change(a) or local_change(a)
  // The baselines after an action. A recorded one has the value that both sides have now.
  def recorded(b: int -> int, a: Act): int -> int = {
    val w = K::baseline_after(a.kind, effect_of(a), a.there != 0).ret
    if (w == K::Baseline_Keep) b
    else if (w == K::Baseline_Record) b.set(a.e, if (remote_change(a)) a.here else a.there)
    else b.set(a.e, 0)
  }

  action start(mode: Resume): bool = {
    val acts = [plan(0), plan(2), plan(1)]
    val same = check.phase != Stored_None and check.acts == acts
    val rest = check.acts.indices().filter(i => i >= check.done).map(i => check.acts[i])
    val continues = acts.indices().forall(i => changes(acts[i]) implies acts[i].in(rest))
    val s = choose_start(check.phase, mode, same, continues).ret
    val go = s.in(Set(Start_Fresh, Start_Same_Plan, Start_Continue))
    val first = if (s == Start_Same_Plan) 1 else 0
    val news = Set(
      if (quiet and s == Start_Other_Plan) "stuck" else "",
      if (settled and acts.indices().exists(i => changes(acts[i]))) "again" else "",
    ).exclude(Set(""))
    all {
      not(mem.on), runs < MAX_RUNS, runs' = runs + 1,
      acts.indices().forall(i => acts[i].kind != K::Kind_Conflict),
      last' = { ...INIT, op: "start", mode: mode },
      mem' = if (not(go)) OFF else {
        on: true, acts: acts, at: if (s == Start_Same_Plan) check.done else 0, sent: first, first: first,
        staged: local_change(acts[1]),
        vault: if (local_change(acts[1])) here.set(2, there.get(2)) else here,
        base: base, vault_saved: false, opened: s == Start_Same_Plan and check.phase == Stored_Executing, unsaved: false,
      },
      approved' = if (s == Start_Fresh) acts.indices().map(i => acts[i]) else approved,
      quiet' = if (s == Start_Fresh) true else quiet, settled' = false,
      bad' = bad.union(news),
      here' = here, there' = there, base' = base, copies' = copies, check' = check, edits' = edits, open' = open,
    }
  }

  // Everything that can follow from one step of the executor.
  def act: Act = mem.acts[mem.at]
  def todo: Do = next_do({
    left: mem.at < 3, remote_next: if (mem.at < 3) remote_change(act) else false,
    local_staged: mem.staged, vault_saved: mem.vault_saved, opened: mem.opened, unsaved: mem.unsaved }).ret
  def look: Look = {
    val t = there.get(act.e)
    if (copies.get(act.e) > 1) Look_Other else if (t == 0) Look_Absent else if (t == act.there) Look_Pinned
    else if (t == act.here) Look_Intended else Look_Other
  }
  def change: Change = if (act.kind == K::Kind_Create) Change_Create else if (act.kind == K::Kind_Update) Change_Update else Change_Delete
  // The next action. After a change on the other side, `sent` is 0: the next one was never sent before.
  def forward(remote: bool): Mem =
    { ...mem, at: mem.at + 1, sent: if (remote) 0 else mem.sent, base: recorded(mem.base, act), unsaved: remote }

  action save_vault = all {
    mem.on, todo == Do_Save_Vault, last' = { ...INIT, op: "tick" },
    here' = mem.vault, mem' = { ...mem, vault_saved: true },
    there' = there, base' = base, copies' = copies, check' = check, edits' = edits, runs' = runs,
    approved' = approved, quiet' = quiet, settled' = settled, open' = open, bad' = bad,
  }
  action save_state = {
    val end = todo == Do_Finish
    val lie = E.exists(e => mem.base.get(e) != base.get(e) and mem.base.get(e) != here.get(e))
    all {
      mem.on, todo.in(Set(Do_Save_State, Do_Finish)), last' = { ...INIT, op: "tick" },
      base' = mem.base,
      check' = { phase: if (end) Stored_Complete else Stored_Executing, acts: mem.acts, done: mem.at },
      mem' = if (end) OFF else { ...mem, opened: true, unsaved: false },
      open' = Set(), bad' = if (lie) bad.union(Set("false_base")) else bad,
      here' = here, there' = there, copies' = copies, edits' = edits, runs' = runs, approved' = approved, quiet' = quiet,
      settled' = (end and quiet),
    }
  }
  action take = all {
    mem.on, todo == Do_Take, last' = { ...INIT, op: "tick" }, mem' = forward(false),
    here' = here, there' = there, base' = base, copies' = copies, check' = check, edits' = edits, runs' = runs,
    approved' = approved, quiet' = quiet, settled' = settled, open' = open, bad' = bad,
  }
  // reply: ok, refused (not applied), lost (applied, no answer), dropped (not applied, no answer)
  action send(reply: str): bool = {
    val m = next_move(change, look, mem.sent).ret
    val applied = m == Move_Send and reply.in(Set("ok", "lost"))
    val news = if (not(applied)) Set() else Set(
      if (check.phase != Stored_Executing or not(act.in(check.acts.indices().map(i => check.acts[i])))) "unsaved_send" else "",
      if (not(act.in(approved))) "unapproved" else "",
      if (act.kind == K::Kind_Create and copies.get(act.e) > 0) "duplicate" else "",
      if (there.get(act.e) != act.there) "unseen" else "",
      if (open.exclude(Set(act.e)) != Set()) "two_open" else "",
    ).exclude(Set(""))
    val confirmed = forward(true)
    all {
      mem.on, todo == Do_Send, last' = { ...INIT, op: "tick", reply: reply },
      m != Move_Send implies reply == "ok",
      mem' = if (m == Move_Confirm) confirmed
        else if (m == Move_Stop or reply == "refused") OFF
        else if (reply == "ok") confirmed else { ...mem, sent: mem.sent + 1 },
      there' = if (applied) there.set(act.e, act.here) else there,
      copies' = if (not(applied)) copies else if (act.kind == K::Kind_Create) copies.setBy(act.e, n => n + 1)
        else if (act.kind == K::Kind_Delete) copies.set(act.e, 0) else copies,
      open' = if (applied) open.union(Set(act.e)) else open, bad' = bad.union(news),
      here' = here, base' = base, check' = check, edits' = edits, runs' = runs, approved' = approved, quiet' = quiet,
      settled' = settled,
    }
  }

  action crash = all {
    mem.on, mem' = OFF, last' = { ...INIT, op: "crash" }, open' = open,
    here' = here, there' = there, base' = base, copies' = copies, check' = check, edits' = edits, runs' = runs,
    approved' = approved, quiet' = quiet, settled' = settled, bad' = bad,
  }
  action edit(side: str, e: int, v: int): bool = {
    val old = if (side == "here") here.get(e) else there.get(e)
    all {
      edits < MAX_EDITS, edits' = edits + 1, v != old, side == "here" implies not(mem.on),
      last' = { ...INIT, op: if (side == "here") "edit_here" else "edit_there", e: e, v: v }, quiet' = false, settled' = false,
      here' = if (side == "here") here.set(e, v) else here,
      there' = if (side == "there") there.set(e, v) else there,
      copies' = if (side == "there") copies.set(e, if (v == 0) 0 else 1) else copies,
      base' = base, check' = check, mem' = mem, runs' = runs, approved' = approved, open' = open, bad' = bad,
    }
  }
  action reset = all {
    not(mem.on), check.phase == Stored_Executing, check' = NO_CHECK, last' = { ...INIT, op: "reset" }, quiet' = false, settled' = false,
    here' = here, there' = there, base' = base, copies' = copies, mem' = mem, edits' = edits, runs' = runs,
    approved' = approved, open' = open, bad' = bad,
  }

  action step = any {
    nondet mode = Set(Resume_Auto, Resume_Require, Resume_Never).oneOf()
    start(mode),
    save_vault, save_state, take,
    nondet reply = Set("ok", "refused", "lost", "dropped").oneOf()
    send(reply),
    crash, reset,
    nondet side = Set("here", "there").oneOf()
    nondet e = E.oneOf()
    nondet v = Set(0, 1, 2, 3).oneOf()
    edit(side, e, v),
  }

  val safe = bad == Set()

  // Witnesses, each must be violated.
  val never_finished = check.phase != Stored_Complete
  val never_continued = not(mem.on and mem.first == 0 and check.phase == Stored_Executing and check.done > 0 and mem.acts != check.acts)
  val never_adopted = not(last.op == "tick" and mem.on and mem.unsaved and mem.acts == check.acts and mem.first == 1 and mem.at == 1)
  val never_updated = not(there.get(0) == 2 and check.phase == Stored_Complete)
  val never_deleted_here = not(mem.on and mem.acts[1].kind == K::Kind_Delete and local_change(mem.acts[1]) and mem.vault_saved)
  val never_pushed_2 = not(mem.on and mem.at == 2 and mem.unsaved)
  val never_dropped_later = not(mem.on and mem.first == 1 and mem.at == 2 and mem.sent == 1 and last.reply == "dropped")
  val never_deleted = not(there.get(1) == 0 and base.get(1) == 0 and check.phase == Stored_Complete and here.get(1) == 0)
}
```

### One-shot kernel

`src/sync/run/one_shot/one_shot.odin`

```odin
package one_shot

// Pure decisions of a one-shot transfer. No imports, no strings, no pointers.

// ---- Sending ----

Sent   :: enum u8 { Not_Started, Unclear, Delivered }
Answer :: enum u8 { Release, Spent, No_Lock, Other_Access, Revoked, Changed }

// What the second, locked look at the vault shows. A step that was not reached is false.
Fresh :: struct { locked, same_access, allowed, same_plan: bool }

// answer decides whether the content may leave. spent: it was released before.
answer :: proc(spent: bool, f: Fresh) -> Answer {
	if spent { return .Spent }
	if !f.locked { return .No_Lock }
	if !f.same_access { return .Other_Access }
	if !f.allowed { return .Revoked }
	if !f.same_plan { return .Changed }
	return .Release
}

// settle turns the report of the provider into what the user is told.
settle :: proc(spent: bool, reported: Sent) -> Sent {
	if !spent { return .Not_Started }
	if reported == .Delivered { return .Delivered }
	return .Unclear
}

// ---- Receiving ----

Turn :: enum u8 { Refuse, Conflict, Preview, Apply }
Got  :: struct { complete, locked, same_access, deletes, writes_back, conflicts, dry_run: bool }

next_turn :: proc(g: Got) -> Turn {
	if !g.complete || !g.locked || !g.same_access { return .Refuse }
	if g.deletes || g.writes_back { return .Refuse }
	if g.conflicts { return .Conflict }
	if g.dry_run { return .Preview }
	return .Apply
}
```

### One-shot Lean draft

`proofs/SyncOneShot.lean`

```lean
import proofs.extracted.SyncOneShot
open OneShot

/-- Content leaves only once, and only after a locked look that found access, permission and content unchanged. -/
theorem release_needs_all (spent : Bool) (f : Fresh) :
    answer spent f = .Release ↔
      spent = false ∧ f.locked = true ∧ f.same_access = true ∧ f.allowed = true ∧ f.same_plan = true := by
  rcases f with ⟨a, b, c, d⟩
  cases spent <;> cases a <;> cases b <;> cases c <;> cases d <;> decide

/-- A send that was used up is never released again, whatever the vault shows. -/
theorem spent_is_final (f : Fresh) : answer true f = .Spent := by
  rcases f with ⟨a, b, c, d⟩
  cases a <;> cases b <;> cases c <;> cases d <;> decide

/-- The user is told that nothing was sent exactly when nothing was released. -/
theorem not_started_is_true (spent : Bool) (r : Sent) : settle spent r = .Not_Started ↔ spent = false := by
  cases spent <;> cases r <;> decide

/-- Delivery is reported only for released content that the provider confirmed. -/
theorem delivered_is_true (spent : Bool) (r : Sent) :
    settle spent r = .Delivered ↔ spent = true ∧ r = .Delivered := by
  cases spent <;> cases r <;> decide

/-- The vault is changed only by a complete batch, under the lock, without conflict, deletion or write to the other side. -/
theorem apply_needs_all (g : Got) :
    next_turn g = .Apply ↔
      g.complete = true ∧ g.locked = true ∧ g.same_access = true ∧ g.deletes = false ∧
      g.writes_back = false ∧ g.conflicts = false ∧ g.dry_run = false := by
  rcases g with ⟨a, b, c, d, e, f, h⟩
  cases a <;> cases b <;> cases c <;> cases d <;> cases e <;> cases f <;> cases h <;> decide

/-- A conflict is reported also in a dry run, and only for a batch that may be shown. -/
theorem conflict_wins_over_preview (g : Got) (h : next_turn g = .Preview) :
    g.conflicts = false ∧ g.dry_run = true ∧ g.complete = true := by
  rcases g with ⟨a, b, c, d, e, f, i⟩
  revert h
  cases a <;> cases b <;> cases c <;> cases d <;> cases e <;> cases f <;> cases i <;> decide
```

### One-shot models draft

`specs/sync_send.qnt`

```quint
// The sending half of a one-shot transfer. Other kinko processes change the vault while it waits.
module sync_send {
  import one_shot.* from "./extracted/sync_one_shot"

  // Entries 0 and 1 are selected, entry 2 is not. Value 0 is absent.
  type Values = { a: int, b: int, c: int }
  type Run = { stage: str, access: int, seen: Values, spent: bool, copies: int, content: Values }
  type Step = { op: str, e: int, v: int, free: bool, reported: Sent, got: Answer }

  val NONE: Values = { a: 0, b: 0, c: 0 }
  val OFF: Run = { stage: "off", access: 0, seen: NONE, spent: false, copies: 0, content: NONE }
  val INIT: Step = { op: "init", e: 0, v: 0, free: true, reported: Sent_Not_Started, got: Answer_Release }
  val MAX_EDITS = 3
  val MAX_RUNS = 2

  var vault: Values
  var allowed: bool
  var access: int          // changes with the vault password
  var locked: bool         // the send holds the mutation lock
  var job: Run
  var edits: int
  var runs: int
  var told: Sent           // what the last run told the user
  var bad: Set[str]
  var last: Step

  pure def pick(v: Values): Values = { ...v, c: 0 }

  action init = all {
    vault' = { a: 1, b: 0, c: 1 }, allowed' = true, access' = 0, locked' = false, job' = OFF, edits' = 0, runs' = 0,
    told' = Sent_Not_Started, bad' = Set(), last' = INIT,
  }

  // Password, lock, plan, preview, unlock. No other process can act in between.
  action start = all {
    job.stage == "off", runs < MAX_RUNS, allowed, pick(vault) != NONE,
    job' = { ...OFF, stage: "waiting", access: access, seen: pick(vault) }, runs' = runs + 1, last' = { ...INIT, op: "start" },
    vault' = vault, allowed' = allowed, access' = access, locked' = locked, edits' = edits, told' = told, bad' = bad,
  }

  // Other processes need the lock for each change.
  action edit(e: int, v: int): bool = {
    val old = if (e == 0) vault.a else if (e == 1) vault.b else vault.c
    all {
      not(locked), edits < MAX_EDITS, v != old, edits' = edits + 1,
      vault' = if (e == 0) { ...vault, a: v } else if (e == 1) { ...vault, b: v } else { ...vault, c: v },
      last' = { ...INIT, op: "edit", e: e, v: v },
      allowed' = allowed, access' = access, locked' = locked, job' = job, runs' = runs, told' = told, bad' = bad,
    }
  }
  action permit(yes: bool): bool = all {
    not(locked), edits < MAX_EDITS, yes != allowed, edits' = edits + 1, allowed' = yes,
    last' = { ...INIT, op: if (yes) "allow" else "revoke" },
    vault' = vault, access' = access, locked' = locked, job' = job, runs' = runs, told' = told, bad' = bad,
  }
  action password = all {
    not(locked), edits < MAX_EDITS, edits' = edits + 1, access' = access + 1, last' = { ...INIT, op: "password" },
    vault' = vault, allowed' = allowed, locked' = locked, job' = job, runs' = runs, told' = told, bad' = bad,
  }

  // The provider has authenticated the allowed device and asks for the content.
  // It may ask again, by mistake, at any later time, also before the first content.
  // free: no other process holds the lock. While the send holds it, no other can.
  action ask(free: bool): bool = {
    val a = answer(job.spent, { locked: free, same_access: access == job.access, allowed: allowed, same_plan: pick(vault) == job.seen }).ret
    val go = a == Answer_Release
    all {
      Set("waiting", "held", "started", "closing").contains(job.stage), locked implies free,
      job' = if (go) { ...job, stage: "held", spent: true, content: pick(vault) }
        else if (job.stage == "waiting") { ...job, stage: "closing" } else job,
      locked' = if (go) true else locked,
      last' = { ...INIT, op: "ask", free: free, got: a },
      vault' = vault, allowed' = allowed, access' = access, edits' = edits, runs' = runs, told' = told, bad' = bad,
    }
  }
  // First content goes out, then the provider gives the lock back.
  action first = all {
    job.stage == "held", locked' = false, job' = { ...job, stage: "started", copies: job.copies + 1 },
    bad' = bad.union(Set(
      if (not(allowed)) "revoked" else "",
      if (access != job.access) "access" else "",
      if (job.content != job.seen or job.content != pick(vault)) "stale" else "",
      if (job.content.c != 0) "outside" else "",
      if (job.copies > 0) "twice" else "",
    ).exclude(Set(""))),
    last' = { ...INIT, op: "first" },
    vault' = vault, allowed' = allowed, access' = access, edits' = edits, runs' = runs, told' = told,
  }
  // The provider returns. A wrong report must not reach the user.
  action finish(reported: Sent): bool = {
    val said = settle(job.spent, reported).ret
    all {
      job.stage != "off", reported == Sent_Delivered implies job.stage != "waiting", job' = OFF, locked' = false, told' = said,
      bad' = if ((said == Sent_Not_Started and job.copies > 0) or (said == Sent_Delivered and not(job.spent))) bad.union(Set("false_report")) else bad,
      last' = { ...INIT, op: "finish", reported: reported },
      vault' = vault, allowed' = allowed, access' = access, edits' = edits, runs' = runs,
    }
  }
  // The next process takes the lock of a dead one.
  action crash = all {
    job.stage != "off", job' = OFF, locked' = false, last' = { ...INIT, op: "crash" },
    vault' = vault, allowed' = allowed, access' = access, edits' = edits, runs' = runs, told' = told, bad' = bad,
  }

  action step = any {
    start, first, crash, password,
    nondet e = Set(0, 1, 2).oneOf()
    nondet v = Set(0, 1, 2).oneOf()
    edit(e, v),
    nondet yes = Set(false, true).oneOf()
    permit(yes),
    nondet free = Set(false, true).oneOf()
    ask(free),
    nondet reported = Set(Sent_Not_Started, Sent_Unclear, Sent_Delivered).oneOf()
    finish(reported),
  }

  // The lock is free while the send waits for the other device.
  val safe = bad == Set() and (locked implies job.stage == "held")

  // Witnesses, each must be violated.
  val never_delivered = told != Sent_Delivered
  val never_unclear = told != Sent_Unclear
  val never_revoked = not(job.stage == "closing" and not(allowed) and access == job.access)
  val never_changed = not(job.stage == "closing" and allowed and access == job.access and pick(vault) != job.seen)
  val never_unselected_edit = not(job.stage == "started" and vault.c == 2)
  val never_after = not(job.stage == "started" and not(allowed))
  val never_asked_twice = not(job.stage == "held" and last.op == "ask" and last.got == Answer_Spent)
}
```

`specs/sync_receive.qnt`

```quint
// The receiving half of a one-shot transfer. Other kinko processes change the vault while it waits.
module sync_receive {
  import one_shot.* from "./extracted/sync_one_shot"
  import sync_kernel as K from "./extracted/sync_kernel"

  // Entries 0 and 1 are selected, entry 2 is not. Value 0 is absent.
  type Values = { a: int, b: int, c: int }
  type Rule = Fail | Remote | Skip
  // How the last run ended. The replay compares it with exit code, output and vault file.
  type Ended = Ended_None | Ended_Lost | Ended_Refused | Ended_Empty | Ended_Conflict | Ended_Shown | Ended_Same | Ended_Saved | Ended_Unsaved | Ended_Crashed
  type Run = { stage: str, access: int, batch: Values, rule: Rule, dry: bool, seen: Values, made: Values }
  type Step = { op: str, e: int, v: int, batch: Values, rule: Rule, dry: bool, saved: bool }

  val NONE: Values = { a: 0, b: 0, c: 0 }
  val OFF: Run = { stage: "off", access: 0, batch: NONE, rule: Fail, dry: false, seen: NONE, made: NONE }
  val INIT: Step = { op: "init", e: 0, v: 0, batch: NONE, rule: Fail, dry: false, saved: false }
  val MAX_EDITS = 2
  val MAX_RUNS = 2

  var vault: Values
  var access: int
  var locked: bool
  var job: Run
  var edits: int
  var runs: int
  var ended: Ended
  var bad: Set[str]
  var last: Step

  action init = all {
    vault' = { a: 1, b: 0, c: 1 }, access' = 0, locked' = false, job' = OFF, edits' = 0, runs' = 0, ended' = Ended_None, bad' = Set(), last' = INIT,
  }

  // build_plan(.Pull) without baselines, then the conflict policy.
  pure def verdict(here: int, there: int): K::Kind =
    K::classify(K::Side_Local, { has_local: here != 0, has_remote: there != 0, has_base: false,
      same_value: here != 0 and here == there, local_as_base: false, same_revision: false }).ret.kind
  pure def kind(here: int, there: int, rule: Rule): K::Kind = {
    val k = verdict(here, there)
    if (k != K::Kind_Conflict or rule == Fail) k
    else K::resolve(if (rule == Remote) K::Resolution_Remote else K::Resolution_Skip, here != 0, there != 0, false).ret.kind
  }
  pure def after(here: int, there: int, rule: Rule): int =
    if (Set(K::Kind_Create, K::Kind_Update).contains(kind(here, there, rule))) there else here
  // A received value that the user did not skip and that is not in the vault.
  pure def short(rule: Rule, b: Values, n: Values): bool =
    rule != Skip and ((b.a != 0 and n.a != b.a) or (b.b != 0 and n.b != b.b))
  pure def is_new(here: int, there: int, now: int): bool = here != now and (now != there or there == 0)

  action start(rule: Rule, dry: bool): bool = all {
    job.stage == "off", runs < MAX_RUNS, runs' = runs + 1,
    job' = { ...OFF, stage: "waiting", access: access, rule: rule, dry: dry }, last' = { ...INIT, op: "start", rule: rule, dry: dry },
    vault' = vault, access' = access, locked' = locked, edits' = edits, ended' = Ended_None, bad' = bad,
  }
  action edit(e: int, v: int): bool = {
    val old = if (e == 0) vault.a else if (e == 1) vault.b else vault.c
    all {
      not(locked), edits < MAX_EDITS, v != old, edits' = edits + 1,
      vault' = if (e == 0) { ...vault, a: v } else if (e == 1) { ...vault, b: v } else { ...vault, c: v },
      last' = { ...INIT, op: "edit", e: e, v: v },
      access' = access, locked' = locked, job' = job, runs' = runs, ended' = ended, bad' = bad,
    }
  }
  action password = all {
    not(locked), edits < MAX_EDITS, edits' = edits + 1, access' = access + 1, last' = { ...INIT, op: "password" },
    vault' = vault, locked' = locked, job' = job, runs' = runs, ended' = ended, bad' = bad,
  }
  // The whole authenticated batch is here. A broken transfer is a `lose`.
  action arrive(batch: Values): bool = all {
    job.stage == "waiting", batch != NONE, job' = { ...job, stage: "arrived", batch: batch }, last' = { ...INIT, op: "arrive", batch: batch },
    vault' = vault, access' = access, locked' = locked, edits' = edits, runs' = runs, ended' = ended, bad' = bad,
  }
  action lose = all {
    job.stage == "waiting", job' = OFF, last' = { ...INIT, op: "lose" }, ended' = Ended_Lost,
    vault' = vault, access' = access, locked' = locked, edits' = edits, runs' = runs, bad' = bad,
  }
  // Lock, load the vault again, plan, preview. Only a plan that changes the vault keeps
  // the lock until the save. Every other one ends the run here.
  action plan = {
    val b = job.batch
    val conflicts = kind(vault.a, b.a, job.rule) == K::Kind_Conflict or kind(vault.b, b.b, job.rule) == K::Kind_Conflict
    val turn = next_turn({ complete: true, locked: true, same_access: access == job.access, deletes: false, writes_back: false,
      conflicts: conflicts, dry_run: job.dry }).ret
    val made = { ...vault, a: after(vault.a, b.a, job.rule), b: after(vault.b, b.b, job.rule) }
    val any_selected = b.a != 0 or b.b != 0
    val writes = any_selected and turn == Turn_Apply and made != vault
    all {
      job.stage == "arrived",
      job' = if (writes) { ...job, stage: "ready", seen: vault, made: made } else OFF,
      locked' = writes,
      ended' = if (writes) Ended_None
        else if (turn == Turn_Refuse) Ended_Refused
        else if (not(any_selected)) Ended_Empty
        else if (turn == Turn_Conflict) Ended_Conflict
        else if (turn == Turn_Preview) Ended_Shown
        else Ended_Same,
      // Without a save the vault must hold already what was received.
      bad' = if (any_selected and turn == Turn_Apply and not(writes) and short(job.rule, b, vault)) bad.union(Set("partial")) else bad,
      last' = { ...INIT, op: "plan" },
      vault' = vault, access' = access, edits' = edits, runs' = runs,
    }
  }
  // One atomic replacement of the vault file. saved = false: it did not happen.
  action save(saved: bool): bool = {
    val n = job.made
    val b = job.batch
    all {
      job.stage == "ready", job' = OFF, locked' = false, vault' = if (saved) n else vault,
      ended' = if (saved) Ended_Saved else Ended_Unsaved,
      bad' = if (not(saved)) bad else bad.union(Set(
        if (job.dry) "dry" else "",
        if (access != job.access) "access" else "",
        if (vault != job.seen) "lost_edit" else "",
        if (n.c != vault.c) "outside" else "",
        if ((vault.a != 0 and n.a == 0) or (vault.b != 0 and n.b == 0)) "deleted" else "",
        if (is_new(vault.a, b.a, n.a) or is_new(vault.b, b.b, n.b)) "invented" else "",
        if (job.rule != Remote and ((vault.a != 0 and n.a != vault.a) or (vault.b != 0 and n.b != vault.b))) "overwrite" else "",
        if (short(job.rule, b, n)) "partial" else "",
      ).exclude(Set(""))),
      last' = { ...INIT, op: "save", saved: saved },
      access' = access, edits' = edits, runs' = runs,
    }
  }
  action crash = all {
    job.stage != "off", job' = OFF, locked' = false, last' = { ...INIT, op: "crash" }, ended' = Ended_Crashed,
    vault' = vault, access' = access, edits' = edits, runs' = runs, bad' = bad,
  }

  action step = any {
    nondet rule = Set(Fail, Remote, Skip).oneOf()
    nondet dry = Set(false, true).oneOf()
    start(rule, dry),
    password, lose, plan, crash,
    nondet e = Set(0, 1, 2).oneOf()
    nondet v = Set(0, 1, 2).oneOf()
    edit(e, v),
    nondet a = Set(0, 1, 2).oneOf()
    nondet b = Set(0, 1, 2).oneOf()
    nondet c = Set(0, 2).oneOf()
    arrive({ a: a, b: b, c: c }),
    nondet saved = Set(false, true).oneOf()
    save(saved),
  }

  val safe = bad == Set() and (locked implies job.stage == "ready")

  // Witnesses, each must be violated.
  val never_created = not(job.stage == "ready" and job.seen.b == 0 and job.made.b != 0)
  val never_updated = not(job.stage == "ready" and job.seen.a != 0 and job.made.a != job.seen.a)
  val never_skipped = not(job.stage == "ready" and job.rule == Skip and job.batch.a != 0 and job.made.a != job.batch.a)
  val never_edited_first = not(job.stage == "ready" and edits > 0 and job.made != job.seen)
  val never_nothing = ended != Ended_Same
  val never_empty = ended != Ended_Empty
}
```
