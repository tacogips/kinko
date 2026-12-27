#+feature dynamic-literals
package main

import "core:fmt"
import "core:os"
import q "../quint-odin"
import "../counter"

add :: proc(p: ^counter.State, row: q.Row) -> bool {
    n, ok := q.integer(row["amount"])
    if !ok || n < 1 || n > 5 { return false }
    counter.add(p, n)
    return true
}

reset :: proc(p: ^counter.State, row: q.Row) -> bool {
    n, ok := q.integer(row["amount"])
    if !ok || n != 0 { return false }
    counter.reset(p)
    return true
}

matches :: proc(p: ^counter.State, row: q.Row) -> bool {
    expected, ok := q.integer(row["value"])
    actual := p.value
    if !ok || actual != expected {
        fmt.eprintln("actual value", actual)
        return false
    }
    return true
}

main :: proc() {
    model := q.Model(counter.State){
        selector = "op",
        actions = {"init" = reset, "add" = add, "reset" = reset},
        matches = matches,
    }
    defer delete(model.actions)
    if len(os.args) < 2 { os.exit(2) }
    for path in os.args[1:] {
        state: counter.State
        if !q.replay(model, &state, path) { os.exit(1) }
        free_all(context.temp_allocator)
    }
    fmt.println("Replayed", len(os.args)-1, "traces")
}
