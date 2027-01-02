-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: src/iroh/peers/kernel
-- source-file: kernel.odin sha256=c8998fa01d529893b749d2840ede02dd4a5a7d1c71c0872ec84e9a885958cc8d
-- overflow-default: wrap
-- fragment: advanced
-- word-bits: 64
-- check-invariants: false
-- body-sha256: 4a99f95e28dd134ccf7ffdc1ba278865bac8f983426e663abcbfffa885ecedf1
set_option linter.unusedVariables false
namespace PeersKernel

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

def NOT_HEX : UInt8 := (16 : UInt8)

-- kernel.odin:6:1
def alphanumeric (b : UInt8) : Except RavenFault Bool := do
  return ((((decide (b ≥ (97 : UInt8))) && (decide (b ≤ (122 : UInt8)))) || ((decide (b ≥ (65 : UInt8))) && (decide (b ≤ (90 : UInt8))))) || ((decide (b ≥ (48 : UInt8))) && (decide (b ≤ (57 : UInt8)))))
-- proof obligation: a call of alphanumeric does not fault
def alphanumeric_no_fault (b : UInt8) : Prop := (_root_.PeersKernel.alphanumeric b).toBool = true

def valid_name__loop0_measure (s : (Array UInt8)) (_end : Int64) (_cursor : Int64) : Except RavenFault Int := pure (_end.toInt - _cursor.toInt)
def valid_name__loop0_m (s : (Array UInt8)) (_end : Int64) (_cursor : Int64) : Nat := match valid_name__loop0_measure s _end _cursor with | .ok v => v.toNat | .error _ => 0

def valid_name__loop0_body (s : (Array UInt8)) (_end : Int64) (_cursor : Int64) : Except RavenFault (Nat × (Option Bool) × Int64) := do
  let mut _cursor := _cursor
  let mut b : UInt8 ← (raven_aget s _cursor.toInt)
  let t12 ← (do let x11 ← (do let x10 ← (do let x9 ← (do let x8 ← (_root_.PeersKernel.alphanumeric b); pure (!x8)); pure (x9 && (decide (b ≠ (46 : UInt8))))); pure (x10 && (decide (b ≠ (95 : UInt8))))); pure (x11 && (decide (b ≠ (45 : UInt8)))))
  if t12 then
    return (2, (some false), _cursor)
  return (0, none, _cursor)

def valid_name__loop0 (s : (Array UInt8)) (_end : Int64) (_cursor : Int64) : Except RavenFault ((Option Bool) × Int64) :=
  let raven_mc : Nat := valid_name__loop0_m s _end _cursor
  do
    let mut _cursor := _cursor
    if !(decide (_cursor < _end)) then
      return (none, _cursor)
    let raven_mcur ← valid_name__loop0_measure s _end _cursor
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← valid_name__loop0_body s _end _cursor
    _cursor := raven_tb.2.2
    if raven_tb.1 == 2 then
      return (raven_tb.2.1, _cursor)
    _cursor := (_cursor + (1 : Int64))
    let raven_mr := valid_name__loop0_measure s _end _cursor
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : valid_name__loop0_m s _end _cursor < raven_mc then
      valid_name__loop0 s _end _cursor
    else
      if (decide (_cursor < _end)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, _cursor)
termination_by valid_name__loop0_m s _end _cursor
decreasing_by all_goals exact h

-- kernel.odin:10:1
-- fault site kernel.odin:11:5: Len_In_Range (int)
-- fault site kernel.odin:11:20: Len_In_Range (int)
-- fault site kernel.odin:12:19: Index_In_Bounds (u8)
-- fault site kernel.odin:13:2: Len_In_Range (int)
-- fault site kernel.odin:13:2: Index_In_Bounds (u8)
def valid_name (s : (Array UInt8)) : Except RavenFault Bool := do
  let t4 ← (do let x3 ← (do let x1 ← (raven_len_i64 s.size); pure (decide (x1 = (0 : Int64)))); (if x3 then pure true else (do let x2 ← (raven_len_i64 s.size); pure (decide (x2 > (64 : Int64))))))
  if t4 then
    return false
  let t7 ← (do let x6 ← (do let x5 ← (raven_aget s ((0 : UInt32).toNat : Int)); (_root_.PeersKernel.alphanumeric x5)); pure (!x6))
  if t7 then
    return false
  let mut _end : Int64 ← (raven_len_i64 s.size)
  let mut _cursor : Int64 := (0 : Int64)
  let t13 ← valid_name__loop0 s _end _cursor
  _cursor := t13.2
  if let some raven_r := t13.1 then
    return raven_r
  return true
-- proof obligation: a call of valid_name does not fault
def valid_name_no_fault (s : (Array UInt8)) : Prop := (_root_.PeersKernel.valid_name s).toBool = true

-- kernel.odin:19:1
def hex_value (c : UInt8) : Except RavenFault UInt8 := do
  if ((decide (c ≥ (48 : UInt8))) && (decide (c ≤ (57 : UInt8)))) then
    return (c - (48 : UInt8))
  if ((decide (c ≥ (97 : UInt8))) && (decide (c ≤ (102 : UInt8)))) then
    return ((c - (97 : UInt8)) + (10 : UInt8))
  if ((decide (c ≥ (65 : UInt8))) && (decide (c ≤ (70 : UInt8)))) then
    return ((c - (65 : UInt8)) + (10 : UInt8))
  return (16 : UInt8)
-- proof obligation: a call of hex_value does not fault
def hex_value_no_fault (c : UInt8) : Prop := (_root_.PeersKernel.hex_value c).toBool = true

-- kernel.odin:26:1
def hex_char (n : UInt8) : Except RavenFault UInt8 := do
  if (decide (n < (10 : UInt8))) then
    return ((48 : UInt8) + n)
  return ((97 : UInt8) + (n - (10 : UInt8)))
-- proof obligation: a call of hex_char does not fault
def hex_char_no_fault (n : UInt8) : Prop := (_root_.PeersKernel.hex_char n).toBool = true

end PeersKernel
