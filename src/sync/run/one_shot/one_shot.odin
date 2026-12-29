package one_shot

// Pure decisions of a one-shot transfer. No imports, no strings, no pointers.

// ---- Sending ----

Sent   :: enum u8 { Not_Started, Unclear, Delivered }
Answer :: enum u8 { Release, Spent, No_Lock, Other_Access, Revoked, Changed }

// What the second, locked look at the vault shows. A step that was not reached is false.
Fresh :: struct { locked, same_access, allowed, same_plan: bool }

// answer decides whether the content may leave. spent: it was released before.
answer :: proc(spent: bool, f: Fresh) -> Answer {
	if spent { return .Spent }
	if !f.locked { return .No_Lock }
	if !f.same_access { return .Other_Access }
	if !f.allowed { return .Revoked }
	if !f.same_plan { return .Changed }
	return .Release
}

// settle turns the report of the provider into what the user is told.
settle :: proc(spent: bool, reported: Sent) -> Sent {
	if !spent { return .Not_Started }
	if reported == .Delivered { return .Delivered }
	return .Unclear
}

// ---- Receiving ----

Turn :: enum u8 { Refuse, Conflict, Preview, Apply }
Got  :: struct { complete, locked, same_access, deletes, writes_back, conflicts, dry_run: bool }

next_turn :: proc(g: Got) -> Turn {
	if !g.complete || !g.locked || !g.same_access { return .Refuse }
	if g.deletes || g.writes_back { return .Refuse }
	if g.conflicts { return .Conflict }
	if g.dry_run { return .Preview }
	return .Apply
}
