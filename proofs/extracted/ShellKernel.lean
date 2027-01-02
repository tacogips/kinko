-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: src/shell/kernel
-- source-file: kernel.odin sha256=4c397b860f2860047b13a15f3a45009c58071c19221e95738d158f335c432b57
-- overflow-default: wrap
-- body-sha256: c2e0ead7762df4b701284aeb66630c215d515d48aa149a81645c5c58a8736cbd
set_option linter.unusedVariables false
namespace ShellKernel

-- kernel.odin:11:1
inductive Shell where
  | Posix
  | Fish
  | Nu
  deriving Repr, DecidableEq, Inhabited
def Shell.value : Shell → Int
  | Shell.Posix => 0
  | Shell.Fish => 1
  | Shell.Nu => 2

def LF : UInt8 := (10 : UInt8)
def CR : UInt8 := (13 : UInt8)
def TAB : UInt8 := (9 : UInt8)
def DOUBLE : UInt8 := (34 : UInt8)
def SINGLE : UInt8 := (39 : UInt8)
def BACKSLASH : UInt8 := (92 : UInt8)

-- kernel.odin:14:1
def width (shell : Shell) (c : UInt8) : UInt8 := Id.run do
  match shell with
  | Shell.Posix =>
    if (decide (c = (39 : UInt8))) then
      return (5 : UInt8)
  | Shell.Fish =>
    if ((decide (c = (92 : UInt8))) || (decide (c = (39 : UInt8)))) then
      return (2 : UInt8)
  | Shell.Nu =>
    if (((((decide (c = (92 : UInt8))) || (decide (c = (34 : UInt8)))) || (decide (c = (10 : UInt8)))) || (decide (c = (13 : UInt8)))) || (decide (c = (9 : UInt8)))) then
      return (2 : UInt8)
  return (1 : UInt8)

-- kernel.odin:27:1
def byte_at (shell : Shell) (c : UInt8) (i : UInt8) : UInt8 := Id.run do
  if (decide ((_root_.ShellKernel.width shell c) = (1 : UInt8))) then
    return c
  if (decide (shell = Shell.Posix)) then
    if ((decide (i = (1 : UInt8))) || (decide (i = (3 : UInt8)))) then
      return (34 : UInt8)
    return (39 : UInt8)
  if (decide (i = (0 : UInt8))) then
    return (92 : UInt8)
  if (decide (c = (10 : UInt8))) then
    return (110 : UInt8)
  if (decide (c = (13 : UInt8))) then
    return (114 : UInt8)
  if (decide (c = (9 : UInt8))) then
    return (116 : UInt8)
  return c

end ShellKernel
