#+test
package parity_session

import "core:crypto/ed25519"
import "core:mem"
import "core:testing"

import "../../../src/fault"
import "../../../src/session"
import "../../../src/session/dbus"
import "../../../src/vault"

Budget :: struct { backing: mem.Allocator, allocations, fail_at: int }

budget_alloc :: proc(ctx: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	b := (^Budget)(ctx)
	if mode == .Alloc || mode == .Alloc_Non_Zeroed {
		b.allocations += 1
		if b.allocations == b.fail_at do return nil, .Out_Of_Memory
	}
	return b.backing.procedure(b.backing.data, mode, size, alignment, old, old_size, loc)
}

@(test)
allocation_failures_leave_publishable_objects_empty :: proc(t: ^testing.T) {
	meta := vault.Meta{session_pub_key_b64 = "test"}
	seed: [32]byte
	defer wipe(seed[:])
	key: ed25519.Private_Key
	defer ed25519.private_key_clear(&key)
	if !testing.expect(t, ed25519.private_key_set_bytes(&key, seed[:])) do return
	completed: [3]bool

	for n in 1..=16 {
		account_budget := Budget{backing = A(), fail_at = n}
		account_a := mem.Allocator{budget_alloc, &account_budget}
		account, ae := session.wrap_key_account("a/../b/.", &meta, account_a)
		if account_budget.allocations < n {
			completed[0] = ok(t, ae) && account != ""
			delete(account, account_a)
		} else {
			expect_kind(t, ae, .Out_Of_Memory)
			testing.expect_value(t, account, "")
		}

		token_budget := Budget{backing = A(), fail_at = n}
		token_a := mem.Allocator{budget_alloc, &token_budget}
		token, te := session.encode_token({true, 0}, "test", &key, token_a)
		if token_budget.allocations < n {
			completed[1] = ok(t, te) && token != ""
			delete(token, token_a)
		} else {
			expect_kind(t, te, .Out_Of_Memory)
			testing.expect_value(t, token, "")
		}

		peer := Peer{t = t, table = GET}
		defer drop_reply(&peer)
		client: dbus.Client
		defer dbus.destroy(&client)
		bus_budget := Budget{backing = A(), fail_at = n}
		err := peer_connect(&client, &peer, {budget_alloc, &bus_budget})
		defer fault.destroy(&err)
		if bus_budget.allocations < n {
			completed[2] = err.kind == .None
		} else {
			testing.expect_value(t, err.kind, fault.Kind.Out_Of_Memory)
		}
		if completed == {true, true, true} do break
	}
	testing.expect_value(t, completed, [3]bool{true, true, true})
}
