import proofs.extracted.IrohKernel

open IrohKernel

theorem release_is_authorized (phase : Phase) (device send : Bool) (vault : Vault) :
    judge phase (look_at phase device send) vault = .Release ↔
      phase = .Waiting ∧ device = true ∧ send = true ∧ vault = .Same := by
  cases phase <;> cases device <;> cases send <;> cases vault <;> decide

theorem release_is_final (phase : Phase) (look : Look) (vault : Vault)
    (release : judge phase look vault = .Release)
    (next : Decision) (nextLook : Look) (nextVault : Vault) :
    judge (phase_after (phase_after phase .Release) next) nextLook nextVault ≠ .Release := by
  revert release
  cases phase <;> cases look <;> cases vault <;> cases next <;>
    cases nextLook <;> cases nextVault <;> decide

theorem stranger_is_refused (phase : Phase) (send : Bool) (vault : Vault) :
    judge phase (look_at phase false send) vault = .Refuse := by
  cases phase <;> cases send <;> cases vault <;> decide

theorem refusal_changes_nothing (phase : Phase) :
    phase_after phase .Refuse = phase := by
  cases phase <;> decide

theorem ending_is_honest (phase : Phase) (confirmed : Bool) :
    ending_of phase confirmed = .Nothing_Sent ↔ phase ≠ .Spent := by
  cases phase <;> cases confirmed <;> decide

theorem fits_is_safe (at_ need size : UInt64) (h : fits at_ need size = true) :
    at_.toNat + need.toNat ≤ size.toNat := by
  have hh : (need ≤ size) ∧ (at_ ≤ size - need) := by
    simpa [fits, Id.run, pure] using h
  have hn := UInt64.le_iff_toNat_le.mp hh.1
  have ha := UInt64.le_iff_toNat_le.mp hh.2
  rw [UInt64.toNat_sub_of_le size need hh.1] at ha
  omega
