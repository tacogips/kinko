# Sync Execution and Recovery in Odin

How the seven `sync` commands run, survive a crash and continue in Odin.

## Overview

Shared names, owners, signatures, errors and test paths are fixed by the [migration contract](design-odin-migration.md). It wins where this document differs.

This area turns a plan into changes. It owns the handlers of `sync push`, `pull`, `bootstrap`, `status`, `reset`, `reconcile` and `prune`, the locked snapshot of the vault, the executor with its checkpoint, retries of reads, progress, and all result output (C58-C64, F29-F31, F34, G44-G46, G49-G53, G57, G59-G63).

- Plans, policies, selection and state JSON come from the [sync-plan design](design-odin-sync-plan.md).
- Providers, their faults and the provider table come from the [bws design](design-odin-bws.md).
- Vault files, lock and encryption come from the [vault design](design-odin-vault.md).

The Go files on `main` (`git show main:internal/kinko/FILE`) stay the reference for all behaviour that this document does not mention.

### Terms

| Term | Meaning |
|---|---|
| other side | What the provider reads and changes. A BWS project now, a peer later |
| change | An action that alters the vault or the other side. Adopt, unchanged and ignore are not changes |
| remote change, local effect | A change of the other side, a change of the vault. `kernel.effect` decides which one an action is |
| pin | What the plan saw of a record: ID, name, revision, hashes |
| state | Baselines, ownership and checkpoint, stored as text in the encrypted config |
| unclear result | A change was sent and no usable answer came back. It may or may not have been applied |

### What changes for the user

Go's resume does not work once something was applied (**confirmed**, see [Go defects](#go-defects-not-ported)): the next `push` fails until the user runs `sync reset`. In Odin the next `push` simply goes on. Everything else that differs is in [Decisions and deviations](#decisions-and-deviations).

## Packages

| Package | Imports | Content |
|---|---|---|
| `src/sync/run/durable` | none | Decisions on enums, booleans and integers, extracted to Lean and Quint |
| `src/sync/run` | `durable`, `sync`, `sync/model`, `sync/kernel`, `provider`, `process`, `session`, `input`, `vault`, `storage`, `app`, `secret`, `fault`, `gostd` | Everything else |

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
| DEK | `Snapshot`, fixed size | `close_snapshot` zeroes it with `mem.zero_explicit` |
| Record values | `provider.Batch` on `backing` | `destroy_batch` as early as possible, see below |
| New state text, map of `save_entry` | Command arena; the map borrows from `Snapshot.config` | With the command |

- No secret value ever enters the command arena. Code that needs a value borrows it from the vault or from a batch and hashes it or passes it on.
- Every `Batch` gets a `defer provider.destroy_batch(&batch)` directly after the call that made it. The exceptions are the batches that the [preflight](#preflight) keeps, for staged local effects and for confirmed changes. The executor owns them in one list and destroys all of them on every path.
- The list of the planning step is destroyed right after the plan is finished. For a provider without `Reread` the handler keeps it until `execute` has returned, because it is the only source of values. The executor borrows it as `Work.records` and never destroys it.
- A record ID or revision that outlives its batch is cloned first.
- `close_snapshot` works on a zero value and twice. Handlers write `defer close_snapshot(&s)` before `open_snapshot`.
- A failed allocation returns the static `Out_Of_Memory` error. Inside the executor it counts as any other failure: nothing that was not saved is reported as saved.

There are no threads and no callbacks from foreign code here. A signal ends the process. The [checkpoint](#durable-execution) makes that safe, so no signal handler is needed. The lock file stays behind and is taken over as the vault design describes.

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

**Provider choice.** With `--provider`, `provider.choose` and `check_foreign_args` run before the password prompt. Without it they run at the place shown above, and the handler prints the notice if the source is `Only_Configured`. `reset` and offline `status` never choose: they use the named provider, or the first row of the table that supports the leaf.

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
| No state key, for example `iroh` | nothing | nothing | nothing |

In the last two rows the loop starts with `opened = true`, and a checkpoint is never written. `--resume=require` fails because there is none. A stored one is treated as none.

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
| After the last save | `complete`, `confirmed` | none |

- Plain: `push execute action=ID entry=ID status=started`, LF. Empty IDs print nothing after `=`.
- JSONL: `operation`, `phase`, `action_id`o, `entry_id`o, `status`, with HTML escaping, LF.
- Progress goes to stderr, results to stdout. Only `push` and `pull` have progress.
- A failed write ends the run with its text, as in Go. For a remote change, `confirmed` follows the save of the state, so emit it in the `Save_State` step. For all other actions emit it in `Take`; the vault is saved later, as in Go.
- `complete` comes after the last save. Go emits it before the vault is saved.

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

None. cli-delivery owns `Sync_Common` and the seven leaf structs and fills the option structs above. It calls `parse_retry`, `parse_resume` and `parse_progress` in `common_options`, after the parsers of sync-plan. No `slap` or `core:flags` type appears in this area.

## Go defects not ported

Reproduced with Go 1.27.3, with an in-memory provider or a fake `bws`, and temporary vaults:

| No. | Go does | Odin does |
|---|---|---|
| R1 | After a push that failed in the middle, `push` and `pull` fail with `sync checkpoint does not match the current pinned plan`. Baselines of confirmed changes are missing in the state | Saves baselines with each change and [continues](#start) |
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
| 14 | A provider without a state key runs without any config access | Extension by user decision. None for `bws` |
| 15 | An intended record next to another one of the same name stops an unclear create | Go adopts it; its next plan then fails with `duplicate machine-owned BWS secret name` |

| 16 | On a `same` run only the first unconfirmed remote change may be found applied already, and it is sent once at most | Go adopts any of them and sends each up to twice. A later one cannot have been sent; if it is there, somebody else made it, and the next run adopts it |
| 17 | A failed run lists local effects only if the vault was replaced | Go counts them in memory: a `pull` that fails at a progress event prints `created=1` although nothing was saved |
| 18 | Automatic prune uses checkpoint confirmations only for actions that establish a record's synchronization or ownership. | Observing an ignored, skipped or retained record must not authorize a later deletion. |
| 19 | Push and pull check the provider's transfer deletion policy after resolution and deletion filtering, before preview and again at execution preflight. | Providers can permit additions and updates while refusing deletion on either side. BWS retains both deletion effects. |

Rows 2, 7, 9, 10, 14, 16, 17 and R1 to R9 need entries in the parity matrix. Matrix targets G44-G46, G49-G53, G57 and G59-G63 move from `src/sync/` to `src/sync/run/`.

## Security

- No plan, checkpoint, progress event, summary or error text contains a secret value. They do contain names, IDs, paths and hashes, as in Go.
- A value reaches the provider only through `provider.Mutation`. Whether it may appear in argv is decided by the bws adapter with its two flags, warning and version gate.
- The mutation lock is held during the whole command, also during network calls and waits.
- The executor deletes one record per call and never deletes in bulk.
- Hashes protect against mistakes, not against an attacker with write access to the project. Such an attacker can change values anyway.

## Platform notes

There is no platform code in this area. Files, lock, random bytes and waiting come from `storage.System`, child processes from `process`. On Windows, path scopes cannot be synchronized, see [sync-plan](design-odin-sync-plan.md#path-maps); shared entries can.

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
| Model with both extracted kernels against all promises, TLC | Exit 0. No violation in 961,220 distinct states, depth 26, queue empty, 22 seconds |
| Eight witnesses, TLC | All reached. `never_dropped_later` cannot be reached if `sent` stays 1 after the first change of a `same` run: no violation in the full search |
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

**Not run:** the 800 traces with the present rule for the [adapter](#quint-model), which passes the rule in more cases than the prototype did; the full executor, handlers and state writer in Odin, which do not exist yet, so the replay prototype holds vault, state and records in memory and has its own small `build_plan` around the kernel; anything on Linux and Windows; benchmarks; Go's R6 to R8.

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

Witnesses that must be violated: `never_finished`, `never_continued`, `never_adopted`, `never_updated`, `never_deleted`, `never_deleted_here`, `never_pushed_2`, `never_dropped_later`. The last one is a later change of a `same` run that gets its second call. Check them with TLC too. Random runs can miss one: with a start that had only creates, no trace ever reached an update.

```sh
raven-quint verify specs/sync_run.qnt --main sync_run --invariant safe --backend tlc
```

`raven-quint verify` picks a free port. With plain `quint verify` two checks at the same time use the same port, and one of them can end with exit 1 and no violation. A test of a mutant or witness must therefore look for `[violation]` in the output, not only for exit 1. The check runner of the [contract](design-odin-migration.md#checks) does this.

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

## Benchmarks

Against `kinko-go.bin`, both with `-o:speed` or Go's release build, the same fake `bws` and the same temporary vault. One warm-up, 20 runs, median and peak memory:

| Case | Entries |
|---|---|
| `sync push`, nothing changed | 10, 1,000, 10,000 |
| `sync pull`, nothing changed | 10, 1,000, 10,000 |
| `sync pull`, all entries new | 10, 1,000 |
| `sync push`, all entries new | 10, 100 |
| `sync status --online --json` | 10, 1,000, 10,000 |

Measure the start of the fake alone and report it, because it dominates every case with many calls. Count calls and config writes too; they must not be higher than in Go. Target: not slower than Go in any row, and less peak memory.

The fixture startup row measures the same release fake executable with `--version`. The 10,000-entry rows allow up to 1,800 seconds per command because the reference invokes the fake sequentially for setup and unchanged runs.

A push of n new entries saves the whole config n + 2 times, so its own work grows with the square of n. Go has the same growth. Each save costs an fsync of about 3 ms on macOS, which is far less than one `bws` call. Do not batch saves, because promise 3 depends on them.

## Shared interfaces

### Offered

| To | Interface |
|---|---|
| cli-delivery | `Host`, the handlers of the seven commands (push and pull share one), option structs, `parse_retry`, `parse_resume`, `parse_progress`. `Services.sync_direction` has the type of `sync_direction` |
| bws | `doctor_host` with `Doctor_Host`; `random` and `random_data` are those of `env.sys`. `run_legacy_engine` is not needed |
| sync-iroh | `execute` and `Work`, also [without a state key](#providers-without-state-or-reread): then only the vault is written. The receiving side of a peer calls `build_plan(.Pull)` and `execute` with a provider that has only `Read` |
| all sync tests | In-memory provider with scripted answers in `tests/fixture/sync_engine`, crash hook, `tests/vectors/sync-run/` |

### Needed

| From | Need |
|---|---|
| sync-plan | `Format` as in the [contract](design-odin-migration.md#sync-planning-and-execution): `State.notice`, `in_boundary`, `survey`, `check_prune_pin`, `infer_context` with a context, `Edit.disown`, `observe` for one record, `intended_*` for every `Write_Remote`. All of these are now in that design |
| sync-plan | `tests/fixture/sync_plan/peer_format.odin` with `peer_record(id: model.Identity, value: string, a: mem.Allocator) -> model.Record`. `observe` finds the identity in such a record. Where it is stored is private to the format and its providers. The fake provider with `Write` uses it in `create` and `update` |
| bws | `Mutation.identity`; empty state keys |
| bws | `Provider`, `Fault.class`, `retryable`, `outcome_unknown`, `retry_after_s`, `require`, `choose`, `check_foreign_args`, `Descriptor.open`. `create` and `update` return exactly one record |
| vault | Lock, load and save with `Replace_Outcome`, `put_secret`, `remove_secret`, `find_scope`, `remove_scope`, `remove_profile`, `System` with faults. From foundation: `fault.is_path_error`, `gostd`. `save_config` only reads its `Config`, so a value that borrows its strings is allowed |
| session-admin | `verify_password`, `input.Line_Reader`, `secret.Secret`, the in-memory store |
| cli-delivery | Option structs filled as in its forwarding table; `app.write`; `gostd.format_duration` |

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

- [Migration constraints](../../.riela/workflows/kinko-odin-migration/CONSTRAINTS.md), [parity matrix](../../impl-plans/active/odin-migration-parity.md)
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
