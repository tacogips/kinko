// raven-ir extract-quint (raven-ir/1 quint)
// GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-quint`.
// source: src/sync/run/one_shot
// source-file: one_shot.odin sha256=6fc7a95331b65f742d116d43ebcb372c2e2756cbd0dab05ecb736ba8e0424a94
// overflow-default: wrap
// body-sha256: 68bbf273cbb924668c5449d05bb4c87685c7a5fcec4f1cebeff040df4d5cbb3a
module one_shot {
  // ---- fixed-width integer primitives (Quint `int` is unbounded) ----
  
  // one_shot.odin:7:1
  type Sent = Sent_Not_Started | Sent_Unclear | Sent_Delivered
  // one_shot.odin:8:1
  type Answer = Answer_Release | Answer_Spent | Answer_No_Lock | Answer_Other_Access | Answer_Revoked | Answer_Changed
  // one_shot.odin:32:1
  type Turn = Turn_Refuse | Turn_Conflict | Turn_Preview | Turn_Apply
  // one_shot.odin:11:1
  type Fresh = { locked: bool, same_access: bool, allowed: bool, same_plan: bool }
  // one_shot.odin:33:1
  type Got = { complete: bool, locked: bool, same_access: bool, deletes: bool, writes_back: bool, conflicts: bool, dry_run: bool }
  
  // one_shot.odin:14:1
  pure def answer(spent: bool, f: Fresh): { ret: Answer, fault: bool } = {
    val f0 = { done: false, fault: false, ret: Answer_Release }
    val f1 = if (spent) {
      val f2 = { ...f0, ret: Answer_Spent, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = if (not(f.locked)) {
        val f5 = { ...f1, ret: Answer_No_Lock, done: true }
        f5
      } else {
        f1
      }
      f4
    }
    val f6 = if (f3.done) f3 else {
      val f7 = if (not(f.same_access)) {
        val f8 = { ...f3, ret: Answer_Other_Access, done: true }
        f8
      } else {
        f3
      }
      f7
    }
    val f9 = if (f6.done) f6 else {
      val f10 = if (not(f.allowed)) {
        val f11 = { ...f6, ret: Answer_Revoked, done: true }
        f11
      } else {
        f6
      }
      f10
    }
    val f12 = if (f9.done) f9 else {
      val f13 = if (not(f.same_plan)) {
        val f14 = { ...f9, ret: Answer_Changed, done: true }
        f14
      } else {
        f9
      }
      f13
    }
    val f15 = if (f12.done) f12 else {
      val f16 = { ...f12, ret: Answer_Release, done: true }
      f16
    }
    { ret: f15.ret, fault: f15.fault }
  }
  
  // one_shot.odin:24:1
  pure def settle(spent: bool, reported: Sent): { ret: Sent, fault: bool } = {
    val f0 = { done: false, fault: false, ret: Sent_Not_Started }
    val f1 = if (not(spent)) {
      val f2 = { ...f0, ret: Sent_Not_Started, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = if ((reported == Sent_Delivered)) {
        val f5 = { ...f1, ret: Sent_Delivered, done: true }
        f5
      } else {
        f1
      }
      f4
    }
    val f6 = if (f3.done) f3 else {
      val f7 = { ...f3, ret: Sent_Unclear, done: true }
      f7
    }
    { ret: f6.ret, fault: f6.fault }
  }
  
  // one_shot.odin:35:1
  pure def next_turn(g: Got): { ret: Turn, fault: bool } = {
    val f0 = { done: false, fault: false, ret: Turn_Refuse }
    val f1 = if (((not(g.complete) or not(g.locked)) or not(g.same_access))) {
      val f2 = { ...f0, ret: Turn_Refuse, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = if ((g.deletes or g.writes_back)) {
        val f5 = { ...f1, ret: Turn_Refuse, done: true }
        f5
      } else {
        f1
      }
      f4
    }
    val f6 = if (f3.done) f3 else {
      val f7 = if (g.conflicts) {
        val f8 = { ...f3, ret: Turn_Conflict, done: true }
        f8
      } else {
        f3
      }
      f7
    }
    val f9 = if (f6.done) f6 else {
      val f10 = if (g.dry_run) {
        val f11 = { ...f6, ret: Turn_Preview, done: true }
        f11
      } else {
        f6
      }
      f10
    }
    val f12 = if (f9.done) f9 else {
      val f13 = { ...f9, ret: Turn_Apply, done: true }
      f13
    }
    { ret: f12.ret, fault: f12.fault }
  }
  
}
