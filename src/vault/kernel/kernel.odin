package vault_kernel

Kdf_Verdict :: enum u8 { Zero, Over_Cap, Bad_Key_Length, Memory_Below_Lanes, Accepted }

@(raven_checked)
kdf_verdict :: proc(time, memory: u32, threads: u8, key_length: u32) -> Kdf_Verdict {
	if time == 0 || memory == 0 || threads == 0 do return .Zero
	if time > 10 || memory > 1048576 || threads > 16 do return .Over_Cap
	if key_length != 32 do return .Bad_Key_Length
	if memory < 8 * u32(threads) do return .Memory_Below_Lanes
	return .Accepted
}

@(raven_checked)
floor_time :: proc(value: u32) -> u32 {
	if value < 3 do return 3
	return value
}

@(raven_checked)
floor_memory :: proc(value: u32) -> u32 {
	if value < 65536 do return 65536
	return value
}

@(raven_checked)
floor_threads :: proc(value: u8) -> u8 {
	if value < 1 do return 1
	return value
}
