-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: src/iroh/kernel
-- source-file: kernel.odin sha256=acacab7b0ed86d4c692ac85b2ca2772f5fb6bc4a3c6bbd929a9e2e9adb560f7b
-- overflow-default: wrap
-- body-sha256: 1356b9c8d7be351e31b9bbe96e39f073931b259166ae89ce645ea8fbc9fc113b
set_option linter.unusedVariables false
namespace IrohKernel

-- kernel.odin:3:1
inductive Phase where
  | Waiting
  | Spent
  | Over
  deriving Repr, DecidableEq, Inhabited
def Phase.value : Phase → Int
  | Phase.Waiting => 0
  | Phase.Spent => 1
  | Phase.Over => 2

-- kernel.odin:4:1
inductive Look where
  | Refuse
  | Ask
  deriving Repr, DecidableEq, Inhabited
def Look.value : Look → Int
  | Look.Refuse => 0
  | Look.Ask => 1

-- kernel.odin:5:1
inductive Vault where
  | Same
  | Revoked
  | Changed
  | Failed
  deriving Repr, DecidableEq, Inhabited
def Vault.value : Vault → Int
  | Vault.Same => 0
  | Vault.Revoked => 1
  | Vault.Changed => 2
  | Vault.Failed => 3

-- kernel.odin:6:1
inductive Decision where
  | Refuse
  | Release
  | Stop
  deriving Repr, DecidableEq, Inhabited
def Decision.value : Decision → Int
  | Decision.Refuse => 0
  | Decision.Release => 1
  | Decision.Stop => 2

-- kernel.odin:7:1
inductive Ending where
  | Nothing_Sent
  | Delivered
  | Unclear
  deriving Repr, DecidableEq, Inhabited
def Ending.value : Ending → Int
  | Ending.Nothing_Sent => 0
  | Ending.Delivered => 1
  | Ending.Unclear => 2

-- kernel.odin:9:1
def look_at (phase : Phase) (same_device : Bool) (same_send : Bool) : Look := Id.run do
  if (((decide (phase = Phase.Waiting)) && same_device) && same_send) then
    return Look.Ask
  return Look.Refuse

-- kernel.odin:14:1
def judge (phase : Phase) (look : Look) (vault : Vault) : Decision := Id.run do
  if ((decide (phase ≠ Phase.Waiting)) || (decide (look ≠ Look.Ask))) then
    return Decision.Refuse
  if (decide (vault ≠ Vault.Same)) then
    return Decision.Stop
  return Decision.Release

-- kernel.odin:20:1
def phase_after (phase : Phase) (d : Decision) : Phase := Id.run do
  if (decide (phase ≠ Phase.Waiting)) then
    return phase
  if (decide (d = Decision.Release)) then
    return Phase.Spent
  if (decide (d = Decision.Stop)) then
    return Phase.Over
  return phase

-- kernel.odin:27:1
def ending_of (phase : Phase) (confirmed : Bool) : Ending := Id.run do
  if (decide (phase ≠ Phase.Spent)) then
    return Ending.Nothing_Sent
  if confirmed then
    return Ending.Delivered
  return Ending.Unclear

-- kernel.odin:33:1
def fits (u_at : UInt64) (need : UInt64) (size : UInt64) : Bool := Id.run do
  return ((decide (need ≤ size)) && (decide (u_at ≤ (size - need))))

end IrohKernel
