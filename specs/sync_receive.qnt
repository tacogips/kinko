// The receiving half of a one-shot transfer. Other kinko processes change the vault while it waits.
module sync_receive {
  import one_shot.* from "./extracted/sync_one_shot"
  import sync_kernel as K from "./extracted/sync_kernel"

  // Entries 0 and 1 are selected, entry 2 is not. Value 0 is absent.
  type Values = { a: int, b: int, c: int }
  type Rule = Fail | Remote | Skip
  // How the last run ended. The replay compares it with exit code, output and vault file.
  type Ended = Ended_None | Ended_Lost | Ended_Refused | Ended_Empty | Ended_Conflict | Ended_Shown | Ended_Same | Ended_Saved | Ended_Unsaved | Ended_Crashed
  type Run = { stage: str, access: int, batch: Values, rule: Rule, dry: bool, seen: Values, made: Values }
  type Step = { op: str, e: int, v: int, batch: Values, rule: Rule, dry: bool, saved: bool }

  val NONE: Values = { a: 0, b: 0, c: 0 }
  val OFF: Run = { stage: "off", access: 0, batch: NONE, rule: Fail, dry: false, seen: NONE, made: NONE }
  val INIT: Step = { op: "init", e: 0, v: 0, batch: NONE, rule: Fail, dry: false, saved: false }
  val MAX_EDITS = 2
  val MAX_RUNS = 2

  var vault: Values
  var access: int
  var locked: bool
  var job: Run
  var edits: int
  var runs: int
  var ended: Ended
  var bad: Set[str]
  var last: Step

  action init = all {
    vault' = { a: 1, b: 0, c: 1 }, access' = 0, locked' = false, job' = OFF, edits' = 0, runs' = 0, ended' = Ended_None, bad' = Set(), last' = INIT,
  }

  // build_plan(.Pull) without baselines, then the conflict policy.
  pure def verdict(here: int, there: int): K::Kind =
    K::classify(K::Side_Local, { has_local: here != 0, has_remote: there != 0, has_base: false,
      same_value: here != 0 and here == there, local_as_base: false, same_revision: false }).ret.kind
  pure def kind(here: int, there: int, rule: Rule): K::Kind = {
    val k = verdict(here, there)
    if (k != K::Kind_Conflict or rule == Fail) k
    else K::resolve(if (rule == Remote) K::Resolution_Remote else K::Resolution_Skip, here != 0, there != 0, false).ret.kind
  }
  pure def after(here: int, there: int, rule: Rule): int =
    if (Set(K::Kind_Create, K::Kind_Update).contains(kind(here, there, rule))) there else here
  // A received value that the user did not skip and that is not in the vault.
  pure def missing(rule: Rule, before: int, there: int, after: int): bool =
    there != 0 and after != there and (rule != Skip or before == 0 or before == there)
  pure def short(rule: Rule, b: Values, before: Values, n: Values): bool =
    missing(rule, before.a, b.a, n.a) or missing(rule, before.b, b.b, n.b)
  pure def is_new(here: int, there: int, now: int): bool = here != now and (now != there or there == 0)

  action start(rule: Rule, dry: bool): bool = all {
    job.stage == "off", runs < MAX_RUNS, runs' = runs + 1,
    job' = { ...OFF, stage: "waiting", access: access, rule: rule, dry: dry }, last' = { ...INIT, op: "start", rule: rule, dry: dry },
    vault' = vault, access' = access, locked' = locked, edits' = edits, ended' = Ended_None, bad' = bad,
  }
  action edit(e: int, v: int): bool = {
    val old = if (e == 0) vault.a else if (e == 1) vault.b else vault.c
    all {
      not(locked), edits < MAX_EDITS, v != old, edits' = edits + 1,
      vault' = if (e == 0) { ...vault, a: v } else if (e == 1) { ...vault, b: v } else { ...vault, c: v },
      last' = { ...INIT, op: "edit", e: e, v: v },
      access' = access, locked' = locked, job' = job, runs' = runs, ended' = ended, bad' = bad,
    }
  }
  action password = all {
    not(locked), edits < MAX_EDITS, edits' = edits + 1, access' = access + 1, last' = { ...INIT, op: "password" },
    vault' = vault, locked' = locked, job' = job, runs' = runs, ended' = ended, bad' = bad,
  }
  // The whole authenticated batch is here. A broken transfer is a `lose`.
  action arrive(batch: Values): bool = all {
    job.stage == "waiting", batch != NONE, job' = { ...job, stage: "arrived", batch: batch }, last' = { ...INIT, op: "arrive", batch: batch },
    vault' = vault, access' = access, locked' = locked, edits' = edits, runs' = runs, ended' = ended, bad' = bad,
  }
  action lose = all {
    job.stage == "waiting", job' = OFF, last' = { ...INIT, op: "lose" }, ended' = Ended_Lost,
    vault' = vault, access' = access, locked' = locked, edits' = edits, runs' = runs, bad' = bad,
  }
  // Lock, load the vault again, plan, preview. Only a plan that changes the vault keeps
  // the lock until the save. Every other one ends the run here.
  action plan = {
    val b = job.batch
    val conflicts = kind(vault.a, b.a, job.rule) == K::Kind_Conflict or kind(vault.b, b.b, job.rule) == K::Kind_Conflict
    val turn = next_turn({ complete: true, locked: true, same_access: access == job.access, deletes: false, writes_back: false,
      conflicts: conflicts, dry_run: job.dry }).ret
    val made = { ...vault, a: after(vault.a, b.a, job.rule), b: after(vault.b, b.b, job.rule) }
    val any_selected = b.a != 0 or b.b != 0
    val writes = any_selected and turn == Turn_Apply and made != vault
    all {
      job.stage == "arrived",
      job' = if (writes) { ...job, stage: "ready", seen: vault, made: made } else OFF,
      locked' = writes,
      ended' = if (writes) Ended_None
        else if (turn == Turn_Refuse) Ended_Refused
        else if (not(any_selected)) Ended_Empty
        else if (turn == Turn_Conflict) Ended_Conflict
        else if (turn == Turn_Preview) Ended_Shown
        else Ended_Same,
      // Without a save the vault must hold already what was received.
      bad' = if (any_selected and turn == Turn_Apply and not(writes) and short(job.rule, b, vault, vault)) bad.union(Set("partial")) else bad,
      last' = { ...INIT, op: "plan" },
      vault' = vault, access' = access, edits' = edits, runs' = runs,
    }
  }
  // One atomic replacement of the vault file. saved = false: it did not happen.
  action save(saved: bool): bool = {
    val n = job.made
    val b = job.batch
    all {
      job.stage == "ready", job' = OFF, locked' = false, vault' = if (saved) n else vault,
      ended' = if (saved) Ended_Saved else Ended_Unsaved,
      bad' = if (not(saved)) bad else bad.union(Set(
        if (job.dry) "dry" else "",
        if (access != job.access) "access" else "",
        if (vault != job.seen) "lost_edit" else "",
        if (n.c != vault.c) "outside" else "",
        if ((vault.a != 0 and n.a == 0) or (vault.b != 0 and n.b == 0)) "deleted" else "",
        if (is_new(vault.a, b.a, n.a) or is_new(vault.b, b.b, n.b)) "invented" else "",
        if (job.rule != Remote and ((vault.a != 0 and n.a != vault.a) or (vault.b != 0 and n.b != vault.b))) "overwrite" else "",
        if (short(job.rule, b, vault, n)) "partial" else "",
      ).exclude(Set(""))),
      last' = { ...INIT, op: "save", saved: saved },
      access' = access, edits' = edits, runs' = runs,
    }
  }
  action crash = all {
    job.stage != "off", job' = OFF, locked' = false, last' = { ...INIT, op: "crash" }, ended' = Ended_Crashed,
    vault' = vault, access' = access, edits' = edits, runs' = runs, bad' = bad,
  }

  action step = any {
    nondet rule = Set(Fail, Remote, Skip).oneOf()
    nondet dry = Set(false, true).oneOf()
    start(rule, dry),
    password, lose, plan, crash,
    nondet e = Set(0, 1, 2).oneOf()
    nondet v = Set(0, 1, 2).oneOf()
    edit(e, v),
    nondet a = Set(0, 1, 2).oneOf()
    nondet b = Set(0, 1, 2).oneOf()
    nondet c = Set(0, 2).oneOf()
    arrive({ a: a, b: b, c: c }),
    nondet saved = Set(false, true).oneOf()
    save(saved),
  }

  val safe = bad == Set() and (locked == (job.stage == "ready"))

  // Witnesses, each must be violated.
  val never_created = not(job.stage == "ready" and job.seen.b == 0 and job.made.b != 0)
  val never_updated = not(job.stage == "ready" and job.seen.a != 0 and job.made.a != job.seen.a)
  val never_skipped = not(job.stage == "ready" and job.rule == Skip and job.batch.a != 0 and job.made.a != job.batch.a)
  val never_edited_first = not(job.stage == "ready" and edits > 0 and job.made != job.seen)
  val never_nothing = ended != Ended_Same
  val never_empty = ended != Ended_Empty
}
