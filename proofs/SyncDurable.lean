import proofs.extracted.SyncDurable
open Durable

/-- A change is sent only while the record still looks as planned, and never a third time. -/
theorem send_needs_untouched (c : Change) (l : Look) (n : UInt8) (h : next_move c l n = .Send) :
    n < 2 ∧ ((c = .Create ∧ l = .Absent) ∨ (c ≠ .Create ∧ l = .Pinned)) := by
  revert h
  cases c <;> cases l <;> simp only [next_move, Id.run, pure] <;> repeat' split
  all_goals simp_all

/-- An unknown or foreign record always stops the run. -/
theorem doubt_stops (c : Change) (l : Look) (n : UInt8) (h : l = .Other ∨ l = .Unknown) :
    next_move c l n = .Stop := by
  rcases h with rfl | rfl <;> cases c <;> simp [next_move, Id.run, pure]

/-- A confirmation without an answer needs the intended result in a fresh read, after a send. -/
theorem confirm_needs_result (c : Change) (l : Look) (n : UInt8) (h : next_move c l n = .Confirm) :
    n > 0 ∧ ((c = .Delete ∧ l = .Absent) ∨ (c ≠ .Delete ∧ l = .Intended)) := by
  revert h
  cases c <;> cases l <;> simp only [next_move, Id.run, pure] <;> repeat' split
  all_goals simp_all

/-- Before a send, the state on disk names the plan, every earlier change is on disk, and the vault is saved. -/
theorem send_is_prepared (r : Run) (h : next_do r = .Send) :
    r.opened = true ∧ r.unsaved = false ∧ (r.local_staged = true → r.vault_saved = true) ∧ r.left = true ∧ r.remote_next = true := by
  rcases r with ⟨a, b, c, d, e, f⟩
  revert h
  cases a <;> cases b <;> cases c <;> cases d <;> cases e <;> cases f <;> decide

/-- The final state is written only after the vault, and only when no action is left. -/
theorem finish_is_last (r : Run) (h : next_do r = .Finish) :
    r.left = false ∧ r.unsaved = false ∧ (r.local_staged = true → r.vault_saved = true) := by
  rcases r with ⟨a, b, c, d, e, f⟩
  revert h
  cases a <;> cases b <;> cases c <;> cases d <;> cases e <;> cases f <;> decide

/-- A run that changes nothing on the other side never writes a checkpoint in between. -/
theorem local_run_saves_once (r : Run) (h : r.unsaved = false) (l : r.left = true → r.remote_next = false) :
    next_do r ≠ .Save_State ∧ next_do r ≠ .Send := by
  rcases r with ⟨a, b, c, d, e, f⟩
  revert h l
  cases a <;> cases b <;> cases c <;> cases d <;> cases e <;> cases f <;> decide

/-- An unfinished checkpoint is never replaced silently: the run is the same plan, a part of it, or refused. -/
theorem unfinished_is_protected (s : Stored) (m : Resume) (same cont : Bool)
    (h : s = .Prepared ∨ s = .Executing) :
    choose_start s m same cont ≠ .Fresh ∧ (choose_start s m same cont = .Same_Plan → same = true) ∧
    (choose_start s m same cont = .Continue → cont = true) ∧
    (m = .Never → choose_start s m same cont = .Must_Reset) := by
  rcases h with rfl | rfl <;> cases m <;> cases same <;> cases cont <;> decide

/-- `require` never starts a fresh run. -/
theorem require_resumes (s : Stored) (same cont : Bool) : choose_start s .Require same cont ≠ .Fresh := by
  cases s <;> cases same <;> cases cont <;> decide

/-- What the retry clock keeps: all waiting is inside both budgets and the attempts are bounded. -/
def InBudget (p : Policy) (c : Clock) : Prop :=
  c.attempt ≤ p.retries ∧ c.cap ≤ p.max_delay ∧ c.waited ≤ p.total ∧ c.waited_all ≤ GLOBAL_BUDGET

/-- One wait: exact sums, no wrap around, delay inside its limits. -/
theorem wait_is_bounded (p : Policy) (c : Clock) (t : Bool) (j a : UInt64)
    (v : valid_policy p = true) (i : InBudget p c) (h : (next_retry p c t j a).verdict = .Wait) :
    let r := next_retry p c t j a
    t = true ∧ InBudget p r.clock ∧ r.delay ≤ p.max_delay ∧ r.delay ≤ MAX_DELAY ∧
    r.clock.attempt.toNat = c.attempt.toNat + 1 ∧
    r.clock.waited.toNat = c.waited.toNat + r.delay.toNat ∧
    r.clock.waited_all.toNat = c.waited_all.toNat + r.delay.toNat := by
  rcases p with ⟨retries, initial, max_delay, total⟩
  rcases c with ⟨attempt, cap, waited, waited_all⟩
  simp only [valid_policy, Id.run, pure, Bool.and_eq_true, decide_eq_true_eq] at v
  simp only [InBudget, GLOBAL_BUDGET] at i
  revert h
  simp only [next_retry, Id.run, pure, InBudget, GLOBAL_BUDGET, MAX_DELAY]
  repeat' split
  all_goals simp_all [UInt64.le_iff_toNat_le, UInt64.lt_iff_toNat_lt, UInt32.le_iff_toNat_le,
    UInt64.toNat_add, UInt64.toNat_mul, UInt64.toNat_div, UInt32.toNat_add]
  all_goals omega

/-- Without a wait nothing changes, so an error can report the time that was really waited. -/
theorem no_wait_keeps_clock (p : Policy) (c : Clock) (t : Bool) (j a : UInt64)
    (h : (next_retry p c t j a).verdict ≠ .Wait) : (next_retry p c t j a).clock = c := by
  revert h
  simp only [next_retry, Id.run, pure]
  repeat' split
  all_goals simp_all

/-- Only a transient failure of a read waits, at most `retries` times. -/
theorem only_transient_waits (p : Policy) (c : Clock) (j a : UInt64) :
    (next_retry p c false j a).verdict = .Give_Up := by
  simp [next_retry, Id.run, pure]

/-- The first clock of a read satisfies the invariant. -/
theorem first_clock (p : Policy) (w : UInt64) (v : valid_policy p = true) (g : w ≤ GLOBAL_BUDGET) :
    InBudget p ⟨0, p.initial, 0, w⟩ := by
  rcases p with ⟨retries, initial, max_delay, total⟩
  simp only [valid_policy, Id.run, pure, Bool.and_eq_true, decide_eq_true_eq] at v
  simp_all [InBudget, UInt64.le_iff_toNat_le, UInt32.le_iff_toNat_le]

/-- How a run starts, by the checkpoint found. An unfinished one is only continued or reported. -/
theorem start_table (s : Stored) (m : Resume) (same cont : Bool) :
    choose_start s m same cont =
      if s = .None then (if m = .Require then .No_Checkpoint else .Fresh)
      else if s = .Complete ∧ same = false then (if m = .Require then .Superseded else .Fresh)
      else if m = .Never then .Must_Reset
      else if same = true then .Same_Plan
      else if cont = true then .Continue else .Other_Plan := by
  cases s <;> cases m <;> cases same <;> cases cont <;> decide

/-- A sent change whose result shows is confirmed. An untouched entry is sent at most twice. All else stops. -/
theorem move_table (c : Change) (l : Look) (n : UInt8) :
    next_move c l n =
      if 0 < n ∧ l = (if c = .Delete then .Absent else .Intended) then .Confirm
      else if n < 2 ∧ l = (if c = .Create then .Absent else .Pinned) then .Send
      else .Stop := by
  cases c <;> cases l <;> by_cases a : 0 < n <;> by_cases b : n < 2 <;>
    simp [next_move, Id.run, pure, a, b]

/-- The order of the durable steps: record a confirmed change, take local changes, save the vault,
finish, open the plan, and only then send. -/
theorem do_table (r : Run) :
    let taking := r.left && !r.remote_next
    let saving := r.local_staged && !r.vault_saved
    (next_do r = .Take ↔ r.unsaved = false ∧ taking = true) ∧
    (next_do r = .Save_Vault ↔ r.unsaved = false ∧ taking = false ∧ saving = true) ∧
    (next_do r = .Finish ↔ r.unsaved = false ∧ saving = false ∧ r.left = false) ∧
    (next_do r = .Save_State ↔
      r.unsaved = true ∨ (saving = false ∧ r.left = true ∧ r.remote_next = true ∧ r.opened = false)) := by
  rcases r with ⟨a, b, c, d, e, f⟩
  cases a <;> cases b <;> cases c <;> cases d <;> cases e <;> cases f <;> decide

/-- The accepted policies: at most 10 retries, delays up to 60 seconds, 300 seconds in total. -/
theorem valid_policy_iff (p : Policy) :
    valid_policy p = true ↔
      p.retries.toNat ≤ 10 ∧ 0 < p.initial.toNat ∧ p.initial.toNat ≤ p.max_delay.toNat ∧
      p.max_delay.toNat ≤ 60000000000 ∧ 0 < p.total.toNat ∧ p.total.toNat ≤ 300000000000 := by
  simp [valid_policy, Id.run, pure, UInt64.le_iff_toNat_le, UInt64.lt_iff_toNat_lt, UInt32.le_iff_toNat_le,
    and_assoc]

/-- The exact retry rule. The delay is the larger request, capped, and it must fit in both budgets. -/
theorem retry_table (p : Policy) (c : Clock) (t : Bool) (j a : UInt64)
    (v : valid_policy p = true) (i : InBudget p c) :
    let r := next_retry p c t j a
    let d := min p.max_delay.toNat (max j.toNat a.toNat)
    (r.verdict = .Give_Up ↔ t = false ∨ p.retries.toNat ≤ c.attempt.toNat) ∧
    (r.verdict = .Wait ↔ t = true ∧ c.attempt.toNat < p.retries.toNat ∧
      c.waited.toNat + d ≤ p.total.toNat ∧ c.waited_all.toNat + d ≤ 300000000000) ∧
    (r.verdict = .Wait → r.delay.toNat = d ∧ r.clock.cap.toNat = min p.max_delay.toNat (2 * c.cap.toNat)) ∧
    (r.verdict ≠ .Wait → r.delay = 0) := by
  rcases p with ⟨retries, initial, max_delay, total⟩
  rcases c with ⟨attempt, cap, waited, waited_all⟩
  rw [valid_policy_iff] at v
  simp only [InBudget, GLOBAL_BUDGET, UInt64.le_iff_toNat_le, UInt32.le_iff_toNat_le] at i
  have g : (300000000000 : UInt64).toNat = 300000000000 := by decide
  rw [g] at i
  simp only at v i
  have s1 : (total - waited).toNat = total.toNat - waited.toNat :=
    UInt64.toNat_sub_of_le _ _ (UInt64.le_iff_toNat_le.mpr i.2.2.1)
  have s2 : ((300000000000 : UInt64) - waited_all).toNat = 300000000000 - waited_all.toNat := by
    rw [UInt64.toNat_sub_of_le _ _ (UInt64.le_iff_toNat_le.mpr (by rw [g]; exact i.2.2.2)), g]
  cases t
  · simp [next_retry, Id.run, pure]
  · simp only [next_retry, Id.run, pure]
    repeat' split
    all_goals simp_all [UInt64.le_iff_toNat_le, UInt64.lt_iff_toNat_lt, UInt32.le_iff_toNat_le,
      UInt64.toNat_mul, UInt64.toNat_div]
    all_goals omega
