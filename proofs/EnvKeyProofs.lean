import proofs.extracted.EnvKey

namespace EnvKeyProofs
open Envkey

def Start (b : UInt8) : Prop :=
  (65 ≤ b.toNat ∧ b.toNat ≤ 90) ∨
  (97 ≤ b.toNat ∧ b.toNat ≤ 122) ∨ b.toNat = 95

def Part (b : UInt8) : Prop := Start b ∨ (48 ≤ b.toNat ∧ b.toNat ≤ 57)

theorem is_start_spec (b : UInt8) : is_start b = true ↔ Start b := by
  simp [is_start, Start, Id.run, pure, UInt8.le_iff_toNat_le, ← UInt8.toNat_inj, or_assoc]

theorem is_part_spec (b : UInt8) : is_part b = true ↔ Part b := by
  simp [is_part, Part, Id.run, pure, is_start_spec, UInt8.le_iff_toNat_le]

theorem invalid_absorbs (b : UInt8) : key_step .Invalid b = .Invalid := by
  simp [key_step, Id.run, pure]

private theorem invalid_run (key : List UInt8) :
    key.foldl key_step .Invalid = .Invalid := by
  induction key with
  | nil => rfl
  | cons b tail ih => simpa [List.foldl, invalid_absorbs] using ih

theorem valid_run (key : List UInt8) :
    key.foldl key_step .Valid = .Valid ↔ ∀ b ∈ key, Part b := by
  induction key with
  | nil => simp
  | cons b tail ih =>
    cases h : is_part b with
    | false =>
      have not_part : ¬ Part b := fun hb => by
        have := (is_part_spec b).mpr hb
        simp [h] at this
      have step : key_step .Valid b = .Invalid := by simp [key_step, Id.run, pure, h]
      simp [step, List.foldl, invalid_run, not_part]
    | true =>
      have part := (is_part_spec b).mp h
      have step : key_step .Valid b = .Valid := by simp [key_step, Id.run, pure, h]
      simp [step, List.foldl, ih, part]

def accepts (key : List UInt8) : Prop := key.foldl key_step .Empty = .Valid

theorem accepts_iff (key : List UInt8) :
    accepts key ↔ ∃ b tail, key = b :: tail ∧ Start b ∧ ∀ x ∈ tail, Part x := by
  cases key with
  | nil => simp [accepts]
  | cons b tail =>
    cases h : is_start b with
    | false =>
      have not_start : ¬ Start b := fun hb => by
        have := (is_start_spec b).mpr hb
        simp [h] at this
      have step : key_step .Empty b = .Invalid := by simp [key_step, Id.run, pure, h]
      simp [accepts, List.foldl, step, invalid_run, not_start]
    | true =>
      have start := (is_start_spec b).mp h
      have step : key_step .Empty b = .Valid := by simp [key_step, Id.run, pure, h]
      rw [accepts, List.foldl, step, valid_run]
      constructor
      · intro parts
        exact ⟨b, tail, rfl, start, parts⟩
      · rintro ⟨first, rest, eq, _, parts⟩
        cases eq
        exact parts

def delimiter (b : UInt8) : Prop :=
  b.toNat ∈ [0, 9, 10, 13, 32, 34, 35, 36, 38, 39, 40, 41, 42, 44,
             59, 60, 61, 62, 92, 96, 124]

theorem accepts_no_delimiter (key : List UInt8) (accepted : accepts key) :
    ∀ b ∈ key, ¬ delimiter b := by
  obtain ⟨first, tail, rfl, hf, ht⟩ := (accepts_iff key).mp accepted
  intro b h
  have hp : Part b := by
    rcases List.mem_cons.mp h with rfl | hm
    · exact Or.inl hf
    · exact ht b hm
  simp [delimiter, Part, Start] at *
  omega

theorem assignment_splits (key value : List UInt8) (accepted : accepts key) :
    let assignment := key ++ (61 : UInt8) :: value
    assignment.takeWhile (· != (61 : UInt8)) = key ∧
    (assignment.dropWhile (· != (61 : UInt8))).tail = value := by
  have keep : ∀ b ∈ key, (b != (61 : UInt8)) = true := by
    intro b hb
    apply bne_iff_ne.mpr
    intro e
    subst b
    exact accepts_no_delimiter key accepted 61 hb (by simp [delimiter])
  simp [List.takeWhile_append_of_pos keep, List.dropWhile_append_of_pos keep]

end EnvKeyProofs
