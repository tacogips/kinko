package counter

// Upper bound of the counter. The default matches specs/counter.qnt; the
// mutation tests rebuild the runner with -define:RAVEN_COUNTER_CAP=11.
CAP :: #config(RAVEN_COUNTER_CAP, 10)

State :: struct {
    value: i64,
}

add :: proc(s: ^State, amount: i64) {
    s.value = min(s.value + amount, CAP)
}

reset :: proc(s: ^State) {
    s.value = 0
}
