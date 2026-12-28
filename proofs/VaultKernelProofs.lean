import proofs.extracted.VaultKernel

namespace VaultKernelProofs
open VaultKernel

def Accepted (time memory : UInt32) (threads : UInt8) (key : UInt32) : Prop :=
  1 ≤ time.toNat ∧ time.toNat ≤ 10 ∧ memory.toNat ≤ 1048576 ∧
  1 ≤ threads.toNat ∧ threads.toNat ≤ 16 ∧ key.toNat = 32 ∧
  8 * threads.toNat ≤ memory.toNat

private theorem lane_word (threads : UInt8) :
    (8 * raven_ofint_u32 (threads.toNat : Int) : UInt32).toNat = 8 * threads.toNat := by
  have ht := threads.toNat_lt
  simp [raven_ofint_u32, UInt32.toNat_mul]
  omega

private theorem lane_product (threads : UInt8) :
    raven_mul_u32 8 (raven_ofint_u32 (threads.toNat : Int)) =
      some (8 * raven_ofint_u32 (threads.toNat : Int)) := by
  have ht := threads.toNat_lt
  simp [raven_mul_u32, raven_ofint_u32]
  omega

set_option linter.unusedSimpArgs false in
theorem accepted_iff (time memory : UInt32) (threads : UInt8) (key : UInt32) :
    kdf_verdict time memory threads key = some .Accepted ↔ Accepted time memory threads key := by
  simp [kdf_verdict, lane_product, Option.bind_eq_bind]
  split <;> simp_all [Accepted, ← UInt32.toNat_inj, ← UInt8.toNat_inj,
    UInt32.lt_iff_toNat_lt, UInt8.lt_iff_toNat_lt, lane_word] <;> try omega
  split <;> simp_all [← UInt32.toNat_inj, ← UInt8.toNat_inj,
    UInt32.lt_iff_toNat_lt, UInt8.lt_iff_toNat_lt, lane_word] <;> try omega
  split <;> simp_all [← UInt32.toNat_inj, ← UInt8.toNat_inj, lane_word] <;> try omega
  have ht := threads.toNat_lt
  simp [raven_ofint_u32]
  omega

theorem accepted_allocation (time memory : UInt32) (threads : UInt8) (key : UInt32)
    (h : kdf_verdict time memory threads key = some .Accepted) :
    memory.toNat * 1024 ≤ 2^30 ∧ 8 * threads.toNat ≤ memory.toNat := by
  have bounds := (accepted_iff time memory threads key).mp h
  unfold Accepted at bounds
  omega

private theorem time_floor_nat (n : UInt32) : (floor_time n).toNat = max 3 n.toNat := by
  simp [floor_time, Id.run, pure, UInt32.lt_iff_toNat_lt]
  split <;> (try simp_all) <;> omega

private theorem memory_floor_nat (n : UInt32) : (floor_memory n).toNat = max 65536 n.toNat := by
  simp [floor_memory, Id.run, pure, UInt32.lt_iff_toNat_lt]
  split <;> (try simp_all) <;> omega

private theorem threads_floor_nat (n : UInt8) : (floor_threads n).toNat = max 1 n.toNat := by
  simp [floor_threads, Id.run, pure, UInt8.lt_iff_toNat_lt]
  split <;> (try simp_all) <;> omega

theorem floor_preserves (time memory : UInt32) (threads : UInt8) (key : UInt32)
    (h : kdf_verdict time memory threads key = some .Accepted) :
    let t := floor_time time
    let m := floor_memory memory
    let p := floor_threads threads
    kdf_verdict t m p key = some .Accepted ∧
    3 ≤ t.toNat ∧ 65536 ≤ m.toNat ∧ 1 ≤ p.toNat ∧
    time.toNat ≤ t.toNat ∧ memory.toNat ≤ m.toNat ∧ threads.toNat ≤ p.toNat := by
  have bounds := (accepted_iff time memory threads key).mp h
  simp only [accepted_iff, Accepted, time_floor_nat, memory_floor_nat, threads_floor_nat]
  unfold Accepted at bounds
  omega

end VaultKernelProofs
