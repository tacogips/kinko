package provider

import "core:mem"
import "../app"
import "../fault"
import "../process"
import "../secret"
import "../sync/model"

Capability :: model.Capability
Capabilities :: bit_set[Capability; u8]
Boundary :: model.Boundary
Attribute :: model.Attribute
Record :: model.Record
Identity :: model.Identity

Mutation :: struct { identity: Identity, id, name, metadata, value: string }
Batch :: struct { records: []Record, arena: secret.Arena }

Deletion_Target :: enum u8 { Local, Remote }
// A transfer may delete only on the sides listed here. An empty policy permits additions and updates only.
// Remote deletion also requires the separate Delete capability.
Transfer_Policy :: bit_set[Deletion_Target; u8]

Provider :: struct {
	data: rawptr,
	capabilities: Capabilities,
	transfer_policy: Transfer_Policy,
	boundary: Boundary,
	state_key: string,
	list: proc(data: rawptr, allocator: mem.Allocator) -> (Batch, Fault),
	reread: proc(data: rawptr, id: string, allocator: mem.Allocator) -> (Batch, Fault),
	create: proc(data: rawptr, m: Mutation, allocator: mem.Allocator) -> (Batch, Fault),
	update: proc(data: rawptr, m: Mutation, allocator: mem.Allocator) -> (Batch, Fault),
	remove: proc(data: rawptr, id: string, allocator: mem.Allocator) -> Fault,
	close: proc(data: rawptr),
	exchange: Exchange,
}

allows_deletion :: proc(p: ^Provider, target: Deletion_Target) -> bool {
	return p != nil && target in p.transfer_policy
}

Leaf :: enum u8 { Push, Pull, Bootstrap, Status, Reset, Reconcile, Prune }
Leaves :: bit_set[Leaf; u8]
Purpose :: enum u8 { Transfer, Maintain, Bootstrap }
Option :: struct { name, value: string, changed: bool }
Settings :: struct {
	env: app.Environment,
	config, shared: map[string]string,
	options: []Option,
	stderr: app.Output,
	runner: process.Runner,
	backing: mem.Allocator,
	leaf: Leaf,
	private: Private, // Valid only during open.
}
Descriptor :: struct {
	name, label, config_prefix: string,
	state_key: string,
	leaves: Leaves,
	flags: []string,
	check_args: proc(args: []Option, allocator: mem.Allocator) -> fault.Error,
	configured: proc(s: ^Settings) -> bool,
	open: proc(s: ^Settings, purpose: Purpose, allocator: mem.Allocator) -> (Provider, Fault),
	doctor: proc(h: ^Doctor_Host, options: Doctor_Options, allocator: mem.Allocator) -> fault.Error,
	format: ^model.Format,
	exchange: bool,
	check_leaf: proc(leaf: Leaf, args: []Option, a: mem.Allocator) -> fault.Error,
}

destroy_batch :: proc(b: ^Batch) {
	secret.arena_destroy(&b.arena)
	b^ = {}
}

capability_name :: model.capability_name
