-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: src/sync/run/one_shot
-- source-file: one_shot.odin sha256=6fc7a95331b65f742d116d43ebcb372c2e2756cbd0dab05ecb736ba8e0424a94
-- overflow-default: wrap
-- body-sha256: f054b0eec21ea484bc7517b6cf1067b0f0a4552210ab1cf35b2540780f24b798
set_option linter.unusedVariables false
namespace OneShot

-- one_shot.odin:7:1
inductive Sent where
  | Not_Started
  | Unclear
  | Delivered
  deriving Repr, DecidableEq, Inhabited
def Sent.value : Sent → Int
  | Sent.Not_Started => 0
  | Sent.Unclear => 1
  | Sent.Delivered => 2

-- one_shot.odin:8:1
inductive Answer where
  | Release
  | Spent
  | No_Lock
  | Other_Access
  | Revoked
  | Changed
  deriving Repr, DecidableEq, Inhabited
def Answer.value : Answer → Int
  | Answer.Release => 0
  | Answer.Spent => 1
  | Answer.No_Lock => 2
  | Answer.Other_Access => 3
  | Answer.Revoked => 4
  | Answer.Changed => 5

-- one_shot.odin:32:1
inductive Turn where
  | Refuse
  | Conflict
  | Preview
  | Apply
  deriving Repr, DecidableEq, Inhabited
def Turn.value : Turn → Int
  | Turn.Refuse => 0
  | Turn.Conflict => 1
  | Turn.Preview => 2
  | Turn.Apply => 3

-- one_shot.odin:11:1
structure Fresh where
  locked : Bool
  same_access : Bool
  allowed : Bool
  same_plan : Bool
  deriving Repr, DecidableEq, Inhabited

-- one_shot.odin:33:1
structure Got where
  complete : Bool
  locked : Bool
  same_access : Bool
  deletes : Bool
  writes_back : Bool
  conflicts : Bool
  dry_run : Bool
  deriving Repr, DecidableEq, Inhabited

-- one_shot.odin:14:1
def answer (spent : Bool) (f : Fresh) : Answer := Id.run do
  if spent then
    return Answer.Spent
  if (!f.locked) then
    return Answer.No_Lock
  if (!f.same_access) then
    return Answer.Other_Access
  if (!f.allowed) then
    return Answer.Revoked
  if (!f.same_plan) then
    return Answer.Changed
  return Answer.Release

-- one_shot.odin:24:1
def settle (spent : Bool) (reported : Sent) : Sent := Id.run do
  if (!spent) then
    return Sent.Not_Started
  if (decide (reported = Sent.Delivered)) then
    return Sent.Delivered
  return Sent.Unclear

-- one_shot.odin:35:1
def next_turn (g : Got) : Turn := Id.run do
  if (((!g.complete) || (!g.locked)) || (!g.same_access)) then
    return Turn.Refuse
  if (g.deletes || g.writes_back) then
    return Turn.Refuse
  if g.conflicts then
    return Turn.Conflict
  if g.dry_run then
    return Turn.Preview
  return Turn.Apply

end OneShot
