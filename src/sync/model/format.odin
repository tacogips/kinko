package model

import "core:mem"
import "../../gostd"
import "../../fault"
import "../kernel"

Observed :: struct { id: Digest, identity: Identity, record: ^Record, pin: Pin }
Change   :: struct { id: Digest, what: kernel.Baseline, baseline: Baseline, owner: Maybe(Owner) } // owner nil: leave the stored one
Edit     :: struct { ctx: ^Context, changes: []Change, disown: []Digest, checkpoint: ^Checkpoint, upgrade: ^Upgrade }
Survey_Kind :: enum u8 { Good, Malformed, Duplicate }
Surveyed    :: struct { record: ^Record, what: Survey_Kind, id: Digest, identity: Identity, pin: Pin }

Format :: struct {
	has_metadata:  bool, // records have a name and metadata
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
	read_state:    proc(s: ^Stored, c: ^Context, a: mem.Allocator) -> (State, fault.Error), // nil context is used offline
	write_state:   proc(s: ^Stored, e: ^Edit, a: mem.Allocator) -> (string, fault.Error),
	forget:        proc(s: ^Stored, entries: Maybe([]string), checkpoint: bool, a: mem.Allocator) -> (string, fault.Error),
	put_identity:  proc(out: ^gostd.Json_Out, id: ^Identity),
	put_pin:       proc(out: ^gostd.Json_Out, pin: ^Pin),
}
Stored :: struct { format: int, text: string, doc: gostd.Json_Document } // format 0: nothing stored
