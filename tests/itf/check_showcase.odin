package main

// Decodes real `quint run specs/itf_showcase.qnt` traces with the Odin ITF
// decoder and verifies exact nested values, >64-bit integers and checked
// conversions. Exit status 0 only if every check passes on every trace.

import "core:fmt"
import "core:mem"
import "core:os"
import q "../../quint-odin"

failures := 0

check :: proc(ok: bool, format: string, args: ..any) {
    if !ok {
        failures += 1
        fmt.eprintf("FAIL: ")
        fmt.eprintfln(format, ..args)
    }
}

field :: proc(r: q.Record, name: string) -> q.Value {
    v, err := q.require_field(r, name)
    check(err == nil, "missing field %s", name)
    return v
}

BIG_BASE :: "1000000000000000000000000000000" // 10^30

check_state :: proc(tr: ^q.Trace, i: int, prev_pairs: int) -> int {
    s, rerr := q.expect_record(tr.states[i])
    check(rerr == nil, "state %d is not a record", i)
    if rerr != nil { return prev_pairs }
    names := []string{"big", "delta", "empty_list", "empty_map", "empty_set", "event", "index", "pairs", "step"}
    check(q.require_exact_fields(s, names) == nil, "state %d field set", i)

    meta_index, merr := q.expect_int(field(tr.state_meta[i], "index"), int)
    check(merr == nil && meta_index == i, "state %d #meta.index = %d", i, meta_index)

    step, serr := q.expect_int(field(s, "step"), i64)
    check(serr == nil && step == i64(i), "state %d step", i)

    big, berr := q.expect_big(field(s, "big"))
    expected := fmt.tprintf("%s%d", BIG_BASE[:len(BIG_BASE) - 1], i) // 10^30 + i, i < 10
    check(berr == nil && string(big) == expected, "state %d big = %s want %s", i, string(big), expected)
    _, oerr := q.expect_int(field(s, "big"), i64)
    check(oerr != nil && oerr.?.kind == .Overflow, "state %d: >64-bit value must not convert to i64", i)
    _, oerr = q.expect_int(field(s, "big"), u64)
    check(oerr != nil && oerr.?.kind == .Overflow, "state %d: >64-bit value must not convert to u64", i)

    delta, derr := q.expect_int(field(s, "delta"), i32)
    check(derr == nil && delta >= -3 && delta <= 2, "state %d delta", i)

    // Event variant tracks delta.
    tag, payload, verr := q.decode_variant(field(s, "event"), {"Nothing", "Count", "Pair"})
    check(verr == nil, "state %d event variant", i)
    if i == 0 {
        check(tag == 0 && q.expect_unit(payload) == nil && delta == -1, "init event")
    } else {
        switch tag {
        case 0:
            check(delta == 0 && q.expect_unit(payload) == nil, "state %d Nothing", i)
        case 1:
            n, nerr := q.expect_int(payload, i32)
            check(nerr == nil && n == delta && delta < 0, "state %d Count(%d) delta %d", i, n, delta)
        case 2:
            t, terr := q.expect_tuple(payload, 2)
            check(terr == nil, "state %d Pair arity", i)
            if terr == nil {
                n, nerr := q.expect_int(t[0], i32)
                k, kerr := q.expect_string(t[1])
                check(nerr == nil && n == delta && delta > 0, "state %d Pair int", i)
                check(kerr == nil && (k == "a" || k == "b"), "state %d Pair key", i)
            }
        }
    }

    // Empty collections keep their kind.
    es, e1 := q.expect_set(field(s, "empty_set"))
    em, e2 := q.expect_map(field(s, "empty_map"))
    el, e3 := q.expect_list(field(s, "empty_list"))
    check(e1 == nil && e2 == nil && e3 == nil && len(es) == 0 && len(em) == 0 && len(el) == 0, "state %d empties", i)

    // pairs : Set[(int, str)] grows monotonically and contains the latest pairs.
    pairs, perr := q.expect_set(field(s, "pairs"))
    check(perr == nil, "state %d pairs", i)
    check(len(pairs) >= prev_pairs, "state %d pairs shrank", i)
    check((i == 0) == (len(pairs) == 0), "state %d pairs emptiness", i)
    has_delta, has_next := false, false
    for e in pairs {
        t, terr := q.expect_tuple(e, 2)
        if terr != nil { check(false, "pair arity"); continue }
        n, nerr := q.expect_int(t[0], i32)
        _, kerr := q.expect_string(t[1])
        check(nerr == nil && kerr == nil, "pair element types")
        if n == delta { has_delta = true }
        if n == delta + 1 { has_next = true }
    }
    if i > 0 { check(has_delta && has_next, "state %d pairs lacks latest (delta, delta+1)", i) }

    // index : str -> List[{id, tags}]
    idx, ierr := q.expect_map(field(s, "index"))
    check(ierr == nil && (i == 0) == (len(idx) == 0), "state %d index map", i)
    for entry in idx {
        key, kerr := q.expect_string(entry.key)
        check(kerr == nil && (key == "a" || key == "b"), "index key")
        items, lerr := q.expect_list(entry.value)
        check(lerr == nil && len(items) == 2, "index value list")
        if lerr != nil || len(items) != 2 { continue }
        for item in items {
            rec, rerr2 := q.expect_record(item)
            check(rerr2 == nil && q.require_exact_fields(rec, {"id", "tags"}) == nil, "item record shape")
            if rerr2 != nil { continue }
            _, ierr2 := q.expect_int(field(rec, "id"), i32)
            tags, terr := q.expect_list(field(rec, "tags"))
            check(ierr2 == nil && terr == nil, "item field types")
        }
        first, _ := q.expect_record(items[0])
        tags, _ := q.expect_list(field(first, "tags"))
        t0, _ := q.expect_string(tags[0] if len(tags) > 0 else nil)
        check(len(tags) == 2 && t0 == key, "first item tags start with key")
        second, _ := q.expect_record(items[1])
        tags2, _ := q.expect_list(field(second, "tags"))
        check(len(tags2) == 0, "second item has empty tags")
    }
    return len(pairs)
}

main :: proc() {
    if len(os.args) < 2 {
        fmt.eprintln("usage: check_showcase TRACE...")
        os.exit(2)
    }
    track: mem.Tracking_Allocator
    mem.tracking_allocator_init(&track, context.allocator)
    alloc := mem.tracking_allocator(&track)
    total_states := 0
    for path in os.args[1:] {
        tr: q.Trace
        derr, oserr := q.read_trace(&tr, path, alloc)
        if oserr != nil {
            fmt.eprintln(path, oserr)
            os.exit(1)
        }
        if derr != nil {
            fmt.eprintln(path, q.error_string(derr))
            os.exit(1)
        }
        src_v, _ := q.require_field(tr.meta.?, "source")
        src, _ := q.expect_string(src_v)
        check(src == "specs/itf_showcase.qnt", "#meta.source")
        check(len(tr.vars) == 9, "vars count")
        check(len(tr.states) >= 1 && len(tr.states) <= 6, "state count %d", len(tr.states))
        prev := 0
        for i in 0 ..< len(tr.states) { prev = check_state(&tr, i, prev) }
        total_states += len(tr.states)
        q.destroy_trace(&tr)
    }
    check(len(track.allocation_map) == 0, "%d leaked allocations", len(track.allocation_map))
    check(len(track.bad_free_array) == 0, "%d bad frees", len(track.bad_free_array))
    if failures > 0 {
        fmt.eprintfln("%d check(s) failed", failures)
        os.exit(1)
    }
    fmt.printfln("ITF showcase: %d traces, %d states decoded; leaks=0 bad_frees=0", len(os.args) - 1, total_states)
}
