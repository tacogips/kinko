package main

// Bounded key-value store with logical-clock leases (implementation under test).
//
// Ownership: the store owns a clone of every key. store_reset and
// store_destroy release them. Keys passed in are only borrowed for the call.
//
// Mutation hook: building with -define:RAVEN_KV_KEEP_EXPIRED=true keeps keys
// whose lease ends exactly at the new clock (expires_at == clock). The model
// requires them to be evicted, so replay must fail on that build.

import "core:strings"

CAPACITY :: 2
MAX_CLOCK :: 6
KEEP_EXPIRED :: #config(RAVEN_KV_KEEP_EXPIRED, false)

Slot :: struct {
    key:        string,
    value:      i64,
    expires_at: i64,
}

Store :: struct {
    slots: [dynamic]Slot,
    clock: i64,
}

store_destroy :: proc(s: ^Store) {
    for slot in s.slots { delete(slot.key) }
    delete(s.slots)
    s^ = {}
}

store_reset :: proc(s: ^Store) {
    store_destroy(s)
}

store_find :: proc(s: ^Store, key: string) -> int {
    for slot, i in s.slots { if slot.key == key { return i } }
    return -1
}

// Inserts or overwrites key; the lease ends at clock + ttl. Returns false
// (state unchanged) for ttl < 1 or when a new key would exceed CAPACITY.
store_put :: proc(s: ^Store, key: string, value, ttl: i64) -> bool {
    if ttl < 1 { return false }
    expires := s.clock + ttl
    if i := store_find(s, key); i >= 0 {
        s.slots[i].value = value
        s.slots[i].expires_at = expires
        return true
    }
    if len(s.slots) >= CAPACITY { return false }
    append(&s.slots, Slot{strings.clone(key), value, expires})
    return true
}

store_delete :: proc(s: ^Store, key: string) -> bool {
    i := store_find(s, key)
    if i < 0 { return false }
    delete(s.slots[i].key)
    ordered_remove(&s.slots, i)
    return true
}

// Advances the clock by dt >= 1 (never past MAX_CLOCK) and evicts every key
// whose lease has ended.
store_tick :: proc(s: ^Store, dt: i64) -> bool {
    if dt < 1 || s.clock + dt > MAX_CLOCK { return false }
    s.clock += dt
    for i := len(s.slots) - 1; i >= 0; i -= 1 {
        expires := s.slots[i].expires_at
        expired := expires < s.clock if KEEP_EXPIRED else expires <= s.clock
        if expired {
            delete(s.slots[i].key)
            ordered_remove(&s.slots, i)
        }
    }
    return true
}
