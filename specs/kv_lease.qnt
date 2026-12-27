// Bounded key-value store with logical-clock leases.
//
// A key is live while clock < expires_at. Tick advances the clock and evicts
// every key whose lease has ended, including keys with expires_at == clock.
// `last` records the action that produced each state so a typed driver can
// decode it from the trace.
module kv_lease {
  type Lease = { value: int, expires_at: int }
  type Action =
    | Init
    | Put({ k: str, v: int, ttl: int })
    | Delete(str)
    | Tick(int)

  val CAPACITY = 2
  val MAX_CLOCK = 6
  val KEYS = Set("a", "b", "c")

  var store: str -> Lease
  var active: Set[str]
  var clock: int
  var last: Action

  action init = all {
    store' = Map(),
    active' = Set(),
    clock' = 0,
    last' = Init,
  }

  action do_put(k: str, v: int, ttl: int): bool = all {
    ttl >= 1,
    store.keys().contains(k) or store.keys().size() < CAPACITY,
    store' = store.put(k, { value: v, expires_at: clock + ttl }),
    active' = store.keys().union(Set(k)),
    clock' = clock,
    last' = Put({ k: k, v: v, ttl: ttl }),
  }

  action do_delete(k: str): bool = all {
    store.keys().contains(k),
    store' = store.keys().exclude(Set(k)).mapBy(x => store.get(x)),
    active' = store.keys().exclude(Set(k)),
    clock' = clock,
    last' = Delete(k),
  }

  action do_tick(dt: int): bool = {
    val now = clock + dt
    val live = store.keys().filter(x => store.get(x).expires_at > now)
    all {
      now <= MAX_CLOCK,
      clock' = now,
      store' = live.mapBy(x => store.get(x)),
      active' = live,
      last' = Tick(dt),
    }
  }

  action step = {
    nondet k = KEYS.oneOf()
    nondet v = 0.to(2).oneOf()
    nondet ttl = 1.to(3).oneOf()
    nondet dt = 1.to(2).oneOf()
    any {
      do_put(k, v, ttl),
      do_delete(k),
      do_tick(dt),
    }
  }

  // Independent of the transition definitions above.
  val safe = and {
    active == store.keys(),
    store.keys().size() <= CAPACITY,
    store.keys().forall(k => store.get(k).expires_at > clock),
    clock >= 0 and clock <= MAX_CLOCK,
  }
}
