-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: src/secrets/envkey
-- source-file: envkey.odin sha256=a98ed0d51a00acdae866ca1dc8fb79463506e28b9dbd6bee6b0c85fb0b60d9b0
-- overflow-default: wrap
-- body-sha256: 4c95f82de9b98435320d5946dffc12edfce0fc8b6fbe60503479d9cd4aa98a4d
set_option linter.unusedVariables false
namespace Envkey

-- envkey.odin:3:1
inductive Key_State where
  | Empty
  | Valid
  | Invalid
  deriving Repr, DecidableEq, Inhabited
def Key_State.value : Key_State → Int
  | Key_State.Empty => 0
  | Key_State.Valid => 1
  | Key_State.Invalid => 2

-- envkey.odin:6:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
def is_start (b : UInt8) : Bool := Id.run do
  return ((((decide (b ≥ (65 : UInt8))) && (decide (b ≤ (90 : UInt8)))) || ((decide (b ≥ (97 : UInt8))) && (decide (b ≤ (122 : UInt8))))) || (decide (b = (95 : UInt8))))

-- envkey.odin:11:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
def is_part (b : UInt8) : Bool := Id.run do
  return ((_root_.Envkey.is_start b) || ((decide (b ≥ (48 : UInt8))) && (decide (b ≤ (57 : UInt8)))))

-- envkey.odin:16:1
-- overflow mode: checked (arithmetic that leaves the type range returns none)
def key_step (state : Key_State) (b : UInt8) : Key_State := Id.run do
  if (decide (state = Key_State.Invalid)) then
    return Key_State.Invalid
  if (decide (state = Key_State.Empty)) then
    if (_root_.Envkey.is_start b) then
      return Key_State.Valid
  else
    if (_root_.Envkey.is_part b) then
      return Key_State.Valid
  return Key_State.Invalid

end Envkey
