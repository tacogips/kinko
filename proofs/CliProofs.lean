import proofs.extracted.CliKernel

namespace CliProofs
open CliKernel

abbrev Fits (n digit base limit : UInt64) : Prop :=
  0 < base.toNat ∧ n.toNat * base.toNat + digit.toNat ≤ limit.toNat

theorem digit_fits_exact (n digit base limit : UInt64) :
    digit_fits n digit base limit = some (decide (Fits n digit base limit)) := by
  by_cases hb : base = 0
  · subst base
    simp [digit_fits, Fits]
  have hpos : 0 < base.toNat := by
    have hne : base.toNat ≠ 0 := by simpa [← UInt64.toNat_inj] using hb
    omega
  by_cases hd : digit ≤ limit
  · have hd' := UInt64.le_iff_toNat_le.mp hd
    have hsub : (limit - digit).toNat = limit.toNat - digit.toNat :=
      UInt64.toNat_sub_of_le _ _ hd
    have hcmp : n ≤ (limit - digit) / base ↔ Fits n digit base limit := by
      rw [UInt64.le_iff_toNat_le, UInt64.toNat_div, hsub, Nat.le_div_iff_mul_le hpos]
      unfold Fits
      omega
    have hdnot : ¬ limit < digit := by
      intro x
      have := UInt64.lt_iff_toNat_lt.mp x
      omega
    simp [digit_fits, hb, hdnot, raven_sub_u64, raven_div_u64, hd', hcmp]
  · have hd' : limit.toNat < digit.toNat := by
      rw [UInt64.le_iff_toNat_le] at hd
      omega
    have invalid : ¬ Fits n digit base limit := by
      unfold Fits
      omega
    simp [digit_fits, hb, UInt64.lt_iff_toNat_lt.mpr hd', invalid]

theorem push_exact (n digit base limit : UInt64)
    (fits : digit_fits n digit base limit = some true) :
    ∃ r, push_digit n digit base = some r ∧
      r.toNat = n.toNat * base.toNat + digit.toNat ∧ r.toNat ≤ limit.toNat := by
  have hfit : Fits n digit base limit := by
    rw [digit_fits_exact] at fits
    simpa using fits
  have hlimit := limit.toNat_lt
  have hm : n.toNat * base.toNat < 2 ^ 64 := by
    have := hfit.2
    omega
  have hadd : n.toNat * base.toNat + digit.toNat < 2 ^ 64 :=
    Nat.lt_of_le_of_lt hfit.2 hlimit
  have hm' : (n * base).toNat = n.toNat * base.toNat := by
    rw [UInt64.toNat_mul, Nat.mod_eq_of_lt hm]
  have hadd' : (n * base + digit).toNat = n.toNat * base.toNat + digit.toNat := by
    rw [UInt64.toNat_add, hm', Nat.mod_eq_of_lt hadd]
  refine ⟨n * base + digit, ?_, hadd', hadd' ▸ hfit.2⟩
  unfold push_digit raven_mul_u64 raven_add_u64
  have hm₁ : n.toNat * base.toNat < 18446744073709551616 := hm
  have ha₁ : n.toNat * base.toNat + digit.toNat < 18446744073709551616 := hadd
  simp [hm₁, Nat.mod_eq_of_lt hm₁, ha₁]

structure Word where
  dash : Bool
  secondDash : Bool
  length : Int64

def wordClass (isOpen : Bool) (word : Word) : UInt8 :=
  classify isOpen word.dash word.secondDash word.length

def scan (isOpen : Bool) (stopAtOperand : Bool) : List Word → List UInt8
  | [] => []
  | word :: tail =>
    let k := wordClass isOpen word
    k :: scan (stays_open isOpen k stopAtOperand) stopAtOperand tail

theorem closed_scan (stopAtOperand : Bool) (tail : List Word) :
    scan false stopAtOperand tail = tail.map (fun _ => 0) := by
  induction tail with
  | nil => rfl
  | cons word tail ih =>
    simp [scan, wordClass, classify, stays_open, Id.run, pure, ih]

theorem child_words_untouched (first : Word) (tail : List Word)
    (boundary : wordClass true first = 0 ∨ wordClass true first = 1) :
    (scan true true (first :: tail)).tail = tail.map (fun _ => 0) := by
  rcases boundary with operand | terminator
  · simpa [scan, operand, stays_open, Id.run, pure] using closed_scan true tail
  · simpa [scan, terminator, stays_open, Id.run, pure] using closed_scan true tail

/-- The class of a word before the terminator: 1 the terminator, 2 a long flag, 3 short flags, 0 an operand. -/
theorem class_of_word (isOpen dash second : Bool) (n : Int64) :
    classify isOpen dash second n =
      if isOpen = false ∨ dash = false ∨ n.toInt ≤ 1 then 0
      else if second = false then 3
      else if n.toInt = 2 then 1 else 2 := by
  have one : (1 : Int64).toInt = 1 := by decide
  have two : (2 : Int64).toInt = 2 := by decide
  cases isOpen <;> cases dash <;> cases second <;>
    simp [classify, Id.run, pure, Int64.le_iff_toInt_le, ← Int64.toInt_inj, one, two]

/-- Flags end after the terminator, and after an operand when the command stops there. -/
theorem stays_open_iff (isOpen stop : Bool) (k : UInt8) :
    stays_open isOpen k stop = true ↔ isOpen = true ∧ k ≠ 1 ∧ ¬(k = 0 ∧ stop = true) := by
  cases isOpen <;> cases stop <;> simp [stays_open, Id.run, pure]

end CliProofs
