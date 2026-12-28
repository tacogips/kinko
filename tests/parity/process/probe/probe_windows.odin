package main

import win "core:sys/windows"

import "../../../../src/process"

foreign import kernel32 "system:kernel32.lib"

foreign kernel32 {
	@(link_name = "SetStdHandle")
	set_std_handle :: proc "stdcall" (kind: win.DWORD, handle: win.HANDLE) -> win.BOOL ---
}

closed_streams :: proc(helper: string, mask: int) -> int {
	kinds := [3]win.DWORD{win.STD_INPUT_HANDLE, win.STD_OUTPUT_HANDLE, win.STD_ERROR_HANDLE}
	for kind, index in kinds {
		if mask & (1 << uint(index)) != 0 && !set_std_handle(kind, nil) do return 3
	}
	a := context.temp_allocator
	child, start := process.start_child(helper, {helper, "exit", "37"}, nil, a, a)
	if start.kind != .None do return 4
	status, wait := process.wait_child(child, a)
	if wait.kind != .None || status.code != 37 do return 5
	return 0
}
