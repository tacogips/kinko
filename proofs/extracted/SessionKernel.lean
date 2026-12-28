-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: src/session/kernel
-- source-file: kernel.odin sha256=329a4d1866b2e8c0946f4472e0ba617c003dc85b7d0a7578a626b5980431528e
-- overflow-default: wrap
-- body-sha256: 9ca3f73d0c6610883d9d07d112200e8aa438e03c527bb5bd42e95190b35b495c
set_option linter.unusedVariables false
namespace SessionKernel

def raven_ofint_i64 (i : Int) : Int64 := Int64.ofInt i

def MAX_EXPIRY : Int64 := (9223371974719179007 : Int64)
def NANOS : Int64 := (1000000000 : Int64)
def INVALID : UInt8 := (0 : UInt8)
def EXPIRED : UInt8 := (1 : UInt8)
def ACTIVE : UInt8 := (2 : UInt8)

-- kernel.odin:13:1
def classify (permanent : Bool) (expires_at : Int64) (now : Int64) : UInt8 := Id.run do
  if permanent then
    if (decide (expires_at = (0 : Int64))) then
      return (2 : UInt8)
    return (0 : UInt8)
  if (decide (expires_at ≤ (0 : Int64))) then
    return (0 : UInt8)
  if (decide (expires_at > (9223371974719179007 : Int64))) then
    return (1 : UInt8)
  if (decide (now < expires_at)) then
    return (2 : UInt8)
  return (1 : UInt8)

-- kernel.odin:34:1
-- fault site kernel.odin:36:17: Div_Nonzero (i64)
-- fault site kernel.odin:36:17: Div_No_Overflow (i64)
-- fault site kernel.odin:39:23: Div_Nonzero (i64)
-- fault site kernel.odin:39:23: Div_No_Overflow (i64)
def expiry_seconds (now_seconds : Int64) (now_nanos : Int64) (timeout : Int64) : Int64 := Id.run do
  let mut carry : Int64 := (0 : Int64)
  if (decide ((now_nanos + (raven_ofint_i64 (Int.tmod timeout.toInt 1000000000))) ≥ (1000000000 : Int64))) then
    carry := (1 : Int64)
  return ((now_seconds + (raven_ofint_i64 (Int.tdiv timeout.toInt 1000000000))) + carry)

end SessionKernel
