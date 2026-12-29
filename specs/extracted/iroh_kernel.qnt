// raven-ir extract-quint (raven-ir/1 quint)
// GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-quint`.
// source: src/iroh/kernel
// source-file: kernel.odin sha256=acacab7b0ed86d4c692ac85b2ca2772f5fb6bc4a3c6bbd929a9e2e9adb560f7b
// overflow-default: wrap
// body-sha256: 7b9def86dfbf8d869b7d0207d7fdc7a73e5379c48057679da25a84cf2bd23c60
module iroh_kernel {
  // ---- fixed-width integer primitives (Quint `int` is unbounded) ----
  pure def wrap_modulo(x: int, modulus: int): int = if (x % modulus < 0) x % modulus + modulus else x % modulus
  pure def wrap_u64(x: int): int = wrap_modulo(x, 18446744073709551616)
  
  // kernel.odin:3:1
  type Phase = Phase_Waiting | Phase_Spent | Phase_Over
  // kernel.odin:4:1
  type Look = Look_Refuse | Look_Ask
  // kernel.odin:5:1
  type Vault = Vault_Same | Vault_Revoked | Vault_Changed | Vault_Failed
  // kernel.odin:6:1
  type Decision = Decision_Refuse | Decision_Release | Decision_Stop
  // kernel.odin:7:1
  type Ending = Ending_Nothing_Sent | Ending_Delivered | Ending_Unclear
  
  // kernel.odin:9:1
  pure def look_at(phase: Phase, same_device: bool, same_send: bool): { ret: Look, fault: bool } = {
    val f0 = { done: false, fault: false, ret: Look_Refuse }
    val f1 = if ((((phase == Phase_Waiting) and same_device) and same_send)) {
      val f2 = { ...f0, ret: Look_Ask, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = { ...f1, ret: Look_Refuse, done: true }
      f4
    }
    { ret: f3.ret, fault: f3.fault }
  }
  
  // kernel.odin:14:1
  pure def judge(phase: Phase, look: Look, vault: Vault): { ret: Decision, fault: bool } = {
    val f0 = { done: false, fault: false, ret: Decision_Refuse }
    val f1 = if (((phase != Phase_Waiting) or (look != Look_Ask))) {
      val f2 = { ...f0, ret: Decision_Refuse, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = if ((vault != Vault_Same)) {
        val f5 = { ...f1, ret: Decision_Stop, done: true }
        f5
      } else {
        f1
      }
      f4
    }
    val f6 = if (f3.done) f3 else {
      val f7 = { ...f3, ret: Decision_Release, done: true }
      f7
    }
    { ret: f6.ret, fault: f6.fault }
  }
  
  // kernel.odin:20:1
  pure def phase_after(phase: Phase, d: Decision): { ret: Phase, fault: bool } = {
    val f0 = { done: false, fault: false, ret: Phase_Waiting }
    val f1 = if ((phase != Phase_Waiting)) {
      val f2 = { ...f0, ret: phase, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = if ((d == Decision_Release)) {
        val f5 = { ...f1, ret: Phase_Spent, done: true }
        f5
      } else {
        f1
      }
      f4
    }
    val f6 = if (f3.done) f3 else {
      val f7 = if ((d == Decision_Stop)) {
        val f8 = { ...f3, ret: Phase_Over, done: true }
        f8
      } else {
        f3
      }
      f7
    }
    val f9 = if (f6.done) f6 else {
      val f10 = { ...f6, ret: phase, done: true }
      f10
    }
    { ret: f9.ret, fault: f9.fault }
  }
  
  // kernel.odin:27:1
  pure def ending_of(phase: Phase, confirmed: bool): { ret: Ending, fault: bool } = {
    val f0 = { done: false, fault: false, ret: Ending_Nothing_Sent }
    val f1 = if ((phase != Phase_Spent)) {
      val f2 = { ...f0, ret: Ending_Nothing_Sent, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = if (confirmed) {
        val f5 = { ...f1, ret: Ending_Delivered, done: true }
        f5
      } else {
        f1
      }
      f4
    }
    val f6 = if (f3.done) f3 else {
      val f7 = { ...f3, ret: Ending_Unclear, done: true }
      f7
    }
    { ret: f6.ret, fault: f6.fault }
  }
  
  // kernel.odin:33:1
  pure def fits(at: int, need: int, u_size: int): { ret: bool, fault: bool } = {
    val f0 = { done: false, fault: false, ret: false }
    val t2 = (u_size - need)
    val f1 = { ...f0, ret: ((need <= u_size) and (at <= wrap_u64(t2))), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
}
