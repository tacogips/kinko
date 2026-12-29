// The sending half of a one-shot transfer. Other kinko processes change the vault while it waits.
module sync_send {
  import one_shot.* from "./extracted/sync_one_shot"

  // Entries 0 and 1 are selected, entry 2 is not. Value 0 is absent.
  type Values = { a: int, b: int, c: int }
  type Run = { stage: str, access: int, seen: Values, spent: bool, copies: int, content: Values }
  type Step = { op: str, e: int, v: int, free: bool, reported: Sent, got: Answer }

  val NONE: Values = { a: 0, b: 0, c: 0 }
  val OFF: Run = { stage: "off", access: 0, seen: NONE, spent: false, copies: 0, content: NONE }
  val INIT: Step = { op: "init", e: 0, v: 0, free: true, reported: Sent_Not_Started, got: Answer_Release }
  val MAX_EDITS = 3
  val MAX_RUNS = 2

  var vault: Values
  var allowed: bool
  var access: int          // changes with the vault password
  var locked: bool         // the send holds the mutation lock
  var job: Run
  var edits: int
  var runs: int
  var told: Sent           // what the last run told the user
  var bad: Set[str]
  var last: Step

  pure def pick(v: Values): Values = { ...v, c: 0 }

  action init = all {
    vault' = { a: 1, b: 0, c: 1 }, allowed' = true, access' = 0, locked' = false, job' = OFF, edits' = 0, runs' = 0,
    told' = Sent_Not_Started, bad' = Set(), last' = INIT,
  }

  // Password, lock, plan, preview, unlock. No other process can act in between.
  action start = all {
    job.stage == "off", runs < MAX_RUNS, allowed, pick(vault) != NONE,
    job' = { ...OFF, stage: "waiting", access: access, seen: pick(vault) }, runs' = runs + 1, last' = { ...INIT, op: "start" },
    vault' = vault, allowed' = allowed, access' = access, locked' = locked, edits' = edits, told' = told, bad' = bad,
  }

  // Other processes need the lock for each change.
  action edit(e: int, v: int): bool = {
    val old = if (e == 0) vault.a else if (e == 1) vault.b else vault.c
    all {
      not(locked), edits < MAX_EDITS, v != old, edits' = edits + 1,
      vault' = if (e == 0) { ...vault, a: v } else if (e == 1) { ...vault, b: v } else { ...vault, c: v },
      last' = { ...INIT, op: "edit", e: e, v: v },
      allowed' = allowed, access' = access, locked' = locked, job' = job, runs' = runs, told' = told, bad' = bad,
    }
  }
  action permit(yes: bool): bool = all {
    not(locked), edits < MAX_EDITS, yes != allowed, edits' = edits + 1, allowed' = yes,
    last' = { ...INIT, op: if (yes) "allow" else "revoke" },
    vault' = vault, access' = access, locked' = locked, job' = job, runs' = runs, told' = told, bad' = bad,
  }
  action password = all {
    not(locked), edits < MAX_EDITS, edits' = edits + 1, access' = access + 1, last' = { ...INIT, op: "password" },
    vault' = vault, allowed' = allowed, locked' = locked, job' = job, runs' = runs, told' = told, bad' = bad,
  }

  // The provider has authenticated the allowed device and asks for the content.
  // It may ask again, by mistake, at any later time, also before the first content.
  // free: no other process holds the lock. While the send holds it, no other can.
  action ask(free: bool): bool = {
    val a = answer(job.spent, { locked: free, same_access: access == job.access, allowed: allowed, same_plan: pick(vault) == job.seen }).ret
    val go = a == Answer_Release
    all {
      Set("waiting", "held", "started").contains(job.stage), locked implies free,
      job' = if (go) { ...job, stage: "held", spent: true, content: pick(vault) }
        else if (job.stage == "waiting") { ...job, stage: "closing" } else job,
      locked' = if (go) true else locked,
      last' = { ...INIT, op: "ask", free: free, got: a },
      vault' = vault, allowed' = allowed, access' = access, edits' = edits, runs' = runs, told' = told, bad' = bad,
    }
  }
  // First content goes out, then the provider gives the lock back.
  action first = all {
    job.stage == "held", locked' = false, job' = { ...job, stage: "started", copies: job.copies + 1 },
    bad' = bad.union(Set(
      if (not(allowed)) "revoked" else "",
      if (access != job.access) "access" else "",
      if (job.content != job.seen or job.content != pick(vault)) "stale" else "",
      if (job.content.c != 0) "outside" else "",
      if (job.copies > 0) "twice" else "",
    ).exclude(Set(""))),
    last' = { ...INIT, op: "first" },
    vault' = vault, allowed' = allowed, access' = access, edits' = edits, runs' = runs, told' = told,
  }
  // The provider returns. A wrong report must not reach the user.
  action finish(reported: Sent): bool = {
    val said = settle(job.spent, reported).ret
    all {
      job.stage != "off", reported == Sent_Delivered implies job.stage != "waiting", job' = OFF, locked' = false, told' = said,
      bad' = if ((said == Sent_Not_Started) != not(job.spent) or (said == Sent_Delivered and (not(job.spent) or reported != Sent_Delivered))) bad.union(Set("false_report")) else bad,
      last' = { ...INIT, op: "finish", reported: reported },
      vault' = vault, allowed' = allowed, access' = access, edits' = edits, runs' = runs,
    }
  }
  // The next process takes the lock of a dead one.
  action crash = all {
    job.stage != "off", job' = OFF, locked' = false, last' = { ...INIT, op: "crash" },
    vault' = vault, allowed' = allowed, access' = access, edits' = edits, runs' = runs, told' = told, bad' = bad,
  }

  action step = any {
    start, first, crash, password,
    nondet e = Set(0, 1, 2).oneOf()
    nondet v = Set(0, 1, 2).oneOf()
    edit(e, v),
    nondet yes = Set(false, true).oneOf()
    permit(yes),
    nondet free = Set(false, true).oneOf()
    ask(free),
    nondet reported = Set(Sent_Not_Started, Sent_Unclear, Sent_Delivered).oneOf()
    finish(reported),
  }

  // The lock is free while the send waits for the other device.
  val safe = bad == Set() and (locked == (job.stage == "held"))

  // Witnesses, each must be violated.
  val never_delivered = told != Sent_Delivered
  val never_unclear = told != Sent_Unclear
  val never_revoked = not(job.stage == "closing" and not(allowed) and access == job.access)
  val never_changed = not(job.stage == "closing" and allowed and access == job.access and pick(vault) != job.seen)
  val never_unselected_edit = not(job.stage == "started" and vault.c == 2)
  val never_after = not(job.stage == "started" and not(allowed))
  val never_asked_twice = not(job.stage == "held" and last.op == "ask" and last.got == Answer_Spent)
}
