// Command-line prefixes after command discovery. Root and sync only select a
// child here. Group options, Find, conversions and completion are checked by
// the oracle suite. No transition represents a handler or a vault operation.
module cli_dispatch {
  type Scan = {
    node: str, pending: str, bad: bool, help: bool, closed: bool,
    force: bool, reveal: bool, path: str, env: str, words: List[str],
    childAt: int
  }
  type Result = {
    outcome: str, command: str, force: bool, reveal: bool, path: str, env: str,
    words: List[str]
  }

  pure val emptyScan = {
    node: "root", pending: "", bad: false, help: false, closed: false,
    force: false, reveal: false, path: ".", env: "", words: List(), childAt: -1
  }
  pure val nouns = Set("get", "exec", "sync", "push", "w")
  pure val tokens = nouns.union(Set(
    "--force", "--path", "--path=p", "--reveal", "--env", "--bad", "--help", "--"
  ))

  var scan: Scan
  var result: Result
  var argv: List[str]
  var op: str
  var token: str

  pure def publish(s: Scan): Result = {
    val group = s.node == "root" or s.node == "sync"
    val wrongCount = (s.node == "get" and s.words.length() != 1)
      or (s.node == "push" and s.words.length() != 0)
    val outcome = if (s.bad or s.pending != "") "error"
      else if (s.help or group) "help"
      else if (wrongCount) "error"
      else "run"
    val running = outcome == "run"
    {
      outcome: outcome,
      command: if (running) s.node else "",
      force: running and s.force,
      reveal: running and s.reveal,
      path: if (running) s.path else "",
      env: if (running) s.env else "",
      words: if (running) s.words else List()
    }
  }

  pure def consume(s: Scan, t: str, i: int): Scan =
    if (s.node == "root" or s.node == "sync") { ...s, node: t }
    else if (s.bad) s
    else if (s.closed) { ...s, words: s.words.append(t) }
    else if (s.pending == "path") { ...s, pending: "", path: t }
    else if (s.pending == "env") { ...s, pending: "", env: t }
    else if (t == "--") {
      ...s, closed: true, childAt: if (s.node == "exec") i + 1 else -1
    }
    else if (t == "--force") { ...s, force: true }
    else if (t == "--path") { ...s, pending: "path" }
    else if (t == "--path=p") { ...s, path: "p" }
    else if (t == "--help") { ...s, help: true }
    else if (t == "--env" and s.node == "exec") { ...s, pending: "env" }
    else if (t == "--reveal" and s.node == "get") { ...s, reveal: true }
    else if (nouns.contains(t)) {
      ...s,
      closed: s.node == "exec",
      childAt: if (s.node == "exec" and s.childAt < 0) i else s.childAt,
      words: s.words.append(t)
    }
    else { ...s, bad: true }

  action init = all {
    scan' = emptyScan,
    result' = publish(emptyScan),
    argv' = List(),
    op' = "init",
    token' = ""
  }

  action add(t: str): bool = {
    val after = consume(scan, t, argv.length())
    all {
      argv' = argv.append(t),
      scan' = after,
      result' = publish(after),
      op' = "append",
      token' = t
    }
  }

  action step = any {
    {
      nondet t = (if (scan.node == "root") Set("get", "exec", "sync")
        else if (scan.node == "sync") Set("push")
        else tokens).oneOf()
      all { argv.length() < 6, add(t) }
    },
    all {
      argv.length() == 6,
      argv' = argv,
      scan' = scan,
      result' = result,
      op' = "idle",
      token' = ""
    }
  }

  val quiet = result.outcome != "run" implies (
    result.command == "" and not(result.force) and not(result.reveal)
      and result.path == "" and result.env == "" and result.words.length() == 0
  )
  val verbatim = result.command == "exec" implies (
    if (scan.childAt < 0) result.words.length() == 0
    else result.words == argv.slice(scan.childAt, argv.length())
  )

  // Independently scan the words before the child boundary. A word taken
  // as a value for --path or --env cannot set force.
  pure def hasForce(prefix: List[str]): bool =
    prefix.foldl({ consumes: false, seen: false }, (state, word) =>
      if (state.consumes) { ...state, consumes: false }
      else {
        consumes: Set("--path", "--env").contains(word),
        seen: state.seen or word == "--force"
      }
    ).seen

  val noChildForce = result.command == "exec" implies
    (result.force == hasForce(argv.slice(1, if (scan.childAt < 0) argv.length() else scan.childAt)))
  val safe = quiet and verbatim and noChildForce

  val neverExecChild = result.command != "exec" or result.words.length() == 0
  val neverFlagError = result.outcome != "error"
}

module cli_dispatch_regression {
  import cli_dispatch.*

  run childTailTest = init
    .then(add("exec"))
    .then(add("w"))
    .then(add("--force"))
    .expect(safe and result.command == "exec" and result.words == List("w", "--force"))

  run quietHelpTest = init
    .then(add("get"))
    .then(add("--force"))
    .then(add("--help"))
    .expect(safe and result.outcome == "help" and not(result.force))
}
