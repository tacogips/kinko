package cli

import "core:mem"
import win "core:sys/windows"

import "../app"
import "../fault"

getwd :: proc(_: ^app.Environment, allocator: mem.Allocator) -> (string, string, fault.Error) {
	capacity: win.DWORD = 260
	for {
		buffer, err := make([]u16, int(capacity), allocator)
		if err != nil do return "", "", fault.out_of_memory()
		count := win.GetCurrentDirectoryW(capacity, raw_data(buffer))
		code := win.GetLastError()
		if count > 0 && count < capacity {
			cwd, alloc_err := win.utf16_to_utf8_alloc(buffer[:count], allocator)
			delete(buffer, allocator)
			if alloc_err != nil do return "", "", fault.out_of_memory()
			return cwd, "", {}
		}
		delete(buffer, allocator)
		if count == 0 do return wd_error("getwd", i32(code), allocator)
		capacity = count
	}
}
