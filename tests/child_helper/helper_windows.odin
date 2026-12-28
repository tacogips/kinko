package main

import "core:c"
import "core:os"
import win "core:sys/windows"

STD_HANDLES := [?]win.DWORD{win.STD_INPUT_HANDLE, win.STD_OUTPUT_HANDLE, win.STD_ERROR_HANDLE}

fd_open :: proc(fd: int) -> bool {
	if fd < 0 || fd >= len(STD_HANDLES) do return false
	handle := win.GetStdHandle(STD_HANDLES[fd])
	flags: win.DWORD
	return handle != nil && handle != win.INVALID_HANDLE_VALUE && bool(win.GetHandleInformation(handle, &flags))
}

close_standard :: proc(fd: int) { win.CloseHandle(win.GetStdHandle(STD_HANDLES[fd])) }

foreign import crt "system:msvcrt.lib"

foreign crt {
	@(link_name = "raise")
	crt_raise :: proc "c" (signal: c.int) -> c.int ---
}

raise_signal :: proc(n: int) {
	crt_raise(c.int(n))
	os.exit(2)
}
