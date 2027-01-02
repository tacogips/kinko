-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: src/admin/kernel
-- source-file: kernel.odin sha256=ead4371c6a2587e784c76afae88df065229abb2c4c68c23fc1d216eaf815b226
-- overflow-default: wrap
-- fragment: advanced
-- word-bits: 64
-- check-invariants: false
-- body-sha256: 2a5793e901fe9bd2731b75ac68b9846c089a2a1fabd25782f6d3897882167dcb
set_option linter.unusedVariables false
namespace AdminKernel

inductive RavenFault where
  | Div_By_Zero
  | Div_Overflow
  | Shift_Range
  | Overflow
  | Index_OOB
  | Slice_OOB
  | Len_Overflow
  | Measure_Negative
  | Measure_Not_Decreasing
  | Bound_Exceeded
  | Invariant_Violation
  deriving Repr, DecidableEq, Inhabited

def raven_len_i64 (n : Nat) : Except RavenFault Int64 := if n ≤ 9223372036854775807 then .ok (Int64.ofInt (n : Int)) else .error .Len_Overflow
def raven_aget {α : Type} (v : Array α) (i : Int) : Except RavenFault α :=
  if h : 0 ≤ i ∧ i < (v.size : Int) then .ok (v[i.toNat]'(by omega)) else .error .Index_OOB

def is_within__loop0_measure (path : (Array UInt8)) (base : (Array UInt8)) (n : Int64) (_end : Int64) (_cursor : Int64) : Except RavenFault Int := pure (_end.toInt - _cursor.toInt)
def is_within__loop0_m (path : (Array UInt8)) (base : (Array UInt8)) (n : Int64) (_end : Int64) (_cursor : Int64) : Nat := match is_within__loop0_measure path base n _end _cursor with | .ok v => v.toNat | .error _ => 0

def is_within__loop0_body (path : (Array UInt8)) (base : (Array UInt8)) (n : Int64) (_end : Int64) (_cursor : Int64) : Except RavenFault (Nat × (Option Bool) × Int64) := do
  let mut _cursor := _cursor
  let mut b : UInt8 ← (raven_aget base _cursor.toInt)
  let mut i : Int64 := _cursor
  let t13 ← (if (decide (i < n)) then (do let x12 ← (raven_aget path i.toInt); pure (decide (x12 ≠ b))) else pure false)
  if t13 then
    return (2, (some false), _cursor)
  return (0, none, _cursor)

def is_within__loop0 (path : (Array UInt8)) (base : (Array UInt8)) (n : Int64) (_end : Int64) (_cursor : Int64) : Except RavenFault ((Option Bool) × Int64) :=
  let raven_mc : Nat := is_within__loop0_m path base n _end _cursor
  do
    let mut _cursor := _cursor
    if !(decide (_cursor < _end)) then
      return (none, _cursor)
    let raven_mcur ← is_within__loop0_measure path base n _end _cursor
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← is_within__loop0_body path base n _end _cursor
    _cursor := raven_tb.2.2
    if raven_tb.1 == 2 then
      return (raven_tb.2.1, _cursor)
    _cursor := (_cursor + (1 : Int64))
    let raven_mr := is_within__loop0_measure path base n _end _cursor
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : is_within__loop0_m path base n _end _cursor < raven_mc then
      is_within__loop0 path base n _end _cursor
    else
      if (decide (_cursor < _end)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, _cursor)
termination_by is_within__loop0_m path base n _end _cursor
decreasing_by all_goals exact h

-- kernel.odin:5:1
-- fault site kernel.odin:6:7: Len_In_Range (int)
-- fault site kernel.odin:7:15: Index_In_Bounds (u8)
-- fault site kernel.odin:8:5: Len_In_Range (int)
-- fault site kernel.odin:9:6: Len_In_Range (int)
-- fault site kernel.odin:9:23: Index_In_Bounds (u8)
-- fault site kernel.odin:9:52: Index_In_Bounds (u8)
-- fault site kernel.odin:10:2: Len_In_Range (int)
-- fault site kernel.odin:10:2: Index_In_Bounds (u8)
-- fault site kernel.odin:11:15: Index_In_Bounds (u8)
-- fault site kernel.odin:13:5: Len_In_Range (int)
-- fault site kernel.odin:15:14: Index_In_Bounds (u8)
-- fault site kernel.odin:16:6: Index_In_Bounds (u8)
-- fault site kernel.odin:20:9: Len_In_Range (int)
-- fault site kernel.odin:20:33: Index_In_Bounds (u8)
-- fault site kernel.odin:20:54: Index_In_Bounds (u8)
def is_within (path : (Array UInt8)) (base : (Array UInt8)) : Except RavenFault Bool := do
  let mut n : Int64 ← (raven_len_i64 base.size)
  let t2 ← (if (decide (n = (1 : Int64))) then (do let x1 ← (raven_aget base ((0 : UInt32).toNat : Int)); pure (decide (x1 = (46 : UInt8)))) else pure false)
  if t2 then
    n := (0 : Int64)
  let t4 ← (do let x3 ← (raven_len_i64 path.size); pure (decide (x3 < n)))
  if t4 then
    return false
  let t11 ← (do let x9 ← (do let x7 ← (do let x5 ← (raven_len_i64 path.size); pure (decide (x5 > (0 : Int64)))); (if x7 then (do let x6 ← (raven_aget path ((0 : UInt32).toNat : Int)); pure (decide (x6 = (47 : UInt8)))) else pure false)); let x10 ← (if (decide (n > (0 : Int64))) then (do let x8 ← (raven_aget base ((0 : UInt32).toNat : Int)); pure (decide (x8 = (47 : UInt8)))) else pure false); pure (decide (x9 ≠ x10)))
  if t11 then
    return false
  let mut _end : Int64 ← (raven_len_i64 base.size)
  let mut _cursor : Int64 := (0 : Int64)
  let t14 ← is_within__loop0 path base n _end _cursor
  _cursor := t14.2
  if let some raven_r := t14.1 then
    return raven_r
  let t16 ← (do let x15 ← (raven_len_i64 path.size); pure (decide (x15 = n)))
  if t16 then
    return true
  let mut rest : Int64 := n
  let t18 ← (if (decide (n > (0 : Int64))) then (do let x17 ← (raven_aget base (n - (1 : Int64)).toInt); pure (decide (x17 ≠ (47 : UInt8)))) else pure false)
  if t18 then
    let t20 ← (do let x19 ← (raven_aget path n.toInt); pure (decide (x19 ≠ (47 : UInt8))))
    if t20 then
      return false
    rest := (n + (1 : Int64))
  let t26 ← (do let x25 ← (do let x23 ← (do let x21 ← (raven_len_i64 path.size); pure (decide (x21 < (rest + (2 : Int64))))); (if x23 then pure true else (do let x22 ← (raven_aget path rest.toInt); pure (decide (x22 ≠ (46 : UInt8)))))); (if x25 then pure true else (do let x24 ← (raven_aget path (rest + (1 : Int64)).toInt); pure (decide (x24 ≠ (46 : UInt8))))))
  return t26
-- proof obligation: a call of is_within does not fault
def is_within_no_fault (path : (Array UInt8)) (base : (Array UInt8)) : Prop := (_root_.AdminKernel.is_within path base).toBool = true

end AdminKernel
