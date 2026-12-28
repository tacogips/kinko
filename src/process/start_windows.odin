package process

import "core:mem"
import win "core:sys/windows"

import "../fault"
import "../gostd"

@(private)
HANDLE_LIST :: 0x0002_0002

@(private)
valid_handle :: proc(h: win.HANDLE) -> bool { return h != nil && h != win.INVALID_HANDLE_VALUE }

@(private)
close_handle :: proc(h: win.HANDLE) {
	if valid_handle(h) do win.CloseHandle(h)
}

@(private)
free_wide :: proc(s: []u16, secret: mem.Allocator) {
	wipe((cast([^]byte)raw_data(s))[:len(s) * size_of(u16)])
	delete(s, secret)
}

@(private)
create_windows :: proc(path: string, argv, env: []string, std: [3]win.HANDLE, secret: mem.Allocator) -> (win.HANDLE, win.DWORD) {
	native, path_err := windows_wide(path, secret)
	if path_err != nil do return nil, win.ERROR_NOT_ENOUGH_MEMORY
	defer free_wide(native, secret)
	line, line_err := windows_command_line(argv, secret)
	if line_err != nil do return nil, win.ERROR_NOT_ENOUGH_MEMORY
	defer free_wide(line, secret)
	block, env_err := windows_env_block(env, secret)
	if env_err != nil do return nil, win.ERROR_NOT_ENOUGH_MEMORY
	defer free_wide(block, secret)
	handles: [3]win.HANDLE
	count := 0
	for handle in std {
		if !valid_handle(handle) do continue
		handles[count] = handle
		count += 1
	}
	flags := win.DWORD(win.CREATE_UNICODE_ENVIRONMENT)
	if count == 0 {
		plain := win.STARTUPINFOW{cb = size_of(win.STARTUPINFOW)}
		return launch_windows(native, line, block, false, flags, &plain)
	}
	info := win.STARTUPINFOEXW{
		StartupInfo = {
			cb = size_of(win.STARTUPINFOEXW),
			dwFlags = win.STARTF_USESTDHANDLES,
			hStdInput = std[0], hStdOutput = std[1], hStdError = std[2],
		},
	}
	size: win.SIZE_T
	win.InitializeProcThreadAttributeList(nil, 1, 0, &size)
	if size == 0 do return nil, win.GetLastError()
	words := size / size_of(uintptr) + win.SIZE_T(size % size_of(uintptr) != 0)
	if words > win.SIZE_T(max(int)) / size_of(uintptr) do return nil, win.ERROR_NOT_ENOUGH_MEMORY
	attributes, err := make([]uintptr, int(words), secret)
	if err != nil do return nil, win.ERROR_NOT_ENOUGH_MEMORY
	defer delete(attributes, secret)
	info.lpAttributeList = cast(win.LPPROC_THREAD_ATTRIBUTE_LIST)raw_data(attributes)
	if !win.InitializeProcThreadAttributeList(info.lpAttributeList, 1, 0, &size) do return nil, win.GetLastError()
	defer win.DeleteProcThreadAttributeList(info.lpAttributeList)
	if !win.UpdateProcThreadAttribute(info.lpAttributeList, 0, HANDLE_LIST, raw_data(handles[:]), win.SIZE_T(count * size_of(win.HANDLE)), nil, nil) {
		return nil, win.GetLastError()
	}
	return launch_windows(native, line, block, true, flags | win.EXTENDED_STARTUPINFO_PRESENT, &info.StartupInfo)
}

@(private)
launch_windows :: proc(native, line, block: []u16, inherit: win.BOOL, flags: win.DWORD, info: ^win.STARTUPINFOW) -> (win.HANDLE, win.DWORD) {
	proc_info: win.PROCESS_INFORMATION
	if !win.CreateProcessW(cstring16(raw_data(native)), cstring16(raw_data(line)), nil, nil, inherit, flags, raw_data(block), nil, info, &proc_info) {
		return nil, win.GetLastError()
	}
	close_handle(proc_info.hThread)
	return proc_info.hProcess, 0
}

@(private)
windows_start_error :: proc(path: string, code: win.DWORD, allocator: mem.Allocator) -> fault.Error {
	buffer: [1024]byte
	return start_error(path, gostd.errno_text(i32(code), buffer[:]), allocator)
}

start_child :: proc(path: string, argv, env: []string, secret, allocator: mem.Allocator) -> (Child, fault.Error) {
	if err := validate_start(path, argv, env, allocator); err.kind != .None do return {}, err
	std: [3]win.HANDLE
	defer for handle in std do close_handle(handle)
	current := win.GetCurrentProcess()
	kinds := [3]win.DWORD{win.STD_INPUT_HANDLE, win.STD_OUTPUT_HANDLE, win.STD_ERROR_HANDLE}
	for kind, i in kinds {
		handle := win.GetStdHandle(kind)
		if !valid_handle(handle) do continue
		if !win.DuplicateHandle(current, handle, current, &std[i], 0, true, win.DUPLICATE_SAME_ACCESS) {
			return {}, windows_start_error(path, win.GetLastError(), allocator)
		}
	}
	proc_handle, code := create_windows(path, argv, env, std, secret)
	if code != 0 do return {}, windows_start_error(path, code, allocator)
	return {uintptr(proc_handle)}, {}
}

@(private)
wait_windows :: proc(handle: win.HANDLE, ms: win.DWORD) -> (exited: bool, exit_code: int, operation: string, error: win.DWORD) {
	switch win.WaitForSingleObject(handle, ms) {
	case win.WAIT_OBJECT_0:
		code: win.DWORD
		if !win.GetExitCodeProcess(handle, &code) do return true, 0, "GetExitCodeProcess: ", win.GetLastError()
		return true, int(code), "", 0
	case win.WAIT_TIMEOUT:
		return false, 0, "", 0
	case:
		return false, 0, "WaitForSingleObject: ", win.GetLastError()
	}
}

wait_child :: proc(child: Child, allocator: mem.Allocator) -> (Child_Status, fault.Error) {
	handle := win.HANDLE(child.handle)
	defer close_handle(handle)
	_, code, operation, error := wait_windows(handle, win.INFINITE)
	if error != 0 do return {}, system_fault(operation, i32(error), allocator)
	text, err := exit_text(code, true, allocator)
	if err != nil do return {}, fault.out_of_memory()
	return {code, text}, {}
}
