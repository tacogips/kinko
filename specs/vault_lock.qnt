module vault_lock {
  type Action = Init(int) | Step(int) | Fault(int) | Crash(int)
  type Attempt = { phase: str, afterDrop: str, retry: int, stale: int }
  type Snapshot = { attempts: int -> Attempt, lockFile: int, intentFile: int, taken: bool }

  pure val recheck = true
  pure val serializeTakeover = true
  pure val cleanFailedTakeover = true
  pure val PIDS = Set(0, 1, 2)
  pure val MAX_RETRIES = 2
  pure val START = {phase: "Try", afterDrop: "Try", retry: 0, stale: 0}

  var state: Snapshot
  var last: Action

  // Positive file numbers are complete metadata, negatives are empty.
  // The fourth process is already dead. Intent number four is orphaned.
  action start(scenario: int): bool = all {
    state' = {
      attempts: PIDS.mapBy(_ => START),
      lockFile: if (scenario == 0) 0 else if (scenario == 2) -4 else 4,
      intentFile: if (scenario == 3) 4 else 0,
      taken: false,
    },
    last' = Init(scenario),
  }

  action init = {
    nondet scenario = 0.to(3).oneOf()
    start(scenario)
  }

  pure def terminal(phase: str): bool =
    Set("Released", "Crashed", "Failed", "Intent_Conflict").contains(phase)

  pure def changePhase(a: Attempt, phase: str): Attempt = { ...a, phase: phase }
  pure def update(s: Snapshot, p: int, a: Attempt): Snapshot =
    { ...s, attempts: s.attempts.put(p, a) }

  pure def drop(a: Attempt, phase: str): Attempt =
    { ...a, phase: "Drop", afterDrop: phase }

  pure def retry(a: Attempt, withDrop: bool, blocked: bool): Attempt = {
    val dest = if (a.retry < MAX_RETRIES) "Try"
      else if (blocked) "Intent_Conflict" else "Failed"
    val b = { ...a, retry: if (a.retry < MAX_RETRIES) a.retry + 1 else a.retry }
    if (withDrop) drop(b, dest) else changePhase(b, dest)
  }

  pure def dead(s: Snapshot, owner: int): bool =
    owner == 4 or (PIDS.contains(owner - 1) and s.attempts.get(owner - 1).phase == "Crashed")

  pure def advance(s: Snapshot, p: int): Snapshot = {
    val a = s.attempts.get(p)
    val owner = p + 1
    val target = s.lockFile
    if (a.phase == "Try") {
      if (target == 0) { ...update(s, p, changePhase(a, "Write")), lockFile: -owner }
      else update(s, p, changePhase(a, "Read"))
    } else if (a.phase == "Write") {
      { ...update(s, p, changePhase(a, "Hold")), lockFile: owner }
    } else if (a.phase == "Read") {
      if (target == 0) update(s, p, retry(a, false, false))
      else if (target < 0 or not(dead(s, target))) update(s, p, changePhase(a, "Failed"))
      else update(s, p, {
        ...a, phase: if (serializeTakeover) "Intent" else "Remove", stale: target,
      })
    } else if (a.phase == "Intent") {
      if (s.intentFile != 0) update(s, p, retry(a, false, true))
      else {
        ...update(s, p, changePhase(a, if (recheck) "Recheck" else "Remove")),
        intentFile: owner,
      }
    } else if (a.phase == "Recheck") {
      if (target < 0) update(s, p, drop(a, "Failed"))
      else if (target != a.stale) update(s, p, retry(a, true, false))
      else update(s, p, changePhase(a, "Remove"))
    } else if (a.phase == "Remove") { ...update(s, p, changePhase(a, "Recreate")), lockFile: 0 }
    else if (a.phase == "Recreate") {
      if (target == 0) { ...update(s, p, changePhase(a, "Write_Taken")), lockFile: -owner }
      else update(s, p, retry(a, true, false))
    } else if (a.phase == "Write_Taken") {
      { ...update(s, p, drop(a, "Hold")), lockFile: owner, taken: true }
    } else if (a.phase == "Drop") {
      { ...update(s, p, changePhase(a, a.afterDrop)), intentFile: 0 }
    } else { ...update(s, p, changePhase(a, "Released")), lockFile: 0 }
  }

  pure def failed(s: Snapshot, p: int): Snapshot = {
    val a = s.attempts.get(p)
    val cleanup = Set("Write", "Write_Taken").contains(a.phase)
    val ownsIntent = Set("Recheck", "Remove", "Recreate", "Write_Taken").contains(a.phase)
    val result = if (ownsIntent and cleanFailedTakeover) drop(a, "Failed") else changePhase(a, "Failed")
    { ...update(s, p, result), lockFile: if (cleanup) 0 else s.lockFile }
  }

  action proceed(p: int): bool = all {
    not(terminal(state.attempts.get(p).phase)),
    state' = advance(state, p),
    last' = Step(p),
  }

  action failStep(p: int): bool = all {
    Set("Try", "Write", "Read", "Intent", "Recheck", "Remove", "Recreate", "Write_Taken")
      .contains(state.attempts.get(p).phase),
    state' = failed(state, p),
    last' = Fault(p),
  }

  action crashProcess(p: int): bool = all {
    not(terminal(state.attempts.get(p).phase)),
    state' = update(state, p, changePhase(state.attempts.get(p), "Crashed")),
    last' = Crash(p),
  }

  action step = {
    nondet p = PIDS.oneOf()
    nondet choice = 0.to(19).oneOf()
    any {
      all { choice < 18, proceed(p) },
      all { choice == 18, failStep(p) },
      all { choice == 19, crashProcess(p) },
    }
  }

  pure def holds(a: Attempt): bool = a.phase == "Hold" or (a.phase == "Drop" and a.afterDrop == "Hold")
  pure def taking(a: Attempt): bool = Set("Recheck", "Remove", "Recreate", "Write_Taken", "Drop").contains(a.phase)

  val one_owner = PIDS.filter(p => holds(state.attempts.get(p))).size() <= 1
  val owner_file = PIDS.forall(p => not(holds(state.attempts.get(p))) or state.lockFile == p+1)
  val one_takeover = PIDS.filter(p => taking(state.attempts.get(p))).size() <= 1
  val no_leftovers = PIDS.forall(p => {
    val a = state.attempts.get(p)
    val owner = p + 1
    and {
      state.intentFile != owner or taking(a) or a.phase == "Crashed",
      state.lockFile != -owner or Set("Write", "Write_Taken", "Crashed").contains(a.phase),
      state.lockFile != owner or holds(a) or a.phase == "Crashed",
    }
  })
  val safe = one_owner and owner_file and one_takeover and no_leftovers

  val never_taken_over = not(state.taken)
  val never_orphan_conflict = not(PIDS.exists(p =>
    state.intentFile == 4 and state.attempts.get(p).phase == "Intent_Conflict"))
  val never_failed_takeover = not(PIDS.exists(p => {
    val a = state.attempts.get(p)
    a.phase == "Drop" and a.afterDrop == "Failed"
  }))

  run acquireAndReleaseTest = start(0).then(proceed(0)).then(proceed(0)).then(proceed(0))
    .expect(state.lockFile == 0 and state.attempts.get(0).phase == "Released")
}
