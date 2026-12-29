// One send that waits for its device. The kernel is extracted from src/iroh/kernel.
module iroh_send {
  import iroh_kernel.* from "./extracted/iroh_kernel"

  type Conn = { dev: str, send: int }               // send 1 is this send, 0 an old one
  type Got = { dev: str, send: int, listed: str, drift: bool, busy: bool }
  type Step = { op: str, dev: str, send: int, reply: str }
  val NONE: Conn = { dev: "", send: 0 }

  var phase: Phase
  var peer: Conn        // greeted, not yet answered. Kept by the helper
  var named: str        // device under the name: "A", "C" or ""
  var drift: bool       // a selected secret differs from the preview
  var busy: bool        // another process holds the mutation lock
  var result: str       // "" while running
  var got: Set[Got]     // who got content, and what the vault said then
  var releases: int
  var told: Set[str]    // devices that got more than a refusal
  var refused: bool     // some connection was refused
  var refused_ok: bool  // each refusal of a waiting send left it waiting
  var moved: bool       // the name meant C at some time
  var last: Step

  action init = all {
    phase' = Phase_Waiting, peer' = NONE, named' = "A", drift' = false, busy' = false, result' = "",
    got' = Set(), releases' = 0, told' = Set(), refused' = false, refused_ok' = true, moved' = false,
    last' = { op: "init", dev: "", send: 0, reply: "" },
  }

  action note(op: str, dev: str, send: int, reply: str): bool =
    last' = { op: op, dev: dev, send: send, reply: reply }
  action keep_vault = all { named' = named, drift' = drift, busy' = busy, moved' = moved }
  action keep_send = all {
    phase' = phase, result' = result, got' = got, releases' = releases, told' = told,
    refused' = refused, refused_ok' = refused_ok,
  }

  // After a release the helper reports no connection any more.
  action arrive_as(dev: str, send: int): bool = all {
    result == "", phase == Phase_Waiting, peer == NONE, peer' = { dev: dev, send: send },
    keep_vault, keep_send, note("arrive", dev, send, ""),
  }
  action arrive = {
    nondet dev = Set("A", "B").oneOf()
    nondet send = Set(0, 1).oneOf()
    arrive_as(dev, send)
  }
  // A connection closes before the helper has reported it.
  action leave = all { result == "", peer != NONE, peer' = NONE, keep_vault, keep_send,
    note("leave", peer.dev, peer.send, "") }

  // Order of the checks as in commit: lock, permission, content.
  val vault = if (busy) Vault_Failed else if (named != "A") Vault_Revoked
    else if (drift) Vault_Changed else Vault_Same
  pure def reply(d: Decision): str =
    if (d == Decision_Release) "release" else if (d == Decision_Stop) "stop" else "refuse"

  // The helper reports the connection and kinko answers: commit, release, content and done
  // are one step, because kinko holds the mutation lock from commit to done.
  action answer = {
    val d = judge(phase, look_at(phase, peer.dev == "A", peer.send == 1).ret, vault).ret
    val after_it = phase_after(phase, d).ret
    all {
      result == "", peer != NONE, phase' = after_it, peer' = NONE, keep_vault,
      result' = if (d == Decision_Stop) "nothing" else result,
      got' = if (d == Decision_Release)
        got.union(Set({ dev: peer.dev, send: peer.send, listed: named, drift: drift, busy: busy })) else got,
      releases' = if (d == Decision_Release) releases + 1 else releases,
      told' = if (d == Decision_Release) told.union(Set(peer.dev)) else told,
      refused' = (refused or d == Decision_Refuse),
      refused_ok' = (refused_ok and (d != Decision_Refuse or releases > 0 or after_it == Phase_Waiting)),
      note("answer", peer.dev, peer.send, reply(d)),
    }
  }

  // Other processes change the vault, each through the mutation lock.
  action can_edit = all { result == "", not(busy), peer' = peer, keep_send, busy' = busy }
  action revoke_name = all {
    named != "", named' = "", drift' = drift, moved' = moved, note("revoke", "", 0, ""),
  }
  action allow_name(dev: str): bool = all {
    named == "", named' = dev, drift' = drift, moved' = (moved or dev == "C"), note("allow", dev, 0, ""),
  }
  action edit_value = all { named' = named, drift' = not(drift), moved' = moved, note("edit", "", 0, "") }
  action edit_vault = all { can_edit, any { revoke_name, allow_name("C"), allow_name("A"), edit_value } }
  action lock_vault = all { result == "", peer' = peer, keep_send, named' = named, drift' = drift, moved' = moved,
    busy' = not(busy), note(if (busy) "free" else "block", "", 0, "") }

  action finish_as(how: str): bool = {
    val e = ending_of(phase, how == "confirm").ret
    all {
      result == "", how != "confirm" or phase == Phase_Spent,
      result' = if (e == Ending_Nothing_Sent) "nothing" else if (e == Ending_Delivered) "delivered" else "unclear",
      phase' = phase, peer' = NONE, got' = got, releases' = releases, told' = told,
      refused' = refused, refused_ok' = refused_ok, keep_vault, note(how, "", 0, ""),
    }
  }
  action finish = {
    nondet how = Set("confirm", "lost", "timeout").oneOf()
    finish_as(how)
  }

  action step = any { arrive, leave, answer, edit_vault, lock_vault, finish }

  val only_the_device = got.forall(g => g.dev == "A" and g.send == 1)
  val once = releases <= 1
  val listed_and_shown = got.forall(g => g.listed == "A" and not(g.drift) and not(g.busy))
  val refused_learn_nothing = told.subseteq(Set("A"))
  val refusal_keeps_send = refused_ok
  val honest = and {
    result == "nothing" implies releases == 0,
    (result == "delivered" or result == "unclear") implies releases > 0,
  }
  val safe = and { only_the_device, once, listed_and_shown, refused_learn_nothing, refusal_keeps_send, honest }

  // Must be violated.
  val never_delivered = result != "delivered"
  val never_after_refusal = not(refused and result == "delivered")
  val never_unclear = result != "unclear"
  val never_stopped = last.reply != "stop"
  val never_relisted = not(moved and named == "A" and releases == 1)
}

// Exercise a refusal and a queued device whose name is restored before the answer.
module iroh_send_regression {
  import iroh_send.* from "./iroh_send"

  import iroh_kernel.* from "./extracted/iroh_kernel"

  action revoke_pending = all { can_edit, revoke_name }
  action allow_pending(dev: str): bool = all { can_edit, allow_name(dev) }

  run refusedThenDeliveredTest = init
    .then(arrive_as("B", 1))
    .then(answer)
    .expect(last.reply == "refuse" and phase == Phase_Waiting and releases == 0 and safe)
    .then(arrive_as("A", 1))
    .then(revoke_pending)
    .then(allow_pending("C"))
    .then(revoke_pending)
    .then(allow_pending("A"))
    .then(answer)
    .expect(last.reply == "release" and phase == Phase_Spent and releases == 1 and safe)
    .then(finish_as("confirm"))
    .expect(last.op == "confirm" and result == "delivered" and safe)
}
