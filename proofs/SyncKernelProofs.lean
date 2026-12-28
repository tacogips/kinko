import proofs.extracted.SyncKernel
open SyncKernel

/-- Everything the planner does to one entry: selection, classification, conflict rule, deletion mode. -/
def outcome (mode : Shared) (m : Match) (t : Side) (s : Seen) (want : Resolution)
    (d : Delete_Mode) (proof_ : Bool) : Effect × Baseline :=
  if selected mode m = false then (.None, .Keep) else
  let v := classify t s
  let r : Resolved :=
    if v.kind = .Conflict ∧ want ≠ .None then resolve want s.has_local s.has_remote proof_ else ⟨v.kind, .None, .None⟩
  if r.refusal ≠ .None then (.None, .Keep) else
  let l := limit_deletion d r.kind (effect t r.kind r.resolution) proof_
  if l.refused then (.None, .Keep) else
  let e := effect t l.kind r.resolution
  (e, baseline_after l.kind e s.has_remote)

/-- An exclusion or the reserved key always wins, whatever the include lists say. -/
theorem exclusion_wins (mode : Shared) (m : Match)
    (h : m.reserved = true ∨ m.key_out = true ∨ (m.shared = false ∧ (m.profile_out = true ∨ m.path_out = true))
      ∨ (m.shared = true ∧ mode = .Exclude) ∨ (m.shared = false ∧ mode = .Only)) :
    selected mode m = false := by
  simp only [selected, Id.run, pure]
  rcases h with h | h | ⟨a, h | h⟩ | ⟨a, h⟩ | ⟨a, h⟩ <;> repeat' split
  all_goals simp_all

/-- Exact meaning of the selection. -/
theorem selected_iff (mode : Shared) (m : Match) :
    selected mode m = true ↔
      m.reserved = false ∧ m.key_out = false ∧ (m.keys = true → m.key_in = true) ∧
      (if m.shared = true then mode ≠ .Exclude
       else mode ≠ .Only ∧ m.profile_out = false ∧ m.path_out = false ∧
         (m.profiles = true → m.profile_in = true) ∧ (m.paths = true → m.path_in = true)) := by
  rcases m with ⟨a, b, c, d, e, f, g, h, i, j, k⟩
  cases mode <;> cases a <;> cases b <;> cases g <;> cases h <;> cases k <;> simp [selected, Id.run, pure] <;>
    cases c <;> cases d <;> cases e <;> cases f <;> cases i <;> cases j <;> simp

theorem excluded_is_untouched (mode : Shared) (m : Match) (t : Side) (s : Seen) (w : Resolution)
    (d : Delete_Mode) (p : Bool) (h : selected mode m = false) : outcome mode m t s w d p = (.None, .Keep) := by
  simp [outcome, h]

/-- Without a rule, push changes only the other side, and only if it was seen unchanged since the baseline. -/
theorem push_is_safe (s : Seen) (h : (classify .Remote s).kind = .Create ∨ (classify .Remote s).kind = .Update ∨ (classify .Remote s).kind = .Delete) :
    (s.has_remote = false ∧ s.has_base = false) ∨ (s.has_remote = true ∧ s.has_base = true ∧ s.same_revision = true) := by
  rcases s with ⟨a, b, c, d, e, f⟩
  revert h
  cases a <;> cases b <;> cases c <;> cases d <;> cases e <;> cases f <;> decide

theorem pull_is_safe (s : Seen) (h : (classify .Local s).kind = .Create ∨ (classify .Local s).kind = .Update ∨ (classify .Local s).kind = .Delete) :
    (s.has_local = false ∧ s.has_base = false) ∨ (s.has_local = true ∧ s.has_base = true ∧ s.local_as_base = true) := by
  rcases s with ⟨a, b, c, d, e, f⟩
  revert h
  cases a <;> cases b <;> cases c <;> cases d <;> cases e <;> cases f <;> decide

/-- A reason is given exactly for conflicts. -/
theorem reason_iff_conflict (t : Side) (s : Seen) :
    (classify t s).kind = .Conflict ↔ (classify t s).reason ≠ .None := by
  rcases s with ⟨a, b, c, d, e, f⟩
  cases t <;> cases a <;> cases b <;> cases c <;> cases d <;> cases e <;> cases f <;> decide

/-- The remote record is deleted only with proof; keep never deletes. -/
theorem remote_delete_needs_proof (mode : Shared) (m : Match) (t : Side) (s : Seen) (w : Resolution)
    (d : Delete_Mode) (p : Bool) (h : (outcome mode m t s w d p).1 = .Delete_Remote) : p = true ∧ d ≠ .Keep := by
  revert h
  simp only [outcome]
  generalize selected mode m = b
  obtain ⟨a, b1, c, d1, e, f⟩ := s
  revert b a b1 c d1 e f p
  cases t <;> cases w <;> cases d <;> decide +kernel

/-- A rule changes the side it names and never the other one. -/
theorem rule_names_the_side (w : Resolution) (l r p : Bool) (t : Side) :
    let x := resolve w l r p
    let e := effect t x.kind x.resolution
    ((w = .Local ∨ w = .Delete_Remote) → e ≠ .Write_Local ∧ e ≠ .Delete_Local) ∧
    ((w = .Remote ∨ w = .Delete_Local) → e ≠ .Write_Remote ∧ e ≠ .Delete_Remote) ∧
    (w = .Skip → e = .None) := by
  cases w <;> cases l <;> cases r <;> cases p <;> cases t <;> decide

/-- Skipped and kept entries leave the baseline alone. -/
theorem ignored_keeps_baseline (e : Effect) (r : Bool) :
    baseline_after .Ignore e r = .Keep ∧ baseline_after .Conflict e r = .Keep := by
  cases e <;> cases r <;> decide

/-- A baseline is recorded only when both sides hold the value afterwards. -/
theorem record_needs_both (t : Side) (s : Seen) (w : Resolution) (d : Delete_Mode) (p : Bool)
    (consistent : s.same_value = true → s.has_local = true ∧ s.has_remote = true)
    (m : Match) (mode : Shared) (h : (outcome mode m t s w d p).2 = .Record) :
    let e := (outcome mode m t s w d p).1
    (s.has_local = true ∨ e = .Write_Local) ∧ (s.has_remote = true ∨ e = .Write_Remote) ∧
    (s.same_value = true ∨ e = .Write_Local ∨ e = .Write_Remote) := by
  revert h consistent
  simp only [outcome]
  generalize selected mode m = b
  obtain ⟨a, b1, c, d1, e, f⟩ := s
  revert b a b1 c d1 e f p
  cases t <;> cases w <;> cases d <;> decide +kernel
