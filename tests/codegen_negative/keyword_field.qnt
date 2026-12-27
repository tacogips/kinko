module keyword_field {
  var s: { map: int }
  var op: str
  action init = all { s' = { map: 1 }, op' = "init" }
}
