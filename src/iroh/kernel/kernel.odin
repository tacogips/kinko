package iroh_kernel

Phase    :: enum u8 { Waiting, Spent, Over }
Look     :: enum u8 { Refuse, Ask }
Vault    :: enum u8 { Same, Revoked, Changed, Failed }
Decision :: enum u8 { Refuse, Release, Stop }
Ending   :: enum u8 { Nothing_Sent, Delivered, Unclear }

look_at :: proc(phase: Phase, same_device, same_send: bool) -> Look {
	if phase == .Waiting && same_device && same_send { return .Ask }
	return .Refuse
}

judge :: proc(phase: Phase, look: Look, vault: Vault) -> Decision {
	if phase != .Waiting || look != .Ask { return .Refuse }
	if vault != .Same { return .Stop }
	return .Release
}

phase_after :: proc(phase: Phase, d: Decision) -> Phase {
	if phase != .Waiting { return phase }
	if d == .Release { return .Spent }
	if d == .Stop { return .Over }
	return phase
}

ending_of :: proc(phase: Phase, confirmed: bool) -> Ending {
	if phase != .Spent { return .Nothing_Sent }
	if confirmed { return .Delivered }
	return .Unclear
}

fits :: proc(at, need, size: u64) -> bool {
	return need <= size && at <= size - need
}
