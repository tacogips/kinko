package provider

import "core:mem"
import "../fault"
import "../secret"

// Private reads sealed values. A missing key or empty value leaves out empty.
Private :: struct {
	data: rawptr,
	read: proc(data: rawptr, key: string, out: ^secret.Secret) -> fault.Error,
}

// Approve runs under the mutation lock. On error, allowed is ignored.
Approve :: struct {
	data: rawptr,
	run: proc(data: rawptr, config: Private) -> (allowed: bool, err: fault.Error),
}
Vault_Check :: enum u8 { Same, Revoked, Changed, Failed }

// Offer belongs to the engine. Callbacks run on the thread calling send.
// After Same, items borrow from the locked snapshot until done.
Offer :: struct {
	data: rawptr,
	invite: proc(data: rawptr, ticket: string) -> fault.Error,
	commit: proc(data: rawptr, approve: Approve, items: ^[]Mutation) -> (Vault_Check, fault.Error),
	done: proc(data: rawptr),
}
Exchange :: struct {
	check: proc(data: rawptr, items: []Mutation) -> fault.Error,
	send: proc(data: rawptr, o: ^Offer, a: mem.Allocator) -> Fault,
	receive: proc(data: rawptr, a: mem.Allocator) -> (Batch, Fault),
}
