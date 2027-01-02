import proofs.extracted.ShellKernel

-- Independent readers for the quoted words of each shell. An exported value must
-- come back unchanged and the word must end exactly at the closing quote.
namespace ShellKernelProofs
open ShellKernel

-- What render_assignment writes for one byte.
def bytes (shell : Shell) (c : UInt8) : List UInt8 :=
  (List.range (width shell c).toNat).map fun i => byte_at shell c (UInt8.ofNat i)

def table (shell : Shell) (c : UInt8) : List UInt8 :=
  match shell with
  | .Posix => if c = 39 then [39, 34, 39, 34, 39] else [c]
  | .Fish => if c = 92 ∨ c = 39 then [92, c] else [c]
  | .Nu =>
    if c = 92 ∨ c = 34 then [92, c] else if c = 10 then [92, 110]
    else if c = 13 then [92, 114] else if c = 9 then [92, 116] else [c]

private theorem every {p : UInt8 → Prop} (h : ∀ n : Fin 256, p (UInt8.ofNat n.val)) (c : UInt8) : p c := by
  have := h ⟨c.toNat, c.toNat_lt⟩
  simpa using this

theorem bytes_table (shell : Shell) (c : UInt8) : bytes shell c = table shell c := by
  cases shell <;> revert c <;> exact every (by decide +kernel)

def encode (shell : Shell) (value : List UInt8) : List UInt8 := value.flatMap (bytes shell)

-- POSIX 2.2: nothing is special in '...'. In "..." the bytes $ ` \ are. A word ends at a newline.
inductive Mode where | bare | single | double

def posix : Mode → List UInt8 → Option (List UInt8 × List UInt8)
  | _, [] => none
  | .bare, c :: rest =>
    if c = 39 then posix .single rest else if c = 34 then posix .double rest
    else if c = 10 then some ([], rest) else none
  | .single, c :: rest =>
    if c = 39 then posix .bare rest else (posix .single rest).map fun (v, r) => (c :: v, r)
  | .double, c :: rest =>
    if c = 34 then posix .bare rest
    else if c = 36 ∨ c = 96 ∨ c = 92 then none
    else (posix .double rest).map fun (v, r) => (c :: v, r)

-- fish: in '...' a backslash only escapes ' and \.
def fish : List UInt8 → Option (List UInt8 × List UInt8)
  | [] => none
  | [c] => if c = 39 then some ([], []) else none
  | c :: d :: rest =>
    if c = 39 then some ([], d :: rest)
    else if c = 92 ∧ (d = 39 ∨ d = 92) then (fish rest).map fun (v, r) => (d :: v, r)
    else (fish (d :: rest)).map fun (v, r) => (c :: v, r)

-- Nu: in "..." every backslash starts an escape. Unknown escapes are refused here.
def nuEscape (d : UInt8) : Option UInt8 :=
  if d = 92 ∨ d = 34 then some d else if d = 110 then some 10
  else if d = 114 then some 13 else if d = 116 then some 9 else none

def nu : List UInt8 → Option (List UInt8 × List UInt8)
  | [] => none
  | [c] => if c = 34 then some ([], []) else none
  | c :: d :: rest =>
    if c = 34 then some ([], d :: rest)
    else if c = 92 then do
      let e ← nuEscape d
      (nu rest).map fun (v, r) => (e :: v, r)
    else (nu (d :: rest)).map fun (v, r) => (c :: v, r)

theorem posix_value (value rest : List UInt8) :
    posix .bare (39 :: encode .Posix value ++ 39 :: 10 :: rest) = some (value, rest) := by
  have inner : posix .single (encode .Posix value ++ 39 :: 10 :: rest) = some (value, rest) := by
    induction value with
    | nil => simp [encode, posix]
    | cons c tail ih =>
      have ih' : posix .single (List.flatMap (bytes .Posix) tail ++ 39 :: 10 :: rest) = some (tail, rest) := ih
      by_cases h : c = 39 <;> simp [encode, bytes_table, table, posix, h, ih']
  simpa [posix] using inner

theorem fish_plain (c : UInt8) (rest : List UInt8) (hq : c ≠ 39) (hb : c ≠ 92) (hr : rest ≠ []) :
    fish (c :: rest) = (fish rest).map fun (v, r) => (c :: v, r) := by
  cases rest with
  | nil => exact absurd rfl hr
  | cons d tail => simp [fish, hq, hb]

theorem fish_value (value rest : List UInt8) :
    fish (encode .Fish value ++ 39 :: rest) = some (value, rest) := by
  induction value with
  | nil => cases rest <;> simp [encode, fish]
  | cons c tail ih =>
    have ih' : fish (List.flatMap (bytes .Fish) tail ++ 39 :: rest) = some (tail, rest) := ih
    by_cases h : c = 92 ∨ c = 39
    · rcases h with h | h <;> subst c <;> simp [encode, bytes_table, table, fish, ih']
    · have hn := not_or.mp h
      have : encode .Fish (c :: tail) ++ 39 :: rest =
          c :: (List.flatMap (bytes .Fish) tail ++ 39 :: rest) := by simp [encode, bytes_table, table, h]
      rw [this, fish_plain c _ hn.2 hn.1 (by simp), ih']
      rfl

theorem nu_plain (c : UInt8) (rest : List UInt8) (hq : c ≠ 34) (hb : c ≠ 92) (hr : rest ≠ []) :
    nu (c :: rest) = (nu rest).map fun (v, r) => (c :: v, r) := by
  cases rest with
  | nil => exact absurd rfl hr
  | cons d tail => simp [nu, hq, hb]

theorem nu_value (value rest : List UInt8) :
    nu (encode .Nu value ++ 34 :: rest) = some (value, rest) := by
  induction value with
  | nil => cases rest <;> simp [encode, nu]
  | cons c tail ih =>
    have ih' : nu (List.flatMap (bytes .Nu) tail ++ 34 :: rest) = some (tail, rest) := ih
    by_cases h : c = 92 ∨ c = 34 ∨ c = 10 ∨ c = 13 ∨ c = 9
    · rcases h with h | h | h | h | h <;> subst c <;> simp [encode, bytes_table, table, nu, nuEscape, ih']
    · simp only [not_or] at h
      have : encode .Nu (c :: tail) ++ 34 :: rest =
          c :: (List.flatMap (bytes .Nu) tail ++ 34 :: rest) := by simp [encode, bytes_table, table, h]
      rw [this, nu_plain c _ h.2.1 h.1 (by simp), ih']
      rfl

-- A Nu assignment stays on one line.
theorem nu_single_line (value : List UInt8) : ∀ b ∈ encode .Nu value, b ≠ 10 ∧ b ≠ 13 := by
  have one : ∀ c : UInt8, ∀ b ∈ bytes .Nu c, b ≠ 10 ∧ b ≠ 13 := every (by decide +kernel)
  intro b hb
  obtain ⟨c, _, h⟩ := List.mem_flatMap.mp hb
  exact one c b h

end ShellKernelProofs
