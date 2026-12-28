package main

import "core:fmt"
import "core:os"
import lean "../../lean-odin"

// Exercises every verified Lean export through the generated Odin wrappers.
// The reference implementations below are written independently in Odin
// (wider integer types instead of Lean's saturation tests) and every export is
// compared against them on the edge values 0, 1, -1, MIN, MAX, MIN+1, MAX-1
// plus a few interior points, over all argument pairs/triples.

failures := 0

check :: proc(ok: bool, name: string, args: ..any) {
    if !ok {
        failures += 1
        fmt.eprintln("MISMATCH", name, args)
    }
}

ref_sat_add_i32 :: proc(a, b: i32) -> i32 {
    s := i64(a) + i64(b)
    return i32(clamp(s, i64(min(i32)), i64(max(i32))))
}

ref_align_up :: proc(n, align: uint) -> uint {
    if align == 0 || align & (align - 1) != 0 { return 0 }
    r := (u128(n) + u128(align) - 1) / u128(align) * u128(align)
    if r > u128(max(uint)) { return 0 }
    return uint(r)
}

main :: proc() {
    // Calls before initialization must be impossible to mistake for success.
    if lean.raven_is_initialized() != 0 { fmt.eprintln("initialized too early"); os.exit(1) }
    for _ in 0 ..< 3 {
        if lean.raven_initialize() != 1 { os.exit(1) }
    }
    if lean.raven_is_initialized() != 1 { os.exit(1) }

    u8s  := []u8{0, 1, 2, 127, 128, 254, 255}
    u32s := []u32{0, 1, 9, 10, 11, 0x7fffffff, 0x80000000, 0xfffffffe, 0xffffffff}
    u64s := []u64{0, 1, 2, 0x7fffffffffffffff, 0x8000000000000000, max(u64) - 1, max(u64)}
    i16s := []i16{0, 1, -1, min(i16), min(i16) + 1, max(i16), max(i16) - 1, 100, -100}
    i32s := []i32{0, 1, -1, min(i32), min(i32) + 1, max(i32), max(i32) - 1, 1 << 30, -(1 << 30)}
    usizes := []uint{0, 1, 2, 3, 4, 7, 8, 4096, 4097, 1 << 62, 1 << 63, max(uint), max(uint) - 1, max(uint) - 4095}

    count := 0
    for pos in u32s { for limit in u32s {
        check(lean.raven_clamp(pos, limit) == min(pos, limit), "raven_clamp", pos, limit)
        count += 1
    } }
    for a in i32s { for b in i32s {
        check(lean.raven_saturating_add_i32(a, b) == ref_sat_add_i32(a, b), "raven_saturating_add_i32", a, b)
        count += 1
    } }
    for a in u64s { for b in u64s {
        expected := a - b if a >= b else 0
        check(lean.raven_checked_sub_u64(a, b) == expected, "raven_checked_sub_u64", a, b)
        count += 1
    } }
    for x in i16s { for lo in i16s { for hi in i16s {
        check(lean.raven_in_closed_range_i16(x, lo, hi) == (lo <= x && x <= hi), "raven_in_closed_range_i16", x, lo, hi)
        count += 1
    } } }
    for a in u8s { for b in u8s {
        expected := a - b if a >= b else b - a
        check(lean.raven_abs_diff_u8(a, b) == expected, "raven_abs_diff_u8", a, b)
        check(lean.raven_abs_diff_u8(a, b) == lean.raven_abs_diff_u8(b, a), "raven_abs_diff_u8 symmetry", a, b)
        count += 2
    } }
    for n in usizes { for align in usizes {
        check(lean.raven_align_up_usize(n, align) == ref_align_up(n, align), "raven_align_up_usize", n, align)
        count += 1
    } }

    if failures > 0 {
        fmt.eprintfln("%d of %d checks failed", failures, count)
        os.exit(1)
    }
    // Spot values that document the semantics.
    fmt.println("clamp(11, 10) =", lean.raven_clamp(11, 10))
    fmt.println("saturating_add_i32(MAX, 1) =", lean.raven_saturating_add_i32(max(i32), 1))
    fmt.println("saturating_add_i32(MIN, -1) =", lean.raven_saturating_add_i32(min(i32), -1))
    fmt.println("checked_sub_u64(1, 2) =", lean.raven_checked_sub_u64(1, 2))
    fmt.println("align_up_usize(4097, 4096) =", lean.raven_align_up_usize(4097, 4096))
    fmt.printfln("%d edge-value checks passed", count)
}
