// raven-ir extract-quint (raven-ir/1 quint)
// GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-quint`.
// source: src/sync/kernel
// source-file: kernel.odin sha256=644b16b36d16c9873657206d20dd759a6c1e5861e7574ac70cfc0498a62b7114
// overflow-default: wrap
// body-sha256: e3400bff993ddf60ede73b8f65a650df9424b76f57e77ac284c05ee13426edc0
module sync_kernel {
  // ---- fixed-width integer primitives (Quint `int` is unbounded) ----
  
  // kernel.odin:5:1
  type Shared = Shared_Include | Shared_Exclude | Shared_Only
  // kernel.odin:6:1
  type Side = Side_Local | Side_Remote
  // kernel.odin:7:1
  type Kind = Kind_Create | Kind_Update | Kind_Delete | Kind_Adopt | Kind_Unchanged | Kind_Conflict | Kind_Ignore
  // kernel.odin:8:1
  type Reason = Reason_None | Reason_Remote_Deleted | Reason_No_Baseline | Reason_Remote_Changed | Reason_Remote_Changed_After_Local_Delete | Reason_Local_Deleted | Reason_Local_Changed | Reason_Local_Changed_After_Remote_Delete
  // kernel.odin:12:1
  type Resolution = Resolution_None | Resolution_Local | Resolution_Remote | Resolution_Delete_Local | Resolution_Delete_Remote | Resolution_Skip
  // kernel.odin:13:1
  type Refusal = Refusal_None | Refusal_Local_Absent | Refusal_Remote_Absent | Refusal_No_Proof | Refusal_No_Proof_Local_Wins | Refusal_No_Side
  // kernel.odin:14:1
  type Delete_Mode = Delete_Mode_Auto | Delete_Mode_Keep | Delete_Mode_Confirm
  // kernel.odin:15:1
  type Effect = Effect_None | Effect_Write_Local | Effect_Write_Remote | Effect_Delete_Local | Effect_Delete_Remote
  // kernel.odin:16:1
  type Baseline = Baseline_Keep | Baseline_Record | Baseline_Drop | Baseline_Drop_Owned
  // kernel.odin:19:1
  type Match = { shared: bool, reserved: bool, profiles: bool, profile_in: bool, paths: bool, path_in: bool, u_keys: bool, key_in: bool, profile_out: bool, path_out: bool, key_out: bool }
  // kernel.odin:39:1
  type Seen = { has_local: bool, has_remote: bool, has_base: bool, same_value: bool, local_as_base: bool, same_revision: bool }
  // kernel.odin:46:1
  type Verdict = { kind: Kind, reason: Reason }
  // kernel.odin:99:1
  type Resolved = { kind: Kind, resolution: Resolution, refusal: Refusal }
  // kernel.odin:149:1
  type Deletion = { kind: Kind, refused: bool }
  
  // kernel.odin:25:1
  pure def selected(mode: Shared, m: Match): { ret: bool, fault: bool } = {
    val f0 = { done: false, fault: false, ret: false }
    val f1 = if (((m.reserved or m.key_out) or (m.u_keys and not(m.key_in)))) {
      val f2 = { ...f0, ret: false, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = if (m.shared) {
        val f5 = { ...f1, ret: (mode != Shared_Exclude), done: true }
        f5
      } else {
        f1
      }
      f4
    }
    val f6 = if (f3.done) f3 else {
      val f7 = if ((((mode == Shared_Only) or m.profile_out) or m.path_out)) {
        val f8 = { ...f3, ret: false, done: true }
        f8
      } else {
        f3
      }
      f7
    }
    val f9 = if (f6.done) f6 else {
      val f10 = { ...f6, ret: ((not(m.profiles) or m.profile_in) and (not(m.paths) or m.path_in)), done: true }
      f10
    }
    { ret: f9.ret, fault: f9.fault }
  }
  
  // kernel.odin:77:1
  pure def classify_pull(s: Seen): { ret: Verdict, fault: bool } = {
    val f0 = { done: false, fault: false, ret: { kind: Kind_Create, reason: Reason_None }, l1_v: { kind: Kind_Create, reason: Reason_None } }
    val f1 = { ...f0, l1_v: { kind: Kind_Ignore, reason: Reason_None } }
    val f2 = if ((s.has_remote and not(s.has_local))) {
      val f3 = if (s.has_base) {
        val f4 = { ...f1, l1_v: { kind: Kind_Conflict, reason: Reason_Local_Deleted } }
        f4
      } else {
        val f5 = { ...f1, l1_v: { ...f1.l1_v, kind: Kind_Create } }
        f5
      }
      f3
    } else {
      val f6 = if ((s.has_remote and s.same_value)) {
        val f7 = if ((s.has_base and s.local_as_base)) {
          val f8 = { ...f1, l1_v: { ...f1.l1_v, kind: Kind_Unchanged } }
          f8
        } else {
          val f9 = { ...f1, l1_v: { ...f1.l1_v, kind: Kind_Adopt } }
          f9
        }
        f7
      } else {
        val f10 = if (s.has_remote) {
          val f11 = if (not(s.has_base)) {
            val f12 = { ...f1, l1_v: { kind: Kind_Conflict, reason: Reason_No_Baseline } }
            f12
          } else {
            val f13 = if (s.local_as_base) {
              val f14 = { ...f1, l1_v: { ...f1.l1_v, kind: Kind_Update } }
              f14
            } else {
              val f15 = { ...f1, l1_v: { kind: Kind_Conflict, reason: Reason_Local_Changed } }
              f15
            }
            f13
          }
          f11
        } else {
          val f16 = if ((s.has_local and s.has_base)) {
            val f17 = if (s.local_as_base) {
              val f18 = { ...f1, l1_v: { ...f1.l1_v, kind: Kind_Delete } }
              f18
            } else {
              val f19 = { ...f1, l1_v: { kind: Kind_Conflict, reason: Reason_Local_Changed_After_Remote_Delete } }
              f19
            }
            f17
          } else {
            val f20 = if (s.has_base) {
              val f21 = { ...f1, l1_v: { ...f1.l1_v, kind: Kind_Unchanged } }
              f21
            } else {
              f1
            }
            f20
          }
          f16
        }
        f10
      }
      f6
    }
    val f22 = { ...f2, ret: f2.l1_v, done: true }
    { ret: f22.ret, fault: f22.fault }
  }
  
  // kernel.odin:55:1
  pure def classify_push(s: Seen): { ret: Verdict, fault: bool } = {
    val f0 = { done: false, fault: false, ret: { kind: Kind_Create, reason: Reason_None }, l1_v: { kind: Kind_Create, reason: Reason_None } }
    val f1 = { ...f0, l1_v: { kind: Kind_Ignore, reason: Reason_None } }
    val f2 = if ((s.has_local and not(s.has_remote))) {
      val f3 = if (s.has_base) {
        val f4 = { ...f1, l1_v: { kind: Kind_Conflict, reason: Reason_Remote_Deleted } }
        f4
      } else {
        val f5 = { ...f1, l1_v: { ...f1.l1_v, kind: Kind_Create } }
        f5
      }
      f3
    } else {
      val f6 = if ((s.has_local and s.same_value)) {
        val f7 = if (((s.has_base and s.local_as_base) and s.same_revision)) {
          val f8 = { ...f1, l1_v: { ...f1.l1_v, kind: Kind_Unchanged } }
          f8
        } else {
          val f9 = { ...f1, l1_v: { ...f1.l1_v, kind: Kind_Adopt } }
          f9
        }
        f7
      } else {
        val f10 = if (s.has_local) {
          val f11 = if (not(s.has_base)) {
            val f12 = { ...f1, l1_v: { kind: Kind_Conflict, reason: Reason_No_Baseline } }
            f12
          } else {
            val f13 = if (s.same_revision) {
              val f14 = { ...f1, l1_v: { ...f1.l1_v, kind: Kind_Update } }
              f14
            } else {
              val f15 = { ...f1, l1_v: { kind: Kind_Conflict, reason: Reason_Remote_Changed } }
              f15
            }
            f13
          }
          f11
        } else {
          val f16 = if ((s.has_remote and s.has_base)) {
            val f17 = if (s.same_revision) {
              val f18 = { ...f1, l1_v: { ...f1.l1_v, kind: Kind_Delete } }
              f18
            } else {
              val f19 = { ...f1, l1_v: { kind: Kind_Conflict, reason: Reason_Remote_Changed_After_Local_Delete } }
              f19
            }
            f17
          } else {
            val f20 = if (s.has_base) {
              val f21 = { ...f1, l1_v: { ...f1.l1_v, kind: Kind_Unchanged } }
              f21
            } else {
              f1
            }
            f20
          }
          f16
        }
        f10
      }
      f6
    }
    val f22 = { ...f2, ret: f2.l1_v, done: true }
    { ret: f22.ret, fault: f22.fault }
  }
  
  // kernel.odin:48:1
  pure def classify(target: Side, s: Seen): { ret: Verdict, fault: bool } = {
    val f0 = { done: false, fault: false, ret: { kind: Kind_Create, reason: Reason_None } }
    val f1 = if ((target == Side_Local)) {
      val t3 = classify_pull(s)
      val f2 = if (t3.fault) { ...f0, done: true, fault: true } else { ...f0, ret: t3.ret, done: true }
      f2
    } else {
      f0
    }
    val f4 = if (f1.done) f1 else {
      val t6 = classify_push(s)
      val f5 = if (t6.fault) { ...f1, done: true, fault: true } else { ...f1, ret: t6.ret, done: true }
      f5
    }
    { ret: f4.ret, fault: f4.fault }
  }
  
  // kernel.odin:102:1
  pure def resolve(want: Resolution, has_local: bool, has_remote: bool, proof: bool): { ret: Resolved, fault: bool } = {
    val f0 = { done: false, fault: false, ret: { kind: Kind_Create, resolution: Resolution_None, refusal: Refusal_None }, l4_r: { kind: Kind_Create, resolution: Resolution_None, refusal: Refusal_None } }
    val f1 = { ...f0, l4_r: { kind: Kind_Conflict, resolution: want, refusal: Refusal_None } }
    val f2 = if ((want == Resolution_Skip)) {
      val f3 = { ...f1, l4_r: { ...f1.l4_r, kind: Kind_Ignore } }
      f3
    } else {
      val f4 = if ((want == Resolution_Delete_Local)) {
        val f5 = if (has_local) {
          val f6 = { ...f1, l4_r: { ...f1.l4_r, kind: Kind_Delete } }
          f6
        } else {
          val f7 = { ...f1, l4_r: { ...f1.l4_r, refusal: Refusal_Local_Absent } }
          f7
        }
        f5
      } else {
        val f8 = if ((want == Resolution_Delete_Remote)) {
          val f9 = if (not(has_remote)) {
            val f10 = { ...f1, l4_r: { ...f1.l4_r, refusal: Refusal_Remote_Absent } }
            f10
          } else {
            val f11 = if (not(proof)) {
              val f12 = { ...f1, l4_r: { ...f1.l4_r, refusal: Refusal_No_Proof } }
              f12
            } else {
              val f13 = { ...f1, l4_r: { ...f1.l4_r, kind: Kind_Delete } }
              f13
            }
            f11
          }
          f9
        } else {
          val f14 = if ((want == Resolution_Local)) {
            val f15 = if ((has_local and has_remote)) {
              val f16 = { ...f1, l4_r: { ...f1.l4_r, kind: Kind_Update } }
              f16
            } else {
              val f17 = if (has_local) {
                val f18 = { ...f1, l4_r: { ...f1.l4_r, kind: Kind_Create } }
                f18
              } else {
                val f19 = if (proof) {
                  val f20 = { ...f1, l4_r: { ...f1.l4_r, kind: Kind_Delete } }
                  val f21 = { ...f20, l4_r: { ...f20.l4_r, resolution: Resolution_Delete_Remote } }
                  f21
                } else {
                  val f22 = { ...f1, l4_r: { ...f1.l4_r, refusal: Refusal_No_Proof_Local_Wins } }
                  f22
                }
                f19
              }
              f17
            }
            f15
          } else {
            val f23 = if ((want == Resolution_Remote)) {
              val f24 = if ((has_local and has_remote)) {
                val f25 = { ...f1, l4_r: { ...f1.l4_r, kind: Kind_Update } }
                f25
              } else {
                val f26 = if (has_remote) {
                  val f27 = { ...f1, l4_r: { ...f1.l4_r, kind: Kind_Create } }
                  f27
                } else {
                  val f28 = if (has_local) {
                    val f29 = { ...f1, l4_r: { ...f1.l4_r, kind: Kind_Delete } }
                    val f30 = { ...f29, l4_r: { ...f29.l4_r, resolution: Resolution_Delete_Local } }
                    f30
                  } else {
                    val f31 = { ...f1, l4_r: { ...f1.l4_r, refusal: Refusal_No_Side } }
                    f31
                  }
                  f28
                }
                f26
              }
              f24
            } else {
              f1
            }
            f23
          }
          f14
        }
        f8
      }
      f4
    }
    val f32 = { ...f2, ret: f2.l4_r, done: true }
    { ret: f32.ret, fault: f32.fault }
  }
  
  // kernel.odin:137:1
  pure def effect(target: Side, kind: Kind, by: Resolution): { ret: Effect, fault: bool } = {
    val f0 = { done: false, fault: false, ret: Effect_None }
    val f1 = if ((kind == Kind_Delete)) {
      val f2 = if (((by == Resolution_Delete_Local) or ((by != Resolution_Delete_Remote) and (target == Side_Local)))) {
        val f3 = { ...f0, ret: Effect_Delete_Local, done: true }
        f3
      } else {
        f0
      }
      val f4 = if (f2.done) f2 else {
        val f5 = { ...f2, ret: Effect_Delete_Remote, done: true }
        f5
      }
      f4
    } else {
      f0
    }
    val f6 = if (f1.done) f1 else {
      val f7 = if (((kind == Kind_Create) or (kind == Kind_Update))) {
        val f8 = if (((by == Resolution_Remote) or ((by != Resolution_Local) and (target == Side_Local)))) {
          val f9 = { ...f1, ret: Effect_Write_Local, done: true }
          f9
        } else {
          f1
        }
        val f10 = if (f8.done) f8 else {
          val f11 = { ...f8, ret: Effect_Write_Remote, done: true }
          f11
        }
        f10
      } else {
        f1
      }
      f7
    }
    val f12 = if (f6.done) f6 else {
      val f13 = { ...f6, ret: Effect_None, done: true }
      f13
    }
    { ret: f12.ret, fault: f12.fault }
  }
  
  // kernel.odin:152:1
  pure def limit_deletion(mode: Delete_Mode, kind: Kind, e: Effect, proof: bool): { ret: Deletion, fault: bool } = {
    val f0 = { done: false, fault: false, ret: { kind: Kind_Create, refused: false }, l4_d: { kind: Kind_Create, refused: false } }
    val f1 = { ...f0, l4_d: { kind: kind, refused: false } }
    val f2 = if ((kind != Kind_Delete)) {
      val f3 = { ...f1, ret: f1.l4_d, done: true }
      f3
    } else {
      f1
    }
    val f4 = if (f2.done) f2 else {
      val f5 = if ((mode == Delete_Mode_Keep)) {
        val f6 = { ...f2, l4_d: { ...f2.l4_d, kind: Kind_Ignore } }
        f6
      } else {
        val f7 = { ...f2, l4_d: { ...f2.l4_d, refused: ((e == Effect_Delete_Remote) and not(proof)) } }
        f7
      }
      f5
    }
    val f8 = if (f4.done) f4 else {
      val f9 = { ...f4, ret: f4.l4_d, done: true }
      f9
    }
    { ret: f8.ret, fault: f8.fault }
  }
  
  // kernel.odin:164:1
  pure def baseline_after(kind: Kind, e: Effect, remote: bool): { ret: Baseline, fault: bool } = {
    val f0 = { done: false, fault: false, ret: Baseline_Keep }
    val f1 = if ((kind == Kind_Delete)) {
      val f2 = if (((e == Effect_Delete_Local) and remote)) {
        val f3 = { ...f0, ret: Baseline_Drop, done: true }
        f3
      } else {
        f0
      }
      val f4 = if (f2.done) f2 else {
        val f5 = { ...f2, ret: Baseline_Drop_Owned, done: true }
        f5
      }
      f4
    } else {
      f0
    }
    val f6 = if (f1.done) f1 else {
      val f7 = if (((kind == Kind_Unchanged) and not(remote))) {
        val f8 = { ...f1, ret: Baseline_Drop, done: true }
        f8
      } else {
        f1
      }
      f7
    }
    val f9 = if (f6.done) f6 else {
      val f10 = if (((kind == Kind_Ignore) or (kind == Kind_Conflict))) {
        val f11 = { ...f6, ret: Baseline_Keep, done: true }
        f11
      } else {
        f6
      }
      f10
    }
    val f12 = if (f9.done) f9 else {
      val f13 = { ...f9, ret: Baseline_Record, done: true }
      f13
    }
    { ret: f12.ret, fault: f12.fault }
  }
  
}
