-- Verified core: every export uses the scalar C ABI only
-- (UInt8/16/32/64, Int8/16/32/64, Bool, USize). Each exported function has a
-- theorem over its full input range. `raven-lean prove` compiles this file
-- with warnings as errors and audits the axioms every declaration uses.

@[export raven_clamp]
def clamp (pos limit : UInt32) : UInt32 :=
  if pos ≤ limit then pos else limit

theorem clamp_spec (pos limit : UInt32) :
    clamp pos limit ≤ limit ∧ (pos ≤ limit → clamp pos limit = pos) := by
  unfold clamp
  by_cases h : pos ≤ limit <;> simp [h]

/-! ### Int32 saturating addition -/

/-- Signed 32-bit addition that saturates instead of wrapping. -/
@[export raven_saturating_add_i32]
def satAddI32 (a b : Int32) : Int32 :=
  if b ≥ 0 then
    if a > Int32.maxValue - b then Int32.maxValue else a + b
  else
    if a < Int32.minValue - b then Int32.minValue else a + b

theorem i32_add_wrap (a b : Int32) :
    ∃ k : Int, (a + b).toInt = a.toInt + b.toInt - 2^32 * k ∧
      -2^31 ≤ (a + b).toInt ∧ (a + b).toInt < 2^31 := by
  have h := Int32.toInt_add a b
  have h1 := Int32.le_toInt (a + b)
  have h2 := Int32.toInt_lt (a + b)
  rw [Int.bmod_def] at h
  split at h
  · exact ⟨(a.toInt + b.toInt) / 2^32, by omega⟩
  · exact ⟨(a.toInt + b.toInt) / 2^32 + 1, by omega⟩

theorem i32_sub_wrap (a b : Int32) :
    ∃ k : Int, (a - b).toInt = a.toInt - b.toInt - 2^32 * k ∧
      -2^31 ≤ (a - b).toInt ∧ (a - b).toInt < 2^31 := by
  have h := Int32.toInt_sub a b
  have h1 := Int32.le_toInt (a - b)
  have h2 := Int32.toInt_lt (a - b)
  rw [Int.bmod_def] at h
  split at h
  · exact ⟨(a.toInt - b.toInt) / 2^32, by omega⟩
  · exact ⟨(a.toInt - b.toInt) / 2^32 + 1, by omega⟩

/-- The result is the mathematical sum clamped into the Int32 range. -/
theorem satAddI32_toInt (a b : Int32) :
    (satAddI32 a b).toInt = max (-2^31) (min (2^31 - 1) (a.toInt + b.toInt)) := by
  have ha := Int32.le_toInt a
  have ha' := Int32.toInt_lt a
  have hb := Int32.le_toInt b
  have hb' := Int32.toInt_lt b
  have hmin := Int32.toInt_minValue
  have hmax := Int32.toInt_maxValue
  have hz : b ≥ 0 ↔ 0 ≤ b.toInt := by
    show (0 : Int32) ≤ b ↔ _
    rw [Int32.le_iff_toInt_le, Int32.toInt_zero]
  unfold satAddI32
  obtain ⟨k1, hk1⟩ := i32_add_wrap a b
  obtain ⟨k2, hk2⟩ := i32_sub_wrap Int32.maxValue b
  obtain ⟨k3, hk3⟩ := i32_sub_wrap Int32.minValue b
  by_cases h0 : b ≥ 0
  · have h0' := hz.1 h0
    simp only [h0, ite_true]
    split
    · rename_i h
      have := Int32.lt_iff_toInt_lt.1 h
      rw [hmax]; omega
    · rename_i h
      have h3 : ¬ ((Int32.maxValue - b).toInt < a.toInt) := fun h2 => h (Int32.lt_iff_toInt_lt.2 h2)
      omega
  · have h0' : b.toInt < 0 := by
      have : ¬ (0 ≤ b.toInt) := fun h2 => h0 (hz.2 h2)
      omega
    simp only [h0, ite_false]
    split
    · rename_i h
      have := Int32.lt_iff_toInt_lt.1 h
      rw [hmin]; omega
    · rename_i h
      have h3 : ¬ (a.toInt < (Int32.minValue - b).toInt) := fun h2 => h (Int32.lt_iff_toInt_lt.2 h2)
      omega

/-! ### UInt64 saturating subtraction -/

/-- Subtraction that stops at zero instead of wrapping around. -/
@[export raven_checked_sub_u64]
def satSubU64 (a b : UInt64) : UInt64 :=
  if b ≤ a then a - b else 0

theorem satSubU64_spec (a b : UInt64) :
    (b ≤ a → (satSubU64 a b).toNat = a.toNat - b.toNat) ∧
    (a < b → satSubU64 a b = 0) ∧ satSubU64 a b ≤ a := by
  unfold satSubU64
  by_cases h : b ≤ a
  · have h' := UInt64.le_iff_toNat_le.1 h
    have := UInt64.toNat_sub_of_le a b h
    simp only [h, ite_true]
    refine ⟨fun _ => this, fun h2 => ?_, ?_⟩
    · have := UInt64.lt_iff_toNat_lt.1 h2; omega
    · rw [UInt64.le_iff_toNat_le]; omega
  · have h2 : a < b := by
      have : ¬ (b.toNat ≤ a.toNat) := fun x => h (UInt64.le_iff_toNat_le.2 x)
      rw [UInt64.lt_iff_toNat_lt]; omega
    have e : (if b ≤ a then a - b else 0) = 0 := by simp [h]
    rw [e]
    refine ⟨fun h3 => absurd h3 h, fun _ => rfl, ?_⟩
    rw [UInt64.le_iff_toNat_le]; simp

/-! ### Int16 closed range (signed comparison, Bool result) -/

/-- Inclusive range test with a signed comparison. -/
@[export raven_in_closed_range_i16]
def inRangeI16 (x lo hi : Int16) : Bool :=
  decide (lo ≤ x) && decide (x ≤ hi)

theorem inRangeI16_spec (x lo hi : Int16) :
    inRangeI16 x lo hi = true ↔ lo.toInt ≤ x.toInt ∧ x.toInt ≤ hi.toInt := by
  unfold inRangeI16
  simp [Int16.le_iff_toInt_le]

/-! ### UInt8 absolute difference -/

/-- Absolute difference of two bytes. -/
@[export raven_abs_diff_u8]
def absDiffU8 (a b : UInt8) : UInt8 :=
  if a ≤ b then b - a else a - b

theorem absDiffU8_spec (a b : UInt8) :
    (absDiffU8 a b).toNat = max a.toNat b.toNat - min a.toNat b.toNat := by
  unfold absDiffU8
  by_cases h : a ≤ b
  · have h' := UInt8.le_iff_toNat_le.1 h
    have := UInt8.toNat_sub_of_le b a h
    simp only [h, ite_true]; omega
  · have h2 : b ≤ a := by
      have : ¬ (a.toNat ≤ b.toNat) := fun x => h (UInt8.le_iff_toNat_le.2 x)
      rw [UInt8.le_iff_toNat_le]; omega
    have := UInt8.toNat_sub_of_le a b h2
    have h3 := UInt8.le_iff_toNat_le.1 h2
    simp only [h, ite_false]; omega

theorem absDiffU8_symm (a b : UInt8) : absDiffU8 a b = absDiffU8 b a := by
  apply UInt8.toNat_inj.1
  rw [absDiffU8_spec, absDiffU8_spec]
  omega

theorem absDiffU8_le (a b : UInt8) : (absDiffU8 a b).toNat ≤ max a.toNat b.toNat := by
  rw [absDiffU8_spec]; omega

/-! ### USize alignment -/

/-- Round `n` up to a multiple of a power-of-two `align`. Returns 0 when `align`
is zero or not a power of two, or when the result does not fit in a USize. -/
@[export raven_align_up_usize]
def alignUp (n align : USize) : USize :=
  if align = 0 ∨ align &&& (align - 1) ≠ 0 then 0
  else
    let r := n % align
    if r = 0 then n
    else
      let d := align - r
      if n + d < n then 0 else n + d

theorem alignUp_spec (n align : USize) :
    (alignUp n align = 0 ∨
      (n ≤ alignUp n align ∧ (alignUp n align).toNat < n.toNat + align.toNat ∧
        (alignUp n align).toNat % align.toNat = 0)) := by
  unfold alignUp
  by_cases hg : align = 0 ∨ align &&& (align - 1) ≠ 0
  · simp only [hg, ↓reduceIte]; simp
  · simp only [hg, ↓reduceIte]
    have hne : align ≠ 0 := fun h => hg (Or.inl h)
    have hpos : 0 < align.toNat := by
      rcases Nat.eq_zero_or_pos align.toNat with h | h
      · exact absurd (USize.toNat_inj.1 (by simpa using h)) hne
      · exact h
    have hn := USize.toNat_lt_size n
    have ha := USize.toNat_lt_size align
    have hmod : (n % align).toNat = n.toNat % align.toNat := USize.toNat_mod n align
    have hlt : n.toNat % align.toNat < align.toNat := Nat.mod_lt _ hpos
    have hdm := Nat.div_add_mod n.toNat align.toNat
    by_cases h0 : n % align = 0
    · simp only [h0, ↓reduceIte]
      have h0' : n.toNat % align.toNat = 0 := by
        rw [← hmod, h0]; simp
      exact Or.inr ⟨USize.le_refl _, by omega, h0'⟩
    · simp only [h0, ↓reduceIte]
      have h0' : n.toNat % align.toNat ≠ 0 := by
        intro h; apply h0
        apply USize.toNat_inj.1
        rw [hmod, h]; simp
      have hle : n % align ≤ align := by
        rw [USize.le_iff_toNat_le, hmod]; omega
      have hd : (align - n % align).toNat = align.toNat - n.toNat % align.toNat := by
        rw [USize.toNat_sub_of_le _ _ hle, hmod]
      have hadd := USize.toNat_add n (align - n % align)
      by_cases hov : n + (align - n % align) < n
      · simp only [hov, ↓reduceIte]; simp
      · simp only [hov, ↓reduceIte]
        right
        have hov' : ¬ ((n + (align - n % align)).toNat < n.toNat) := fun h => hov (USize.lt_iff_toNat_lt.2 h)
        have hnum : USize.size = 2 ^ System.Platform.numBits := rfl
        have hres : (n + (align - n % align)).toNat = n.toNat + (align.toNat - n.toNat % align.toNat) := by
          rcases System.Platform.numBits_eq with hb | hb <;> rw [hb] at hadd hnum <;>
            rw [hadd, hd] at hov' ⊢ <;> omega
        refine ⟨?_, ?_, ?_⟩
        · rw [USize.le_iff_toNat_le, hres]; omega
        · rw [hres]; omega
        · rw [hres]
          have : n.toNat + (align.toNat - n.toNat % align.toNat) = align.toNat * (n.toNat / align.toNat + 1) := by
            rw [Nat.mul_succ]; omega
          rw [this]; exact Nat.mul_mod_right _ _
