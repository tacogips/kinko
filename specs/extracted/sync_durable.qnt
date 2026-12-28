// raven-ir extract-quint (raven-ir/1 quint)
// GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-quint`.
// source: src/sync/run/durable
// source-file: durable.odin sha256=1a07d714c9e7ee3bcf8e68a7b3f2a5c9b71f50965b8d0f06599489404a6fbcb7
// overflow-default: wrap
// body-sha256: beba01f49ee0398bda501187d7fbab91c2b72877644946856faffc2e884de6d9
module durable {
  // ---- fixed-width integer primitives (Quint `int` is unbounded) ----
  pure def wrap_modulo(x: int, modulus: int): int = if (x % modulus < 0) x % modulus + modulus else x % modulus
  pure def wrap_u32(x: int): int = wrap_modulo(x, 4294967296)
  pure def wrap_u64(x: int): int = wrap_modulo(x, 18446744073709551616)
  pure def div_trunc(a: int, b: int): int = if (b == 0) 0 else a / b
  
  // durable.odin:7:1
  type Stored = Stored_None | Stored_Prepared | Stored_Executing | Stored_Complete
  // durable.odin:8:1
  type Resume = Resume_Auto | Resume_Require | Resume_Never
  // durable.odin:9:1
  type Start = Start_Fresh | Start_Same_Plan | Start_Continue | Start_No_Checkpoint | Start_Superseded | Start_Must_Reset | Start_Other_Plan
  // durable.odin:30:1
  type Change = Change_Create | Change_Update | Change_Delete
  // durable.odin:31:1
  type Look = Look_Absent | Look_Pinned | Look_Intended | Look_Other | Look_Unknown
  // durable.odin:32:1
  type Move = Move_Send | Move_Confirm | Move_Stop
  // durable.odin:47:1
  type Do = Do_Save_Vault | Do_Save_State | Do_Send | Do_Take | Do_Finish
  // durable.odin:75:1
  type Verdict = Verdict_Wait | Verdict_Give_Up | Verdict_Exhausted
  // durable.odin:49:1
  type Run = { left: bool, remote_next: bool, local_staged: bool, vault_saved: bool, opened: bool, unsaved: bool }
  // durable.odin:73:1
  type Policy = { retries: int, initial: int, max_delay: int, total: int }
  // durable.odin:74:1
  type Clock = { attempt: int, cap: int, waited: int, waited_all: int }
  // durable.odin:76:1
  type Retry = { verdict: Verdict, delay: int, clock: Clock }
  pure val MAX_RETRIES = 10
  pure val MAX_DELAY = 60000000000
  pure val GLOBAL_BUDGET = 300000000000
  
  // durable.odin:13:1
  pure def choose_start(stored: Stored, mode: Resume, same: bool, continues: bool): { ret: Start, fault: bool } = {
    val f0 = { done: false, fault: false, ret: Start_Fresh }
    val f1 = if ((stored == Stored_None)) {
      val f2 = if ((mode == Resume_Require)) {
        val f3 = { ...f0, ret: Start_No_Checkpoint, done: true }
        f3
      } else {
        f0
      }
      val f4 = if (f2.done) f2 else {
        val f5 = { ...f2, ret: Start_Fresh, done: true }
        f5
      }
      f4
    } else {
      f0
    }
    val f6 = if (f1.done) f1 else {
      val f7 = if (((stored == Stored_Complete) and not(same))) {
        val f8 = if ((mode == Resume_Require)) {
          val f9 = { ...f1, ret: Start_Superseded, done: true }
          f9
        } else {
          f1
        }
        val f10 = if (f8.done) f8 else {
          val f11 = { ...f8, ret: Start_Fresh, done: true }
          f11
        }
        f10
      } else {
        f1
      }
      f7
    }
    val f12 = if (f6.done) f6 else {
      val f13 = if ((mode == Resume_Never)) {
        val f14 = { ...f6, ret: Start_Must_Reset, done: true }
        f14
      } else {
        f6
      }
      f13
    }
    val f15 = if (f12.done) f12 else {
      val f16 = if (same) {
        val f17 = { ...f12, ret: Start_Same_Plan, done: true }
        f17
      } else {
        f12
      }
      f16
    }
    val f18 = if (f15.done) f15 else {
      val f19 = if (continues) {
        val f20 = { ...f15, ret: Start_Continue, done: true }
        f20
      } else {
        f15
      }
      f19
    }
    val f21 = if (f18.done) f18 else {
      val f22 = { ...f18, ret: Start_Other_Plan, done: true }
      f22
    }
    { ret: f21.ret, fault: f21.fault }
  }
  
  // durable.odin:35:1
  pure def next_move(change: Change, look: Look, sent: int): { ret: Move, fault: bool } = {
    val f0 = { done: false, fault: false, ret: Move_Send, l3_untouched: false, l4_applied: false }
    val f1 = { ...f0, l3_untouched: (look == Look_Pinned) }
    val f2 = { ...f1, l4_applied: (look == Look_Intended) }
    val f3 = if ((change == Change_Create)) {
      val f4 = { ...f2, l3_untouched: (look == Look_Absent) }
      f4
    } else {
      f2
    }
    val f5 = if ((change == Change_Delete)) {
      val f6 = { ...f3, l4_applied: (look == Look_Absent) }
      f6
    } else {
      f3
    }
    val f7 = if (((sent > 0) and f5.l4_applied)) {
      val f8 = { ...f5, ret: Move_Confirm, done: true }
      f8
    } else {
      f5
    }
    val f9 = if (f7.done) f7 else {
      val f10 = if (((sent < 2) and f7.l3_untouched)) {
        val f11 = { ...f7, ret: Move_Send, done: true }
        f11
      } else {
        f7
      }
      f10
    }
    val f12 = if (f9.done) f9 else {
      val f13 = { ...f9, ret: Move_Stop, done: true }
      f13
    }
    { ret: f12.ret, fault: f12.fault }
  }
  
  // durable.odin:58:1
  pure def next_do(r: Run): { ret: Do, fault: bool } = {
    val f0 = { done: false, fault: false, ret: Do_Save_Vault }
    val f1 = if (r.unsaved) {
      val f2 = { ...f0, ret: Do_Save_State, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = if ((r.left and not(r.remote_next))) {
        val f5 = { ...f1, ret: Do_Take, done: true }
        f5
      } else {
        f1
      }
      f4
    }
    val f6 = if (f3.done) f3 else {
      val f7 = if ((r.local_staged and not(r.vault_saved))) {
        val f8 = { ...f3, ret: Do_Save_Vault, done: true }
        f8
      } else {
        f3
      }
      f7
    }
    val f9 = if (f6.done) f6 else {
      val f10 = if (not(r.left)) {
        val f11 = { ...f6, ret: Do_Finish, done: true }
        f11
      } else {
        f6
      }
      f10
    }
    val f12 = if (f9.done) f9 else {
      val f13 = if (not(r.opened)) {
        val f14 = { ...f9, ret: Do_Save_State, done: true }
        f14
      } else {
        f9
      }
      f13
    }
    val f15 = if (f12.done) f12 else {
      val f16 = { ...f12, ret: Do_Send, done: true }
      f16
    }
    { ret: f15.ret, fault: f15.fault }
  }
  
  // durable.odin:78:1
  pure def valid_policy(p: Policy): { ret: bool, fault: bool } = {
    val f0 = { done: false, fault: false, ret: false }
    val f1 = { ...f0, ret: ((((((p.retries <= MAX_RETRIES) and (p.initial > 0)) and (p.initial <= p.max_delay)) and (p.max_delay <= MAX_DELAY)) and (p.total > 0)) and (p.total <= GLOBAL_BUDGET)), done: true }
    { ret: f1.ret, fault: f1.fault }
  }
  
  // durable.odin:84:1
  pure def next_retry(p: Policy, c: Clock, transient: bool, jitter: int, retry_after: int): { ret: Retry, fault: bool } = {
    val f0 = { done: false, fault: false, ret: { verdict: Verdict_Wait, delay: 0, clock: { attempt: 0, cap: 0, waited: 0, waited_all: 0 } }, l5_r: { verdict: Verdict_Wait, delay: 0, clock: { attempt: 0, cap: 0, waited: 0, waited_all: 0 } }, l6_delay: 0 }
    val f1 = { ...f0, l5_r: { verdict: Verdict_Give_Up, delay: 0, clock: c } }
    val f2 = if ((not(transient) or (c.attempt >= p.retries))) {
      val f3 = { ...f1, ret: f1.l5_r, done: true }
      f3
    } else {
      f1
    }
    val f4 = if (f2.done) f2 else {
      val f5 = { ...f2, l6_delay: jitter }
      f5
    }
    val f6 = if (f4.done) f4 else {
      val f7 = if ((retry_after > f4.l6_delay)) {
        val f8 = { ...f4, l6_delay: retry_after }
        f8
      } else {
        f4
      }
      f7
    }
    val f9 = if (f6.done) f6 else {
      val f10 = if ((f6.l6_delay > p.max_delay)) {
        val f11 = { ...f6, l6_delay: p.max_delay }
        f11
      } else {
        f6
      }
      f10
    }
    val f12 = if (f9.done) f9 else {
      val t13 = (p.total - c.waited)
      val t14 = (GLOBAL_BUDGET - c.waited_all)
      val f15 = if (((((c.waited > p.total) or (f9.l6_delay > wrap_u64(t13))) or (c.waited_all > GLOBAL_BUDGET)) or (f9.l6_delay > wrap_u64(t14)))) {
        val f16 = { ...f9, l5_r: { ...f9.l5_r, verdict: Verdict_Exhausted } }
        val f17 = { ...f16, ret: f16.l5_r, done: true }
        f17
      } else {
        f9
      }
      f15
    }
    val f18 = if (f12.done) f12 else {
      val f19 = { ...f12, l5_r: { ...f12.l5_r, verdict: Verdict_Wait } }
      f19
    }
    val f20 = if (f18.done) f18 else {
      val f21 = { ...f18, l5_r: { ...f18.l5_r, delay: f18.l6_delay } }
      f21
    }
    val f22 = if (f20.done) f20 else {
      val t23 = (c.attempt + 1)
      val f24 = { ...f20, l5_r: { ...f20.l5_r, clock: { ...f20.l5_r.clock, attempt: wrap_u32(t23) } } }
      f24
    }
    val f25 = if (f22.done) f22 else {
      val t26 = (c.waited + f22.l6_delay)
      val f27 = { ...f22, l5_r: { ...f22.l5_r, clock: { ...f22.l5_r.clock, waited: wrap_u64(t26) } } }
      f27
    }
    val f28 = if (f25.done) f25 else {
      val t29 = (c.waited_all + f25.l6_delay)
      val f30 = { ...f25, l5_r: { ...f25.l5_r, clock: { ...f25.l5_r.clock, waited_all: wrap_u64(t29) } } }
      f30
    }
    val f31 = if (f28.done) f28 else {
      val f32 = { ...f28, l5_r: { ...f28.l5_r, clock: { ...f28.l5_r.clock, cap: p.max_delay } } }
      f32
    }
    val f33 = if (f31.done) f31 else {
      val f34 = if ((c.cap <= div_trunc(p.max_delay, 2))) {
        val t35 = (c.cap * 2)
        val f36 = { ...f31, l5_r: { ...f31.l5_r, clock: { ...f31.l5_r.clock, cap: wrap_u64(t35) } } }
        f36
      } else {
        f31
      }
      f34
    }
    val f37 = if (f33.done) f33 else {
      val f38 = { ...f33, ret: f33.l5_r, done: true }
      f38
    }
    { ret: f37.ret, fault: f37.fault }
  }
  
}
