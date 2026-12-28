import proofs.extracted.ArchiveKernel
namespace ArchiveKernel

/-- `fits` is the exact range test over the integers. The subtraction never wraps. -/
theorem fits_iff (limit start length : Int64) :
    ArchiveKernel.fits limit start length = true ↔
      0 ≤ start.toInt ∧ 0 ≤ length.toInt ∧ start.toInt + length.toInt ≤ limit.toInt := by
  have z : (0 : Int64).toInt = 0 := by decide
  have hl := Int64.toInt_lt limit
  have hm := Int64.le_toInt limit
  simp only [ArchiveKernel.fits, Id.run, pure, Bool.and_eq_true, decide_eq_true_eq, ge_iff_le, Int64.le_iff_toInt_le, z]
  constructor
  · rintro ⟨⟨⟨h1, h2⟩, h3⟩, h4⟩
    have e : (limit - length).toInt = limit.toInt - length.toInt := by
      rw [Int64.toInt_sub, Int.bmod_def]; split <;> omega
    rw [e] at h4; omega
  · rintro ⟨h1, h2, h3⟩
    have e : (limit - length).toInt = limit.toInt - length.toInt := by
      rw [Int64.toInt_sub, Int.bmod_def]; split <;> omega
    rw [e]; omega

/-- Data is accepted only if every entry passed both checks. -/
theorem intact_iff (count checked intact : UInt32) :
    ArchiveKernel.verdict count checked intact = .Intact ↔ intact = count ∧ (count = 0 ∨ checked ≠ 0) := by
  have pos : count > 0 ↔ count ≠ 0 := by
    simp only [gt_iff_lt, UInt32.lt_iff_toNat_lt, ne_eq, ← UInt32.toNat_inj]; simp; omega
  simp only [ArchiveKernel.verdict, Id.run, pure, Bool.and_eq_true, decide_eq_true_eq, pos]
  by_cases a : count = 0 <;> by_cases b : checked = 0 <;> by_cases c : intact = count <;> simp [a, b, c]

/-- The password is blamed only if no entry matched it. -/
theorem wrong_password_iff (count checked intact : UInt32) :
    ArchiveKernel.verdict count checked intact = .Wrong_Password ↔ count ≠ 0 ∧ checked = 0 := by
  have pos : count > 0 ↔ count ≠ 0 := by
    simp only [gt_iff_lt, UInt32.lt_iff_toNat_lt, ne_eq, ← UInt32.toNat_inj]; simp; omega
  simp only [ArchiveKernel.verdict, Id.run, pure, Bool.and_eq_true, decide_eq_true_eq, pos]
  by_cases a : count = 0 <;> by_cases b : checked = 0 <;> by_cases c : intact = count <;> simp [a, b, c] <;> split <;> simp
end ArchiveKernel
