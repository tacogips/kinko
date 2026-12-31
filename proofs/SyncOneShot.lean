import proofs.extracted.SyncOneShot
open OneShot

/-- Content leaves only once, and only after a locked look that found access, permission and content unchanged. -/
theorem release_needs_all (spent : Bool) (f : Fresh) :
    answer spent f = .Release ↔
      spent = false ∧ f.locked = true ∧ f.same_access = true ∧ f.allowed = true ∧ f.same_plan = true := by
  rcases f with ⟨a, b, c, d⟩
  cases spent <;> cases a <;> cases b <;> cases c <;> cases d <;> decide

/-- A send that was used up is never released again, whatever the vault shows. -/
theorem spent_is_final (f : Fresh) : answer true f = .Spent := by
  rcases f with ⟨a, b, c, d⟩
  cases a <;> cases b <;> cases c <;> cases d <;> decide

/-- The user is told that nothing was sent exactly when nothing was released. -/
theorem not_started_is_true (spent : Bool) (r : Sent) : settle spent r = .Not_Started ↔ spent = false := by
  cases spent <;> cases r <;> decide

/-- Delivery is reported only for released content that the provider confirmed. -/
theorem delivered_is_true (spent : Bool) (r : Sent) :
    settle spent r = .Delivered ↔ spent = true ∧ r = .Delivered := by
  cases spent <;> cases r <;> decide

/-- The vault is changed only by a complete batch, under the lock, without conflict, deletion or write to the other side. -/
theorem apply_needs_all (g : Got) :
    next_turn g = .Apply ↔
      g.complete = true ∧ g.locked = true ∧ g.same_access = true ∧ g.deletes = false ∧
      g.writes_back = false ∧ g.conflicts = false ∧ g.dry_run = false := by
  rcases g with ⟨a, b, c, d, e, f, h⟩
  cases a <;> cases b <;> cases c <;> cases d <;> cases e <;> cases f <;> cases h <;> decide

/-- A conflict is reported also in a dry run, and only for a batch that may be shown. -/
theorem conflict_wins_over_preview (g : Got) (h : next_turn g = .Preview) :
    g.conflicts = false ∧ g.dry_run = true ∧ g.complete = true := by
  rcases g with ⟨a, b, c, d, e, f, i⟩
  revert h
  cases a <;> cases b <;> cases c <;> cases d <;> cases e <;> cases f <;> cases i <;> decide

/-- The user is told the first reason that stopped the release. -/
theorem answer_table (spent : Bool) (f : Fresh) :
    answer spent f =
      if spent = true then .Spent
      else if f.locked = false then .No_Lock
      else if f.same_access = false then .Other_Access
      else if f.allowed = false then .Revoked
      else if f.same_plan = false then .Changed else .Release := by
  rcases f with ⟨a, b, c, d⟩
  cases spent <;> cases a <;> cases b <;> cases c <;> cases d <;> decide

/-- An unusable batch is refused before its conflicts count, and a conflict before a dry run. -/
theorem turn_table (g : Got) :
    let usable := g.complete && g.locked && g.same_access && !g.deletes && !g.writes_back
    (next_turn g = .Refuse ↔ usable = false) ∧
    (next_turn g = .Conflict ↔ usable = true ∧ g.conflicts = true) ∧
    (next_turn g = .Preview ↔ usable = true ∧ g.conflicts = false ∧ g.dry_run = true) := by
  rcases g with ⟨a, b, c, d, e, f, h⟩
  cases a <;> cases b <;> cases c <;> cases d <;> cases e <;> cases f <;> cases h <;> decide
