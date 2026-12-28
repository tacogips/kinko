-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: src/cli/kernel
-- source-file: kernel.odin sha256=4338d84259a07f55f35d86ab45dcb8ae49a2dc86e8b11e6c1783675dfd52a734
-- overflow-default: wrap
-- body-sha256: 9223cc7f26b08e0fa1241a7e62b2c1c7821c7fac7fb5ff095b0af8e98c51b9a6
set_option linter.unusedVariables false
namespace CliKernel

def raven_ofint_u64 (i : Int) : UInt64 := UInt64.ofNat (i % 18446744073709551616).toNat
def raven_add_u64 (a b : UInt64) : Option UInt64 := if a.toNat + b.toNat < 18446744073709551616 then some (a + b) else none
def raven_sub_u64 (a b : UInt64) : Option UInt64 := if b.toNat ≤ a.toNat then some (a - b) else none
def raven_mul_u64 (a b : UInt64) : Option UInt64 := if a.toNat * b.toNat < 18446744073709551616 then some (a * b) else none
def raven_div_u64 (a b : UInt64) : Option UInt64 := if b = 0 then none else some (a / b)

-- kernel.odin:4:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
-- fault site kernel.odin:7:14: Div_Nonzero (u64)
-- fault site kernel.odin:7:15: No_Overflow (u64)
def digit_fits (n : UInt64) (digit : UInt64) (base : UInt64) (limit : UInt64) : Option Bool := do
  if (decide (base = (0 : UInt64))) then
    return false
  if (decide (digit > limit)) then
    return false
  let t3 ← (do let x2 ← (do let x1 ← (raven_sub_u64 limit digit); (raven_div_u64 x1 base)); pure (decide (n ≤ x2)))
  return t3
-- proof obligation: a call of digit_fits does not fault
def digit_fits_no_fault (n : UInt64) (digit : UInt64) (base : UInt64) (limit : UInt64) : Prop := (CliKernel.digit_fits n digit base limit).isSome = true

-- kernel.odin:11:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
-- fault site kernel.odin:12:9: No_Overflow (u64)
-- fault site kernel.odin:12:9: No_Overflow (u64)
def push_digit (n : UInt64) (digit : UInt64) (base : UInt64) : Option UInt64 := do
  let t2 ← (do let x1 ← (raven_mul_u64 n base); (raven_add_u64 x1 digit))
  return t2
-- proof obligation: a call of push_digit does not fault
def push_digit_no_fault (n : UInt64) (digit : UInt64) (base : UInt64) : Prop := (CliKernel.push_digit n digit base).isSome = true

-- kernel.odin:16:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
def classify (u_open : Bool) (dash : Bool) (second_dash : Bool) (length : Int64) : UInt8 := Id.run do
  if (((!u_open) || (!dash)) || (decide (length ≤ (1 : Int64)))) then
    return (0 : UInt8)
  if (!second_dash) then
    return (3 : UInt8)
  if (decide (length = (2 : Int64))) then
    return (1 : UInt8)
  return (2 : UInt8)

-- kernel.odin:24:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
def stays_open (u_open : Bool) (u_class : UInt8) (stop_at_operand : Bool) : Bool := Id.run do
  return ((u_open && (decide (u_class ≠ (1 : UInt8)))) && (!((decide (u_class = (0 : UInt8))) && stop_at_operand)))

end CliKernel
