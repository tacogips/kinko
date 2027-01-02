import proofs.extracted.PeersKernel

namespace PeersKernelProofs
open PeersKernel

def AlphaNum (b : UInt8) : Prop :=
  (97 ≤ b.toNat ∧ b.toNat ≤ 122) ∨ (65 ≤ b.toNat ∧ b.toNat ≤ 90) ∨ (48 ≤ b.toNat ∧ b.toNat ≤ 57)

def Allowed (b : UInt8) : Prop := AlphaNum b ∨ b = 46 ∨ b = 95 ∨ b = 45

instance (b : UInt8) : Decidable (AlphaNum b) := by unfold AlphaNum; infer_instance
instance (b : UInt8) : Decidable (Allowed b) := by unfold Allowed; infer_instance

private def gives (r : Except RavenFault α) [DecidableEq α] (v : α) : Bool :=
  match r with
  | .ok x => decide (x = v)
  | .error _ => false

private theorem of_gives [DecidableEq α] {r : Except RavenFault α} {v : α} (h : gives r v = true) : r = .ok v := by
  cases r <;> simp_all [gives]

private theorem every {p : UInt8 → Prop} (h : ∀ n : Fin 256, p (UInt8.ofNat n.val)) (c : UInt8) : p c := by
  have := h ⟨c.toNat, c.toNat_lt⟩
  simpa using this

theorem alphanumeric_spec (b : UInt8) : alphanumeric b = .ok (decide (AlphaNum b)) :=
  every (p := fun b => alphanumeric b = .ok (decide (AlphaNum b)))
    (fun n => of_gives (by revert n; decide +kernel)) b

private theorem toInt_ofNat {k : Nat} (h : k < 2 ^ 63) : (Int64.ofInt k).toInt = k :=
  Int64.toInt_ofInt_of_le (by omega) (by omega)

theorem body_spec (s : Array UInt8) (k : Nat) (e : Int64) (hk : k < s.size) (hs : s.size < 2 ^ 63) :
    valid_name__loop0_body s e (Int64.ofInt k) =
      .ok (if Allowed s[k] then (0, none, Int64.ofInt k) else (2, some false, Int64.ofInt k)) := by
  have hi := toInt_ofNat (show k < 2 ^ 63 by omega)
  have get : raven_aget s (Int64.ofInt k).toInt = .ok s[k] := by
    simp [raven_aget, hi, hk]
  simp only [valid_name__loop0_body, get, alphanumeric_spec]
  by_cases ha : AlphaNum s[k] <;> by_cases h1 : s[k] = 46 <;> by_cases h2 : s[k] = 95 <;>
    by_cases h3 : s[k] = 45 <;> simp_all [Allowed, bind, Except.bind, pure, Except.pure]

theorem loop_spec (s : Array UInt8) (hs : s.size < 2 ^ 63) (d k : Nat) (hd : s.size - k = d) (hk : k ≤ s.size) :
    ∃ c, valid_name__loop0 s (Int64.ofInt s.size) (Int64.ofInt k) =
      .ok (if ∀ b ∈ s.toList.drop k, Allowed b then none else some false, c) := by
  have he := toInt_ofNat hs
  have hi := toInt_ofNat (show k < 2 ^ 63 by omega)
  induction d generalizing k with
  | zero =>
    have : k = s.size := by omega
    subst k
    have none_left : ∀ b ∈ s.toList.drop s.size, Allowed b := by
      rw [List.drop_eq_nil_of_le (by simp)]; simp
    rw [ite_eq_left none_left, valid_name__loop0]
    simp [pure, Except.pure]
  | succ d ih =>
    have lt : k < s.size := by omega
    have hn := toInt_ofNat (show k + 1 < 2 ^ 63 by omega)
    have add : Int64.ofInt k + 1 = Int64.ofInt (k + 1 : Nat) := by
      rw [show ((k + 1 : Nat) : Int) = (k : Int) + 1 by omega, Int64.ofInt_add]; rfl
    have cons : s.toList.drop k = s[k] :: s.toList.drop (k + 1) := by
      rw [List.drop_eq_getElem_cons (by simpa using lt)]; simp
    have go : Int64.ofInt k < Int64.ofInt s.size := by rw [Int64.lt_iff_toInt_lt, hi, he]; omega
    obtain ⟨c, rest⟩ := ih (k + 1) (by omega) (by omega) hn
    rw [valid_name__loop0]
    simp only [body_spec s k _ lt hs, go, valid_name__loop0_measure, valid_name__loop0_m, he, hi]
    by_cases ok : Allowed s[k]
    · refine ⟨c, ?_⟩
      rw [cons]
      have m1 : ¬ (s.size : Int) - k < 0 := by omega
      have m2 : (s.size : Int) - (k + 1 : Nat) < (s.size : Int) - k := by omega
      simp [-Int.natCast_add, ok, add, hn, m1, m2, rest, bind, Except.bind, pure, Except.pure]
      intro impossible
      omega
    · refine ⟨Int64.ofInt k, ?_⟩
      rw [cons]
      have m1 : ¬ (s.size : Int) - k < 0 := by omega
      simp [ok, m1, bind, Except.bind, pure, Except.pure]

-- The accepted names, for every input an Odin slice can hold.
theorem valid_name_iff (s : Array UInt8) (hs : s.size < 2 ^ 63) :
    valid_name s = .ok true ↔
      1 ≤ s.size ∧ s.size ≤ 64 ∧ (∀ h : 0 < s.size, AlphaNum s[0]) ∧ ∀ b ∈ s.toList, Allowed b := by
  have he := toInt_ofNat hs
  have len : raven_len_i64 s.size = .ok (Int64.ofInt s.size) := by simp [raven_len_i64]; omega
  have zero : Int64.ofInt s.size = 0 ↔ s.size = 0 := by
    rw [← Int64.toInt_inj, he]; simp
  have big : Int64.ofInt s.size > 64 ↔ 64 < s.size := by
    rw [gt_iff_lt, Int64.lt_iff_toInt_lt, he]; simp; omega
  obtain ⟨c, loop⟩ := loop_spec s hs s.size 0 (by omega) (by omega)
  have loop' : valid_name__loop0 s (Int64.ofInt s.size) 0 =
      .ok (if ∀ b ∈ s.toList, Allowed b then none else some false, c) := by simpa using loop
  have get : ∀ pos : 0 < s.size, raven_aget s (((0 : UInt32).toNat : Nat) : Int) = .ok s[0] := by
    intro pos; simp [raven_aget, pos]
  simp only [valid_name, len, loop', bind, Except.bind, pure, Except.pure]
  by_cases h0 : s.size = 0
  · simp [h0]
  have pos : 0 < s.size := by omega
  by_cases h64 : 64 < s.size
  · simp [zero, big, h0, h64]; omega
  simp only [zero, big, h0, h64, get pos, alphanumeric_spec]
  by_cases first : AlphaNum s[0] <;> by_cases all : ∀ b ∈ s.toList, Allowed b
  · have none_bad : (if ∀ b ∈ s.toList, Allowed b then (none : Option Bool) else some false) = none :=
      ite_eq_left all
    have all' : ∀ b ∈ s, Allowed b := by simpa using all
    simp only [none_bad]
    simp [first, pos]
    exact ⟨by omega, by omega, all'⟩
  · have all' : ¬ ∀ b ∈ s, Allowed b := by simpa using all
    simp [first, all']
  · simp [first, pos]
  · simp [first, pos]

theorem hex_round_trip (n : UInt8) (h : n < 16) : (hex_char n).bind hex_value = .ok n :=
  every (p := fun n => n < 16 → (hex_char n).bind hex_value = .ok n)
    (fun n h => of_gives (by revert n; decide +kernel)) n h

theorem hex_value_table (c : UInt8) : hex_value c = .ok (
    if 48 ≤ c ∧ c ≤ 57 then c - 48 else if 97 ≤ c ∧ c ≤ 102 then c - 87
    else if 65 ≤ c ∧ c ≤ 70 then c - 55 else 16) :=
  every (p := fun c => hex_value c = .ok (
    if 48 ≤ c ∧ c ≤ 57 then c - 48 else if 97 ≤ c ∧ c ≤ 102 then c - 87
    else if 65 ≤ c ∧ c ≤ 70 then c - 55 else 16))
    (fun n => of_gives (by revert n; decide +kernel)) c

end PeersKernelProofs
