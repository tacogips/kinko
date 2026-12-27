package spec

// Zero-effect verification annotations, typechecked natively by `odin`.
// Compile with -define:RAVEN_RUNTIME_CHECKS=true to check invariants natively.
RAVEN_RUNTIME_CHECKS :: #config(RAVEN_RUNTIME_CHECKS, false)

invariant :: #force_inline proc "contextless" (cond: bool) {
    when RAVEN_RUNTIME_CHECKS {
        if !cond {
            panic_contextless("raven spec.invariant violated")
        }
    }
}

decreases :: #force_inline proc "contextless" (measure: $T) {
    _ = measure
}

bound :: #force_inline proc "contextless" ($max_steps: u64) {
    _ = max_steps
}

panic_contextless :: proc "contextless" (msg: string) {
    context = {}
    panic(msg)
}
