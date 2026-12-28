// One entry under repeated edits and syncs. Decisions come from the extracted Odin kernel.
module sync_plan {
  import sync_kernel.* from "./extracted/sync_kernel" // module name = Odin package

  type Copy = { v: int, id: int, rev: int }   // v = 0: absent. The local side uses only v.
  type Step = { op: str, v: int, side: Side, by: Resolution, mode: Delete_Mode, key_out: bool }
  type Rule = { by: Resolution, mode: Delete_Mode, key_out: bool }

  val GONE: Copy = { v: 0, id: 0, rev: 0 }
  val START: Step = { op: "init", v: 0, side: Side_Remote, by: Resolution_None, mode: Delete_Mode_Auto, key_out: false }
  val MAX_CLOCK = 4
  val MAX_SYNCS = 4

  var here: int
  var there: Copy
  var base: Copy        // v = 0: no baseline
  var owner: Copy       // v = 0: no proof
  var clock: int        // source of ids and revisions
  var syncs: int
  var agreed: int       // ghost: value that both sides last had in common through a sync
  var quiet: bool       // ghost: a plain sync of `target` just ran and nobody edited since
  var deleted: bool     // ghost: a sync removed a previously present copy
  var target: Side
  var bad: Set[str]     // ghost: broken promises
  var last: Step        // input of the replay adapter

  action init = all {
    here' = 0, there' = GONE, base' = GONE, owner' = GONE, clock' = 0, syncs' = 0,
    agreed' = 0, quiet' = false, deleted' = false, target' = Side_Remote, bad' = Set(), last' = START,
  }

  action edit_here(v: int): bool = all {
    here != v, here' = v, quiet' = false, last' = { ...START, op: "edit_here", v: v },
    there' = there, base' = base, owner' = owner, clock' = clock, syncs' = syncs,
    agreed' = agreed, deleted' = deleted, target' = target, bad' = bad,
  }
  action edit_there(v: int): bool = all {
    there.v != v, clock < MAX_CLOCK, clock' = clock + 1, quiet' = false,
    last' = { ...START, op: "edit_there", v: v },
    there' = if (v == 0) GONE else { v: v, id: if (there.v == 0) clock + 1 else there.id, rev: clock + 1 },
    here' = here, base' = base, owner' = owner, syncs' = syncs,
    agreed' = agreed, deleted' = deleted, target' = target, bad' = bad,
  }

  def look: Seen = {
    has_local: here != 0, has_remote: there.v != 0, has_base: base.v != 0,
    same_value: here != 0 and here == there.v,
    local_as_base: base.v != 0 and here == base.v,
    same_revision: base.v != 0 and there.v != 0 and there.rev == base.rev,
  }
  def proof: bool = or {
    base.v != 0 and (there.v == 0 or there.id == base.id),
    owner.v != 0 and there.v != 0 and there.id == owner.id and there.rev == owner.rev,
  }
  def decide(t: Side, r: Rule): { kind: Kind, by: Resolution, e: Effect, b: Baseline, stop: bool } = {
    val m = { shared: true, reserved: false, profiles: false, profile_in: false, paths: false, path_in: false,
              u_keys: false, key_in: false, profile_out: false, path_out: false, key_out: r.key_out }
    val plan = classify(t, look).ret
    // Only a rule for one entry can ask for a deletion, and a rule without a conflict is refused.
    val unmatched = plan.kind != Kind_Conflict and (r.by == Resolution_Delete_Local or r.by == Resolution_Delete_Remote)
    val fixed = if (plan.kind == Kind_Conflict and r.by != Resolution_None)
        resolve(r.by, look.has_local, look.has_remote, proof).ret
      else { kind: plan.kind, resolution: Resolution_None, refusal: Refusal_None }
    val limited = limit_deletion(r.mode, fixed.kind, effect(t, fixed.kind, fixed.resolution).ret, proof).ret
    val e = effect(t, limited.kind, fixed.resolution).ret
    val stop = unmatched or not(selected(Shared_Include, m).ret) or fixed.refusal != Refusal_None or limited.refused
    { kind: limited.kind, by: fixed.resolution, stop: stop,
      e: if (stop) Effect_None else e,
      b: if (stop) Baseline_Keep else baseline_after(limited.kind, e, look.has_remote).ret }
  }

  action sync(t: Side, r: Rule): bool = {
    val d = decide(t, r)
    val h = if (d.e == Effect_Write_Local) there.v else if (d.e == Effect_Delete_Local) 0 else here
    val c = if (d.e == Effect_Write_Remote)
        { v: here, id: if (there.v == 0) clock + 1 else there.id, rev: clock + 1 }
      else if (d.e == Effect_Delete_Remote) GONE else there
    val plain = d.by == Resolution_None
    val lost = plain and ((h != here and here != agreed) or (c.v != there.v and there.v != agreed))
    val wrong_side = plain and ((t == Side_Remote and h != here) or (t == Side_Local and c != there))
    val news = Set(
      if (lost) "lost_edit" else "",
      if (wrong_side) "wrong_side" else "",
      if (r.key_out and (h != here or c != there or d.b != Baseline_Keep)) "fence" else "",
      if (d.e == Effect_Delete_Remote and base.v == 0 and owner.v == 0) "unproved_delete" else "",
      if (r.mode == Delete_Mode_Keep and ((here != 0 and h == 0) or (there.v != 0 and c.v == 0))) "keep" else "",
      if (d.b == Baseline_Record and (h != c.v or h == 0)) "false_baseline" else "",
      if (d.by == Resolution_Local and h != here) "rule_side" else "",
      if (d.by == Resolution_Remote and c != there) "rule_side" else "",
    ).exclude(Set(""))
    all {
      clock < MAX_CLOCK, syncs < MAX_SYNCS, syncs' = syncs + 1,
      last' = { op: "sync", v: 0, side: t, by: r.by, mode: r.mode, key_out: r.key_out },
      clock' = if (d.e == Effect_Write_Remote) clock + 1 else clock,
      here' = h, there' = c, bad' = bad.union(news), target' = t,
      base' = if (d.b == Baseline_Record) c else if (d.b == Baseline_Keep) base else GONE,
      owner' = if (d.b == Baseline_Record) c else if (d.b == Baseline_Drop_Owned) GONE else owner,
      agreed' = if (d.stop or d.kind == Kind_Conflict or d.kind == Kind_Ignore) agreed
        else if (h == c.v) h else 0,
      quiet' = (r.by == Resolution_None and r.mode == Delete_Mode_Auto and not(r.key_out)),
      deleted' = (deleted or (d.e == Effect_Delete_Local and here != 0) or (d.e == Effect_Delete_Remote and there.v != 0)),
    }
  }

  action step = any {
    nondet v = Set(0, 1, 2).oneOf()
    any { edit_here(v), edit_there(v) },
    nondet t = Set(Side_Local, Side_Remote).oneOf()
    nondet by = Set(Resolution_None, Resolution_Local, Resolution_Remote, Resolution_Delete_Local, Resolution_Delete_Remote, Resolution_Skip).oneOf()
    nondet mode = Set(Delete_Mode_Auto, Delete_Mode_Keep).oneOf()
    nondet out = Set(true, false).oneOf()
    sync(t, { by: by, mode: mode, key_out: out }),
  }

  val lost_edit = not(bad.contains("lost_edit"))
  val fence = not(bad.contains("fence"))
  val false_baseline = not(bad.contains("false_baseline"))
  val rule_side = not(bad.contains("rule_side"))
  val promises = bad == Set()
  // The same plain sync again does nothing.
  val stable = quiet implies decide(target, { by: Resolution_None, mode: Delete_Mode_Auto, key_out: false }).e == Effect_None
  // A baseline always describes a value that both sides once shared.
  val base_is_real = base.v != 0 implies (base.rev > 0 and base.id > 0)
  val safe = promises and stable and base_is_real

  // Witnesses, each must be violated.
  val never_conflict = classify(Side_Remote, look).ret.kind != Kind_Conflict
  val never_deleted = not(deleted)
  val never_owner_only = not(owner.v != 0 and base.v == 0)
}


module sync_plan_regression {
  import sync_plan.* from "./sync_plan"
  import sync_kernel.* from "./extracted/sync_kernel"

  run emptyPushDoesNotDeleteTest =
    init
      .then(edit_there(1))
      .then(edit_there(0))
      .then(sync(Side_Remote, { by: Resolution_None, mode: Delete_Mode_Auto, key_out: false }))
      .expect(safe and never_deleted)

  run ownerAfterLocalDeleteTest =
    init
      .then(edit_here(1))
      .then(sync(Side_Remote, { by: Resolution_None, mode: Delete_Mode_Auto, key_out: false }))
      .then(edit_here(2))
      .then(edit_there(2))
      .then(edit_there(1))
      .then(sync(Side_Local, { by: Resolution_Delete_Local, mode: Delete_Mode_Auto, key_out: false }))
      .expect(safe and not(never_deleted) and here == 0 and base.v == 0 and owner.v == 1 and there.v == 1)
}
