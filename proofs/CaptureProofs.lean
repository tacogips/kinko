import proofs.extracted.Capture
open Capture

/-- Success needs the exit status and the end of both streams. -/
theorem success_is_complete (s : State) (h : done s = true) (ok : s.failure = NONE) :
    s.reaped = true ∧ s.out_closed = true ∧ s.err_closed = true := by
  simpa [done, Id.run, pure, NONE, ok] using h

/-- No signal is sent after the process ID was given back, and never twice. -/
theorem kill_only_owned (s : State) (h : must_kill s = true) :
    s.reaped = false ∧ s.killed = false ∧ s.failure ≠ NONE := by
  simp [must_kill, Id.run, pure, NONE] at *
  simp [h]

/-- The first failure wins. -/
theorem failure_sticks (s : State) (e : UInt8) (h : s.failure ≠ NONE) :
    (step s e).failure = s.failure := by
  simp only [step, Id.run, NONE, pure] at *
  repeat' split
  all_goals simp_all

/-- Observations are never taken back. -/
theorem monotone (s : State) (e : UInt8) :
    (s.reaped = true → (step s e).reaped = true) ∧ (s.killed = true → (step s e).killed = true) ∧
    (s.out_closed = true → (step s e).out_closed = true) ∧ (s.err_closed = true → (step s e).err_closed = true) := by
  simp only [step, Id.run, pure]
  repeat' split
  all_goals simp_all

/-- A finished call stays as it is. -/
theorem done_is_final (s : State) (e : UInt8) (h : done s = true) : step s e = s := by
  simp [step, Id.run, pure, h]

/-- After a failure the exit of the child is enough; an open stream cannot hold the caller. -/
theorem failure_ends_with_exit (s : State) (h : s.failure ≠ NONE) : done (step s EXITED) = true := by
  cases hd : done s with
  | true => rw [done_is_final s EXITED hd]; exact hd
  | false =>
    have hs : step s EXITED = { s with reaped := true } := by simp [step, Id.run, pure, hd, EXITED]
    simp [NONE] at h
    simp [hs, done, Id.run, pure, h]

/-- A failed call whose child still runs always gets its signal. -/
theorem failure_is_killed (s : State) (h : s.failure ≠ NONE) (r : s.reaped = false) (k : s.killed = false) :
    must_kill s = true ∧ (step s KILLED).killed = true := by
  simp [NONE] at h
  simp [must_kill, step, done, KILLED, Id.run, pure, h, r, k]

/-- A child whose exit was seen is never signalled, whatever comes later. -/
theorem exited_is_never_killed (s : State) (e f : UInt8) (h : s.reaped = true) :
    must_kill (step (step s e) f) = false := by
  have h2 := (monotone (step s e) f).1 ((monotone s e).1 h)
  simp [must_kill, Id.run, pure, h2]

/-- What each event does to an unfinished call. Only the first failure is kept, under its own name. -/
theorem step_table (s : State) (h : done s = false) :
    step s EXITED = { s with reaped := true } ∧
    step s OUT_CLOSED = { s with out_closed := true } ∧
    step s ERR_CLOSED = { s with err_closed := true } ∧
    step s KILLED = { s with killed := s.killed || must_kill s } ∧
    (s.failure = NONE →
      step s FAILED_TIMEOUT = { s with failure := TIMEOUT } ∧
      step s FAILED_TOO_LARGE = { s with failure := TOO_LARGE } ∧
      step s FAILED_IO = { s with failure := u_IO }) := by
  rcases s with ⟨r, o, e, k, f⟩
  refine ⟨?_, ?_, ?_, ?_, ?_⟩
  · simp [step, h, Id.run, pure, EXITED]
  · simp [step, h, Id.run, pure, OUT_CLOSED]
  · simp [step, h, Id.run, pure, ERR_CLOSED]
  · cases m : must_kill ⟨r, o, e, k, f⟩ <;> simp [step, h, m, Id.run, pure, KILLED]
  · intro z
    simp only [NONE] at z
    subst z
    simp [step, h, Id.run, pure, FAILED_TIMEOUT, FAILED_TOO_LARGE, FAILED_IO, TIMEOUT, TOO_LARGE, u_IO]

/-- An event outside the list changes nothing. -/
theorem unknown_event_ignored (s : State) (e : UInt8) (h : 6 < e) : step s e = s := by
  have n : e ≠ 0 ∧ e ≠ 1 ∧ e ≠ 2 ∧ e ≠ 3 ∧ e ≠ 4 ∧ e ≠ 5 ∧ e ≠ 6 := by
    refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_⟩ <;> rintro rfl <;> exact absurd h (by decide)
  simp [step, n, Id.run, pure]
