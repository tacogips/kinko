-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: src/archive/kernel
-- source-file: kernel.odin sha256=2d8960decef73e3e5d30eb7d59a3295f2bdc8c0d62dca0a9d8cf4b01d579afb6
-- overflow-default: wrap
-- body-sha256: 4fc58b6ebd8d7b341d9a29cf49460ce37ccfb6e87a44f153fc59159ea64f3019
set_option linter.unusedVariables false
namespace ArchiveKernel

-- kernel.odin:7:1
inductive Verdict where
  | Wrong_Password
  | Damaged
  | Intact
  deriving Repr, DecidableEq, Inhabited
def Verdict.value : Verdict → Int
  | Verdict.Wrong_Password => 0
  | Verdict.Damaged => 1
  | Verdict.Intact => 2

-- kernel.odin:3:1
def fits (limit : Int64) (start : Int64) (length : Int64) : Bool := Id.run do
  return ((((decide (start ≥ (0 : Int64))) && (decide (length ≥ (0 : Int64)))) && (decide (length ≤ limit))) && (decide (start ≤ (limit - length))))

-- kernel.odin:9:1
def verdict (count : UInt32) (checked : UInt32) (intact : UInt32) : Verdict := Id.run do
  if ((decide (count > (0 : UInt32))) && (decide (checked = (0 : UInt32)))) then
    return Verdict.Wrong_Password
  if (decide (intact ≠ count)) then
    return Verdict.Damaged
  return Verdict.Intact

end ArchiveKernel
