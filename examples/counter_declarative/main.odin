package main

// Declarative driver for the Stage 1 counter: the same implementation and
// model as replay/main.odin, but with schema-generated types and decoders
// (counter_types.gen.odin, counter_adapter.gen.odin) instead of hand-written
// row parsing.

import "core:os"
import q "../../quint-odin"
import "../../counter"

apply_init :: proc(s: ^counter.State, a: Action) -> bool {
    if a.op != "init" || a.amount != 0 { return false }
    counter.reset(s)
    return true
}

apply_step :: proc(s: ^counter.State, a: Action) -> bool {
    switch a.op {
    case "add":
        if a.amount < 1 || a.amount > 5 { return false }
        counter.add(s, a.amount)
        return true
    case "reset":
        if a.amount != 0 { return false }
        counter.reset(s)
        return true
    }
    return false
}

compare :: proc(s: ^counter.State, expected: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
    return q.check_field(diffs, "value", expected.value, s.value)
}

action_name :: proc(a: Action) -> string { return a.op }

main :: proc() {
    driver := q.Driver(counter.State, Expected, Action){
        name            = "counter",
        decode_action   = decode_action,
        decode_expected = decode_expected,
        apply_init      = apply_init,
        apply_step      = apply_step,
        compare         = compare,
        action_name     = action_name,
    }
    os.exit(q.run_cli(driver))
}
