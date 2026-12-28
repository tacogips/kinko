-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: src/sync/kernel
-- source-file: kernel.odin sha256=644b16b36d16c9873657206d20dd759a6c1e5861e7574ac70cfc0498a62b7114
-- overflow-default: wrap
-- body-sha256: a3a019423cc03252163ea24c95083f27f1a07af521d3e6986c209a2adbe8c036
set_option linter.unusedVariables false
namespace SyncKernel

-- kernel.odin:5:1
inductive Shared where
  | Include
  | Exclude
  | Only
  deriving Repr, DecidableEq, Inhabited
def Shared.value : Shared → Int
  | Shared.Include => 0
  | Shared.Exclude => 1
  | Shared.Only => 2

-- kernel.odin:6:1
inductive Side where
  | Local
  | Remote
  deriving Repr, DecidableEq, Inhabited
def Side.value : Side → Int
  | Side.Local => 0
  | Side.Remote => 1

-- kernel.odin:7:1
inductive Kind where
  | Create
  | Update
  | Delete
  | Adopt
  | Unchanged
  | Conflict
  | Ignore
  deriving Repr, DecidableEq, Inhabited
def Kind.value : Kind → Int
  | Kind.Create => 0
  | Kind.Update => 1
  | Kind.Delete => 2
  | Kind.Adopt => 3
  | Kind.Unchanged => 4
  | Kind.Conflict => 5
  | Kind.Ignore => 6

-- kernel.odin:8:1
inductive Reason where
  | None
  | Remote_Deleted
  | No_Baseline
  | Remote_Changed
  | Remote_Changed_After_Local_Delete
  | Local_Deleted
  | Local_Changed
  | Local_Changed_After_Remote_Delete
  deriving Repr, DecidableEq, Inhabited
def Reason.value : Reason → Int
  | Reason.None => 0
  | Reason.Remote_Deleted => 1
  | Reason.No_Baseline => 2
  | Reason.Remote_Changed => 3
  | Reason.Remote_Changed_After_Local_Delete => 4
  | Reason.Local_Deleted => 5
  | Reason.Local_Changed => 6
  | Reason.Local_Changed_After_Remote_Delete => 7

-- kernel.odin:12:1
inductive Resolution where
  | None
  | Local
  | Remote
  | Delete_Local
  | Delete_Remote
  | Skip
  deriving Repr, DecidableEq, Inhabited
def Resolution.value : Resolution → Int
  | Resolution.None => 0
  | Resolution.Local => 1
  | Resolution.Remote => 2
  | Resolution.Delete_Local => 3
  | Resolution.Delete_Remote => 4
  | Resolution.Skip => 5

-- kernel.odin:13:1
inductive Refusal where
  | None
  | Local_Absent
  | Remote_Absent
  | No_Proof
  | No_Proof_Local_Wins
  | No_Side
  deriving Repr, DecidableEq, Inhabited
def Refusal.value : Refusal → Int
  | Refusal.None => 0
  | Refusal.Local_Absent => 1
  | Refusal.Remote_Absent => 2
  | Refusal.No_Proof => 3
  | Refusal.No_Proof_Local_Wins => 4
  | Refusal.No_Side => 5

-- kernel.odin:14:1
inductive Delete_Mode where
  | Auto
  | Keep
  | Confirm
  deriving Repr, DecidableEq, Inhabited
def Delete_Mode.value : Delete_Mode → Int
  | Delete_Mode.Auto => 0
  | Delete_Mode.Keep => 1
  | Delete_Mode.Confirm => 2

-- kernel.odin:15:1
inductive Effect where
  | None
  | Write_Local
  | Write_Remote
  | Delete_Local
  | Delete_Remote
  deriving Repr, DecidableEq, Inhabited
def Effect.value : Effect → Int
  | Effect.None => 0
  | Effect.Write_Local => 1
  | Effect.Write_Remote => 2
  | Effect.Delete_Local => 3
  | Effect.Delete_Remote => 4

-- kernel.odin:16:1
inductive Baseline where
  | Keep
  | Record
  | Drop
  | Drop_Owned
  deriving Repr, DecidableEq, Inhabited
def Baseline.value : Baseline → Int
  | Baseline.Keep => 0
  | Baseline.Record => 1
  | Baseline.Drop => 2
  | Baseline.Drop_Owned => 3

-- kernel.odin:19:1
structure Match where
  shared : Bool
  reserved : Bool
  profiles : Bool
  profile_in : Bool
  paths : Bool
  path_in : Bool
  keys : Bool
  key_in : Bool
  profile_out : Bool
  path_out : Bool
  key_out : Bool
  deriving Repr, DecidableEq, Inhabited

-- kernel.odin:39:1
structure Seen where
  has_local : Bool
  has_remote : Bool
  has_base : Bool
  same_value : Bool
  local_as_base : Bool
  same_revision : Bool
  deriving Repr, DecidableEq, Inhabited

-- kernel.odin:46:1
structure Verdict where
  kind : Kind
  reason : Reason
  deriving Repr, DecidableEq, Inhabited

-- kernel.odin:99:1
structure Resolved where
  kind : Kind
  resolution : Resolution
  refusal : Refusal
  deriving Repr, DecidableEq, Inhabited

-- kernel.odin:149:1
structure Deletion where
  kind : Kind
  refused : Bool
  deriving Repr, DecidableEq, Inhabited

-- kernel.odin:25:1
def selected (mode : Shared) (m : Match) : Bool := Id.run do
  if ((m.reserved || m.key_out) || (m.keys && (!m.key_in))) then
    return false
  if m.shared then
    return (decide (mode ≠ Shared.Exclude))
  if (((decide (mode = Shared.Only)) || m.profile_out) || m.path_out) then
    return false
  return (((!m.profiles) || m.profile_in) && ((!m.paths) || m.path_in))

-- kernel.odin:77:1
def classify_pull (s : Seen) : Verdict := Id.run do
  let mut v : Verdict := ({ kind := Kind.Ignore, reason := Reason.None } : Verdict)
  if (s.has_remote && (!s.has_local)) then
    if s.has_base then
      v := ({ kind := Kind.Conflict, reason := Reason.Local_Deleted } : Verdict)
    else
      v := { v with kind := Kind.Create }
  else
    if (s.has_remote && s.same_value) then
      if (s.has_base && s.local_as_base) then
        v := { v with kind := Kind.Unchanged }
      else
        v := { v with kind := Kind.Adopt }
    else
      if s.has_remote then
        if (!s.has_base) then
          v := ({ kind := Kind.Conflict, reason := Reason.No_Baseline } : Verdict)
        else
          if s.local_as_base then
            v := { v with kind := Kind.Update }
          else
            v := ({ kind := Kind.Conflict, reason := Reason.Local_Changed } : Verdict)
      else
        if (s.has_local && s.has_base) then
          if s.local_as_base then
            v := { v with kind := Kind.Delete }
          else
            v := ({ kind := Kind.Conflict, reason := Reason.Local_Changed_After_Remote_Delete } : Verdict)
        else
          if s.has_base then
            v := { v with kind := Kind.Unchanged }
  return v

-- kernel.odin:55:1
def classify_push (s : Seen) : Verdict := Id.run do
  let mut v : Verdict := ({ kind := Kind.Ignore, reason := Reason.None } : Verdict)
  if (s.has_local && (!s.has_remote)) then
    if s.has_base then
      v := ({ kind := Kind.Conflict, reason := Reason.Remote_Deleted } : Verdict)
    else
      v := { v with kind := Kind.Create }
  else
    if (s.has_local && s.same_value) then
      if ((s.has_base && s.local_as_base) && s.same_revision) then
        v := { v with kind := Kind.Unchanged }
      else
        v := { v with kind := Kind.Adopt }
    else
      if s.has_local then
        if (!s.has_base) then
          v := ({ kind := Kind.Conflict, reason := Reason.No_Baseline } : Verdict)
        else
          if s.same_revision then
            v := { v with kind := Kind.Update }
          else
            v := ({ kind := Kind.Conflict, reason := Reason.Remote_Changed } : Verdict)
      else
        if (s.has_remote && s.has_base) then
          if s.same_revision then
            v := { v with kind := Kind.Delete }
          else
            v := ({ kind := Kind.Conflict, reason := Reason.Remote_Changed_After_Local_Delete } : Verdict)
        else
          if s.has_base then
            v := { v with kind := Kind.Unchanged }
  return v

-- kernel.odin:48:1
def classify (target : Side) (s : Seen) : Verdict := Id.run do
  if (decide (target = Side.Local)) then
    return (_root_.SyncKernel.classify_pull s)
  return (_root_.SyncKernel.classify_push s)

-- kernel.odin:102:1
def resolve (want : Resolution) (has_local : Bool) (has_remote : Bool) (proof : Bool) : Resolved := Id.run do
  let mut r : Resolved := ({ kind := Kind.Conflict, resolution := want, refusal := Refusal.None } : Resolved)
  if (decide (want = Resolution.Skip)) then
    r := { r with kind := Kind.Ignore }
  else
    if (decide (want = Resolution.Delete_Local)) then
      if has_local then
        r := { r with kind := Kind.Delete }
      else
        r := { r with refusal := Refusal.Local_Absent }
    else
      if (decide (want = Resolution.Delete_Remote)) then
        if (!has_remote) then
          r := { r with refusal := Refusal.Remote_Absent }
        else
          if (!proof) then
            r := { r with refusal := Refusal.No_Proof }
          else
            r := { r with kind := Kind.Delete }
      else
        if (decide (want = Resolution.Local)) then
          if (has_local && has_remote) then
            r := { r with kind := Kind.Update }
          else
            if has_local then
              r := { r with kind := Kind.Create }
            else
              if proof then
                r := { r with kind := Kind.Delete }
                r := { r with resolution := Resolution.Delete_Remote }
              else
                r := { r with refusal := Refusal.No_Proof_Local_Wins }
        else
          if (decide (want = Resolution.Remote)) then
            if (has_local && has_remote) then
              r := { r with kind := Kind.Update }
            else
              if has_remote then
                r := { r with kind := Kind.Create }
              else
                if has_local then
                  r := { r with kind := Kind.Delete }
                  r := { r with resolution := Resolution.Delete_Local }
                else
                  r := { r with refusal := Refusal.No_Side }
  return r

-- kernel.odin:137:1
def effect (target : Side) (kind : Kind) (u_by : Resolution) : Effect := Id.run do
  if (decide (kind = Kind.Delete)) then
    if ((decide (u_by = Resolution.Delete_Local)) || ((decide (u_by ≠ Resolution.Delete_Remote)) && (decide (target = Side.Local)))) then
      return Effect.Delete_Local
    return Effect.Delete_Remote
  if ((decide (kind = Kind.Create)) || (decide (kind = Kind.Update))) then
    if ((decide (u_by = Resolution.Remote)) || ((decide (u_by ≠ Resolution.Local)) && (decide (target = Side.Local)))) then
      return Effect.Write_Local
    return Effect.Write_Remote
  return Effect.None

-- kernel.odin:152:1
def limit_deletion (mode : Delete_Mode) (kind : Kind) (e : Effect) (proof : Bool) : Deletion := Id.run do
  let mut d : Deletion := ({ kind := kind, refused := false } : Deletion)
  if (decide (kind ≠ Kind.Delete)) then
    return d
  if (decide (mode = Delete_Mode.Keep)) then
    d := { d with kind := Kind.Ignore }
  else
    d := { d with refused := ((decide (e = Effect.Delete_Remote)) && (!proof)) }
  return d

-- kernel.odin:164:1
def baseline_after (kind : Kind) (e : Effect) (remote : Bool) : Baseline := Id.run do
  if (decide (kind = Kind.Delete)) then
    if ((decide (e = Effect.Delete_Local)) && remote) then
      return Baseline.Drop
    return Baseline.Drop_Owned
  if ((decide (kind = Kind.Unchanged)) && (!remote)) then
    return Baseline.Drop
  if ((decide (kind = Kind.Ignore)) || (decide (kind = Kind.Conflict))) then
    return Baseline.Keep
  return Baseline.Record

end SyncKernel
