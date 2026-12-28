-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: src/process/kernel
-- source-file: kernel.odin sha256=dc771663bcca77f961493d099e4c225487d4b8b92bdcd5c97a9cc5c27de7efc8
-- overflow-default: wrap
-- body-sha256: 5b630fb406f1a8a08c45ff40a72b9cc8f70d64f6ce7e6d53d89fd889a6fec99e
set_option linter.unusedVariables false
namespace Capture

-- kernel.odin:17:1
structure State where
  reaped : Bool
  out_closed : Bool
  err_closed : Bool
  killed : Bool
  failure : UInt8
  deriving Repr, DecidableEq, Inhabited

def NONE : UInt8 := (0 : UInt8)
def TIMEOUT : UInt8 := (1 : UInt8)
def TOO_LARGE : UInt8 := (2 : UInt8)
def u_IO : UInt8 := (3 : UInt8)
def EXITED : UInt8 := (0 : UInt8)
def OUT_CLOSED : UInt8 := (1 : UInt8)
def ERR_CLOSED : UInt8 := (2 : UInt8)
def KILLED : UInt8 := (3 : UInt8)
def FAILED_TIMEOUT : UInt8 := (4 : UInt8)
def FAILED_TOO_LARGE : UInt8 := (5 : UInt8)
def FAILED_IO : UInt8 := (6 : UInt8)

-- kernel.odin:22:1
def done (s : State) : Bool := Id.run do
  return (s.reaped && ((decide (s.failure ≠ (0 : UInt8))) || (s.out_closed && s.err_closed)))

-- kernel.odin:27:1
def must_kill (s : State) : Bool := Id.run do
  return (((decide (s.failure ≠ (0 : UInt8))) && (!s.reaped)) && (!s.killed))

-- kernel.odin:32:1
def step (s : State) (event : UInt8) : State := Id.run do
  let mut next : State := s
  if (_root_.Capture.done s) then
    return next
  if (decide (event = (0 : UInt8))) then
    next := { next with reaped := true }
  else
    if (decide (event = (1 : UInt8))) then
      next := { next with out_closed := true }
    else
      if (decide (event = (2 : UInt8))) then
        next := { next with err_closed := true }
      else
        if (decide (event = (3 : UInt8))) then
          if (_root_.Capture.must_kill s) then
            next := { next with killed := true }
        else
          if (decide (s.failure = (0 : UInt8))) then
            if (decide (event = (4 : UInt8))) then
              next := { next with failure := (1 : UInt8) }
            else
              if (decide (event = (5 : UInt8))) then
                next := { next with failure := (2 : UInt8) }
              else
                if (decide (event = (6 : UInt8))) then
                  next := { next with failure := (3 : UInt8) }
  return next

end Capture
