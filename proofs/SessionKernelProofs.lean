import proofs.extracted.SessionKernel
namespace SessionKernel

theorem zero : (0 : Int64).toInt = 0 := by decide
theorem top : (9223371974719179007 : Int64).toInt = 9223371974719179007 := by decide

/-- A token opens access exactly when it is a marked permanent token or an unexpired bounded one. -/
theorem active_iff (permanent : Bool) (e now : Int64) :
    SessionKernel.classify permanent e now = 2 ↔
      (permanent = true ∧ e.toInt = 0) ∨
      (permanent = false ∧ 0 < e.toInt ∧ e.toInt ≤ 9223371974719179007 ∧ now.toInt < e.toInt) := by
  have z := zero
  have m := top
  have hz : e = 0 ↔ e.toInt = 0 := by rw [← Int64.toInt_inj, z]
  cases permanent
  · simp only [SessionKernel.classify, Id.run, pure, Int64.le_iff_toInt_le, Int64.lt_iff_toInt_lt, gt_iff_lt, z, m,
      decide_eq_true_eq, Bool.false_eq_true]
    by_cases h1 : e.toInt ≤ 0
    · simp [h1]; omega
    · by_cases h2 : 9223371974719179007 < e.toInt
      · simp [h1, h2]; omega
      · by_cases h3 : now.toInt < e.toInt
        · simp [h1, h2, h3]; omega
        · simp [h1, h2, h3]
  · simp only [SessionKernel.classify, Id.run, pure, decide_eq_true_eq]
    by_cases h : e = 0 <;> simp [h, ← hz]

/-- Once a bounded token is not active, it never becomes active again. -/
theorem never_revives (e a b : Int64) (h : a.toInt ≤ b.toInt)
    (dead : SessionKernel.classify false e a ≠ 2) : SessionKernel.classify false e b ≠ 2 := by
  rw [ne_eq, active_iff] at *
  simp only [Bool.false_eq_true, false_and, true_and, false_or] at *
  omega

/-- The stored expiry is the floor of now + timeout, so a session never outlives its timeout. -/
theorem expiry_is_floor (s n t : Int64)
    (hs0 : 0 ≤ s.toInt) (hs : s.toInt ≤ 253402300799)
    (hn0 : 0 ≤ n.toInt) (hn : n.toInt < 1000000000) (ht : 0 < t.toInt) :
    let x := (SessionKernel.expiry_seconds s n t).toInt
    x * 1000000000 ≤ s.toInt * 1000000000 + n.toInt + t.toInt ∧
      s.toInt * 1000000000 + n.toInt + t.toInt < (x + 1) * 1000000000 := by
  have tl := Int64.toInt_lt t
  have g : (1000000000 : Int64).toInt = 1000000000 := by decide
  have o : (1 : Int64).toInt = 1 := by decide
  have z := zero
  have dv : Int.tdiv t.toInt 1000000000 = t.toInt / 1000000000 := Int.tdiv_eq_ediv_of_nonneg (by omega)
  have md : Int.tmod t.toInt 1000000000 = t.toInt % 1000000000 := Int.tmod_eq_emod_of_nonneg (by omega)
  have d1 : (Int64.ofInt (t.toInt / 1000000000)).toInt = t.toInt / 1000000000 :=
    Int64.toInt_ofInt_of_le (by omega) (by omega)
  have m1 : (Int64.ofInt (t.toInt % 1000000000)).toInt = t.toInt % 1000000000 :=
    Int64.toInt_ofInt_of_le (by omega) (by omega)
  have a1 : (n + Int64.ofInt (t.toInt % 1000000000)).toInt = n.toInt + t.toInt % 1000000000 := by
    rw [Int64.toInt_add, m1, Int.bmod_def]; split <;> omega
  have a2 : (s + Int64.ofInt (t.toInt / 1000000000)).toInt = s.toInt + t.toInt / 1000000000 := by
    rw [Int64.toInt_add, d1, Int.bmod_def]; split <;> omega
  simp only [SessionKernel.expiry_seconds, SessionKernel.raven_ofint_i64, Id.run, pure, dv, md, ge_iff_le,
    Int64.le_iff_toInt_le, a1, g, decide_eq_true_eq]
  split
  · have a3 : (s + Int64.ofInt (t.toInt / 1000000000) + 1).toInt = s.toInt + t.toInt / 1000000000 + 1 := by
      rw [Int64.toInt_add, a2, o, Int.bmod_def]; split <;> omega
    simp only [a3]; omega
  · have a3 : (s + Int64.ofInt (t.toInt / 1000000000) + 0).toInt = s.toInt + t.toInt / 1000000000 := by
      rw [Int64.toInt_add, a2, z, Int.bmod_def]; split <;> omega
    simp only [a3]; omega

/-- Malformed tokens are told apart from expired ones: only a bounded token with a positive expiry can expire. -/
theorem inactive_kinds (permanent : Bool) (e now : Int64) :
    (SessionKernel.classify permanent e now = 0 ↔
      (permanent = true ∧ e.toInt ≠ 0) ∨ (permanent = false ∧ e.toInt ≤ 0)) ∧
    (SessionKernel.classify permanent e now = 1 ↔
      permanent = false ∧ 0 < e.toInt ∧ (9223371974719179007 < e.toInt ∨ e.toInt ≤ now.toInt)) := by
  have z := zero
  have m := top
  have hz : e = 0 ↔ e.toInt = 0 := by rw [← Int64.toInt_inj, z]
  cases permanent
  · simp only [SessionKernel.classify, Id.run, pure, Int64.le_iff_toInt_le, Int64.lt_iff_toInt_lt, gt_iff_lt, z, m,
      decide_eq_true_eq, Bool.false_eq_true]
    by_cases h1 : e.toInt ≤ 0
    · simp [h1] <;> omega
    · by_cases h2 : 9223371974719179007 < e.toInt
      · simp [h1, h2] <;> omega
      · by_cases h3 : now.toInt < e.toInt
        · simp [h1, h2, h3] <;> omega
        · simp [h1, h2, h3] <;> omega
  · simp only [SessionKernel.classify, Id.run, pure, decide_eq_true_eq]
    by_cases h : e = 0 <;> simp [h, ← hz]

end SessionKernel
