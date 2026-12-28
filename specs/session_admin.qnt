// Sessions, revocation and password change with faults. Every action is one
// command, except `race`, which runs a password change inside an unlock.
module session_admin {
  type Token = { live: bool, gen: int, wrap: int, permanent: bool, exp: int }
  type Ghost = { pw: int, deadline: int }
  const EXPIRY_SLACK: int     // 0. Mutant 1 accepts the token at its expiry.
  const ROTATE: bool          // true. Mutant 2 keeps the session key.
  const UNDO_SYNC: bool       // true. Mutant 3 reports "unchanged" without undo (Go).
  const RELOCK: bool          // true. Mutant 4 asks for the password before locking.

  pure val GENS = 0.to(5)
  pure val NONE: Token = { live: false, gen: 0, wrap: 0, permanent: false, exp: 0 }
  pure val FAULTS = Set("none", "sync", "sync_twice", "revoke", "revoke_twice", "token")

  var gen: int
  var pw: int
  var token: Token
  var ghost: Ghost
  var wraps: int -> int
  var now: int
  var fresh: int
  var op: str
  var arg: { guess: int, ttl: int, fault: str }
  var result: str
  var before: int

  def opens(t: Token, g: int, w: int -> int, n: int): bool = and {
    t.live, t.gen == g, t.permanent or n < t.exp + EXPIRY_SLACK,
    t.wrap != 0, w.get(g) == t.wrap,
  }
  val authorized = opens(token, gen, wraps, now)
  // A status read that finds a correctly signed but expired token removes it and its wrap key.
  val stale = and {
    token.live, token.gen == gen, not(token.permanent), now >= token.exp + EXPIRY_SLACK,
  }

  action record(o: str, g: int, ttl: int, f: str, r: str): bool = all {
    op' = o, arg' = { guess: g, ttl: ttl, fault: f }, result' = r, before' = pw,
  }
  action init = all {
    gen' = 0, pw' = 0, token' = NONE, ghost' = { pw: 0, deadline: 0 },
    wraps' = GENS.mapBy(_ => 0), now' = 0, fresh' = 1, op' = "init",
    arg' = { guess: 0, ttl: 0, fault: "none" }, result' = "", before' = 0,
  }
  // ttl 0 means permanent.
  def mint(g: int, w: int, ttl: int): Token =
    { live: true, gen: g, wrap: w, permanent: ttl == 0, exp: if (ttl == 0) 0 else now + ttl }
  action unlock(guess: int, ttl: int): bool = {
    // The first status read clears a stale token, whatever the password. RELOCK clears a valid one.
    val cleared = stale or (RELOCK and authorized)
    val w0 = if (cleared) wraps.set(gen, 0) else wraps
    val key = if (w0.get(gen) != 0) w0.get(gen) else fresh
    if (guess == pw) all {
      token' = mint(gen, key, ttl), ghost' = { pw: pw, deadline: now + ttl },
      wraps' = w0.set(gen, key), fresh' = if (key == fresh) fresh + 1 else fresh,
      gen' = gen, pw' = pw, now' = now, record("unlock", guess, ttl, "none", "unlocked"),
    } else all {
      token' = if (cleared) NONE else token, wraps' = w0,
      fresh' = fresh, ghost' = ghost, gen' = gen, pw' = pw, now' = now,
      record("unlock", guess, ttl, "none", "auth"),
    }
  }
  action lock(f: str): bool = all {
    token' = NONE, wraps' = if (f == "revoke") wraps else wraps.set(gen, 0),
    ghost' = ghost, fresh' = fresh, gen' = gen, pw' = pw, now' = now,
    record("lock", 0, 0, f, "locked"),
  }
  action status = all {
    token' = if (stale) NONE else token, wraps' = if (stale) wraps.set(gen, 0) else wraps,
    ghost' = ghost, fresh' = fresh, gen' = gen, pw' = pw, now' = now,
    record("status", 0, 0, "none", if (authorized) "unlocked" else "locked"),
  }
  action tick = all {
    now < 4, now' = now + 1, token' = token, wraps' = wraps, ghost' = ghost,
    fresh' = fresh, gen' = gen, pw' = pw, record("tick", 0, 0, "none", ""),
  }
  // Another program removes the keychain item, or the token is altered.
  action damage(f: str): bool = all {
    token' = if (f == "tamper") { ...token, gen: -1 } else token,
    wraps' = if (f == "lose") wraps.set(gen, 0) else wraps,
    ghost' = ghost, fresh' = fresh, gen' = gen, pw' = pw, now' = now,
    record("damage", 0, 0, f, ""),
  }
  action change(guess: int, f: str): bool = {
    val g1 = if (ROTATE) gen + 1 else gen
    val keeps = or { f == "sync" and UNDO_SYNC, f == "revoke", f == "token" }
    val told = if (guess != pw) "auth"
      else if (f == "none") "changed"
      else if (keeps or f == "sync") "unchanged" else "unknown"
    val moved = guess == pw and not(keeps)
    all {
      gen < 5, record("change", guess, 0, f, told),
      pw' = if (moved) pw + 1 else pw, gen' = if (moved) g1 else gen,
      wraps' = if (guess == pw and f.in(Set("none", "token"))) wraps.set(gen, 0) else wraps,
      token' = if (guess == pw and f == "none") NONE else token,
      ghost' = ghost, now' = now, fresh' = fresh,
    }
  }
  // The change runs after unlock has checked the password and before it reads the wrap key.
  // It deletes that key, so unlock creates a new one under the old account name.
  action race(ttl: int): bool = all {
    gen < 5, not(authorized),
    pw' = pw + 1, gen' = if (ROTATE) gen + 1 else gen, token' = mint(gen, fresh, ttl),
    wraps' = wraps.set(gen, fresh), ghost' = { pw: pw, deadline: now + ttl },
    now' = now, fresh' = fresh + 1, record("race", pw, ttl, "none", "locked"),
  }
  action step = {
    nondet guess = Set(pw, pw + 7).oneOf()
    nondet ttl = Set(0, 1, 2).oneOf()
    nondet f = FAULTS.oneOf()
    nondet lf = Set("none", "revoke").oneOf()
    nondet d = Set("tamper", "lose").oneOf()
    any { unlock(guess, ttl), lock(lf), status, tick, damage(d), change(guess, f), race(ttl) }
  }

  // Deterministic trace covering expiry, failed refresh, race and commit faults.
  action replay_regression = all {
    op != "damage",
    if (op == "init") unlock(pw, 1)
    else if (op == "unlock" and arg.ttl == 1 and result == "unlocked") tick
    else if (op == "tick") unlock(pw + 7, 1)
    else if (op == "unlock" and arg.ttl == 1) unlock(pw, 0)
    else if (op == "unlock" and result == "unlocked" and gen == 0) unlock(pw + 7, 0)
    else if (op == "unlock" and result == "auth") race(1)
    else if (op == "race") lock("revoke")
    else if (op == "lock") change(pw, "sync")
    else if (op == "change" and arg.fault == "sync") change(pw, "sync_twice")
    else if (op == "change" and arg.fault == "sync_twice") change(pw, "revoke")
    else if (op == "change" and arg.fault == "revoke") change(pw, "revoke_twice")
    else if (op == "change" and arg.fault == "revoke_twice") unlock(pw, 0)
    else if (op == "unlock") change(pw, "token")
    else if (op == "change" and arg.fault == "token") change(pw, "none")
    else damage("lose"),
  }

  // Exhaustive checking bounds the generations, keys and clock.
  action short_step = all { gen < 2, fresh < 4, now < 3, step }

  // Invariants use the ghost record of the password and deadline at mint time.
  val current_password_only = authorized implies ghost.pw == pw
  val inside_deadline = (authorized and not(token.permanent)) implies now < ghost.deadline
  val lock_revokes = op == "lock" implies not(authorized)
  val failed_refresh_locks = (op == "unlock" and result == "auth") implies not(authorized)
  val honest_change = and {
    result == "changed" implies (pw == before + 1 and not(authorized)),
    result.in(Set("unchanged", "auth")) implies pw == before,
  }
  val safe = and { current_password_only, inside_deadline, lock_revokes, failed_refresh_locks, honest_change }
  // Witnesses: each must be violated.
  val never_authorized_after_change = not(authorized and pw > 0)
  val never_expired_live = not(token.live and not(token.permanent) and now >= token.exp and token.gen == gen)
  val never_orphan = not(gen > 0 and wraps.get(gen - 1) != 0 and token.live and token.gen == gen - 1)
  val never_unknown = result != "unknown"
}
module session_ok { import session_admin(EXPIRY_SLACK = 0, ROTATE = true, UNDO_SYNC = true, RELOCK = true).* }
module mutant_expiry { import session_admin(EXPIRY_SLACK = 1, ROTATE = true, UNDO_SYNC = true, RELOCK = true).* }
module mutant_rotate { import session_admin(EXPIRY_SLACK = 0, ROTATE = false, UNDO_SYNC = true, RELOCK = true).* }
module mutant_go_sync { import session_admin(EXPIRY_SLACK = 0, ROTATE = true, UNDO_SYNC = false, RELOCK = true).* }
module mutant_relock { import session_admin(EXPIRY_SLACK = 0, ROTATE = true, UNDO_SYNC = true, RELOCK = false).* }
// The first status read of unlock clears an expired session, also before a wrong password.
module session_regression {
  import session_admin(EXPIRY_SLACK = 0, ROTATE = true, UNDO_SYNC = true, RELOCK = true).*
  run expiredThenWrongPasswordTest = init.then(unlock(0, 1)).then(tick).then(unlock(7, 1))
    .expect(and { result == "auth", not(token.live), wraps.get(0) == 0 })
  run raceLeavesOrphanTest = init.then(unlock(0, 1)).then(tick).then(race(1))
    .expect(and { result == "locked", gen == 1, token.gen == 0, wraps.get(0) == token.wrap, not(authorized) })
}
