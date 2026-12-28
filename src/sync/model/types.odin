package model

import "../kernel"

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
