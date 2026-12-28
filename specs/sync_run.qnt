// A sync run that can crash after every step. Decisions come from the two extracted Odin kernels.
module sync_run {
  import durable.* from "./extracted/sync_durable" // module name = Odin package
  import sync_kernel as K from "./extracted/sync_kernel"

  // Every run is a push. A conflict of entry 2 is resolved with `remote`, a conflict of another entry blocks the start.
  // An action is identified by its entry, its kind, its resolution and both values seen while planning.
  type Act = { e: int, kind: K::Kind, by: K::Resolution, here: int, there: int, base: bool, proof: bool, reason: K::Reason }
  type Check = { phase: Stored, acts: List[Act], done: int }
  type Mem = {
    on: bool, acts: List[Act], at: int, sent: int, first: int,
    staged: bool, vault: int -> int, base: int -> int, owned: int -> int,
    vault_saved: bool, opened: bool, unsaved: bool,
  }
  type Step = { op: str, e: int, v: int, mode: Resume, reply: str, task: Do, adopted: bool }

  val E = Set(0, 1, 2)
  val ZERO = Map(0 -> 0, 1 -> 0, 2 -> 0)
  val NO_CHECK: Check = { phase: Stored_None, acts: [], done: 0 }
  val OFF: Mem = { on: false, acts: [], at: 0, sent: 0, first: 0, staged: false, vault: ZERO, base: ZERO, owned: ZERO,
    vault_saved: false, opened: false, unsaved: false }
  val INIT: Step = { op: "init", e: 0, v: 0, mode: Resume_Auto, reply: "", task: Do_Finish, adopted: false }
  val MAX_EDITS = 2
  val MAX_RUNS = 3

  // Disk
  var here: int -> int     // vault, 0 = absent
  var base: int -> int     // stored baseline, 0 = none
  var owned: int -> int    // ownership revision, 0 = none
  var check: Check
  // Other side
  var there: int -> int
  var copies: int -> int   // records with this name
  // Process
  var mem: Mem
  // Bounds, ghosts, replay input
  var edits: int
  var runs: int
  var approved: Set[Act]   // plan of the last fresh start
  var quiet: bool          // nobody edited since the last fresh start
  var settled: bool        // the last run finished and nobody edited since it started
  var open: Set[int]       // applied changes that the disk does not know as confirmed
  var bad: Set[str]
  var remote_changes: Set[K::Kind] // updates and deletes applied by the executor
  var last: Step

  // Never synchronized: two creates. Synchronized before: an update and a delete.
  action init = {
    nondet synced = Set(false, true).oneOf()
    val t = if (synced) Map(0 -> 1, 1 -> 1, 2 -> 2) else Map(0 -> 0, 1 -> 0, 2 -> 2)
    all {
      here' = if (synced) Map(0 -> 2, 1 -> 0, 2 -> 1) else Map(0 -> 1, 1 -> 1, 2 -> 1), there' = t,
      base' = if (synced) Map(0 -> 1, 1 -> 1, 2 -> 1) else ZERO,
      owned' = ZERO, copies' = E.mapBy(e => if (t.get(e) == 0) 0 else 1), check' = NO_CHECK, mem' = OFF, edits' = 0, runs' = 0,
      approved' = Set(), quiet' = false, settled' = false, open' = Set(), bad' = Set(), remote_changes' = Set(), last' = INIT,
    }
  }

  // What build_plan and resolve_conflicts do. A value stands for its revision.
  def plan(e: int): Act = {
    val h = here.get(e)
    val t = there.get(e)
    val b = base.get(e)
    val k = K::classify(K::Side_Remote, { has_local: h != 0, has_remote: t != 0, has_base: b != 0,
      same_value: h == t, local_as_base: h == b, same_revision: t == b }).ret
    val proof = b != 0 or (t != 0 and owned.get(e) == t)
    val r = K::resolve(K::Resolution_Remote, h != 0, t != 0, proof).ret
    if (k.kind == K::Kind_Conflict and e == 2) { e: e, kind: r.kind, by: r.resolution, here: h, there: t, base: b != 0, proof: proof, reason: K::Reason_None }
    else { e: e, kind: k.kind, by: K::Resolution_None, here: h, there: t, base: b != 0, proof: proof, reason: k.reason }
  }
  def effect_of(a: Act): K::Effect = K::effect(K::Side_Remote, a.kind, a.by).ret
  def remote_change(a: Act): bool = effect_of(a).in(Set(K::Effect_Write_Remote, K::Effect_Delete_Remote))
  def local_change(a: Act): bool = effect_of(a).in(Set(K::Effect_Write_Local, K::Effect_Delete_Local))
  def changes(a: Act): bool = remote_change(a) or local_change(a)
  // The baselines after an action. A recorded one has the value that both sides have now.
  def recorded(b: int -> int, a: Act): int -> int = {
    val w = K::baseline_after(a.kind, effect_of(a), a.there != 0).ret
    if (w == K::Baseline_Keep) b
    else if (w == K::Baseline_Record) b.set(a.e, if (remote_change(a)) a.here else a.there)
    else b.set(a.e, 0)
  }

  def ownership(o: int -> int, a: Act): int -> int = {
    val w = K::baseline_after(a.kind, effect_of(a), a.there != 0).ret
    if (w == K::Baseline_Drop_Owned) o.set(a.e, 0)
    else if (w == K::Baseline_Record) o.set(a.e, if (remote_change(a)) a.here else a.there)
    else o
  }
  def exists_entry(e: int): bool = here.get(e) != 0 or there.get(e) != 0 or base.get(e) != 0 or owned.get(e) != 0

  action start(mode: Resume): bool = {
    val entries = [0, 2, 1]
    val acts = entries.foldl([], (sofar, e) => if (exists_entry(e)) sofar.append(plan(e)) else sofar)
    val staged = acts.indices().exists(i => local_change(acts[i]))
    val same = check.phase != Stored_None and check.acts == acts
    val rest = check.acts.indices().filter(i => i >= check.done).map(i => check.acts[i])
    val continues = acts.indices().forall(i => changes(acts[i]) implies acts[i].in(rest))
    val s = choose_start(check.phase, mode, same, continues).ret
    val go = s.in(Set(Start_Fresh, Start_Same_Plan, Start_Continue))
    val first = if (s == Start_Same_Plan) 1 else 0
    val news = Set(
      if (quiet and s == Start_Other_Plan) "stuck" else "",
      if (settled and acts.indices().exists(i => changes(acts[i]))) "again" else "",
    ).exclude(Set(""))
    all {
      not(mem.on), runs < MAX_RUNS, runs' = runs + 1,
      acts.length() > 0, acts.indices().forall(i => acts[i].kind != K::Kind_Conflict),
      last' = { ...INIT, op: "start", mode: mode },
      mem' = if (not(go)) OFF else {
        on: true, acts: acts, at: if (s == Start_Same_Plan) check.done else 0, sent: first, first: first,
        staged: staged,
        vault: if (staged) here.set(2, there.get(2)) else here,
        base: base, owned: owned, vault_saved: false, opened: s == Start_Same_Plan and check.phase == Stored_Executing, unsaved: false,
      },
      approved' = if (s == Start_Fresh) acts.indices().map(i => acts[i]) else approved,
      quiet' = if (s == Start_Fresh) true else quiet, settled' = false,
      bad' = bad.union(news), remote_changes' = remote_changes,
      here' = here, there' = there, base' = base, owned' = owned, copies' = copies, check' = check, edits' = edits, open' = open,
    }
  }

  // Everything that can follow from one step of the executor.
  def act: Act = mem.acts[mem.at]
  def todo: Do = next_do({
    left: mem.at < mem.acts.length(), remote_next: if (mem.at < mem.acts.length()) remote_change(act) else false,
    local_staged: mem.staged, vault_saved: mem.vault_saved, opened: mem.opened, unsaved: mem.unsaved }).ret
  def look: Look = {
    val t = there.get(act.e)
    if (copies.get(act.e) > 1) Look_Other else if (t == 0) Look_Absent else if (t == act.there) Look_Pinned
    else if (t == act.here) Look_Intended else Look_Other
  }
  def change: Change = if (act.kind == K::Kind_Create) Change_Create else if (act.kind == K::Kind_Update) Change_Update else Change_Delete
  // The next action. After a change on the other side, `sent` is 0: the next one was never sent before.
  def forward(remote: bool): Mem =
    { ...mem, at: mem.at + 1, sent: if (remote) 0 else mem.sent, base: recorded(mem.base, act), owned: ownership(mem.owned, act), unsaved: remote }

  action save_vault = all {
    mem.on, todo == Do_Save_Vault, last' = { ...INIT, op: "tick", task: todo },
    here' = mem.vault, mem' = { ...mem, vault_saved: true },
    there' = there, base' = base, owned' = owned, copies' = copies, check' = check, edits' = edits, runs' = runs,
    approved' = approved, quiet' = quiet, settled' = settled, open' = open, bad' = bad, remote_changes' = remote_changes,
  }
  action save_state = {
    val end = todo == Do_Finish
    val lie = E.exists(e => mem.base.get(e) != base.get(e) and mem.base.get(e) != here.get(e))
    all {
      mem.on, todo.in(Set(Do_Save_State, Do_Finish)), last' = { ...INIT, op: "tick", task: todo },
      base' = mem.base, owned' = mem.owned,
      check' = { phase: if (end) Stored_Complete else Stored_Executing, acts: mem.acts, done: mem.at },
      mem' = if (end) OFF else { ...mem, opened: true, unsaved: false },
      open' = Set(), bad' = if (lie) bad.union(Set("false_base")) else bad,
      here' = here, there' = there, copies' = copies, edits' = edits, runs' = runs, approved' = approved, quiet' = quiet,
      settled' = (end and quiet), remote_changes' = remote_changes,
    }
  }
  action take = all {
    mem.on, todo == Do_Take, last' = { ...INIT, op: "tick", task: todo }, mem' = forward(false),
    here' = here, there' = there, base' = base, owned' = owned, copies' = copies, check' = check, edits' = edits, runs' = runs,
    approved' = approved, quiet' = quiet, settled' = settled, open' = open, bad' = bad, remote_changes' = remote_changes,
  }
  // reply: ok, refused (not applied), lost (applied, no answer), dropped (not applied, no answer)
  action send(reply: str): bool = {
    val m = next_move(change, look, mem.sent).ret
    val applied = m == Move_Send and reply.in(Set("ok", "lost"))
    val news = if (not(applied)) Set() else Set(
      if (check.phase != Stored_Executing or not(act.in(check.acts.indices().map(i => check.acts[i])))) "unsaved_send" else "",
      if (not(act.in(approved))) "unapproved" else "",
      if (act.kind == K::Kind_Create and copies.get(act.e) > 0) "duplicate" else "",
      if (there.get(act.e) != act.there) "unseen" else "",
      if (open.exclude(Set(act.e)) != Set()) "two_open" else "",
    ).exclude(Set(""))
    val confirmed = forward(true)
    all {
      mem.on, todo == Do_Send,
      last' = { ...INIT, op: "tick", reply: reply, task: todo, adopted: m == Move_Confirm },
      m != Move_Send implies reply == "ok",
      mem' = if (m == Move_Confirm) confirmed
        else if (m == Move_Stop or reply == "refused") OFF
        else if (reply == "ok") confirmed else { ...mem, sent: mem.sent + 1 },
      there' = if (applied) there.set(act.e, act.here) else there,
      copies' = if (not(applied)) copies else if (act.kind == K::Kind_Create) copies.setBy(act.e, n => n + 1)
        else if (act.kind == K::Kind_Delete) copies.set(act.e, 0) else copies,
      open' = if (applied) open.union(Set(act.e)) else open, bad' = bad.union(news),
      here' = here, base' = base, owned' = owned, check' = check, edits' = edits, runs' = runs, approved' = approved, quiet' = quiet,
      settled' = settled,
      remote_changes' = if (applied and act.kind.in(Set(K::Kind_Update, K::Kind_Delete)))
        remote_changes.union(Set(act.kind)) else remote_changes,
    }
  }

  action crash = all {
    mem.on, mem' = OFF, last' = { ...INIT, op: "crash", task: todo }, open' = open,
    here' = here, there' = there, base' = base, owned' = owned, copies' = copies, check' = check, edits' = edits, runs' = runs,
    approved' = approved, quiet' = quiet, settled' = settled, bad' = bad, remote_changes' = remote_changes,
  }
  action edit(side: str, e: int, v: int): bool = {
    val old = if (side == "here") here.get(e) else there.get(e)
    all {
      edits < MAX_EDITS, edits' = edits + 1, v != old, side == "here" implies not(mem.on),
      last' = { ...INIT, op: if (side == "here") "edit_here" else "edit_there", e: e, v: v }, quiet' = false, settled' = false,
      here' = if (side == "here") here.set(e, v) else here,
      there' = if (side == "there") there.set(e, v) else there,
      copies' = if (side == "there") copies.set(e, if (v == 0) 0 else 1) else copies,
      base' = base, owned' = owned, check' = check, mem' = mem, runs' = runs, approved' = approved, open' = open, bad' = bad,
      remote_changes' = remote_changes,
    }
  }
  action reset = all {
    not(mem.on), check.phase == Stored_Executing, check' = NO_CHECK, last' = { ...INIT, op: "reset" }, quiet' = false, settled' = false,
    here' = here, there' = there, base' = base, owned' = owned, copies' = copies, mem' = mem, edits' = edits, runs' = runs,
    approved' = approved, open' = open, bad' = bad, remote_changes' = remote_changes,
  }

  action step = any {
    nondet mode = Set(Resume_Auto, Resume_Require, Resume_Never).oneOf()
    start(mode),
    save_vault, save_state, take,
    nondet reply = Set("ok", "refused", "lost", "dropped").oneOf()
    send(reply),
    crash, reset,
    nondet side = Set("here", "there").oneOf()
    nondet e = E.oneOf()
    nondet v = Set(0, 1, 2, 3).oneOf()
    edit(side, e, v),
  }

  val rule_side = not(mem.on) or mem.acts.indices().forall(i =>
    mem.acts[i].by.in(Set(K::Resolution_Remote, K::Resolution_Delete_Local)) implies local_change(mem.acts[i]))
  val safe = bad == Set() and rule_side
  val unsaved_send = not("unsaved_send".in(bad))
  val unapproved = not("unapproved".in(bad))
  val duplicate = not("duplicate".in(bad))
  val unseen = not("unseen".in(bad))
  val two_open = not("two_open".in(bad))
  val false_base = not("false_base".in(bad))
  val stuck = not("stuck".in(bad))

  // Witnesses, each must be violated.
  val never_finished = check.phase != Stored_Complete
  val never_continued = not(mem.on and mem.first == 0 and check.phase == Stored_Executing and check.done > 0 and mem.acts != check.acts)
  val never_adopted = not(last.adopted and mem.on and mem.unsaved and mem.acts == check.acts and mem.first == 1 and mem.at == 1)
  val never_updated = not(K::Kind_Update.in(remote_changes) and check.phase == Stored_Complete)
  val never_deleted_here = not(mem.on and mem.vault_saved and mem.acts.indices().exists(i => mem.acts[i].kind == K::Kind_Delete and local_change(mem.acts[i])))
  val never_pushed_2 = not(mem.on and mem.at == 2 and mem.unsaved)
  val never_dropped_later = not(mem.on and mem.first == 1 and mem.at == 2 and mem.sent == 1 and last.reply == "dropped")
  val never_deleted = not(K::Kind_Delete.in(remote_changes) and check.phase == Stored_Complete)
}
