package parity_bws

import "core:mem"
import "core:strings"
import "core:testing"
import "../../../src/bws"
import "../../../src/fault"
import "../../../src/provider"
import "../../../src/storage"
import fake "../../fixture/fake_bws"

Failing :: struct { backing: mem.Allocator, seen, limit: int }

fail_at :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	state := (^Failing)(data)
	if mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed {
		state.seen += 1
		if state.seen >= state.limit do return nil, .Out_Of_Memory
	}
	return state.backing.procedure(state.backing.data, mode, size, alignment, old, old_size, loc)
}

@(test)
allocation_failures_leave_no_isolated_directory :: proc(t: ^testing.T) {
	a := context.allocator
	dir := test_root(t)
	defer drop_root(dir)
	reached := false
	for limit in 1..<512 {
		failing := Failing{a, 0, limit}
		backing := mem.Allocator{fail_at, &failing}
		state := Script{t = t, stdout = "[" + ROW + "]"}
		client := script_client(&state, dir)
		when ODIN_OS == .Windows {
			// Windows chooses its temporary parent through GetTempPathW.
			// Its filesystem behavior is verified on a native runner.
			return
		}
		adapter := bws.Adapter{client = client, project = "fixture-project", backing = backing}
		p := bws.adapter_provider(&adapter, {})
		rows, e := p.list(p.data, a)
		defer fault.destroy(&e.err)
		provider.destroy_batch(&rows)
		entries, le := storage.list_dir(nil, dir, a)
		defer delete(entries, a)
		defer for name in entries do delete(name, a)
		defer fault.destroy(&le)
		testing.expect_value(t, le.kind, fault.Kind.None)
		testing.expectf(t, len(entries) == 0, "allocation %d left a child home", limit)
		if failing.seen < limit {
			testing.expect_value(t, e.err.kind, fault.Kind.None)
			reached = true
			break
		}
		testing.expect_value(t, e.err.kind, fault.Kind.Out_Of_Memory)
	}
	testing.expect(t, reached)
}

@(test)
canary_cleans_up_when_cleanup_id_allocation_fails :: proc(t: ^testing.T) {
	a := context.allocator
	c := Canary{allocator = a}
	p := provider.Provider{data = &c, capabilities = {.Read, .Reread, .Write, .Delete}, create = canary_create, reread = canary_read, remove = canary_delete}
	fail := Failing{a, 0, 1}
	check, err := bws.run_write_canary(&p, "proj", canary_random, &c, {fail_at, &fail})
	defer fault.destroy(&err)
	testing.expect_value(t, err.kind, fault.Kind.Out_Of_Memory)
	testing.expect_value(t, check.cleanup_id, "")
	testing.expect_value(t, c.calls, 2)
}

@(test)
normal_transport_does_not_grant_ops_after_open :: proc(t: ^testing.T) {
	a := context.allocator
	dir := test_root(t)
	defer drop_root(dir)
	paths, e := fake.fake_bws_paths(dir, a)
	defer fake.destroy_paths(&paths, a)
	defer fault.destroy(&e)
	if !testing.expect_value(t, e.kind, fault.Kind.None) do return
	out := strings.builder_make()
	defer strings.builder_destroy(&out)
	s := fixture_settings(dir, paths.success, &out)
	s.options = {{"allow-secret-argv", "true", true}}
	p, f := bws.DESCRIPTOR.open(&s, .Transfer, a)
	defer fault.destroy(&f.err)
	if !testing.expect_value(t, f.err.kind, fault.Kind.None) do return
	defer p.close(p.data)
	testing.expect_value(t, p.capabilities, provider.Capabilities{.Read, .Reread, .Delete})
	testing.expect_value(t, provider.allows_deletion(&p, .Local), true)
	testing.expect_value(t, provider.allows_deletion(&p, .Remote), true)
	_, denied := p.create(p.data, {name = "ITEM", value = "fixture-local"}, a)
	expect_fault(t, denied, .Refused, bws.SECURE_UNAVAILABLE)
	testing.expect_value(t, strings.to_string(out), "")
}
