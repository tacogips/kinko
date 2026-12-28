module vault_replace {
  type Action = Init | Next | Fail(int) | Crash | PowerLoss
  type State = {
    phase: str,
    target: str,
    staged: str,
    fileSynced: bool,
    dirSynced: bool,
    outcome: str,
    stopped: bool,
  }

  pure val syncFile = true
  pure val syncDirectory = true

  var state: State
  var last: Action

  action init = all {
    state' = {
      phase: "create", target: "old", staged: "absent",
      fileSynced: false, dirSynced: false, outcome: "pending", stopped: false,
    },
    last' = Init,
  }

  pure def advance(s: State): State =
    if (s.phase == "create") { ...s, phase: "half", staged: "empty" }
    else if (s.phase == "half") { ...s, phase: "write", staged: "half" }
    else if (s.phase == "write") { ...s, phase: "sync", staged: "new" }
    else if (s.phase == "sync") { ...s, phase: "close", fileSynced: syncFile }
    else if (s.phase == "close") { ...s, phase: "rename" }
    else if (s.phase == "rename") {
      ...s, phase: "openDir", target: s.staged, staged: "absent",
    }
    else if (s.phase == "openDir") { ...s, phase: "syncDir" }
    else {
      ...s, phase: "done", dirSynced: syncDirectory, outcome: "replaced",
    }

  action recordNext = all {
    not(state.stopped),
    state.phase != "done",
    state' = advance(state),
    last' = Next,
  }

  action recordFailure(which: int): bool = all {
    not(state.stopped),
    state.phase != "done",
    which == 0 or state.phase == "create",
    state' = {
      ...state, phase: "failed", staged: "absent", stopped: true,
      outcome: if (state.target == "new") "unsynced" else "notReplaced",
    },
    last' = Fail(which),
  }

  action recordCrash = all {
    not(state.stopped),
    state.phase != "done",
    state' = { ...state, stopped: true, phase: "crashed" },
    last' = Crash,
  }

  // A rename whose directory was not synced may be lost. If the rename
  // survives without a prior file sync, a reader may instead see torn data.
  action powerLoss = {
    nondet renameSurvives = Set(false, true).oneOf()
    all {
      state.phase != "powerLoss",
      state' = {
        ...state, phase: "powerLoss", staged: "absent", stopped: true,
        target: if (state.target == "old" or (not(state.dirSynced) and not(renameSurvives))) "old"
          else if (state.fileSynced) "new" else "torn",
      },
      last' = PowerLoss,
    }
  }

  action step = {
    nondet choice = 0.to(19).oneOf()
    nondet which = 0.to(1).oneOf()
    any {
      all { choice < 16, recordNext },
      all { choice == 16, recordFailure(which) },
      all { choice == 17, recordCrash },
      all { choice >= 18, powerLoss },
    }
  }

  val whole = state.target == "old" or state.target == "new"
  val honest = and {
    state.outcome != "replaced" or state.target == "new",
    state.outcome != "notReplaced" or state.target == "old",
    state.outcome != "unsynced" or state.phase == "powerLoss" or state.target == "new",
  }
  val clean = state.outcome == "pending" or state.staged == "absent"
  val safe = whole and honest and clean
  val never_unsynced = state.outcome != "unsynced"

  run replacementCompletesTest = init.then(recordNext).then(recordNext).then(recordNext)
    .then(recordNext).then(recordNext).then(recordNext).then(recordNext).then(recordNext)
    .expect(state.outcome == "replaced" and state.dirSynced)
}
