-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: src/bws/kernel
-- source-file: kernel.odin sha256=3fba1775852f56b749b7c93162d9772092e9b719bac2a78cffd7469b12c0c5f6
-- overflow-default: wrap
-- body-sha256: 795a900afab534f11d5b78a3b6773736c995a747b51a0b98c2a9c7231ccb11e1
set_option linter.unusedVariables false
namespace Transport

def AUTO : UInt8 := (0 : UInt8)
def CLI_LEGACY : UInt8 := (1 : UInt8)
def ACK_MISSING : UInt8 := (0 : UInt8)
def UNAVAILABLE : UInt8 := (1 : UInt8)
def READ_ONLY : UInt8 := (2 : UInt8)
def VALUE_SAFE : UInt8 := (3 : UInt8)
def ARGV : UInt8 := (4 : UInt8)
def UNSUPPORTED : UInt8 := (5 : UInt8)

-- kernel.odin:15:1
def choose (mode : UInt8) (acknowledged : Bool) (safe : Bool) (cli : Bool) : UInt8 := Id.run do
  if (decide (mode = (1 : UInt8))) then
    if (!acknowledged) then
      return (0 : UInt8)
    if (!cli) then
      return (1 : UInt8)
    return (4 : UInt8)
  if (decide (mode ≠ (0 : UInt8))) then
    return (5 : UInt8)
  if safe then
    return (3 : UInt8)
  if cli then
    return (2 : UInt8)
  return (1 : UInt8)

-- kernel.odin:38:1
def may_expose (transport : UInt8) (version_exact : Bool) : Bool := Id.run do
  return ((decide (transport = (4 : UInt8))) && version_exact)

end Transport
