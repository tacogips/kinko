-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: src/vault/kernel
-- source-file: kernel.odin sha256=93fea5f15a036f11aac7b27706f847a961b11bf75509a2ed6e0754ede1f77714
-- overflow-default: wrap
-- body-sha256: 4b894e79d4efd5799ae8cb1b26ce81b8cb21bddef33b4ad76d99d94562a06b29
set_option linter.unusedVariables false
namespace VaultKernel

def raven_ofint_u32 (i : Int) : UInt32 := UInt32.ofNat (i % 4294967296).toNat
def raven_mul_u32 (a b : UInt32) : Option UInt32 := if a.toNat * b.toNat < 4294967296 then some (a * b) else none

-- kernel.odin:3:1
inductive Kdf_Verdict where
  | Zero
  | Over_Cap
  | Bad_Key_Length
  | Memory_Below_Lanes
  | Accepted
  deriving Repr, DecidableEq, Inhabited
def Kdf_Verdict.value : Kdf_Verdict → Int
  | Kdf_Verdict.Zero => 0
  | Kdf_Verdict.Over_Cap => 1
  | Kdf_Verdict.Bad_Key_Length => 2
  | Kdf_Verdict.Memory_Below_Lanes => 3
  | Kdf_Verdict.Accepted => 4

-- kernel.odin:6:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
-- fault site kernel.odin:10:14: No_Overflow (u32)
def kdf_verdict (time : UInt32) (memory : UInt32) (threads : UInt8) (key_length : UInt32) : Option Kdf_Verdict := do
  if (((decide (time = (0 : UInt32))) || (decide (memory = (0 : UInt32)))) || (decide (threads = (0 : UInt8)))) then
    return Kdf_Verdict.Zero
  if (((decide (time > (10 : UInt32))) || (decide (memory > (1048576 : UInt32)))) || (decide (threads > (16 : UInt8)))) then
    return Kdf_Verdict.Over_Cap
  if (decide (key_length ≠ (32 : UInt32))) then
    return Kdf_Verdict.Bad_Key_Length
  let t2 ← (do let x1 ← (raven_mul_u32 (8 : UInt32) (raven_ofint_u32 (threads.toNat : Int))); pure (decide (memory < x1)))
  if t2 then
    return Kdf_Verdict.Memory_Below_Lanes
  return Kdf_Verdict.Accepted
-- proof obligation: a call of kdf_verdict does not fault
def kdf_verdict_no_fault (time : UInt32) (memory : UInt32) (threads : UInt8) (key_length : UInt32) : Prop := (VaultKernel.kdf_verdict time memory threads key_length).isSome = true

-- kernel.odin:15:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
def floor_time (u_value : UInt32) : UInt32 := Id.run do
  if (decide (u_value < (3 : UInt32))) then
    return (3 : UInt32)
  return u_value

-- kernel.odin:21:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
def floor_memory (u_value : UInt32) : UInt32 := Id.run do
  if (decide (u_value < (65536 : UInt32))) then
    return (65536 : UInt32)
  return u_value

-- kernel.odin:27:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
def floor_threads (u_value : UInt8) : UInt8 := Id.run do
  if (decide (u_value < (1 : UInt8))) then
    return (1 : UInt8)
  return u_value

end VaultKernel
