// Exercises every ITF value form that the Odin decoder must handle:
// nested Set[Tuple], Map[str, List[Record]], unit and payload sum variants,
// negative integers, empty collections and integers beyond 64 bits.
module itf_showcase {
  type Item = { id: int, tags: List[str] }
  type Event =
    | Nothing
    | Count(int)
    | Pair((int, str))

  var step: int
  var pairs: Set[(int, str)]
  var index: str -> List[Item]
  var event: Event
  var delta: int
  var big: int
  var empty_set: Set[int]
  var empty_map: str -> int
  var empty_list: List[int]

  action init = all {
    step' = 0,
    pairs' = Set(),
    index' = Map(),
    event' = Nothing,
    delta' = -1,
    big' = 1000000000000000000000000000000,
    empty_set' = Set(),
    empty_map' = Map(),
    empty_list' = List(),
  }

  action step_ = {
    nondet n = Set(-3, -1, 0, 2).oneOf()
    nondet k = Set("a", "b").oneOf()
    all {
      step' = step + 1,
      pairs' = pairs.union(Set((n, k), (n + 1, k))),
      index' = index.put(k, [{ id: n, tags: [k, "t"] }, { id: n + 1, tags: [] }]),
      event' = if (n < 0) Count(n) else if (n == 0) Nothing else Pair((n, k)),
      delta' = n,
      big' = big + 1,
      empty_set' = Set(),
      empty_map' = Map(),
      empty_list' = List(),
    }
  }

  val bounded = step >= 0 and step <= 10
}
