// Calls of the bws client: consent, warning, environment directory, child and outcome.
module bws_call {
  type Op = Read | Write | Delete
  type Child = Absent | Alive | Reaped
  type Trouble = Nothing | Timeout | Too_Large | Io // the failures of the capture kernel
  type Result = Pending | Refused | Good | Failed | Timed_Out | Bad_Response

  var event: str       // last action with its input, for the replay
  var legacy: bool     // cli-legacy with its acknowledgement
  var exact: bool      // inspected version is 2.0.0
  var op: Op
  var active: bool
  var warnings: int
  var directory: bool  // the private environment directory exists
  var child: Child
  var streams_open: bool
  var status_ok: bool
  var failing: Trouble
  var kills: int       // signals sent in this call
  var result: Result
  var ambiguous: bool
  var exposed: bool    // some child had a value in argv
  var bad_kill: bool   // a signal went to a process ID that was given back
  var calls: int
  var repeat_write: bool
  var cut: bool        // the call ended while a stream was open

  val MAX_CALLS = 3

  // What the client reports for a child that is gone.
  pure def outcome(o: Op, f: Trouble, ok: bool, json_ok: bool): Result =
    if (f == Timeout) Timed_Out
    else if (f != Nothing) { if (o == Read) Failed else Bad_Response }
    else if (not(ok)) Failed
    else if (json_ok or o == Delete) Good
    else Bad_Response

  action configure(l: bool, e: bool): bool = all {
    legacy' = l, exact' = e,
    event' = "init",
    op' = Read, active' = false, warnings' = 0, directory' = false, child' = Absent,
    streams_open' = false, status_ok' = false, failing' = Nothing, kills' = 0, result' = Pending,
    ambiguous' = false, exposed' = false, bad_kill' = false, calls' = 0, cut' = false, repeat_write' = false,
  }

  action init = {
    nondet l = Set(true, false).oneOf()
    nondet e = Set(true, false).oneOf()
    configure(l, e)
  }

  action keep_config = all { legacy' = legacy, exact' = exact }

  action begin(o: Op): bool = all {
    not(active), calls < MAX_CALLS,
    keep_config, op' = o, calls' = calls + 1, event' = "begin", kills' = 0,
    streams_open' = false, status_ok' = false, failing' = Nothing, child' = Absent,
    repeat_write' = (o == Write and warnings == 1),
    ambiguous' = false, exposed' = exposed, bad_kill' = bad_kill, cut' = false,
    if (o == Write and not(legacy and exact)) all {
      active' = false, result' = Refused, warnings' = warnings, directory' = false,
    } else all {
      active' = true, result' = Pending, directory' = true,
      warnings' = if (o == Write and warnings == 0) 1 else warnings,
    }
  }

  action finish(e: str, r: Result): bool = all {
    event' = e, active' = false, result' = r, directory' = false, repeat_write' = repeat_write,
    ambiguous' = (op != Read and (r == Timed_Out or r == Bad_Response)),
    keep_config, op' = op, calls' = calls, warnings' = warnings, kills' = kills,
    exposed' = exposed, bad_kill' = bad_kill, cut' = streams_open,
    child' = child, streams_open' = false, status_ok' = status_ok, failing' = failing,
  }

  action start_fails = all { active, child == Absent, finish("start_fails", Failed) }

  action running(e: str, c: Child, s: bool, ok: bool, f: Trouble, k: int, x: bool, b: bool): bool = all {
    event' = e, child' = c, streams_open' = s, status_ok' = ok, failing' = f, kills' = k,
    exposed' = x, bad_kill' = b,
    active' = active, result' = result, directory' = directory, ambiguous' = ambiguous,
    keep_config, op' = op, calls' = calls, warnings' = warnings, cut' = cut, repeat_write' = repeat_write,
  }

  action start = all {
    active, child == Absent,
    running("start", Alive, true, false, Nothing, kills, exposed or op == Write, bad_kill),
  }
  action close_streams = all {
    active, child != Absent, streams_open, failing == Nothing,
    running("close_streams", child, false, status_ok, failing, kills, exposed, bad_kill),
  }
  // The real call sees the exit at the next waitpid, also at the one before a failure is recorded.
  action exit(ok: bool): bool = all {
    active, child == Alive, failing == Nothing,
    running(if (ok) "exit_good" else "exit_bad", Reaped, streams_open, ok, failing, kills, exposed, bad_kill),
  }
  // An open stream can outlive the child, and a child its streams. Only a deadline is possible in the latter case.
  action trouble(f: Trouble): bool = all {
    active, child != Absent, failing == Nothing,
    if (f == Timeout) (child == Alive or streams_open) else streams_open,
    running(if (f == Timeout) "deadline" else if (f == Too_Large) "too_large" else "read_error",
      child, streams_open, status_ok, f, kills, exposed, bad_kill),
  }
  action kill_and_reap = all {
    active, failing != Nothing, child == Alive,
    running("kill_and_reap", Reaped, streams_open, false, failing, kills + 1, exposed, bad_kill or child != Alive),
  }
  action complete(json_ok: bool): bool = all {
    active, child == Reaped,
    failing != Nothing or not(streams_open),
    finish(if (json_ok) "complete_good" else "complete_bad", outcome(op, failing, status_ok, json_ok)),
  }

  action step = any {
    nondet o = Set(Read, Write, Delete).oneOf()
    begin(o),
    start_fails, start, close_streams, kill_and_reap,
    nondet ok = Set(true, false).oneOf()
    any { exit(ok), complete(ok) },
    nondet f = Set(Timeout, Too_Large, Io).oneOf()
    trouble(f),
  }

  val ended = not(active) and child == Reaped // a call that had a child

  val consent = exposed implies (legacy and exact and warnings == 1)
  val one_warning = warnings <= 1
  val nothing_left = not(active) implies (not(directory) and child != Alive)
  val kill_owned = not(bad_kill) and kills <= 1 and (kills == 1 implies failing != Nothing)
  val complete_success = result == Good implies (status_ok and not(cut) and failing == Nothing)
  val timeout_reported = ended implies (failing == Timeout iff result == Timed_Out)
  // Unclear exactly if a mutating child ran and neither a good answer nor a failing exit status is known.
  val ambiguity = not(active) implies
    (ambiguous iff (op != Read and child == Reaped and result != Good and (failing != Nothing or status_ok)))
  val refused_early = result == Refused implies child == Absent
  val safe = and {
    consent, one_warning, nothing_left, kill_owned, complete_success,
    timeout_reported, ambiguity, refused_early,
  }

  // Witnesses: each must be violated by a run.
  val never_exposed = not(exposed)
  val never_ambiguous = not(ambiguous)
  val never_held_pipe = not(result == Timed_Out and status_ok and kills == 0)
  val never_lost_answer = not(op == Write and ended and failing == Too_Large and ambiguous)
  val never_second_write = not(repeat_write and warnings == 1 and result == Good)
}

module bws_call_regression {
  import bws_call.*

  run pipeOutlivesChildTest = configure(false, true)
    .then(begin(Read))
    .then(start)
    .then(exit(true))
    .then(trouble(Timeout))
    .then(complete(true))
    .expect(safe and result == Timed_Out and kills == 0 and cut)

  run mutationIsUnclearTest = configure(true, true)
    .then(begin(Write))
    .then(start)
    .then(trouble(Too_Large))
    .then(kill_and_reap)
    .then(complete(false))
    .expect(safe and exposed and ambiguous and result == Bad_Response and warnings == 1)

  run exactVersionGatesMutationTest = configure(true, false)
    .then(begin(Write))
    .expect(safe and result == Refused and child == Absent and warnings == 0)
}
