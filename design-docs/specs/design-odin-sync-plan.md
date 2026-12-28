# Sync State, Selection and Planning in Odin

This document specifies how the Odin port of kinko identifies, selects and compares synchronized entries, how it turns the comparison into a plan, and how it stores what it knows about the other side.

## Overview

Shared names, owners, signatures, errors and test paths are fixed by the [migration contract](design-odin-migration.md). It wins where this document differs.

The behaviour reference is Go source at `main` (`0e4fdef`, version 0.1.11). Go names below are in `internal/kinko/` on `main`. Where this document says "as Go", read the named procedure; the logic is unchanged.

It covers matrix rows F26-F28, F32, G47-G48, G54-G56, G64-G69 and suites T49, T52, T60-T63, T69-T73.

The code here is pure. It reads no file, starts no process and calls no provider. Input is the open vault, the records that a provider returned and the stored state text. Output is a plan, a new state text or a status. sync-run does the rest: it lists records, executes plans and saves.

### Terms

- **Entry**: one key in one scope. A scope is `shared`, or a profile with a path.
- **Record**: one item on the other side, for example a Bitwarden secret.
- **Baseline**: what kinko stored about an entry after the last sync: value hash, record ID and revision.
- **Ownership**: proof that kinko confirmed a record at a revision. It outlives the baseline and permits a deletion.
- **Pin**: the record as seen during planning. The executor must see the same before it changes anything.
- **Format**: the code that translates between neutral types and the names, notes and state JSON of one provider.

### Two things changed on purpose

1. **Provider boundary.** By user decision of 2026-12-27 the planner knows no Bitwarden term. Go's planner is written for BWS only.
2. **Five Go defects are fixed.** They lose or overwrite secrets. See [Go defects](#go-defects-not-ported).

## Packages

| Package | Files | Imports | Content |
|---|---|---|---|
| `src/sync/kernel` | `kernel.odin` | none | Decisions on booleans and enums, extracted to Lean and Quint |
| `src/sync/model` | `types.odin`, `identity.odin`, `path.odin`, `format.odin`, `json.odin` | `gostd`, `fault`, `sync/kernel`, `secrets/keys` | Neutral types, entry IDs, path rules, `Format`, neutral JSON |
| `src/sync`, declared as [`kinko_sync`](design-odin-migration.md#package-names) | `selector.odin`, `glob.odin`, `path_map.odin`, `local.odin`, `plan.odin`, `policy.odin`, `status.odin` | `gostd`, `fault`, `sync/model`, `sync/kernel` | Selection, planning, policies, status |
| `src/bws/format` | `name.odin`, `note.odin`, `state_v1.odin`, `state_v2.odin`, `format.odin` | `gostd`, `fault`, `sync/model`, `sync/kernel`, `secrets/keys` | Everything Bitwarden-specific of this area |

Import rules. `verify:packages` checks direct imports against the [import table](design-odin-migration.md#import-rules) of the contract:

- `src/sync/**` never imports `src/bws` or any other provider.
- `src/bws/format` imports `src/sync/model`, never `src/sync`. The package `src/bws` imports neither of them directly. It reaches `src/sync/model` through `src/provider` and `src/bws/format`.
- `src/provider` imports `src/sync/model`, not the other way round. `Record`, `Boundary`, `Attribute` and `Capability` of the [bws design](design-odin-bws.md#contract) move to `model`, and `provider` keeps aliases. Without this the `format` field of `provider.Descriptor` would be an import cycle.

`model` is separate because `provider`, `bws/format` and `sync` all need it. None of the four packages imports the vault. `collect_local`, which reads vault data, is in `src/sync/run/collect.odin` and belongs to sync-run.

Go to Odin:

| Go | Odin |
|---|---|
| `sync_conflict.go`, `sync_delete_policy.go` | `src/sync/policy.odin`, `kernel` |
| `sync_path_map.go` | `src/sync/path_map.odin`, `src/sync/model/path.odin` |
| `sync_plan.go` | `collectSyncEntries` in `src/sync/run/collect.odin`. The rest is dead code, see below |
| `sync_plan_v2.go` | `src/sync/plan.odin`, `kernel`; pins and remote metadata in `src/bws/format/format.odin` |
| `sync_scope.go`, `sync_scope_v2.go` | `src/bws/format/name.odin`, `note.odin` |
| `sync_selector.go` | `src/sync/selector.odin`, `glob.odin` |
| `sync_state.go`, `sync_state_v2.go` | `src/bws/format/state_v1.odin`, `state_v2.odin` |
| `sync_status.go` | `src/sync/status.odin` |

**Not ported.** These have no production caller in Go: the first engine (`buildPushPlan`, `buildPullPlan`, `loadBWSSyncState`, `saveBWSSyncState`), `saveEncryptedSyncPathMaps`, `sameSyncProviderContext`, `validatePinnedSyncPlan`, `applySyncPruneAcknowledgements`, `encryptedSyncCheckpointStore`, and the case-insensitive mode of the path maps. What their tests check runs on the code that replaces them, see [Parity suites](#parity-suites).

## Neutral model

### Types

```odin
package model

Digest     :: distinct [64]u8 // lower-case hex SHA-256; all bytes zero: absent
Capability :: enum u8 { Read, Reread, Write, Delete }
Attribute  :: struct { name, value: string }
Boundary   :: struct { identity, realm: string, attributes: []Attribute } // identity: 64 hex digits
Record     :: struct { id, name, metadata, revision, value: string, attributes: []Attribute } // value is secret

SCOPE_PATH   :: "path"
SCOPE_SHARED :: "shared"
Identity :: struct { provider, realm, machine, profile, scope, path, key: string }
Scope    :: struct { profile, path: string, shared: bool } // a place in the vault
Path_Map :: struct { anchor, root: string }

Context :: struct {
	boundary:        Boundary,
	machine:         string, // machine ID of the vault
	path_maps:       []Path_Map,
	path_map_digest: Digest,
}
Pin :: struct {
	boundary: Boundary, // as observed on the record
	machine, id, name, revision: string,
	metadata_sha256, value_sha256: Digest,
}
```

- `Identity.path` is `local:` plus a clean absolute path, `logical:` plus a logical path, or empty for shared.
- `scope` stays a string, because error texts quote unknown values from stored JSON.
- For BWS, `realm` is the project ID and `machine` the machine ID. A peer without projects uses an empty realm. Nothing in `sync` requires a realm, an attribute, a record name or a record ID.

```odin
Operation :: enum u8 { Push, Pull, Bootstrap, Reset, Reconcile, Prune }
Action :: struct {
	id, entry_id: Digest,
	kind:         kernel.Kind,
	resolution:   kernel.Resolution,
	reason:       string,
	identity:     Identity,
	pinned:       bool,
	pin:          Pin,
	needs:        bit_set[Capability; u8],
	local, remote, baseline, remote_delete_allowed: bool,
	intended_name: string,
	intended_metadata_sha256, intended_value_sha256: Digest,
	local_sha256: Digest, // hash of the local value if local; never written to JSON, so zero after decoding
}
Conflict :: struct { entry_id: Digest, reason: string, local, remote, baseline, remote_delete_allowed: bool }
Plan :: struct {
	operation: Operation,
	provider_identity: string,
	selector_digest, path_map_digest, digest: Digest,
	actions:     []Action,   // sorted by entry_id
	conflicts:   []Conflict, // sorted by entry_id
	maintenance: string,     // JSON object written by sync-run, "" if none
}
```

A plan contains no secret value, only hashes. It is not a public document either: keys, profiles and paths are in it. It is printed only as far as Go prints it.

```odin
Baseline :: struct {
	id:           Digest,
	stored_key:   string, // member name under "entries"
	identity:     Identity,
	boundary:     Boundary,
	record_id, name, revision: string,
	value_sha256: Digest,
	local_path:   string, // for a logical path: where it was last found, may be empty
}
Owner      :: struct {
	id:         Digest, // entry_id(identity), computed
	stored_key: string, // member name under "ownership", any text
	identity:   Identity,
	provider_identity, record_id, revision: string,
}
Phase      :: enum u8 { Prepared, Executing, Complete }
Confirmed  :: struct { action_id: Digest, record_id, revision: string }
Checkpoint :: struct {
	operation: Operation, provider_identity: string,
	selector_digest, plan_digest: Digest,
	actions: []Action, phase: Phase, confirmed: []Confirmed,
}
Upgrade_Phase :: enum u8 { Created, State_Replaced }
Upgrade :: struct { old, new: Pin, phase: Upgrade_Phase }
State   :: struct {
	known:     bool,    // ctx was stored
	ctx:       Context,
	baselines: []Baseline, // sorted by stored_key
	owners:    []Owner,    // sorted by stored_key
	checkpoint: Maybe(Checkpoint),
	upgrade:    Maybe(Upgrade),
	notice:     string, // a line for the user, see State format 1
}
```

`Checkpoint` and `Upgrade` are here because the state decoder must check them. Their meaning and every transition belong to sync-run.

### Entry ID

SHA-256 in hex of these eight parts, joined with NUL: `kinko.sync.entry.v2`, provider, realm, machine, profile, scope, path, key. For BWS this is exactly Go's `syncEntryID`.

```odin
entry_id          :: proc(id: Identity) -> Digest
sha256_hex        :: proc(data: string) -> Digest
is_lower_hex      :: proc(s: string, length: int) -> bool
check_identity    :: proc(id: Identity, a: mem.Allocator) -> fault.Error // validateSyncIdentity
check_key         :: keys.validate_env_key // texts of validateEnvKey
check_anchor      :: proc(anchor: string) -> fault.Error
check_logical     :: proc(path: string) -> fault.Error
check_local       :: proc(path: string, a: mem.Allocator) -> fault.Error
check_boundary    :: proc(b: Boundary) -> fault.Error // identity is 64 lower-case hex digits
```

`entry_id` feeds the parts to `core:crypto/sha2` one by one and allocates nothing.

### Format

One static table per provider.

```odin
Observed :: struct { id: Digest, identity: Identity, record: ^Record, pin: Pin }
Change   :: struct { id: Digest, what: kernel.Baseline, baseline: Baseline, owner: Maybe(Owner) } // owner nil: leave the stored one
Edit     :: struct { ctx: ^Context, changes: []Change, disown: []Digest, checkpoint: ^Checkpoint, upgrade: ^Upgrade }
Survey_Kind :: enum u8 { Good, Malformed, Duplicate }
Surveyed    :: struct { record: ^Record, what: Survey_Kind, id: Digest, identity: Identity, pin: Pin }

Format :: struct {
	has_metadata:  bool, // records have a name and metadata; true for BWS
	check_context: proc(c: ^Context, a: mem.Allocator) -> fault.Error,
	infer_context: proc(c: ^Context, records: []Record, s: ^Stored, a: mem.Allocator) -> (Context, fault.Error), // may be nil
	state_context: proc(s: ^State, a: mem.Allocator) -> (Context, fault.Error), // may be nil
	check_scopes:  proc(scopes: []Scope, a: mem.Allocator) -> fault.Error, // may be nil
	in_boundary:   proc(c: ^Context, r: ^Record) -> bool,
	observe:       proc(c: ^Context, records: []Record, a: mem.Allocator) -> ([]Observed, fault.Error),
	survey:        proc(c: ^Context, records: []Record, a: mem.Allocator) -> ([]Surveyed, fault.Error), // may be nil
	intended:      proc(id: Identity, a: mem.Allocator) -> (name, metadata: string, err: fault.Error), // nil without has_metadata
	check_pin:     proc(pin: ^Pin, record: ^Record, a: mem.Allocator) -> fault.Error,
	check_prune_pin: proc(pin: ^Pin, malformed: bool, record: ^Record, a: mem.Allocator) -> fault.Error, // may be nil
	open_state:    proc(text: string, a: mem.Allocator) -> (Stored, fault.Error),
	read_state:    proc(s: ^Stored, c: ^Context, a: mem.Allocator) -> (State, fault.Error), // c is nil without a provider
	write_state:   proc(s: ^Stored, e: ^Edit, a: mem.Allocator) -> (string, fault.Error),
	forget:        proc(s: ^Stored, entries: Maybe([]string), checkpoint: bool, a: mem.Allocator) -> (string, fault.Error),
	put_identity:  proc(out: ^gostd.Json_Out, id: ^Identity),
	put_pin:       proc(out: ^gostd.Json_Out, pin: ^Pin),
}
Stored :: struct { format: int, text: string, doc: gostd.Json_Document } // format 0: nothing stored
```

- `observe` ignores records that are not ours and rejects ours if their metadata is broken. It accepts a slice of one record.
- `in_boundary` is the first check of `validateRemotePlanSecrets`: the project, and the organization if the context has one. It never looks at name or metadata.
- `survey` is `classifyPruneRemote`. It does not stop at a broken record. `pin` is set for all three kinds, with the observed organization if the context has none, and owns its strings like the pin of `observe`. `id` and `identity` are empty for `Malformed`.
- `check_prune_pin` is `validatePrunePrecondition` with its two texts. With `malformed` it checks the machine prefix of the name, else it also calls `check_pin`.
- `read_state` gets the context because BWS format 1 does not store the provider identity. Offline status and `sync reset` open no provider and pass nil. The result is then good for selection, display and `forget`, not for a plan. See [format 1](#state-format-1-f27).
- `has_metadata` is false for a provider whose records are only identity and value. Then `pin.name`, `pin.metadata_sha256`, `intended_name` and `intended_metadata_sha256` stay empty, and `check_plan` refuses a plan in which one is set. With true it checks the two metadata hashes and `intended_name` as Go does.
- `infer_context` and `state_context` serve reconcile, metadata upgrade and prune. In `infer_context`, `c` takes the place of the stored context, because Go overwrites that before it plans; path maps and digest of `c` are kept. A provider without the maintenance commands leaves these two, `survey` and `check_prune_pin` nil. A provider without a state key leaves `open_state`, `read_state`, `write_state` and `forget` nil.
- `put_identity` and `put_pin` are the only provider-specific parts of plan JSON.
- `provider.Descriptor.format` points to this table. The planner receives the pointer in its input and never looks into the provider table.

A provider that cannot be reached later still works. `build_plan(.Pull)` needs the received records, the vault and the stored state, nothing else. This is what the receiving side of a peer will call.

**State keys.** `sync.bws.v1` keeps Go's bytes. Another provider with state uses keys under `sync.<name>.`; the key can come from the opened provider. Both keys may be empty: by the user decision for `iroh` it has no state at all.

## Memory

- Every procedure that allocates takes the allocator. A plan, a state and all strings in them live in the command arena of the caller. There are no `destroy` procedures for them.
- `Local.value` and `Record.value` are borrowed from the vault and from the batch. They are only hashed. The planner copies no value.
- `Observed.record` borrows from the batch, so the batch must outlive the plan input. Nothing else in `Observed` does. `observe` clones into its allocator: profile, path and key of the identity, and `id`, `name`, `revision` and every observed attribute value of the pin, for example the organization ID. This holds also if the JSON decoder returned a slice of the metadata text. The batch arena is wiped after the listing, so a borrowed string would be a dangling pointer.
- The other strings of a pin and an identity (boundary identity, realm, machine, endpoint, attribute names) are borrowed from the context. `build_plan` clones the strings of the context once and uses this copy for the whole plan.
- `Plan` owns all its strings. `build_plan` clones the identity of each selected entry, also of those that come only from the vault or the state. So a plan stays valid when the executor changes the vault, replaces the stored state or closes the provider. Reasons are static texts.
- `infer_context` and `state_context` return clones too.
- `Stored.doc` borrows from `Stored.text`, and `State` from both and from the context. Keep them until the new state is written.
- A policy works on a copy of `actions` and assigns the result at the end. After an error the plan is unchanged.
- Failed allocations return the static `Out_Of_Memory` error.
- The state text contains key names, paths and value hashes, but no values. It needs no wiping. The config that contains it is encrypted and handled by the vault area.

## Bytes

`put_*` procedures write compact JSON as Go's `json.Marshal`: field order as below, `<`, `>`, `&`, U+2028 and U+2029 escaped, invalid UTF-8 replaced by U+FFFD. Numbers and booleans are plain. "o" marks a field that is left out when it is empty, zero or false.

| Object | Fields in order |
|---|---|
| Selector | `include_profiles`o, `include_paths`o, `include_keys`o, `exclude_profiles`o, `exclude_paths`o, `exclude_keys`o, `shared` |
| Path map | `anchor`, `root` |
| Identity (BWS) | `provider`o, `project_id`o, `machine_id`o, `profile`o, `path`o, `key`, `scope` |
| Pin (BWS) | `provider_identity`, `endpoint`, `organization_id`o, `project_id`, `machine_id`, `secret_id`o, `name`o, `revision`o, `note_sha256`o, `value_sha256`o |
| Action | `action_id`, `entry_id`, `kind`, `identity`, `precondition`o, `required_capabilities`o, `reason`o, `resolution`o, `local_present`, `remote_present`, `baseline_present`o, `remote_delete_allowed`o, `intended_name`o, `intended_note_sha256`o, `intended_value_sha256`o |
| Conflict | `entry_id`, `reason`, `local_present`, `remote_present`, `baseline_present`o, `remote_delete_allowed`o |
| Plan | `format` (2), `operation`, `provider_identity`, `selector_digest`, `path_map_digest`o, `plan_digest`, `actions`, `conflicts`, `maintenance`o |
| Checkpoint | `format` (1), `operation`, `provider_identity`, `selector_digest`, `plan_digest`, `actions`, `phase`, `confirmed` |
| Confirmed | `action_id`, `secret_id`o, `revision`o |
| Upgrade | `old`, `new`, `phase` |

- `kind` is a number: create 0, update 1, delete 2, adopt 3, unchanged 4, conflict 5, ignore 6.
- `resolution`: `local`, `remote`, `delete-local`, `delete-remote`, `skip`.
- `required_capabilities` is sorted by text: `delete`, `read`, `value-safe-mutation`. The planner never asks for `reread`. Go does not know it, and the digest would change.
- `phase` is `prepared`, `executing`, `complete`; for an upgrade `created`, `state-replaced`.
- Empty `actions`, `conflicts` and `confirmed` are `[]`.

**Digests.** `action_id` is the SHA-256 of the action with `"action_id":""` in place. Then sort actions and conflicts by `entry_id`, and hash the plan with `"plan_digest":""`. The selector digest hashes the normalized selector. The path map digest hashes the maps sorted by anchor; without maps it hashes the four bytes `null`.

```odin
put_action     :: proc(out: ^gostd.Json_Out, f: ^Format, a: ^Action)
put_checkpoint :: proc(out: ^gostd.Json_Out, f: ^Format, c: ^Checkpoint)
finish_plan    :: proc(p: ^Plan, f: ^Format, a: mem.Allocator) -> fault.Error // IDs, order, digest
check_plan     :: proc(p: ^Plan, f: ^Format, a: mem.Allocator) -> fault.Error // validateSyncPlanShape
```

`check_plan` follows `validateSyncPlanShape` with its order and texts. Three points are different:

- The checks of `NoteSHA256`, `IntendedName` and `IntendedNoteSHA256` depend on `format.has_metadata`, as described under [Format](#format). The value hashes are required for every format. The texts are Go's in both cases: `action ID has invalid content hashes` for a pin, `action ID has invalid intended remote content pins` for the rest.
- An action with `kernel.effect` = `Write_Remote` must have `intended_value_sha256`. Otherwise: `action ID has invalid intended remote content pins`. In Go such a plan reaches the executor.
- `local_sha256` is not in the digest and is not checked.

Hash without building the text: a `Json_Out` that writes through a fixed buffer into the SHA-256 context is enough. If `gostd` cannot do this, reuse one buffer for all actions.

### Known answers

All values come from Go 1.27.3. They go into `tests/vectors/sync-plan/plan.json` with their inputs.

| Input | Result |
|---|---|
| Default selector `{"shared":"include"}` | `48f707e07124319aadde7d5a99a7acdf56e2dd25332060088e3aeb10aa6966b7` |
| `{"include_profiles":["a\u0001b","pé\u2028"],"include_keys":["B","glob:A\u003c\u0026\u003e*"],"exclude_paths":["local:/w/x","logical:work/a"],"shared":"include"}` | `4c5eb3e1b77538df1d4c7d3ff4dd6011424a315245abda493ece3ac346467803` |
| No path maps | `74234e98afe7498fb5daf1f36ac2d78acc339464f950703b8c019892f982b90b` |
| Path maps `b=/b` and `a=/a<b` | `51b8cf87749e5f454f8bff6e17a9e9df7b4a4232ba85a6bcdd92a16611ba704f` |
| Name for machine `0123456789abcdef`, profile `p<1>`, path `/w/é&`, key `K1` | `0123456789abcdef_d238664a_K1` |
| Format 2 name, profile `p`, logical path `work/a&b`, key `K2` | `0123456789abcdef_fd6c2b6a_K2` |
| Shared scope hash | `402883a7` |

The plan vector has machine `0123456789abcdef`, provider identity 64 times `a`, endpoint `https://api.example.invalid`, organization `org`, project `project`, the digest for no path maps, operation push, no state:

- Local: `K1` = `local` in profile `p<1>`, path `/w/é&`; shared `NEW` = `x`.
- Remote: ID `s1`, revision `r1`, value `remote`, the first name above with its note.
- Plan digest `564fe8d29f9afcb1de88ebe761905e3707899566c45bd0d8392f11535cfde92a`. After resolving the conflict with `remote`: `9b851564073e3bd16d8c448864b0816ad9a5179d5d149d9a30f5f68fd4fe7dad`.
- The same input as a pull: `1dcb6096cab7d705c630666089d5455c522499bc6aa4df60711f0b7f051535a9`, resolved with `remote` `25e7bf5c7156f79d0891c9ce1d68467136b8cab3ff0685f134aa698ac9d5a224`.
- The pull resolved with `local`: `c9c8e22f85618727a48b898c2bdb27e6e6a5724e0def1378e6114c5050269a43`. This value is Odin's, computed with Go's encoder after setting the three `intended_*` fields. Go itself gives `362ace6fde7f899f91104ac6144aa524be5d7fd1366fdeb89e7da3d0b63c8fbb` without them, see [decision 12](#decisions-and-deviations).
- Entry ID of `NEW` `4f0a1eaf825baeff61c67c412b98d42d27a44696d85ba732a3c2ab4a305d385c`, of `K1` `cd65673d3e12d728569a3893c681f8c7f26048329ca9118cee27cdf4c7665394`.

## Selection

```odin
Shared_Mode :: kernel.Shared
Selector_Options :: struct {
	include_profiles, include_paths, include_keys, exclude_profiles, exclude_paths, exclude_keys: []string,
	shared: string, // "" means include
}
Selector :: struct { /* the same six lists, sorted and without duplicates */ mode: Shared_Mode, digest: model.Digest, is_default: bool }

make_selector :: proc(o: Selector_Options, a: mem.Allocator) -> (Selector, fault.Error)
includes      :: proc(s: ^Selector, id: model.Identity) -> bool
select        :: proc(s: ^Selector, ids: []model.Identity, a: mem.Allocator) -> ([]bool, fault.Error)
```

- `make_selector` checks in Go's order: mode, included profiles, excluded profiles, included keys, excluded keys, included paths, excluded paths. Texts are those of `normalizeSyncSelector` and its two helpers. Lists sort by bytes.
- `includes` compares strings, fills a `kernel.Match` and calls `kernel.selected`. For a shared entry it leaves profile and path fields false.
- `select` checks every identity before it excludes anything, so that a broken identity cannot hide behind the reserved key. Its error is `invalid sync identity: ...`. Go also reports an ambiguous ID, which would need a SHA-256 collision; this is left out.
- `KINKO_BWS_ACCESS_TOKEN` is the reserved key. It is excluded for every provider, because it is a credential of this machine.

**Globs.** `glob_match(pattern, name: string) -> (matched, bad: bool)` is a port of `path.Match` of Go 1.27.3. Do not use `core:path/slashpath.match`: it is the older algorithm and returns no error for some malformed patterns. A pattern is checked by matching it against the empty name. `*` and `?` do not match `/`, which matters for profile names only. The malformed text is `malformed glob "[": syntax error in pattern`.

## Path maps

Config key `sync.paths.v1` is a JSON array of path maps (F26). The next iterations of other providers use it too; nothing in it is specific to BWS.

```odin
parse_path_map   :: proc(value: string, a: mem.Allocator) -> (model.Path_Map, fault.Error) // anchor=/root
check_path_maps  :: proc(maps: []model.Path_Map, a: mem.Allocator) -> fault.Error
resolve_path_maps :: proc(config: map[string]string, given: []model.Path_Map, a: mem.Allocator) -> ([]model.Path_Map, fault.Error)
path_map_digest  :: proc(maps: []model.Path_Map, a: mem.Allocator) -> (model.Digest, fault.Error)
to_logical       :: proc(local: string, maps: []model.Path_Map, a: mem.Allocator) -> (string, fault.Error)
to_local         :: proc(logical: string, maps: []model.Path_Map, a: mem.Allocator) -> (string, fault.Error)
```

- Maps given on the command line replace the stored ones completely.
- Decode: unknown members are ignored, `null` means none. The type names in errors are `kinko.syncPathMap` and `[]kinko.syncPathMap`, for example `json: cannot unmarshal number into .0 of type kinko.syncPathMap`. Prefixes: `decode encrypted sync path maps: `, `validate encrypted sync path maps: `.
- `to_logical` uses the longest root that contains the path. A root contains itself and everything below it. The logical path is the anchor, or the anchor, `/` and the rest of the path after the root. Root `/` has no extra separator.
- `to_local` finds the anchor and appends a separator and the rest. The separator inside local paths is `\` on Windows and `/` elsewhere; a logical path always uses `/`, so both procedures convert.
- Checked paths have no `.` and `..`, so `to_local` needs no cleaning and its result cannot leave the root. The Go check `logical path escapes its mapped root` cannot fail; use an assertion.
- Nothing here touches the file system.

`check_local` makes these checks in this order. The volume check is the same on all platforms. The last two use the rules of the platform kinko runs on, as Go does: `gostd.is_abs_path` and `gostd.clean_path`, not a test for a leading `/` and not the `_posix` versions.

| Refused | Text |
|---|---|
| Empty, or contains NUL | `path is empty or contains NUL` |
| Starts with a letter and `:`, or with `\\` | `path uses unsupported platform volume syntax` |
| `gostd.is_abs_path` is false | `path must be absolute` |
| `gostd.clean_path` changes it | `path must already be cleaned` |

On Windows this refuses all normal paths: `C:\x` and `\\srv\share\x` by the second check, `/work/project` and `\work` by the third, because they have no volume. So path scopes cannot be synchronized there. Go behaves the same; only the device form `\??\c:\x` passes in both. Shared entries work. Keep this and say so in the README.

## Local entries

```odin
Local :: struct { scope: model.Scope, key, value: string }
local_scope_of :: proc(id: model.Identity, maps: []model.Path_Map, a: mem.Allocator) -> (model.Scope, fault.Error) // materializedIdentityScopeRef
```

`collect_local` of `src/sync/run/collect.odin` produces the entries with these rules:

- Skip the reserved key in every scope.
- Order: path entries by profile, path and key, then shared entries by key. Go sorts by a formatted string; the order is visible only in the index of `local entry N: `.
- Paths are normalized with `app.normalize_path_input` (trim, remove the `-` of a leading `-/`), then `gostd.clean_path`. A path that is not absolute gives 11 `A stored path scope is invalid for sync.`
- `f.check_scopes` sees all scopes, also those without entries. For BWS it looks for equal scope hashes: 11 `Scope hash collision HASH between REF and REF.` with `shared` or `profile="p" path="/x"`. Scopes are compared in sorted order. The check always uses format 1 hashes. A format without such names leaves the procedure nil.

## Planning

```odin
Plan_Input :: struct {
	operation: model.Operation,
	local:     []Local,
	records:   []model.Record,
	stored:    ^model.Stored,
	selector:  ^Selector,
	ctx:       ^model.Context,
	format:    ^model.Format,
}
build_plan :: proc(in_: Plan_Input, a: mem.Allocator) -> (model.Plan, fault.Error)
build_plan_from_state :: proc(in_: Plan_Input, state: ^model.State, a: mem.Allocator) -> (model.Plan, fault.Error)
```

Steps, in this order, because the first error is what Go reports:

1. `format.check_context`.
2. Local identities. With path maps, a path becomes logical; without, it stays local. Errors: `local entry N: ...`, `duplicate local sync identity ID`.
3. `format.observe`.
4. `format.read_state`, only if something is stored.
5. Ownership: `check_owners` with the checks and texts of `ownershipRecordsForPlan`, sorted by `stored_key`. The first check is `is_lower_hex(o.stored_key, 64)` and `o.id` equal to it, else `ownership record %q has an invalid entry identity` with the stored key. `read_state` accepts any key, as Go, so that status and reset still work.
6. Merge by entry ID. Different identities for one ID would need a hash collision, so Go's three `disagrees` texts are assertions here.
7. Selection. An empty result has kind `Empty_Selection` and the text `effective sync selection is empty for a mutating workflow`.
8. For each selected entry in order of its ID: clone the identity, fill `kernel.Seen`, call `kernel.classify`, build the action.
9. `finish_plan`.

Push, pull and online status can supply a state already decoded for the same planning context. The planner still checks the context, selection and ownership. Before building selected actions it rejects distinct identities that would write the same local profile, scope, path and key, including identities from the relevant stored state. The resulting plan owns the values it retains.

Everything that Go iterates in map order is iterated in sorted order. Go reports a random one of several errors; Odin reports the first.

### Action fields

| Field | Value |
|---|---|
| `pin` | From `observe`, if the record exists |
| `local_sha256` | Whenever the entry exists locally, for every operation |
| `intended_*` | Set by `set_intended` if the entry exists locally and the operation is not pull or bootstrap. `resolve_conflicts` sets them for the rest, see [Policies](#policies). So every action with the effect `Write_Remote` has them |
| `remote_delete_allowed` | A baseline with a record ID, and the record is absent or has this ID; or ownership with the same ID and the same revision as the record |
| `needs` | `Delete` for `Delete_Remote`, `Read` and `Write` for `Write_Remote`, else `Read` |
| `reason` | Table below, empty without a conflict |

```odin
@(private) set_intended :: proc(action: ^model.Action, f: ^model.Format, a: mem.Allocator)
```

It copies `local_sha256` to `intended_value_sha256`. With `has_metadata` it also sets the name and the metadata hash from `format.intended`. If that procedure fails, only the value hash is set, as in Go, and `check_plan` refuses the plan.

`same_revision` compares the baseline revision with the record. `local_as_base` compares the hash of the local value with the baseline hash.

### Classification

`target` is the side that the operation changes: the local side for pull and bootstrap, the remote side for all others.

| Local | Remote | Baseline | Push | Pull |
|---|---|---|---|---|
| yes | no | no | create | ignore |
| yes | no | yes | conflict | delete if local is unchanged, else conflict |
| no | yes | no | ignore | create |
| no | yes | yes | delete if the revision is unchanged, else conflict | conflict |
| equal values | | | adopt; unchanged if hash and revision match the baseline | adopt; unchanged if the hash matches |
| different values | | no | conflict | conflict |
| different values | | yes | update if the revision is unchanged, else conflict | update if local is unchanged, else conflict |
| no | no | yes | unchanged | unchanged |

| `kernel.Reason` | Text |
|---|---|
| `Remote_Deleted` | `remote secret was deleted after the last sync` |
| `No_Baseline` | `local and remote values differ without a sync baseline` |
| `Remote_Changed` | `remote secret changed after the last sync` |
| `Remote_Changed_After_Local_Delete` | `remote secret changed after the local deletion` |
| `Local_Deleted` | `local secret was deleted after the last sync` |
| `Local_Changed` | `local secret changed after the last sync` |
| `Local_Changed_After_Remote_Delete` | `local secret changed after the remote deletion` |

## Policies

```odin
Conflict_Policy :: enum u8 { Fail, Local, Remote, Skip }
Rule            :: struct { entry_id: string, by: kernel.Resolution }
parse_conflict_policy :: proc(s: string, a: mem.Allocator) -> (Conflict_Policy, fault.Error) // "" is fail
parse_resolution      :: proc(s: string, a: mem.Allocator) -> (kernel.Resolution, fault.Error)
parse_delete_mode     :: proc(s: string, a: mem.Allocator) -> (kernel.Delete_Mode, fault.Error) // "" is auto

resolve_conflicts :: proc(p: ^model.Plan, f: ^model.Format, policy: Conflict_Policy, rules: []Rule, force: bool, a: mem.Allocator) -> fault.Error
limit_deletions   :: proc(p: ^model.Plan, f: ^model.Format, mode: kernel.Delete_Mode, yes: bool, a: mem.Allocator) -> fault.Error
```

**Conflicts.** `force` together with a policy or a rule is refused. Every rule must name a current conflict. A rule wins over the policy; `force` means `local` for push and `remote` for pull, and is refused for other operations. Then `kernel.resolve` decides.

| `Refusal` | Text after `resolve conflict ID: ` |
|---|---|
| `Local_Absent` | `cannot delete an absent local side` |
| `Remote_Absent` | `cannot delete an absent remote side` |
| `No_Proof` | `remote deletion lacks baseline, ownership, or exact prune acknowledgement` |
| `No_Proof_Local_Wins` | `local-wins remote deletion lacks ownership proof` |
| `No_Side` | `remote resolution has no present side` |

If the resolved action has `kernel.effect` = `Write_Remote` and no `intended_value_sha256`, call `set_intended`. This happens when a pull or bootstrap is resolved with `local`. Without these pins the executor could not check that the name is free, verify the written record or resume. In all other cases the fields stay as `build_plan` left them, so the digests are Go's. A push resolved with `remote` therefore still shows the hash of the local value in `intended_value_sha256`. It says nothing about the value that is written, see below.

A resolved action gets the reason `conflict resolved by RESOLUTION` with the final resolution, and leaves the conflict list. A skipped one becomes `ignore`.

**Deletions.** `keep` turns every deletion into `ignore` with the reason `deletion retained by keep policy` and `needs` = `Read`. Otherwise a remote deletion without proof fails: `remote deletion ID lacks baseline, ownership, or exact prune acknowledgement`. `confirm` without `--yes` fails if at least one deletion is planned: `confirm deletion mode requires yes for a plan containing deletions`.

Both end with `finish_plan`. They do not repeat `check_plan` on the plan that was just built; sync-run calls it before a checkpoint is created and before execution.

### Which side changes, and what is remembered

This is the part where Odin differs from Go. sync-run must take both answers from the kernel.

```odin
effect         :: proc(target: Side, kind: Kind, by: Resolution) -> Effect
baseline_after :: proc(kind: Kind, e: Effect, remote: bool) -> Baseline
```

| Action | Effect |
|---|---|
| Create, update without rule | Write the target side |
| Create, update by `local` | Write remote |
| Create, update by `remote` | Write local |
| Delete without rule | Delete on the target side |
| Delete by `delete-local`, `delete-remote` | Delete on that side |
| Adopt, unchanged, conflict, ignore | None |

| Finished action | Baseline and ownership |
|---|---|
| Create, update, adopt; unchanged while the record exists | `Record`: store the baseline with the confirmed ID and revision; store the ownership too if both are known. Reconcile never supplies an owner |
| Unchanged while both sides are absent | `Drop`: remove the baseline, keep the ownership |
| Local deletion while the record still exists | `Drop` |
| Any other deletion | `Drop_Owned`: remove both |
| Ignore, conflict | `Keep`: change nothing |

Consequences for sync-run:

- A push can change the vault, and a pull can change the other side. Save the vault whenever an action has a local effect, before the state.
- A local effect in a push needs the value of the record that was read, not of the local entry.
- Use `intended_*` only if the effect is `Write_Remote`. After `Write_Local` the baseline gets value hash and name of the record.
- Everything that Go does for a push because it changes the other side depends on the effect: check for a free name, checkpoint, resume check of the local value, check of the written record. A pull with a `local` rule needs all of it, and a provider with `Write`.
- The preview shows kind and reason, which name the resolution. Go's output stays the same.

## Status

```odin
Status :: struct {
	online: bool, provider_identity: string, selector_digest: model.Digest,
	formats: []int, path_maps: []model.Path_Map,
	baseline_health, checkpoint_health: string,
	drift: []Item,
}
Item :: struct { action, profile, scope, path, key, reason: string }
Status_Input :: struct {
	using plan:  Plan_Input,       // operation is ignored; offline also records and ctx, which may be nil
	online:      bool,
	has_records: bool,             // the provider was listed; an empty list is a valid answer
	path_maps:   []model.Path_Map, // the resolved maps, for display only
}
build_status :: proc(in_: Status_Input, a: mem.Allocator) -> (Status, fault.Error)
put_status   :: proc(out: ^gostd.Json_Out, s: ^Status) // no HTML escaping, as Go's encoder there
kind_name    :: proc(k: kernel.Kind) -> string
```

- JSON fields in order: `online`, `provider_identity`o, `selector_digest`, `formats`, `path_maps`, `baseline_health`, `checkpoint_health`, `drift`. An item has `action`, `profile`o, `scope`, `path`o, `key`, `reason`o. Empty `path_maps` prints `null`, empty `formats` and `drift` print `[]`.
- `baseline_health` is `absent` without state, else `healthy`. `checkpoint_health` is `absent` or the phase.
- `path_maps` of the status is a copy of `in_.path_maps`, online and offline.
- Offline: `read_state` with a nil context, then the local identities, then `select` on both to check them. Compare nothing. Local identities have an empty provider, realm and machine and always a `local:` path. Maps are not applied, so a path without a map is no error, as in Go. If mapping were applied, `local path ... is not covered by a sync path map` would break the command.
- Online with `has_records` = false fails with `online sync status requires a pinned provider snapshot`, after the state was read. An empty slice cannot tell this from a provider without records.
- Online: build a plan with operation reconcile. Every action except unchanged and adopt is drift. An empty selection is not an error; the drift is empty.
- Sort drift by the concatenation scope, profile, path, key. `path` keeps its `local:` or `logical:` prefix.
- `provider_identity` online is that of the context. Offline, and online with an empty selection, it is that of the first baseline by stored key, else of the first owner, else the SHA-256 of `kinko.sync.maintenance.local`. Only format 2 is asked. For format 1 it is always the last one.

Go does not pass path maps to the online status and to reconcile, so mapped entries are reported as drift there (seen in the source, not run). sync-run passes them in `ctx.path_maps`, [decision 13](#decisions-and-deviations).

## BWS format

`src/bws/format` exports `FORMAT: model.Format` and the procedures below.

### Names and notes (F32)

```odin
Note :: struct { format: int, machine, profile, scope, path, key: string } // path is physical (1) or logical (2)
scope_hash   :: proc(format: int, profile, scope, path: string) -> [8]u8
build_name   :: proc(format: int, id: model.Identity, a: mem.Allocator) -> string
parse_name   :: proc(machine, name: string) -> (hash, key: string, ok: bool) // borrows
encode_note  :: proc(n: Note, a: mem.Allocator) -> (string, fault.Error)
parse_note   :: proc(text: string, a: mem.Allocator) -> (Note, fault.Error)
check_name   :: proc(machine, name: string, n: Note, a := context.allocator) -> fault.Error
```

- Name: machine ID, `_`, scope hash, `_`, key.
- Scope hash: the first four bytes, as eight hex digits, of the SHA-256 of `kinko.scope.v1` or `kinko.scope.v2`, profile, scope, path, joined with NUL. Shared has an empty profile and path.
- Format 1 note: `kinko_sync_format`, `machine_id`, `profile`o, `scope`, `path`o, `key`. Format 2 has `logical_path`o in place of `path`. The JSON rules are those under [Bytes](#bytes).
- An entry with a logical path gets format 2, every other entry format 1, also shared ones.
- Read `kinko_sync_format` first, then parse strictly: unknown members and a second JSON value are errors, member names compare without regard to case, the last duplicate wins.
- Checks and texts as `normalizeBWSNoteMetadata`, `normalizeBWSNoteMetadataV2`, `verifyNoteMatchesName` and `verifyNoteMatchesNameV2`. Only format 2 refuses the reserved key in a note; format 1 accepts it and the selection drops it. Keep both.
- A format 1 path is trimmed and cleaned before the hash is checked. A relative path is an error here. Go resolves it against the working directory and then compares the hash.
- The caller's allocator owns any dynamically formatted error from `check_name`.

### Context, records and pins

- `check_context`: texts of `validateSyncPlanContext`. The endpoint is attribute `endpoint`.
- `observe` follows `validateRemotePlanSecrets`: duplicate IDs first (11 `Duplicate BWS secret ids: A, B.`), then for each record project and organization, name prefix, metadata, duplicate names, duplicate entries. Broken metadata is collected, and all IDs are reported at the end in sorted order.
- The organization of a record must match only if one is configured. If none is configured, the pin stores a clone of the observed one, see [Memory](#memory).
- `check_pin`: `validateSecretPrecondition`. It must run on a fresh read before every change.
- `infer_context`: `inferSyncPlanContext`, used by reconcile. An empty organization agrees with any other, two different ones do not.
- `state_context`: `inferMaintenanceContext`, used by metadata upgrade and prune. It checks the owners itself, sorted by stored key, with its own texts such as `maintenance ownership record %q is invalid` with the stored key.

### State format 1 (F27)

Config key `sync.bws.v1`. Go no longer writes this format, but reads it. Odin does the same.

```json
{"format":1,"machine_id":"...","project_id":"...","entries":{"NAME":{"secret_id":"...","name":"NAME",
"profile":"...","scope":"path","path":"/x","key":"K","revision_date":"...","value_sha256":"..."}}}
```

Checks: `validateBWSSyncState`, entries in sorted order. The member name must equal `name` and the name built from the fields. Two entries must not share a secret ID or a scope hash. `read_state` turns each entry into a `Baseline` with the boundary of the given context. There is no ownership.

If the state names another machine or realm than the context, it says nothing about this vault. `read_state` then returns no baselines and sets `State.notice` to the text of [sync-run](design-odin-sync-run.md#state-of-another-machine-or-project); `write_state` drops these entries. With a nil context nothing counts as foreign.

With a nil context the identity has an empty provider, and realm and machine from `project_id` and `machine_id` of the state, as `resetStateIdentities`. The boundary has an empty identity, the same realm and no endpoint. The entry IDs then differ from those of an online plan, but they are what Go prints for a reset of format 1. `stored_key` is the name, which `forget` needs.

The prefixes are `decode legacy BWS sync state: ` and `validate legacy BWS sync state: `.

### State format 2 (F28)

| Member | Content |
|---|---|
| `format` | 2 |
| `context`o | `provider_identity`, `endpoint`, `organization_id`o, `project_id`, `machine_id`, `path_map_digest`o, in this order |
| `entries` | Entry ID to entry |
| `ownership` | Entry ID to `secret_id`, `provider_identity`, `revision`, `identity`, in this order |
| `checkpoint`o | [Checkpoint](#bytes) |
| `metadata_upgrade`o | [Upgrade](#bytes) |
| any other | Kept as it is |

An entry has its members sorted by name: `endpoint`, `key`, `local_path`o, `logical_path`o, `machine_id`, `name`, `organization_id`o, `profile`o, `project_id`, `provider_identity`, `revision`, `schema`, `scope`, `secret_id`, `value_sha256`, and unknown ones between them. `schema` is `kinko.sync.state.entry.v2`. The root is sorted by name too.

**Reading.** `open_state` checks text, root object and format number. `read_state` decodes in the order context, entries, ownership, checkpoint, upgrade. Checks are those of Go's `validate...` procedures; where Go loops over a map, use the order of the table above.

| Input | Text |
|---|---|
| Empty or white space | `BWS sync state is empty` |
| `null` | `BWS sync state must be a JSON object` |
| `[]` | `decode BWS sync state envelope: json: cannot unmarshal array into Go value of type map[string]jsontext.Value` |
| `{` | `decode BWS sync state envelope: unexpected EOF` |
| `{"format":2}{}` | `decode BWS sync state envelope: multiple JSON values` |
| `{"format":2} x` | `decode BWS sync state envelope: invalid character 'x' looking for beginning of value` |
| No `format`, or `Format` | `BWS sync state format is required` |
| `"format":"2"` or `2.0` | `decode BWS sync state format: json: cannot unmarshal string into Go value of type int`, `... number 2.0 into ...` |
| `"format":3` or `null` | `unsupported BWS sync state format 3`, `... 0` |
| `"context":3` | `decode BWS sync provider context: json: cannot unmarshal number into Go value of type kinko.syncPlanContext` |
| Wrong field in the context | `... into Go struct field .provider_identity of type string` |
| Entry is `null` | `decode BWS sync state entry "a": unsupported schema ""` |
| Wrong field in an entry | `... into Go struct field syncStateEntryV2.schema of type string` |
| Wrong field in ownership | `decode BWS sync ownership: ... Go struct field .a.identity.key of type string` |
| Unknown member in the checkpoint, at any level | `decode BWS sync checkpoint: json: unknown field "zz"` |
| Unknown upgrade phase | `validate BWS metadata-upgrade checkpoint: unsupported metadata-upgrade phase ""` |

- Root members compare exactly and the last duplicate wins. Fields of structs compare without regard to case.
- Null means absent for `context`, `entries`, `ownership`, `checkpoint`, `metadata_upgrade`.
- The member name of an entry must equal its computed ID: `entry "a" has an invalid entry identity`. Go does not notice and plans without that baseline.
- The member name of an owner is not checked here. It stays in `Owner.stored_key`, and `check_owners` or `state_context` refuse it later.
- `"confirmed":null` decodes as an empty list; Go writes it in its first checkpoint.
- An unknown kind number, operation, capability or `resolution` text in a checkpoint is an error. Go accepts some of them and refuses the checkpoint later.
- Decode a digest member as a string first. Convert it at the point where Go checks the field, so that a type error or an unknown member elsewhere is still reported first. In a checkpoint: `sync checkpoint digest pins are invalid`, `sync checkpoint contains an invalid action id`, and for the digests that Go does not check there (`entry_id`, those of a precondition, `intended_*`) `sync checkpoint contains an invalid digest`. For the last group an empty text means absent.
- An empty string under `sync.bws.v1` counts as absent, as on Go's public path. sync-run decides this before `open_state`.

**Writing.** `write_state` starts from the stored root and changes only what the edit names.

1. If nothing is stored, start with an empty object. If format 1 is stored, replace `entries` by the converted baselines first. This needs `e.ctx`; without it fail with `BWS sync state format 1 cannot be converted without a provider context`. All other root members stay, also `machine_id` and `project_id`.
2. Apply each change under the member name `Change.id`. For `Record` it must equal the entry ID of the baseline's identity, and of the owner's if there is one (assertion):

   | `what` | `entries[id]` | `ownership[id]` |
   |---|---|---|
   | `Record` with an owner | Replaced | Replaced |
   | `Record` without an owner | Replaced | Not touched: raw bytes stay, a missing one stays missing |
   | `Drop` | Removed | Not touched |
   | `Drop_Owned` | Removed | Removed |
   | `Keep` | Not touched | Not touched |

   An owner without a record ID leaves the ownership as it is. `Edit.disown` then removes the members with these names from `ownership`, and nothing else.

   Entries and owners that are not named keep their exact bytes. They are not decoded, so an entry of an unknown schema survives.
3. `Record` first checks the fields of the baseline as Go's `validateSyncStateEntryV2`. A failure is `encode selected BWS sync entry %q: ` with the member name, then its text, and nothing is written. It keeps unknown members of the old entry and removes known ones that are now empty. An old entry that is no object has none. For a logical path, `local_path` is `Baseline.local_path` . If that is empty, the old entry's `local_path` stays if its logical path is equal, else the member is left out. The caller fills it, because `src/bws/format` has no path maps: sync-run calls `sync.to_local` and leaves the field empty on an error, as `updateV2StateForConfirmedAction`; reconcile copies it from the old baseline. For a `local:` path the member always comes from the identity.
4. Write `context` if `e.ctx` is given, after `check_context`. Without one a stored context keeps its bytes, and none is added. Write `checkpoint` if the edit has one, else keep the stored one. Write `metadata_upgrade` if the edit has one, else remove it.
5. Always write `entries` and `ownership`, as `{}` if they are empty, missing or null. If one of them has another type: `decode existing BWS sync entries: ...`, `decode existing BWS sync ownership: ...`.
6. Set `format` to 2 and write the members sorted by name, without white space between them. An empty edit on nothing gives `{"entries":{},"format":2,"ownership":{}}`.

Raw values are copied byte by byte, with their inner white space, number spelling and invalid UTF-8. Member names are decoded and encoded again.

`forget` serves `sync reset`: remove the named entries and, if asked, the checkpoint. It keeps the format number, the ownership and everything else. It never adds `ownership`. `entries` holds stored keys: for format 1 these are names. Nil means that baselines are not reset, and the member `entries` stays as it is. An empty list still writes the member, as `{}` if it was missing, as Go.

Saving a checkpoint in the middle of a run is an edit with no changes and a checkpoint. sync-run also passes the context, so that a format 1 state is converted at the first save.

**Compatibility.** Go reads what Odin writes and the reverse. For a state that Go wrote, the bytes of an unchanged part are equal. An interrupted Go run can be continued by Odin if the plan digest is equal, which the known answers and the differential test check.

## Errors and exit codes

| Where | Code | Printed text |
|---|---|---|
| `make_selector`, `parse_*`, `check_path_maps` in the CLI preflight | 11 | `Invalid sync options.`, set by the caller |
| `resolve_path_maps` | 1 | Its own text |
| `open_state` | 14 | `Encrypted BWS sync state is invalid.`, set by the caller |
| `collect_local` | 11 | Its own text |
| `build_plan` in push and pull | 11 | `Could not build the completion sync plan.` |
| `resolve_conflicts` | 11 | `Invalid sync conflict resolution.` |
| `limit_deletions` | 11 | `Invalid sync deletion policy.` |
| Everything in status, reset, reconcile, prune | 1, or the code of the error | Its own text |

All errors of this area have code 1 unless a text above has a code. The caller puts the inner text into `cause`, where tests read it. New kinds for `fault.Kind`: `Empty_Selection` and `Sync_State_Invalid`. No text contains a secret value. Texts contain record IDs, names, keys and paths, as in Go.

## slap types

None. cli-delivery owns the flag structs and calls these procedures in its preflight: `make_selector`, `parse_path_map`, `check_path_maps`, `parse_conflict_policy`, `parse_resolution`, `parse_delete_mode`. A duplicate `--resolve` for one entry is refused while parsing. A `slap` or `core:flags` type never appears in this area.

## Go defects not ported

All five were reproduced with Go 1.27.3 and its V2 executor against an in-memory provider.

| No. | Go does | Odin does |
|---|---|---|
| D1 | `push` stores a baseline for a secret that exists only remotely. The next `push` deletes that secret | Ignored entries store nothing |
| D2 | `pull` with an entry that exists only locally saves the vault, then fails with 13 because the state needs a secret ID | Same rule; the command succeeds |
| D3 | `push --on-conflict=skip` stores the remote revision. The next plain `push` overwrites the remote value without a conflict | A skipped conflict stays a conflict |
| D4 | An entry that is gone on both sides makes saving the state fail | Its baseline is removed |
| D5 | The executor looks at the operation, not at the resolution. `push --on-conflict=remote` overwrites the remote value, `push --resolve ID=delete-local` deletes the remote secret, `pull` with `local` overwrites the local value | `effect` names the side. The existing design [BWS sync](design-bws-sync.md) says the same: the policy does not depend on the direction |

A baseline that Go stored through D1 or D3 looks like any other and cannot be detected. The release notes should say: run `sync reset` for the affected entries before the first push with the new version. `--delete=keep` protects against D1 only.

## Decisions and deviations

| No. | Decision | Difference to Go |
|---|---|---|
| 1 | Neutral planner, provider-specific `Format` | None visible. Extension by user decision |
| 2 | Defects D1 to D5 fixed | See above |
| 3 | `pull` with `delete-remote` needs `Delete`, not `Read` | Plan digest differs in this case only |
| 4 | Errors from maps in sorted order; offline status takes the first provider identity | Go picks a random one |
| 5 | Entry name in the state must equal the computed ID | Go plans without that baseline |
| 6 | Relative paths in the vault, in notes and in format 1 state are refused | Go resolves them against the working directory. kinko never writes one |
| 7 | Unknown kind, operation, capability or resolution, or an invalid digest, in a checkpoint is an error while decoding | Go refuses it later |
| 8 | Unknown members of a recorded entry are kept | Go drops them when it replaces an entry |
| 9 | Broken format 1 state has the prefix `validate legacy ...` also in status and reset | Go prints the inner text only |
| 10 | Policies do not verify the digest of the plan they get | None. `check_plan` runs before execution |
| 11 | Dead Go code is not ported | None |
| 12 | A pull or bootstrap resolved with `local` has `intended_name`, `intended_note_sha256` and `intended_value_sha256`. Follows from D5 | Plan digest differs in this case only. No stored checkpoint is affected: Go writes none for a pull |
| 13 | Online status and reconcile apply the stored path maps | Go shows mapped entries as drift. A path without a map is now an error there, as in push and pull |
| 14 | `check_plan` requires the intended value hash for every remote write | None for plans that Go can execute |
| 15 | Reject distinct selected sync identities that materialize to one local key. | A physical remote path could otherwise overwrite an existing local value represented by a logical path and be reported as a creation. |

## Platform notes

- No system call, thread, time or random source is used. The same code runs on macOS, Linux and Windows.
- `check_local` uses `gostd.is_abs_path` and `gostd.clean_path`, which select the rules of the platform. On Windows a POSIX path such as `/work/project` gives `path must be absolute`, never `path must already be cleaned`.
- Path maps from another platform are safe to decode: a root of the other platform is refused with a clear text, `path uses unsupported platform volume syntax` or `path must be absolute`.
- The selection of the platform rules lives in `gostd`. The tests of the `_windows` versions belong to that package; here one test per platform checks the four texts.

## Tests

Test files are in `tests/parity/sync-plan`. They use `src/sync`, `src/sync/model` and `src/bws/format` directly. No test here starts a process, opens a vault directory or needs the network. Seven cases need later packages and are written by `sync-run` in `tests/parity/sync-run`, under the same file names: T61:286 calls `collect_local`; T62:72, T62:98 and T63:78 test the preflight and its fresh read; T62:111 tests the prune plan; T72:29 and T72:91 save and load an encrypted configuration in a temporary directory, next to `folders.v1` and `user.setting`.

### Parity suites

| Suite | Test | Port |
|---|---|---|
| T49 | 8 | Five rows of `resolve_conflicts`; build the plan by hand with `local_sha256` and call `finish_plan` |
| | 44 | Two rows, text contains `absent` |
| T52 | 8 | Five rows of `limit_deletions`; `needs` is exactly `{Delete}` |
| T60 | 11, 39, 64, 97 | Parsing, aliases and longest prefix, round trip without file access, stored and given maps. The case alias still fails, because `WORK` is no valid anchor. Saving is replaced by a stored text from Go |
| T61 | 12, 71 | Both decision tables through `build_plan` with format 1 state. `wantForced` becomes a second run with `force`. Rows that ignore every record get one more ordinary entry, because an empty selection is an error now |
| | 139 | Broken records and the reserved key, through `observe` |
| | 222 | Two local entries with the same normalized path: `duplicate local sync identity` |
| | 244 | Collision through `check_scopes` with an injected hash |
| | 286 | Written by sync-run: `collect_local` |
| T62 | 9, 32, 41, 61 | Ownership revision, foreign boundary, selection and empty selection, `needs` |
| | 72, 98 | Written by sync-run. Its preflight: capabilities before any read, and `delete` alone is enough |
| | 111 | Written by sync-run. Its prune plan with exact IDs: a wrong or repeated ID leaves the plan unchanged |
| T63 | 11, 47, 56 | Deterministic digest without values, broken record before selection, pinned hashes |
| | 78 | Written by sync-run: `check_pin` in its fresh read. This package tests `check_pin` alone, with a changed revision and another project |
| | 101, 117 | Organization in the pin |
| | 133, 150 | `infer_context` |
| T69 | 10, 29, 38, 55, 69, 115, 141 | Hash vectors, trailing slash, names, collisions, format 1 notes |
| T70 | 9, 21, 54 | Format 2 hashes and notes |
| T71 | 8, 36, 69, 101 | Normalization, combination of rules, shared modes, broken identity with the reserved key |
| T72 | 9, 102, 185 | `open_state` and `read_state` with format 1; the kind is `Sync_State_Invalid` after the wrapper |
| | 29, 91 | Written by sync-run. Round trip next to other config keys. The writer of format 1 lives in the test fixture |
| T73 | 12, 30, 98, 129 | Formats, ownership after a reset, unknown fields |
| | 41 | `Record` without an owner: the raw ownership, the excluded entry of an unknown schema, the opaque checkpoint and `future` keep their bytes. The identity of the test uses provider 64 times `a`, so that it fits the baseline |
| | 170 | Context stored without entries, read by `state_context` |

These are all 53 tests: 2, 1, 4, 6, 7, 8, 7, 3, 4, 5 and 6. This package writes 46 of them, sync-run 7.

### Additional tests

- **Second provider.** `tests/fixture/sync_plan/peer_format.odin` is a `Format` without realm, attributes, record names and `Write`. `has_metadata` is false. `peer_record(id: model.Identity, value: string, a: mem.Allocator) -> model.Record` makes a record in which `observe` finds the identity; sync-run's fake provider uses it. All planner tests that do not mention Bitwarden run with both formats, and each plan must pass `check_plan`. A pin with a metadata hash must fail there with the peer format, one without it with the BWS format. `tests/repository_policy.py` of `foundation` makes sure that `src/sync` contains no `bws`, `bitwarden`, `organization` or `project_id`; the reserved key `KINKO_BWS_ACCESS_TOKEN` is the one exception. The JSON names in `model/json.odin` are fixed names and exempt. The exact rule is in the [contract](design-odin-migration.md#repository-policy).
- **Known answers.** The table above and every error text of this document.
- **Defects.** D1 to D5 as scenarios: sync twice, skip then sync, both sides gone, all resolutions in both directions.
- **Intended content.** For all inputs of `classify`, operations push, pull and bootstrap, all rules, and both formats: after a successful `resolve_conflicts` an action has `intended_value_sha256` if its effect is `Write_Remote`, and `check_plan` accepts the plan.
- **Baseline without ownership.** Reconcile a record without an owner: no owner appears. With an owner: its bytes stay, also unknown members.
- **State without a provider.** `read_state` with a nil context for both formats, reset of format 1 by name, offline status with a path that no map covers, online status with zero records and without a listing.
- **Owner keys.** `zz`, 64 hex digits of another entry, and a key with a control character: `read_state` succeeds, `build_plan` and `state_context` fail with the quoted key.
- **Lifetime.** Build a plan with no organization configured, overwrite the batch, the vault strings, the state text and the context with `0xAA` and free them, then compare the plan digest and run `check_plan`. Do the same for `infer_context`.
- **Exhaustive kernel.** All inputs of `classify`, `resolve`, `effect` and `limit_deletion` against a table that a Go program wrote. `classify` has 128 inputs.
- **Glob.** 20,000 stored cases of the Go fuzz run, among them all kinds of malformed patterns.
- **State.** Go writes 200 random states; read, write without changes, compare bytes. Truncate a state at every byte: an error, no crash.
- **Memory.** A failing allocator at each allocation of `build_plan`, `write_state` and the policies: an error, plan unchanged, nothing leaked.
- **Secrets.** Canary values never appear in a plan, state, status or error.

### Differential test

The `sync-run` package writes these scenarios into `tests/scenarios/sync-run/`, because this package has no command. With `kinko-go` as oracle and the fake `bws` of the bws area: `sync push --dry-run --json`, `sync pull --dry-run --json` and `sync status --online --json` for unchanged, changed, deleted and conflicting entries, each selector flag, path maps, both state formats, and all error texts. Then one side pushes and the other pulls and shows the status. Scenarios that touch D1 to D5 state what Odin does in the field `differs`, see [documented deviations](design-odin-cli-delivery.md#documented-deviations). So they compare Odin with this document and still show Go's defect in the reference run. Each scenario sets the machine ID after `init`, because entry IDs, their order and the digests depend on it.

## Quint model

`specs/sync_plan.qnt` ([draft](#quint-draft)) follows one entry through edits on both sides and syncs in both directions, with every rule, the keep mode and an exclusion. It imports `specs/extracted/sync_kernel.qnt`, which `raven-ir extract-quint` makes from the Odin kernel. So the model checks the code and not a copy.

| Promise | Meaning |
|---|---|
| `lost_edit` | Without a rule, no sync replaces or removes a value that the other side has not seen |
| `wrong_side` | Without a rule, push never changes the vault and pull never changes the other side |
| `rule_side` | A `local` rule never changes the vault, a `remote` rule never the other side |
| `fence` | An excluded entry and its baseline stay as they are |
| `unproved_delete` | A record is deleted only with a baseline or ownership |
| `keep` | `--delete=keep` deletes nothing |
| `false_baseline` | A baseline is stored only if both sides have the value |
| `stable` | The same sync again does nothing |

Three witnesses must be violated: a conflict occurs, an entry disappears on both sides, ownership outlives its baseline.

```sh
raven-quint verify specs/sync_plan.qnt --main sync_plan --invariant safe --backend tlc
```

The checkpoint, crashes and unclear results are sync-run's model.

**Replay adapter**, `replay/sync_plan/main.odin`. `last` holds the input of each step. `edit_here` and `edit_there` change a list of `Local` values and a list of records. `sync` calls the production code: `build_plan`, `resolve_conflicts`, `limit_deletions`, then applies `effect` and `baseline_after` in memory, calls `write_state` and reads the result back. `key_out` becomes an `exclude_keys` entry; an empty selection counts as no change.

`last.by` becomes the arguments of `resolve_conflicts` like this:

| `last.by` | Policy | Rules |
|---|---|---|
| `None` | `Fail` | none |
| `Local`, `Remote`, `Skip` | The same name | none |
| `Delete_Local`, `Delete_Remote` | `Fail` | One rule for the entry |

A policy without a conflict does nothing. A rule without a conflict is refused with `resolution rule ID matches no current conflict`, and nothing changes. The model does the same (`unmatched`). If a conflict exists, the adapter runs `Local`, `Remote` and `Skip` also as a rule on a copy and expects an equal plan.

If one entry fails with a refusal, nothing changes. After each step compare `here`, `there`, `base` and `owner`. Run it with the BWS format and with the peer format. At least 200 traces belong to the test task.

## Lean theorems

`raven-ir extract-lean src/sync/kernel -o proofs/extracted/SyncKernel.lean`. The proofs are in `proofs/SyncKernelProofs.lean` ([draft](#lean-draft)). `outcome` composes the kernel as the planner does.

| Theorem | Statement |
|---|---|
| `exclusion_wins` | A matching exclusion, the reserved key or the shared mode always excludes, whatever the include lists say |
| `selected_iff` | The exact meaning of a selection |
| `excluded_is_untouched` | An excluded entry has no effect and keeps its baseline, for all rules and modes |
| `push_is_safe`, `pull_is_safe` | Without a rule, a side is changed only if it was seen unchanged since the baseline, or was empty without one |
| `reason_iff_conflict` | Conflicts and only conflicts have a reason |
| `remote_delete_needs_proof` | No remote deletion without proof, none with `keep` |
| `rule_names_the_side` | A rule changes only the side it names |
| `ignored_keeps_baseline` | Fixes D1 and D3 |
| `record_needs_both` | A baseline is stored only if both sides have the entry afterwards |

**Mutants.** The test task changes a copy of the kernel, extracts it again and expects a failure of the unchanged proof file:

| Mutant | Lean | Quint |
|---|---|---|
| Key exclusion ignored for shared entries | `exclusion_wins`, `selected_iff` | `fence` |
| Push updates without comparing revisions | `push_is_safe` | `lost_edit` |
| Ignored entries store a baseline (D1, D3) | `ignored_keeps_baseline`, `record_needs_both` | `false_baseline` |
| The effect ignores a `remote` rule (D5) | `rule_names_the_side`, `record_needs_both` | `rule_side` |
| Deletion without proof accepted | `remote_delete_needs_proof` | Survives |

The last one survives in Quint because the planner never produces such an action; the check is a second line of defence for maintenance plans. Lean quantifies over the proof flag and finds it.

The theorems cover the extracted text. They do not cover the string comparisons that fill `Match` and `Seen`, SHA-256, JSON or the compiler.

## Benchmarks

Two parts, both with `-o:speed`:

1. **Planner alone.** Half of the entries exist on both sides with different values, 50 scopes, values of 64 bytes. Build, resolve with `local`, limit deletions. Go 1.27.3 needed on this machine:

| Entries | Go time | Go allocations |
|---|---|---|
| 10 | 0.20 ms | 0.4 MB |
| 1,000 | 20 ms | 48 MB |
| 10,000 | 195 ms | 508 MB |

2. **Whole command.** `sync push --dry-run --json` and `sync status --online --json` with 10, 1,000 and 10,000 entries and the fake `bws`, against `kinko-go.bin`, one warm-up, 20 runs, median and peak memory.

Target: not slower than Go in either part, and less peak memory. The measured SHA-256 of `core:crypto` costs 0.35 microseconds for 1,200 bytes, Go's 0.37. JSON writing decides the result, so avoid building texts twice.

## What was confirmed

Small programs outside the repository, deleted afterwards:

| Question | Result |
|---|---|
| Digests, names, notes, state bytes and error texts | Printed by Go 1.27.3 from the original sources; they are the tables above |
| Defects D1 to D5 | Reproduced with Go's executor and an in-memory provider |
| Glob port in Odin | 1,000,000 random pairs of pattern and name, 144,155 with a malformed pattern: no difference to Go |
| Kernel passes `raven-ir check` | Yes, no obligations. A field must not be called `local`: Lean reserves the word |
| Lean proofs | All pass with Lean 4.36.0. All five mutants are rejected |
| Quint model with the extracted kernel, including refused rules | TLC: 27,268 states, depth 13, no violation. Four of five mutants found, all three witnesses violated |
| Go digests of the pull vectors, with and without `intended_*` | Printed by Go; `validateSyncPlanShape` accepts the plan with the three fields |
| Offline status, reset of format 1, online status without a listing and with zero records | Go output is as described under [Status](#status) and [format 1](#state-format-1-f27) |
| Unusual ownership keys | Go decodes them; both later checks quote the raw key |
| Go merges a checkpoint into format 1 without a context | The result cannot be read again. So Odin refuses this |
| Windows path rules of Go 1.27.3, run on macOS | `/work/project` is not absolute; `\??\c:\x` is absolute and clean |
| SHA-256 speed in Odin | Table above; no own implementation is needed |

Not run: the Odin planner itself, the JSON writer, the replay adapter and Windows. The sanitizer build of the glob program did not link on this machine (a missing `asan` symbol), so it ran without it. No slap behaviour was in question.

## Shared interfaces

### Offered

| To | Interface |
|---|---|
| sync-run | `build_plan`, `resolve_conflicts`, `limit_deletions`, `finish_plan`, `check_plan`, `kernel.effect`, `kernel.baseline_after`, `local_scope_of`, `to_local`, `Format` with `check_pin`, `write_state`, `forget`, `infer_context`, `state_context`, `read_state` without a context |
| sync-run | Types `Checkpoint`, `Confirmed`, `Upgrade`, `put_checkpoint`, and their checks while decoding |
| sync-run | `build_status`, `put_status`, `Item`, `kind_name`, `path_map_digest` |
| cli-delivery | `make_selector`, `parse_path_map`, `check_path_maps`, `parse_conflict_policy`, `parse_resolution`, `parse_delete_mode` |
| bws | `format.FORMAT` for its descriptor, name and note procedures for the fake |
| sync-iroh | `Format`, the peer format of the tests as an example |
| all sync tests | The plan vector, the peer format, Go state fixtures |

### Needed

| From | Need |
|---|---|
| foundation | `gostd`: JSON parser with raw text, `prefix` mode and the type names above, writer with and without HTML escaping and with a sink, `quote`, `trim_space`, `clean_path`, `is_abs_path`. `keys.validate_env_key` |
| cli-delivery | `fault.Error` with the kinds `Empty_Selection` and `Sync_State_Invalid` |
| sync-run | `collect_local`. Follow `effect` and `baseline_after`, also for checkpoints and resume of a pull with a `local` rule; use `intended_*` only for `Write_Remote`; fill `Baseline.local_path`; give `Change.owner` only for confirmed changes, never in reconcile; pass the context in every edit; set `has_records` after a listing; save the vault after any local effect; call `check_plan` before a checkpoint and before execution; compare a stored checkpoint with the plan as Go does; pass path maps to status and reconcile; write `maintenance` with `put_identity` |

## Usage Examples

Plan a push:

```odin
ctx := model.Context{boundary = p.boundary, machine = meta.machine_id, path_maps = maps, path_map_digest = digest}
local := run.collect_local(&data, format, arena) or_return
batch, failure := p.list(p.data, secret)
plan := sync.build_plan({.Push, local, batch.records, &stored, &selector, &ctx, format}, arena) or_return
sync.resolve_conflicts(&plan, format, .Fail, rules, false, arena) or_return
sync.limit_deletions(&plan, format, .Auto, false, arena) or_return
```

What a user sees:

```bash
kinko sync push --provider=bws --select-key 'glob:APP_*' --dry-run
kinko sync push --provider=bws --resolve 'ENTRY_ID=remote'   # takes the remote value into the vault
kinko sync pull --provider=bws --map-path work=/home/me/work --delete=keep
```

## References

- [Design references](../references/README.md)
- [Existing BWS sync design](design-bws-sync.md)
- [Bitwarden provider](design-odin-bws.md), [vault](design-odin-vault.md), [secrets and shell](design-odin-secrets-shell.md), [CLI and delivery](design-odin-cli-delivery.md)
- [Parity matrix](../../impl-plans/active/odin-migration-parity.md)

## Appendix: checked drafts

These texts passed the checks named under [What was confirmed](#what-was-confirmed). Copy them.

### Kernel

`src/sync/kernel/kernel.odin`:

```odin
package sync_kernel

// Pure decisions of the sync planner. No imports, no strings, no pointers.

Shared :: enum u8 { Include, Exclude, Only }
Side   :: enum u8 { Local, Remote } // the side that an operation writes by default
Kind   :: enum u8 { Create, Update, Delete, Adopt, Unchanged, Conflict, Ignore } // numbers are on disk
Reason :: enum u8 {
	None, Remote_Deleted, No_Baseline, Remote_Changed, Remote_Changed_After_Local_Delete,
	Local_Deleted, Local_Changed, Local_Changed_After_Remote_Delete,
}
Resolution  :: enum u8 { None, Local, Remote, Delete_Local, Delete_Remote, Skip }
Refusal     :: enum u8 { None, Local_Absent, Remote_Absent, No_Proof, No_Proof_Local_Wins, No_Side }
Delete_Mode :: enum u8 { Auto, Keep, Confirm }
Effect      :: enum u8 { None, Write_Local, Write_Remote, Delete_Local, Delete_Remote }
Baseline    :: enum u8 { Keep, Record, Drop, Drop_Owned }

// Match holds the results of the string comparisons for one identity.
Match :: struct {
	shared, reserved: bool,
	profiles, profile_in, paths, path_in, keys, key_in: bool, // is there an include list, does it match
	profile_out, path_out, key_out: bool,                     // an exclude rule matches
}

selected :: proc(mode: Shared, m: Match) -> bool {
	if m.reserved || m.key_out || (m.keys && !m.key_in) {
		return false
	}
	if m.shared {
		return mode != .Exclude
	}
	if mode == .Only || m.profile_out || m.path_out {
		return false
	}
	return (!m.profiles || m.profile_in) && (!m.paths || m.path_in)
}

// Seen is one entry on both sides and in the stored baseline.
Seen :: struct {
	has_local, has_remote, has_base: bool,
	same_value:    bool, // local and remote hash are equal
	local_as_base: bool, // local hash equals the baseline hash
	same_revision: bool, // remote revision equals the baseline revision
}

Verdict :: struct { kind: Kind, reason: Reason }

classify :: proc(target: Side, s: Seen) -> Verdict {
	if target == .Local {
		return classify_pull(s)
	}
	return classify_push(s)
}

classify_push :: proc(s: Seen) -> Verdict {
	v := Verdict{.Ignore, .None}
	if s.has_local && !s.has_remote {
		if s.has_base { v = Verdict{.Conflict, .Remote_Deleted} } else { v.kind = .Create }
	} else if s.has_local && s.same_value {
		if s.has_base && s.local_as_base && s.same_revision { v.kind = .Unchanged } else { v.kind = .Adopt }
	} else if s.has_local {
		if !s.has_base {
			v = Verdict{.Conflict, .No_Baseline}
		} else if s.same_revision {
			v.kind = .Update
		} else {
			v = Verdict{.Conflict, .Remote_Changed}
		}
	} else if s.has_remote && s.has_base {
		if s.same_revision { v.kind = .Delete } else { v = Verdict{.Conflict, .Remote_Changed_After_Local_Delete} }
	} else if s.has_base {
		v.kind = .Unchanged
	}
	return v
}

classify_pull :: proc(s: Seen) -> Verdict {
	v := Verdict{.Ignore, .None}
	if s.has_remote && !s.has_local {
		if s.has_base { v = Verdict{.Conflict, .Local_Deleted} } else { v.kind = .Create }
	} else if s.has_remote && s.same_value {
		if s.has_base && s.local_as_base { v.kind = .Unchanged } else { v.kind = .Adopt }
	} else if s.has_remote {
		if !s.has_base {
			v = Verdict{.Conflict, .No_Baseline}
		} else if s.local_as_base {
			v.kind = .Update
		} else {
			v = Verdict{.Conflict, .Local_Changed}
		}
	} else if s.has_local && s.has_base {
		if s.local_as_base { v.kind = .Delete } else { v = Verdict{.Conflict, .Local_Changed_After_Remote_Delete} }
	} else if s.has_base {
		v.kind = .Unchanged
	}
	return v
}

Resolved :: struct { kind: Kind, resolution: Resolution, refusal: Refusal }

// resolve turns a conflict into an action. proof: the remote record may be deleted.
resolve :: proc(want: Resolution, has_local, has_remote, proof: bool) -> Resolved {
	r := Resolved{.Conflict, want, .None}
	if want == .Skip {
		r.kind = .Ignore
	} else if want == .Delete_Local {
		if has_local { r.kind = .Delete } else { r.refusal = .Local_Absent }
	} else if want == .Delete_Remote {
		if !has_remote { r.refusal = .Remote_Absent } else if !proof { r.refusal = .No_Proof } else { r.kind = .Delete }
	} else if want == .Local {
		if has_local && has_remote {
			r.kind = .Update
		} else if has_local {
			r.kind = .Create
		} else if proof {
			r.kind = .Delete
			r.resolution = .Delete_Remote
		} else {
			r.refusal = .No_Proof_Local_Wins
		}
	} else if want == .Remote {
		if has_local && has_remote {
			r.kind = .Update
		} else if has_remote {
			r.kind = .Create
		} else if has_local {
			r.kind = .Delete
			r.resolution = .Delete_Local
		} else {
			r.refusal = .No_Side
		}
	}
	return r
}

// effect names the one side that an action changes. The executor must follow it.
effect :: proc(target: Side, kind: Kind, by: Resolution) -> Effect {
	if kind == .Delete {
		if by == .Delete_Local || (by != .Delete_Remote && target == .Local) { return .Delete_Local }
		return .Delete_Remote
	}
	if kind == .Create || kind == .Update {
		if by == .Remote || (by != .Local && target == .Local) { return .Write_Local }
		return .Write_Remote
	}
	return .None
}

Deletion :: struct { kind: Kind, refused: bool }

// limit_deletion applies the deletion mode to one action.
limit_deletion :: proc(mode: Delete_Mode, kind: Kind, e: Effect, proof: bool) -> Deletion {
	d := Deletion{kind, false}
	if kind != .Delete { return d }
	if mode == .Keep {
		d.kind = .Ignore
	} else {
		d.refused = e == .Delete_Remote && !proof
	}
	return d
}

// baseline_after says what the finished action does to the stored baseline.
baseline_after :: proc(kind: Kind, e: Effect, remote: bool) -> Baseline {
	if kind == .Delete {
		if e == .Delete_Local && remote { return .Drop }
		return .Drop_Owned
	}
	if kind == .Unchanged && !remote { return .Drop }
	if kind == .Ignore || kind == .Conflict { return .Keep }
	return .Record
}
```

### Glob

`src/sync/glob.odin`:

```odin
// path.Match of Go 1.27.3. bad: the pattern is malformed.
glob_match :: proc(pattern, name: string) -> (matched, bad: bool) {
	pattern, name := pattern, name
	outer: for len(pattern) > 0 {
		star: bool
		chunk: string
		star, chunk, pattern = scan_chunk(pattern)
		if star && chunk == "" { return strings.index_byte(name, '/') < 0, false }
		rest, ok, broken := match_chunk(chunk, name)
		if ok && (len(rest) == 0 || len(pattern) > 0) { name = rest; continue }
		if broken { return false, true }
		if star {
			for i := 0; i < len(name) && name[i] != '/'; i += 1 {
				rest, ok, broken = match_chunk(chunk, name[i+1:])
				if ok {
					if len(pattern) == 0 && len(rest) > 0 { continue }
					name = rest
					continue outer
				}
				if broken { return false, true }
			}
		}
		for len(pattern) > 0 {
			_, chunk, pattern = scan_chunk(pattern)
			if _, _, broken = match_chunk(chunk, ""); broken { return false, true }
		}
		return false, false
	}
	return len(name) == 0, false
}

scan_chunk :: proc(pattern: string) -> (star: bool, chunk, rest: string) {
	p := pattern
	for len(p) > 0 && p[0] == '*' { p = p[1:]; star = true }
	in_range := false
	for i := 0; i < len(p); i += 1 {
		switch p[i] {
		case '\\': if i+1 < len(p) { i += 1 }
		case '[': in_range = true
		case ']': in_range = false
		case '*': if !in_range { return star, p[:i], p[i:] }
		}
	}
	return star, p, ""
}

match_chunk :: proc(chunk, s: string) -> (rest: string, ok, bad: bool) {
	chunk, s := chunk, s
	failed := false
	for len(chunk) > 0 {
		failed = failed || len(s) == 0
		switch chunk[0] {
		case '[':
			r: rune
			if !failed { n: int; r, n = utf8.decode_rune_in_string(s); s = s[n:] }
			chunk = chunk[1:]
			negated := len(chunk) > 0 && chunk[0] == '^'
			if negated { chunk = chunk[1:] }
			hit := false
			for count := 0; ; count += 1 {
				if len(chunk) > 0 && chunk[0] == ']' && count > 0 { chunk = chunk[1:]; break }
				lo, hi: rune
				lo, chunk, bad = class_rune(chunk)
				if bad { return "", false, true }
				hi = lo
				if chunk[0] == '-' {
					hi, chunk, bad = class_rune(chunk[1:])
					if bad { return "", false, true }
				}
				hit = hit || (lo <= r && r <= hi)
			}
			failed = failed || hit == negated
		case '?':
			if !failed {
				failed = s[0] == '/'
				_, n := utf8.decode_rune_in_string(s)
				s = s[n:]
			}
			chunk = chunk[1:]
		case:
			if chunk[0] == '\\' {
				chunk = chunk[1:]
				if len(chunk) == 0 { return "", false, true }
			}
			if !failed { failed = chunk[0] != s[0]; s = s[1:] }
			chunk = chunk[1:]
		}
	}
	if failed { return "", false, false }
	return s, true, false
}

class_rune :: proc(chunk: string) -> (r: rune, rest: string, bad: bool) {
	chunk := chunk
	if len(chunk) == 0 || chunk[0] == '-' || chunk[0] == ']' { return 0, "", true }
	if chunk[0] == '\\' {
		chunk = chunk[1:]
		if len(chunk) == 0 { return 0, "", true }
	}
	n: int
	r, n = utf8.decode_rune_in_string(chunk)
	rest = chunk[n:]
	return r, rest, (r == utf8.RUNE_ERROR && n == 1) || len(rest) == 0
}
```

### Lean draft

`proofs/SyncKernelProofs.lean`:

```lean
import proofs.extracted.SyncKernel
open SyncKernel

/-- Everything the planner does to one entry: selection, classification, conflict rule, deletion mode. -/
def outcome (mode : Shared) (m : Match) (t : Side) (s : Seen) (want : Resolution)
    (d : Delete_Mode) (proof_ : Bool) : Effect × Baseline :=
  if selected mode m = false then (.None, .Keep) else
  let v := classify t s
  let r : Resolved :=
    if v.kind = .Conflict ∧ want ≠ .None then resolve want s.has_local s.has_remote proof_ else ⟨v.kind, .None, .None⟩
  if r.refusal ≠ .None then (.None, .Keep) else
  let l := limit_deletion d r.kind (effect t r.kind r.resolution) proof_
  if l.refused then (.None, .Keep) else
  let e := effect t l.kind r.resolution
  (e, baseline_after l.kind e s.has_remote)

/-- An exclusion or the reserved key always wins, whatever the include lists say. -/
theorem exclusion_wins (mode : Shared) (m : Match)
    (h : m.reserved = true ∨ m.key_out = true ∨ (m.shared = false ∧ (m.profile_out = true ∨ m.path_out = true))
      ∨ (m.shared = true ∧ mode = .Exclude) ∨ (m.shared = false ∧ mode = .Only)) :
    selected mode m = false := by
  simp only [selected, Id.run, pure]
  rcases h with h | h | ⟨a, h | h⟩ | ⟨a, h⟩ | ⟨a, h⟩ <;> repeat' split
  all_goals simp_all

/-- Exact meaning of the selection. -/
theorem selected_iff (mode : Shared) (m : Match) :
    selected mode m = true ↔
      m.reserved = false ∧ m.key_out = false ∧ (m.keys = true → m.key_in = true) ∧
      (if m.shared = true then mode ≠ .Exclude
       else mode ≠ .Only ∧ m.profile_out = false ∧ m.path_out = false ∧
         (m.profiles = true → m.profile_in = true) ∧ (m.paths = true → m.path_in = true)) := by
  rcases m with ⟨a, b, c, d, e, f, g, h, i, j, k⟩
  cases mode <;> cases a <;> cases b <;> cases g <;> cases h <;> cases k <;> simp [selected, Id.run, pure] <;>
    cases c <;> cases d <;> cases e <;> cases f <;> cases i <;> cases j <;> simp

theorem excluded_is_untouched (mode : Shared) (m : Match) (t : Side) (s : Seen) (w : Resolution)
    (d : Delete_Mode) (p : Bool) (h : selected mode m = false) : outcome mode m t s w d p = (.None, .Keep) := by
  simp [outcome, h]

/-- Without a rule, push changes only the other side, and only if it was seen unchanged since the baseline. -/
theorem push_is_safe (s : Seen) (h : (classify .Remote s).kind = .Create ∨ (classify .Remote s).kind = .Update ∨ (classify .Remote s).kind = .Delete) :
    (s.has_remote = false ∧ s.has_base = false) ∨ (s.has_remote = true ∧ s.has_base = true ∧ s.same_revision = true) := by
  rcases s with ⟨a, b, c, d, e, f⟩
  revert h
  cases a <;> cases b <;> cases c <;> cases d <;> cases e <;> cases f <;> decide

theorem pull_is_safe (s : Seen) (h : (classify .Local s).kind = .Create ∨ (classify .Local s).kind = .Update ∨ (classify .Local s).kind = .Delete) :
    (s.has_local = false ∧ s.has_base = false) ∨ (s.has_local = true ∧ s.has_base = true ∧ s.local_as_base = true) := by
  rcases s with ⟨a, b, c, d, e, f⟩
  revert h
  cases a <;> cases b <;> cases c <;> cases d <;> cases e <;> cases f <;> decide

/-- A reason is given exactly for conflicts. -/
theorem reason_iff_conflict (t : Side) (s : Seen) :
    (classify t s).kind = .Conflict ↔ (classify t s).reason ≠ .None := by
  rcases s with ⟨a, b, c, d, e, f⟩
  cases t <;> cases a <;> cases b <;> cases c <;> cases d <;> cases e <;> cases f <;> decide

/-- The remote record is deleted only with proof; keep never deletes. -/
theorem remote_delete_needs_proof (mode : Shared) (m : Match) (t : Side) (s : Seen) (w : Resolution)
    (d : Delete_Mode) (p : Bool) (h : (outcome mode m t s w d p).1 = .Delete_Remote) : p = true ∧ d ≠ .Keep := by
  revert h
  simp only [outcome]
  generalize selected mode m = b
  obtain ⟨a, b1, c, d1, e, f⟩ := s
  revert b a b1 c d1 e f p
  cases t <;> cases w <;> cases d <;> decide +kernel

/-- A rule changes the side it names and never the other one. -/
theorem rule_names_the_side (w : Resolution) (l r p : Bool) (t : Side) :
    let x := resolve w l r p
    let e := effect t x.kind x.resolution
    ((w = .Local ∨ w = .Delete_Remote) → e ≠ .Write_Local ∧ e ≠ .Delete_Local) ∧
    ((w = .Remote ∨ w = .Delete_Local) → e ≠ .Write_Remote ∧ e ≠ .Delete_Remote) ∧
    (w = .Skip → e = .None) := by
  cases w <;> cases l <;> cases r <;> cases p <;> cases t <;> decide

/-- Skipped and kept entries leave the baseline alone. -/
theorem ignored_keeps_baseline (e : Effect) (r : Bool) :
    baseline_after .Ignore e r = .Keep ∧ baseline_after .Conflict e r = .Keep := by
  cases e <;> cases r <;> decide

/-- A baseline is recorded only when both sides hold the value afterwards. -/
theorem record_needs_both (t : Side) (s : Seen) (w : Resolution) (d : Delete_Mode) (p : Bool)
    (consistent : s.same_value = true → s.has_local = true ∧ s.has_remote = true)
    (m : Match) (mode : Shared) (h : (outcome mode m t s w d p).2 = .Record) :
    let e := (outcome mode m t s w d p).1
    (s.has_local = true ∨ e = .Write_Local) ∧ (s.has_remote = true ∨ e = .Write_Remote) ∧
    (s.same_value = true ∨ e = .Write_Local ∨ e = .Write_Remote) := by
  revert h consistent
  simp only [outcome]
  generalize selected mode m = b
  obtain ⟨a, b1, c, d1, e, f⟩ := s
  revert b a b1 c d1 e f p
  cases t <;> cases w <;> cases d <;> decide +kernel
```

### Quint draft

`specs/sync_plan.qnt`:

```quint
// One entry under repeated edits and syncs. Decisions come from the extracted Odin kernel.
module sync_plan {
  import sync_kernel.* from "./extracted/sync_kernel" // module name = Odin package

  type Copy = { v: int, id: int, rev: int }   // v = 0: absent. The local side uses only v.
  type Step = { op: str, v: int, side: Side, by: Resolution, mode: Delete_Mode, key_out: bool }
  type Rule = { by: Resolution, mode: Delete_Mode, key_out: bool }

  val GONE: Copy = { v: 0, id: 0, rev: 0 }
  val START: Step = { op: "init", v: 0, side: Side_Remote, by: Resolution_None, mode: Delete_Mode_Auto, key_out: false }
  val MAX_CLOCK = 4
  val MAX_SYNCS = 4

  var here: int
  var there: Copy
  var base: Copy        // v = 0: no baseline
  var owner: Copy       // v = 0: no proof
  var clock: int        // source of ids and revisions
  var syncs: int
  var agreed: int       // ghost: value that both sides last had in common through a sync
  var quiet: bool       // ghost: a plain sync of `target` just ran and nobody edited since
  var target: Side
  var bad: Set[str]     // ghost: broken promises
  var last: Step        // input of the replay adapter

  action init = all {
    here' = 0, there' = GONE, base' = GONE, owner' = GONE, clock' = 0, syncs' = 0,
    agreed' = 0, quiet' = false, target' = Side_Remote, bad' = Set(), last' = START,
  }

  action edit_here(v: int): bool = all {
    here != v, here' = v, quiet' = false, last' = { ...START, op: "edit_here", v: v },
    there' = there, base' = base, owner' = owner, clock' = clock, syncs' = syncs,
    agreed' = agreed, target' = target, bad' = bad,
  }
  action edit_there(v: int): bool = all {
    there.v != v, clock < MAX_CLOCK, clock' = clock + 1, quiet' = false,
    last' = { ...START, op: "edit_there", v: v },
    there' = if (v == 0) GONE else { v: v, id: if (there.v == 0) clock + 1 else there.id, rev: clock + 1 },
    here' = here, base' = base, owner' = owner, syncs' = syncs,
    agreed' = agreed, target' = target, bad' = bad,
  }

  def look: Seen = {
    has_local: here != 0, has_remote: there.v != 0, has_base: base.v != 0,
    same_value: here != 0 and here == there.v,
    local_as_base: base.v != 0 and here == base.v,
    same_revision: base.v != 0 and there.v != 0 and there.rev == base.rev,
  }
  def proof: bool = or {
    base.v != 0 and (there.v == 0 or there.id == base.id),
    owner.v != 0 and there.v != 0 and there.id == owner.id and there.rev == owner.rev,
  }
  def decide(t: Side, r: Rule): { kind: Kind, by: Resolution, e: Effect, b: Baseline, stop: bool } = {
    val m = { shared: true, reserved: false, profiles: false, profile_in: false, paths: false, path_in: false,
              u_keys: false, key_in: false, profile_out: false, path_out: false, key_out: r.key_out }
    val plan = classify(t, look).ret
    // Only a rule for one entry can ask for a deletion, and a rule without a conflict is refused.
    val unmatched = plan.kind != Kind_Conflict and (r.by == Resolution_Delete_Local or r.by == Resolution_Delete_Remote)
    val fixed = if (plan.kind == Kind_Conflict and r.by != Resolution_None)
        resolve(r.by, look.has_local, look.has_remote, proof).ret
      else { kind: plan.kind, resolution: Resolution_None, refusal: Refusal_None }
    val limited = limit_deletion(r.mode, fixed.kind, effect(t, fixed.kind, fixed.resolution).ret, proof).ret
    val e = effect(t, limited.kind, fixed.resolution).ret
    val stop = unmatched or not(selected(Shared_Include, m).ret) or fixed.refusal != Refusal_None or limited.refused
    { kind: limited.kind, by: fixed.resolution, stop: stop,
      e: if (stop) Effect_None else e,
      b: if (stop) Baseline_Keep else baseline_after(limited.kind, e, look.has_remote).ret }
  }

  action sync(t: Side, r: Rule): bool = {
    val d = decide(t, r)
    val h = if (d.e == Effect_Write_Local) there.v else if (d.e == Effect_Delete_Local) 0 else here
    val c = if (d.e == Effect_Write_Remote)
        { v: here, id: if (there.v == 0) clock + 1 else there.id, rev: clock + 1 }
      else if (d.e == Effect_Delete_Remote) GONE else there
    val plain = d.by == Resolution_None
    val lost = plain and ((h != here and here != agreed) or (c.v != there.v and there.v != agreed))
    val wrong_side = plain and ((t == Side_Remote and h != here) or (t == Side_Local and c != there))
    val news = Set(
      if (lost) "lost_edit" else "",
      if (wrong_side) "wrong_side" else "",
      if (r.key_out and (h != here or c != there or d.b != Baseline_Keep)) "fence" else "",
      if (d.e == Effect_Delete_Remote and base.v == 0 and owner.v == 0) "unproved_delete" else "",
      if (r.mode == Delete_Mode_Keep and ((here != 0 and h == 0) or (there.v != 0 and c.v == 0))) "keep" else "",
      if (d.b == Baseline_Record and (h != c.v or h == 0)) "false_baseline" else "",
      if (d.by == Resolution_Local and h != here) "rule_side" else "",
      if (d.by == Resolution_Remote and c != there) "rule_side" else "",
    ).exclude(Set(""))
    all {
      clock < MAX_CLOCK, syncs < MAX_SYNCS, syncs' = syncs + 1,
      last' = { op: "sync", v: 0, side: t, by: r.by, mode: r.mode, key_out: r.key_out },
      clock' = if (d.e == Effect_Write_Remote) clock + 1 else clock,
      here' = h, there' = c, bad' = bad.union(news), target' = t,
      base' = if (d.b == Baseline_Record) c else if (d.b == Baseline_Keep) base else GONE,
      owner' = if (d.b == Baseline_Record) c else if (d.b == Baseline_Drop_Owned) GONE else owner,
      agreed' = if (d.stop or d.kind == Kind_Conflict or d.kind == Kind_Ignore) agreed
        else if (h == c.v) h else 0,
      quiet' = (r.by == Resolution_None and r.mode == Delete_Mode_Auto and not(r.key_out)),
    }
  }

  action step = any {
    nondet v = Set(0, 1, 2).oneOf()
    any { edit_here(v), edit_there(v) },
    nondet t = Set(Side_Local, Side_Remote).oneOf()
    nondet by = Set(Resolution_None, Resolution_Local, Resolution_Remote, Resolution_Delete_Local, Resolution_Delete_Remote, Resolution_Skip).oneOf()
    nondet mode = Set(Delete_Mode_Auto, Delete_Mode_Keep).oneOf()
    nondet out = Set(true, false).oneOf()
    sync(t, { by: by, mode: mode, key_out: out }),
  }

  val promises = bad == Set()
  // The same plain sync again does nothing.
  val stable = quiet implies decide(target, { by: Resolution_None, mode: Delete_Mode_Auto, key_out: false }).e == Effect_None
  // A baseline always describes a value that both sides once shared.
  val base_is_real = base.v != 0 implies (base.rev > 0 and base.id > 0)
  val safe = promises and stable and base_is_real

  // Witnesses, each must be violated.
  val never_conflict = classify(Side_Remote, look).ret.kind != Kind_Conflict
  val never_deleted = not(syncs > 0 and quiet and here == 0 and there.v == 0 and clock > 0 and base.v == 0 and agreed == 0)
  val never_owner_only = not(owner.v != 0 and base.v == 0)
}
```
