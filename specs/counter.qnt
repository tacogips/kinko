module counter {
  var value: int
  var op: str
  var amount: int
  action init = all { value' = 0, op' = "init", amount' = 0 }
  action step = {
    nondet n = 1.to(5).oneOf()
    any {
      all { op' = "add", amount' = n, value' = if (value + n > 10) 10 else value + n },
      all { op' = "reset", amount' = 0, value' = 0 }
    }
  }
  val safe = value >= 0 and value <= 10
}
