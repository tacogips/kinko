-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: src/sync/run/durable
-- source-file: durable.odin sha256=1a07d714c9e7ee3bcf8e68a7b3f2a5c9b71f50965b8d0f06599489404a6fbcb7
-- overflow-default: wrap
-- body-sha256: 78d14e5a53c972d568886179337cc81aec235717ea15f37b64581a558a4538bd
set_option linter.unusedVariables false
namespace Durable

-- durable.odin:7:1
inductive Stored where
  | None
  | Prepared
  | Executing
  | Complete
  deriving Repr, DecidableEq, Inhabited
def Stored.value : Stored → Int
  | Stored.None => 0
  | Stored.Prepared => 1
  | Stored.Executing => 2
  | Stored.Complete => 3

-- durable.odin:8:1
inductive Resume where
  | Auto
  | Require
  | Never
  deriving Repr, DecidableEq, Inhabited
def Resume.value : Resume → Int
  | Resume.Auto => 0
  | Resume.Require => 1
  | Resume.Never => 2

-- durable.odin:9:1
inductive Start where
  | Fresh
  | Same_Plan
  | Continue
  | No_Checkpoint
  | Superseded
  | Must_Reset
  | Other_Plan
  deriving Repr, DecidableEq, Inhabited
def Start.value : Start → Int
  | Start.Fresh => 0
  | Start.Same_Plan => 1
  | Start.Continue => 2
  | Start.No_Checkpoint => 3
  | Start.Superseded => 4
  | Start.Must_Reset => 5
  | Start.Other_Plan => 6

-- durable.odin:30:1
inductive Change where
  | Create
  | Update
  | Delete
  deriving Repr, DecidableEq, Inhabited
def Change.value : Change → Int
  | Change.Create => 0
  | Change.Update => 1
  | Change.Delete => 2

-- durable.odin:31:1
inductive Look where
  | Absent
  | Pinned
  | Intended
  | Other
  | Unknown
  deriving Repr, DecidableEq, Inhabited
def Look.value : Look → Int
  | Look.Absent => 0
  | Look.Pinned => 1
  | Look.Intended => 2
  | Look.Other => 3
  | Look.Unknown => 4

-- durable.odin:32:1
inductive Move where
  | Send
  | Confirm
  | Stop
  deriving Repr, DecidableEq, Inhabited
def Move.value : Move → Int
  | Move.Send => 0
  | Move.Confirm => 1
  | Move.Stop => 2

-- durable.odin:47:1
inductive Do where
  | Save_Vault
  | Save_State
  | Send
  | Take
  | Finish
  deriving Repr, DecidableEq, Inhabited
def Do.value : Do → Int
  | Do.Save_Vault => 0
  | Do.Save_State => 1
  | Do.Send => 2
  | Do.Take => 3
  | Do.Finish => 4

-- durable.odin:75:1
inductive Verdict where
  | Wait
  | Give_Up
  | Exhausted
  deriving Repr, DecidableEq, Inhabited
def Verdict.value : Verdict → Int
  | Verdict.Wait => 0
  | Verdict.Give_Up => 1
  | Verdict.Exhausted => 2

-- durable.odin:49:1
structure Run where
  left : Bool
  remote_next : Bool
  local_staged : Bool
  vault_saved : Bool
  opened : Bool
  unsaved : Bool
  deriving Repr, DecidableEq, Inhabited

-- durable.odin:73:1
structure Policy where
  retries : UInt32
  initial : UInt64
  max_delay : UInt64
  total : UInt64
  deriving Repr, DecidableEq, Inhabited

-- durable.odin:74:1
structure Clock where
  attempt : UInt32
  cap : UInt64
  waited : UInt64
  waited_all : UInt64
  deriving Repr, DecidableEq, Inhabited

-- durable.odin:76:1
structure Retry where
  verdict : Verdict
  delay : UInt64
  clock : Clock
  deriving Repr, DecidableEq, Inhabited

def MAX_RETRIES : UInt32 := (10 : UInt32)
def MAX_DELAY : UInt64 := (60000000000 : UInt64)
def GLOBAL_BUDGET : UInt64 := (300000000000 : UInt64)

-- durable.odin:13:1
def choose_start (stored : Stored) (mode : Resume) (same : Bool) (continues : Bool) : Start := Id.run do
  if (decide (stored = Stored.None)) then
    if (decide (mode = Resume.Require)) then
      return Start.No_Checkpoint
    return Start.Fresh
  if ((decide (stored = Stored.Complete)) && (!same)) then
    if (decide (mode = Resume.Require)) then
      return Start.Superseded
    return Start.Fresh
  if (decide (mode = Resume.Never)) then
    return Start.Must_Reset
  if same then
    return Start.Same_Plan
  if continues then
    return Start.Continue
  return Start.Other_Plan

-- durable.odin:35:1
def next_move (change : Change) (look : Look) (sent : UInt8) : Move := Id.run do
  let mut untouched : Bool := (decide (look = Look.Pinned))
  let mut applied : Bool := (decide (look = Look.Intended))
  if (decide (change = Change.Create)) then
    untouched := (decide (look = Look.Absent))
  if (decide (change = Change.Delete)) then
    applied := (decide (look = Look.Absent))
  if ((decide (sent > (0 : UInt8))) && applied) then
    return Move.Confirm
  if ((decide (sent < (2 : UInt8))) && untouched) then
    return Move.Send
  return Move.Stop

-- durable.odin:58:1
def next_do (r : Run) : Do := Id.run do
  if r.unsaved then
    return Do.Save_State
  if (r.left && (!r.remote_next)) then
    return Do.Take
  if (r.local_staged && (!r.vault_saved)) then
    return Do.Save_Vault
  if (!r.left) then
    return Do.Finish
  if (!r.opened) then
    return Do.Save_State
  return Do.Send

-- durable.odin:78:1
def valid_policy (p : Policy) : Bool := Id.run do
  return ((((((decide (p.retries ≤ (10 : UInt32))) && (decide (p.initial > (0 : UInt64)))) && (decide (p.initial ≤ p.max_delay))) && (decide (p.max_delay ≤ (60000000000 : UInt64)))) && (decide (p.total > (0 : UInt64)))) && (decide (p.total ≤ (300000000000 : UInt64))))

-- durable.odin:84:1
-- fault site durable.odin:101:14: Div_Nonzero (u64)
def next_retry (p : Policy) (c : Clock) (transient : Bool) (jitter : UInt64) (retry_after : UInt64) : Retry := Id.run do
  let mut r : Retry := ({ verdict := Verdict.Give_Up, delay := (0 : UInt64), clock := c } : Retry)
  if ((!transient) || (decide (c.attempt ≥ p.retries))) then
    return r
  let mut delay : UInt64 := jitter
  if (decide (retry_after > delay)) then
    delay := retry_after
  if (decide (delay > p.max_delay)) then
    delay := p.max_delay
  if ((((decide (c.waited > p.total)) || (decide (delay > (p.total - c.waited)))) || (decide (c.waited_all > (300000000000 : UInt64)))) || (decide (delay > ((300000000000 : UInt64) - c.waited_all)))) then
    r := { r with verdict := Verdict.Exhausted }
    return r
  r := { r with verdict := Verdict.Wait }
  r := { r with delay := delay }
  r := { r with clock := { r.clock with attempt := (c.attempt + (1 : UInt32)) } }
  r := { r with clock := { r.clock with waited := (c.waited + delay) } }
  r := { r with clock := { r.clock with waited_all := (c.waited_all + delay) } }
  r := { r with clock := { r.clock with cap := p.max_delay } }
  if (decide (c.cap ≤ (p.max_delay / (2 : UInt64)))) then
    r := { r with clock := { r.clock with cap := (c.cap * (2 : UInt64)) } }
  return r

end Durable
