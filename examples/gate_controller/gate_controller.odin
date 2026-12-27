package gate_controller

// Access / pressure gate controller.
//
// One Odin source of truth for the extractors (Stage 7 Quint, Stage 8 Lean):
// enum modes, mixed u8/u16/u32/i32 fields, pure guard helpers, an exhaustive
// switch state machine, nested switches and single-state updates, both
// wrapping and `@(raven_checked)` arithmetic.
//
// Intended invariants (checked independently, never inside this file):
//   * the gate is never Open while the pressure exceeds the threshold
//   * Fault is latching: only the Reset event leaves it
//   * the checked procedures never fault on reachable states
//
// Compile natively with `-custom-attribute:raven_checked,raven_wrap` (the
// raven_* attributes are read by raven-ir, not by the Odin compiler).

Mode :: enum u8 {
    Closed,
    Arming,
    Open,
    Fault,
}

Event :: enum u8 {
    Tick,
    Request_Open,
    Request_Close,
    Reset,
}

ARM_TICKS :: 3 // ticks of continuous arming before the gate may open
SENSOR_FAULT :: u16(65000) // a reading at or above this is a sensor fault
MAX_FAULTS :: u32(0xFFFF_FFFF)

State :: struct {
    mode:      Mode,
    pressure:  u16,
    threshold: i32, // largest pressure at which Open is safe
    arm_ticks: u8,
    faults:    u32, // number of times Fault was entered (saturating)
}

// ---------------------------------------------------------------- pure helpers

safe_to_open :: proc(pressure: u16, threshold: i32) -> bool {
    return i32(pressure) <= threshold
}

// Distance below the threshold. Wraps for extreme thresholds: the wrapping
// semantics is the specified behaviour of this procedure.
headroom :: proc(pressure: u16, threshold: i32) -> i32 {
    return threshold - i32(pressure)
}

// The same computation, but an overflow is a fault (proof obligation).
@(raven_checked)
headroom_checked :: proc(pressure: u16, threshold: i32) -> i32 {
    return threshold - i32(pressure)
}

@(raven_checked)
next_arm_ticks :: proc(ticks: u8) -> u8 {
    return min(ticks + 1, ARM_TICKS)
}

@(raven_checked)
saturating_incr :: proc(n: u32) -> u32 {
    if n == MAX_FAULTS {
        return n
    }
    return n + 1
}

// ---------------------------------------------------------------- state updates

init :: proc(s: ^State, threshold: i32) {
    s^ = State{mode = .Closed, threshold = threshold}
}

@(raven_checked)
enter_fault :: proc(s: ^State) {
    s.mode = .Fault
    s.arm_ticks = 0
    s.faults = saturating_incr(s.faults)
}

// Record a pressure reading. A sensor fault, or an unsafe reading while Open,
// latches Fault. A reading never leaves Fault.
@(raven_checked)
sense :: proc(s: ^State, pressure: u16) {
    s.pressure = pressure
    if s.mode == .Fault {
        return
    }
    if pressure >= SENSOR_FAULT {
        enter_fault(s)
        return
    }
    if s.mode == .Open && !safe_to_open(pressure, s.threshold) {
        enter_fault(s)
    }
}

// Handle one event; reports whether the event was accepted.
@(raven_checked)
step :: proc(s: ^State, ev: Event) -> bool {
    switch s.mode {
    case .Fault:
        if ev == .Reset {
            s.mode = .Closed
            s.arm_ticks = 0
            return true
        }
        return false
    case .Closed:
        if ev == .Request_Open {
            s.mode = .Arming
            s.arm_ticks = 0
            return true
        }
        return false
    case .Arming:
        switch ev {
        case .Tick:
            s.arm_ticks = next_arm_ticks(s.arm_ticks)
            if s.arm_ticks >= ARM_TICKS && safe_to_open(s.pressure, s.threshold) {
                s.mode = .Open
            }
            return true
        case .Request_Close:
            s.mode = .Closed
            s.arm_ticks = 0
            return true
        case .Request_Open, .Reset:
            return false
        }
    case .Open:
        switch ev {
        case .Request_Close:
            s.mode = .Closed
            s.arm_ticks = 0
            return true
        case .Tick, .Request_Open, .Reset:
            return false
        }
    }
    return false
}

// One controller cycle: sample the sensor, then handle the event.
@(raven_checked)
update :: proc(s: ^State, ev: Event, pressure: u16) -> bool {
    sense(s, pressure)
    return step(s, ev)
}

// Remaining headroom of the current reading; faults when the subtraction overflows.
@(raven_checked)
margin :: proc(s: ^State) -> i32 {
    return headroom_checked(s.pressure, s.threshold)
}
