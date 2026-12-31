import proofs.extracted.Transport
open Transport

/-- A value reaches argv exactly with both opt-ins, a CLI and the exact version. -/
theorem exposure_needs_consent (mode : UInt8) (ack safe cli exact : Bool) :
    may_expose (choose mode ack safe cli) exact = true ↔
      mode = CLI_LEGACY ∧ ack = true ∧ cli = true ∧ exact = true := by
  simp only [may_expose, choose, Id.run, CLI_LEGACY, pure]
  repeat' split
  all_goals simp_all

/-- Automatic choice never falls back to argv. -/
theorem auto_never_argv (ack safe cli : Bool) : choose AUTO ack safe cli ≠ ARGV := by
  cases ack <;> cases safe <;> cases cli <;> decide

/-- The acknowledgement flag alone changes nothing in automatic mode. -/
theorem ack_ignored_in_auto (safe cli : Bool) : choose AUTO true safe cli = choose AUTO false safe cli := by
  cases safe <;> cases cli <;> decide

theorem unknown_mode_rejected (mode : UInt8) (ack safe cli : Bool) (a : mode ≠ AUTO) (b : mode ≠ CLI_LEGACY) :
    choose mode ack safe cli = UNSUPPORTED := by
  simp_all [choose, Id.run, pure, AUTO, CLI_LEGACY, UNSUPPORTED]

/-- The complete choice, so that the message for every refusal names the real cause. -/
theorem choose_table (mode : UInt8) (ack safe cli : Bool) :
    choose mode ack safe cli =
      if mode = AUTO then (if safe then VALUE_SAFE else if cli then READ_ONLY else UNAVAILABLE)
      else if mode = CLI_LEGACY then (if !ack then ACK_MISSING else if cli then ARGV else UNAVAILABLE)
      else UNSUPPORTED := by
  by_cases a : mode = AUTO
  · subst a; cases ack <;> cases safe <;> cases cli <;> decide
  · by_cases b : mode = CLI_LEGACY
    · subst b; cases ack <;> cases safe <;> cases cli <;> decide
    · rw [unknown_mode_rejected mode ack safe cli a b]; simp [a, b]
