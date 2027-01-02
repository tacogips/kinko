import proofs.extracted.AdminKernel

-- Explosion deletes only inside its base folders. Paths are cleaned before the call.
namespace AdminKernelProofs
open AdminKernel

private theorem toInt_ofNat {k : Nat} (h : k < 2 ^ 63) : (Int64.ofInt k).toInt = k :=
  Int64.toInt_ofInt_of_le (by omega) (by omega)

private theorem lt_ofNat {a b : Nat} (ha : a < 2 ^ 63) (hb : b < 2 ^ 63) :
    Int64.ofInt a < Int64.ofInt b ↔ a < b := by
  rw [Int64.lt_iff_toInt_lt, toInt_ofNat ha, toInt_ofNat hb]; omega

theorem body_spec (p b : Array UInt8) (k : Nat) (e : Int64) (hk : k < b.size) (hp : b.size ≤ p.size)
    (hs : p.size < 2 ^ 63) :
    is_within__loop0_body p b (Int64.ofInt b.size) e (Int64.ofInt k) =
      .ok (if p[k] = b[k] then (0, none, Int64.ofInt k) else (2, some false, Int64.ofInt k)) := by
  have hi := toInt_ofNat (show k < 2 ^ 63 by omega)
  have gb : raven_aget b (Int64.ofInt k).toInt = .ok b[k] := by simp [raven_aget, hi, hk]
  have gp : raven_aget p (Int64.ofInt k).toInt = .ok p[k] := by
    simp [raven_aget, hi, show k < p.size by omega]
  have lt := (lt_ofNat (show k < 2 ^ 63 by omega) (show b.size < 2 ^ 63 by omega)).mpr hk
  simp only [is_within__loop0_body, gb, gp, lt, bind, Except.bind]
  by_cases h : p[k] = b[k] <;> simp [h, pure, Except.pure]

theorem loop_spec (p b : Array UInt8) (hp : b.size ≤ p.size) (hs : p.size < 2 ^ 63)
    (d k : Nat) (hd : b.size - k = d) (hk : k ≤ b.size) :
    ∃ c, is_within__loop0 p b (Int64.ofInt b.size) (Int64.ofInt b.size) (Int64.ofInt k) =
      .ok (if b.toList.drop k <+: p.toList.drop k then none else some false, c) := by
  have he := toInt_ofNat (show b.size < 2 ^ 63 by omega)
  have hi := toInt_ofNat (show k < 2 ^ 63 by omega)
  induction d generalizing k with
  | zero =>
    have : k = b.size := by omega
    subst k
    rw [is_within__loop0]
    have done : b.toList.drop b.size = [] := List.drop_eq_nil_of_le (by simp)
    simp [done, pure, Except.pure]
  | succ d ih =>
    have lt : k < b.size := by omega
    have hn := toInt_ofNat (show k + 1 < 2 ^ 63 by omega)
    have add : Int64.ofInt k + 1 = Int64.ofInt (k + 1 : Nat) := by
      rw [show ((k + 1 : Nat) : Int) = (k : Int) + 1 by omega, Int64.ofInt_add]; rfl
    have cb : b.toList.drop k = b[k] :: b.toList.drop (k + 1) := by
      rw [List.drop_eq_getElem_cons (by simpa using lt)]; simp
    have cp : p.toList.drop k = p[k] :: p.toList.drop (k + 1) := by
      rw [List.drop_eq_getElem_cons (by simp; omega)]; simp
    have go := (lt_ofNat (show k < 2 ^ 63 by omega) (show b.size < 2 ^ 63 by omega)).mpr lt
    have m1 : ¬ (b.size : Int) - k < 0 := by omega
    have m2 : (b.size : Int) - (k + 1 : Nat) < (b.size : Int) - k := by omega
    obtain ⟨c, rest⟩ := ih (k + 1) (by omega) (by omega) hn
    rw [is_within__loop0]
    simp only [body_spec p b k _ lt hp hs, go, is_within__loop0_measure, is_within__loop0_m, he, hi]
    by_cases ok : p[k] = b[k]
    · refine ⟨c, ?_⟩
      rw [cb, cp]
      simp [-Int.natCast_add, ok, add, hn, m1, m2, rest, bind, Except.bind, pure, Except.pure]
      intro impossible
      omega
    · refine ⟨Int64.ofInt k, ?_⟩
      rw [cb, cp]
      simp [ok, Ne.symm ok, m1, bind, Except.bind, pure, Except.pure]

-- The base with its closing separator. Only the root already ends with one.
def folder (b : List UInt8) : List UInt8 := if b.getLast? = some 47 then b else b ++ [47]

-- The path is the base itself, or the base, a separator and a rest that does not start with two dots.
def Inside (p b : List UInt8) : Prop :=
  p = b ∨ ∃ rest, p = folder b ++ rest ∧ ¬ [46, 46] <+: rest

private theorem aget {p : Array UInt8} {k : Nat} {x : UInt8} (h : p.toList[k]? = some x) (hk : k < 2 ^ 63) :
    raven_aget p (Int64.ofInt k).toInt = .ok x := by
  have ⟨lt, eq⟩ := List.getElem?_eq_some_iff.mp h
  rw [toInt_ofNat hk]
  have lt' : k < p.size := by simpa using lt
  simp [raven_aget, lt']
  simpa using eq

private theorem len_ofNat {n : Nat} (h : n < 2 ^ 63) : raven_len_i64 n = .ok (Int64.ofInt n) := by
  unfold raven_len_i64
  exact ite_eq_left (by omega)

private theorem add_ofNat (a b : Nat) : Int64.ofInt a + Int64.ofInt b = Int64.ofInt (a + b : Nat) := by
  rw [show ((a + b : Nat) : Int) = (a : Int) + (b : Int) by omega, Int64.ofInt_add]

-- The last test of is_within, from the first byte after the separator.
private theorem tail_check (p : Array UInt8) (at_ : Nat) (rest : List UInt8) (hp : p.toList.drop at_ = rest)
    (ha : at_ ≤ p.size) (hs : p.size < 2 ^ 62) :
    (do let x25 ← (do let x23 ← (do let x21 ← (raven_len_i64 p.size); pure (decide (x21 < (Int64.ofInt at_ + (2 : Int64))))); (if x23 then pure true else (do let x22 ← (raven_aget p (Int64.ofInt at_).toInt); pure (decide (x22 ≠ (46 : UInt8)))))); (if x25 then pure true else (do let x24 ← (raven_aget p (Int64.ofInt at_ + (1 : Int64)).toInt); pure (decide (x24 ≠ (46 : UInt8))))) : Except RavenFault Bool) =
      .ok (decide (¬ [46, 46] <+: rest)) := by
  have len := len_ofNat (show p.size < 2 ^ 63 by omega)
  have a2 : Int64.ofInt at_ + 2 = Int64.ofInt (at_ + 2 : Nat) := add_ofNat at_ 2
  have a1 : Int64.ofInt at_ + 1 = Int64.ofInt (at_ + 1 : Nat) := add_ofNat at_ 1
  have cmp := lt_ofNat (show p.size < 2 ^ 63 by omega) (show at_ + 2 < 2 ^ 63 by omega)
  have size : p.size = at_ + rest.length := by
    have := congrArg List.length hp
    simp at this; omega
  have g0 : p.toList[at_]? = rest[0]? := by rw [← hp]; simp
  have g1 : p.toList[at_ + 1]? = rest[1]? := by rw [← hp]; simp
  rw [a2, a1]
  rcases rest with _ | ⟨x, _ | ⟨y, t⟩⟩
  · have : p.size < at_ + 2 := by simp at size; omega
    simp only [len, bind, Except.bind, pure, Except.pure, cmp.mpr this]; simp
  · have : p.size < at_ + 2 := by simp at size; omega
    simp only [len, bind, Except.bind, pure, Except.pure, cmp.mpr this]; simp [List.cons_prefix_cons]
  · have : ¬ p.size < at_ + 2 := by simp at size; omega
    have e0 := aget (p := p) (k := at_) (x := x) (by rw [g0]; rfl) (by omega)
    have e1 := aget (p := p) (k := at_ + 1) (x := y) (by rw [g1]; rfl) (by omega)
    have no : ¬ Int64.ofInt p.size < Int64.ofInt (at_ + 2 : Nat) := fun h => this (cmp.mp h)
    simp only [len, bind, Except.bind, pure, Except.pure, no, e0, e1]
    by_cases hx : x = 46 <;> by_cases hy : y = 46 <;>
      simp [hx, hy, List.cons_prefix_cons, eq_comm]

theorem is_within_exact (p b : Array UInt8) (hb : 0 < b.size) (hd : b.toList ≠ [46])
    (hs : p.size < 2 ^ 62) (hbs : b.size < 2 ^ 62) :
    ∃ r, is_within p b = .ok r ∧ (r = true ↔ Inside p.toList b.toList) := by
  have lp := len_ofNat (show p.size < 2 ^ 63 by omega)
  have lb := len_ofNat (show b.size < 2 ^ 63 by omega)
  have b0 : raven_aget b (((0 : UInt32).toNat : Nat) : Int) = .ok b[0] := by simp [raven_aget, hb]
  have one : Int64.ofInt b.size = 1 ↔ b.size = 1 := by
    rw [← Int64.toInt_inj, toInt_ofNat (by omega)]; simp; omega
  have pos : Int64.ofInt b.size > 0 := (lt_ofNat (a := 0) (by omega) (by omega)).mpr hb
  have short := lt_ofNat (show p.size < 2 ^ 63 by omega) (show b.size < 2 ^ 63 by omega)
  have same : Int64.ofInt p.size = Int64.ofInt b.size ↔ p.size = b.size := by
    rw [← Int64.toInt_inj, toInt_ofNat (by omega), toInt_ofNat (by omega)]; omega
  have dot : b.size = 1 → b[0] ≠ 46 := by
    intro h1 h
    apply hd
    have : b.toList.length = 1 := by simpa using h1
    obtain ⟨x, hx⟩ := List.length_eq_one_iff.mp this
    have : b.toList[0]'(by simpa using hb) = x := by simp [hx]
    rw [hx]; simp at this; rw [← this, h]
  have outside : ¬ b.toList <+: p.toList → ¬ Inside p.toList b.toList := by
    rintro no (h | ⟨rest, h, _⟩)
    · exact no (h ▸ List.prefix_refl _)
    · apply no
      rw [h]; unfold folder; split
      · exact List.prefix_append _ _
      · rw [List.append_assoc]; exact List.prefix_append _ _
  have nodot : (if decide (Int64.ofInt b.size = 1) = true then
      (Except.ok (decide (b[0] = 46)) : Except RavenFault Bool) else Except.ok false) = Except.ok false := by
    by_cases h : b.size = 1
    · simp [dot h]
    · simp [one, h]
  simp only [is_within, lp, lb, b0, bind, Except.bind, pure, Except.pure, nodot]
  by_cases hshort : p.size < b.size
  · refine ⟨false, by simp [short.mpr hshort], ?_⟩
    have : ¬ b.toList <+: p.toList := fun h => by have := h.length_le; simp at this; omega
    simpa using outside this
  have hge : b.size ≤ p.size := by omega
  have hp0 : 0 < p.size := by omega
  have p0 : raven_aget p (((0 : UInt32).toNat : Nat) : Int) = .ok p[0] := by simp [raven_aget, hp0]
  have ppos : Int64.ofInt p.size > 0 := (lt_ofNat (a := 0) (by omega) (by omega)).mpr hp0
  have nshort : ¬ Int64.ofInt p.size < Int64.ofInt b.size := fun h => hshort (short.mp h)
  obtain ⟨c, loop⟩ := loop_spec p b hge (by omega) b.size 0 (by omega) (by omega)
  have loop' : is_within__loop0 p b (Int64.ofInt b.size) (Int64.ofInt b.size) 0 =
      .ok (if b.toList <+: p.toList then none else some false, c) := by simpa using loop
  simp only [nshort, ppos, pos, p0, loop', decide_true, decide_false, ite_true, Bool.false_eq_true, ite_false]
  by_cases pre : b.toList <+: p.toList
  case neg =>
    refine ⟨false, ?_, by simpa using outside pre⟩
    simp only [ite_eq_right pre]
    split <;> rfl
  obtain ⟨t, ht⟩ := pre
  have first : p[0] = b[0] := by
    have := congrArg (·[0]?) ht
    simp [List.getElem?_append, hb, hp0] at this
    exact this.symm
  have found : (if b.toList <+: p.toList then (none : Option Bool) else some false) = none :=
    ite_eq_left ⟨t, ht⟩
  simp only [found, first, ne_eq, not_true_eq_false, decide_false, Bool.false_eq_true, ite_false]
  have size : p.size = b.size + t.length := by
    have := congrArg List.length ht
    simp at this; omega
  have dropped : p.toList.drop b.size = t := by rw [← ht]; simp
  rcases t with _ | ⟨x, t⟩
  · have : p.size = b.size := by simpa using size
    refine ⟨true, by simp [same.mpr this], ?_⟩
    simp only [true_iff]
    exact Or.inl (by simpa using ht.symm)
  have longer : ¬ p.size = b.size := by simp at size; omega
  have differ : ¬ Int64.ofInt p.size = Int64.ofInt b.size := fun h => longer (same.mp h)
  have back : Int64.ofInt b.size - 1 = Int64.ofInt (b.size - 1 : Nat) := by
    rw [show ((b.size - 1 : Nat) : Int) = (b.size : Int) - 1 by omega, Int64.ofInt_sub]; rfl
  have last := aget (p := b) (k := b.size - 1) (x := b[b.size - 1]) (by simp) (by omega)
  have sep := aget (p := p) (k := b.size) (x := x) (by rw [← ht]; simp) (by omega)
  have getLast : b.toList.getLast? = some b[b.size - 1] := by
    rw [List.getLast?_eq_getElem?]; simp
  have notBase : ¬ p.toList = b.toList := fun h => longer (by simpa using congrArg List.length h)
  simp only [differ, back, last, sep, decide_false, Bool.false_eq_true, ite_false]
  by_cases slash : b[b.size - 1] = 47
  · have tc := tail_check p b.size (x :: t) dropped (by omega) hs
    simp only [lp, sep, ne_eq, bind, Except.bind, pure, Except.pure] at tc
    refine ⟨_, by simpa only [slash, not_true_eq_false, decide_false, Bool.false_eq_true, ite_false] using tc, ?_⟩
    have f : folder b.toList = b.toList := by simp [folder, getLast, slash]
    simp only [decide_eq_true_eq, Inside, notBase, false_or, f]
    constructor
    · exact fun h => ⟨x :: t, ht.symm, h⟩
    · rintro ⟨rest, h, no⟩
      rw [← ht] at h
      exact List.append_cancel_left h ▸ no
  · have f : folder b.toList = b.toList ++ [47] := by simp [folder, getLast, slash]
    by_cases hx : x = 47
    · subst x
      have next : Int64.ofInt b.size + 1 = Int64.ofInt (b.size + 1 : Nat) := add_ofNat b.size 1
      have tc := tail_check p (b.size + 1) t (by rw [← List.drop_drop, dropped]; rfl) (by omega) hs
      simp only [lp, ne_eq, bind, Except.bind, pure, Except.pure] at tc
      refine ⟨_, by simpa only [slash, next, not_true_eq_false, not_false_eq_true, decide_true, decide_false, Bool.false_eq_true, ite_true, ite_false] using tc, ?_⟩
      simp only [decide_eq_true_eq, Inside, notBase, false_or, f]
      constructor
      · exact fun h => ⟨t, by rw [← ht]; simp, h⟩
      · rintro ⟨rest, h, no⟩
        rw [← ht, List.append_assoc] at h
        have := List.append_cancel_left h
        simp at this
        exact this ▸ no
    · refine ⟨false, by simp [slash, hx], ?_⟩
      simp only [Bool.false_eq_true, false_iff, Inside, notBase, false_or, f]
      rintro ⟨rest, h, _⟩
      rw [← ht, List.append_assoc] at h
      have := List.append_cancel_left h
      simp at this
      exact hx this.1

-- The base "." accepts relative paths that do not start with two dots.
theorem is_within_dot (p : Array UInt8) (hs : p.size < 2 ^ 62) :
    ∃ r, is_within p #[46] = .ok r ∧
      (r = true ↔ p.toList.head? ≠ some 47 ∧ ¬ [46, 46] <+: p.toList) := by
  have lp := len_ofNat (show p.size < 2 ^ 63 by omega)
  have tc := tail_check p 0 p.toList (by simp) (by omega) hs
  have neg : ¬ Int64.ofInt p.size < 0 := fun h => by
    rw [Int64.lt_iff_toInt_lt, toInt_ofNat (by omega)] at h; simp at h; omega
  have loop : ∃ c, is_within__loop0 p #[46] 0 1 0 = .ok (none, c) := by
    refine ⟨1, ?_⟩
    have last : is_within__loop0 p #[46] 0 1 1 = .ok (none, 1) := by
      rw [is_within__loop0]; simp [pure, Except.pure]
    have body : is_within__loop0_body p #[46] 0 1 0 = .ok (0, none, 0) := by
      simp [is_within__loop0_body, raven_aget, bind, Except.bind, pure, Except.pure]
    rw [is_within__loop0]
    simp [body, last, is_within__loop0_measure, is_within__loop0_m, bind, Except.bind, pure, Except.pure]
  obtain ⟨c, loop⟩ := loop
  have one : raven_len_i64 (#[46] : Array UInt8).size = .ok 1 := by
    simpa using len_ofNat (show 1 < 2 ^ 63 by omega)
  have dot : raven_aget (#[46] : Array UInt8) (((0 : UInt32).toNat : Nat) : Int) = .ok 46 := by
    simp [raven_aget]
  have zero : Int64.ofInt p.size = 0 ↔ p.size = 0 := by
    rw [← Int64.toInt_inj, toInt_ofNat (by omega)]; simp
  simp only [lp, ne_eq, bind, Except.bind, pure, Except.pure] at tc
  simp only [is_within, lp, one, dot, bind, Except.bind, pure, Except.pure, decide_true, ite_true]
  simp only [neg, loop, decide_false, Bool.false_eq_true, ite_false]
  by_cases h0 : p.size = 0
  · have : p = #[] := Array.eq_empty_of_size_eq_zero h0
    subst this
    exact ⟨true, by simp, by simp⟩
  have pos : 0 < p.size := by omega
  have gt : Int64.ofInt p.size > 0 := (lt_ofNat (a := 0) (by omega) (by omega)).mpr pos
  have p0 : raven_aget p 0 = .ok p[0] := by simp [raven_aget, pos]
  have head : p.toList.head? = some p[0] := by rw [List.head?_eq_getElem?]; simp [pos]
  have nz : ¬ Int64.ofInt p.size = 0 := fun h => h0 (zero.mp h)
  by_cases slash : p[0] = 47
  · exact ⟨false, by simp [gt, p0, slash], by simp [head, slash]⟩
  · refine ⟨decide (¬ [46, 46] <+: p.toList), ?_, by simp [head, slash]⟩
    simpa [gt, p0, slash, nz] using tc

end AdminKernelProofs
