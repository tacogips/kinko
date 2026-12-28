package cli

import "core:time"
import win "core:sys/windows"

import "../app"

install_sigpipe :: proc() {}

@(private)
explorer_parent :: proc() -> bool {
	snapshot := win.CreateToolhelp32Snapshot(win.TH32CS_SNAPPROCESS, 0)
	if snapshot == win.INVALID_HANDLE_VALUE do return false
	defer win.CloseHandle(snapshot)
	pid := win.GetCurrentProcessId()
	parent: win.DWORD
	entry := win.PROCESSENTRY32W{dwSize = size_of(win.PROCESSENTRY32W)}
	ok := win.Process32FirstW(snapshot, &entry)
	for ok {
		if entry.th32ProcessID == pid {
			parent = entry.th32ParentProcessID
			break
		}
		ok = win.Process32NextW(snapshot, &entry)
	}
	if parent == 0 do return false

	ok = win.Process32FirstW(snapshot, &entry)
	for ok {
		if entry.th32ProcessID == parent {
			name := "explorer.exe"
			for token, i in transmute([]byte)name {
				w := entry.szExeFile[i]
				if w >= 'A' && w <= 'Z' do w += 'a' - 'A'
				if w != u16(token) do return false
			}
			return entry.szExeFile[len(name)] == 0
		}
		ok = win.Process32NextW(snapshot, &entry)
	}
	return false
}

// True tells the entry point to exit 1 after displaying Cobra's notice.
explorer_check :: proc(out: ^app.Output) -> bool {
	if !explorer_parent() do return false
	notice := "This is a command line tool.\n\nYou need to open cmd.exe and run it from there.\n"
	app.write_quiet(out, transmute([]byte)notice)
	time.sleep(5 * time.Second)
	return true
}
