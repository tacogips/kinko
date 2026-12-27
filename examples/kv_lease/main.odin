package main

// Declarative driver for specs/kv_lease.qnt.

import "core:os"
import q "../../quint-odin"

apply_init :: proc(s: ^Store, a: Action) -> bool {
    if _, ok := a.(Action_Init); !ok { return false }
    store_reset(s)
    return true
}

apply_step :: proc(s: ^Store, a: Action) -> bool {
    switch act in a {
    case Action_Init:   return false // Init is only valid as the first state
    case Action_Put:    return store_put(s, act.k, act.v, act.ttl)
    case Action_Delete: return store_delete(s, act.value)
    case Action_Tick:   return store_tick(s, act.value)
    }
    return false
}

compare :: proc(s: ^Store, expected: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
    store := make([]q.Entry(string, Lease), len(s.slots), context.temp_allocator)
    keys := make([]string, len(s.slots), context.temp_allocator)
    for slot, i in s.slots {
        store[i] = {slot.key, Lease{slot.value, slot.expires_at}}
        keys[i] = slot.key
    }
    ok := q.check_field(diffs, "clock", expected.clock, s.clock)
    ok = q.check_set(diffs, "store", expected.store, store) && ok
    ok = q.check_set(diffs, "active", expected.active, keys) && ok
    return ok
}

action_name :: proc(a: Action) -> string {
    switch _ in a {
    case Action_Init:   return "Init"
    case Action_Put:    return "Put"
    case Action_Delete: return "Delete"
    case Action_Tick:   return "Tick"
    }
    return "?"
}

cleanup :: proc(s: ^Store) { store_destroy(s) }

main :: proc() {
    driver := q.Driver(Store, Expected, Action){
        name            = "kv_lease",
        decode_action   = decode_action,
        decode_expected = decode_expected,
        apply_init      = apply_init,
        apply_step      = apply_step,
        compare         = compare,
        action_name     = action_name,
        cleanup         = cleanup,
    }
    os.exit(q.run_cli(driver))
}
