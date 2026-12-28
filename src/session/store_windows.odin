package session

import "core:c"
import "core:mem"
import "core:strings"
import win "core:sys/windows"

import "../app"
import "../fault"
import "../gostd"

OS_Store :: struct {
	env: ^app.Environment,
	allocator: mem.Allocator,
}

os_store_init :: proc(s: ^OS_Store, env: ^app.Environment, allocator := context.allocator) -> Store {
	s^ = {env, allocator}
	return {s, windows_get, windows_set, windows_delete}
}

os_store_destroy :: proc(s: ^OS_Store) { s^ = {} }

@(private)
CREDENTIALW :: struct {
	Flags, Type: u32,
	TargetName, Comment: win.LPWSTR,
	LastWritten: win.FILETIME,
	CredentialBlobSize: u32,
	CredentialBlob: [^]byte,
	Persist, AttributeCount: u32,
	Attributes: rawptr,
	TargetAlias, UserName: win.LPWSTR,
}
#assert(size_of(CREDENTIALW) == 80)

foreign import advapi32 "system:Advapi32.lib"
@(private, default_calling_convention = "system")
foreign advapi32 {
	CredReadW :: proc(target: win.LPWSTR, type, flags: u32, credential: ^^CREDENTIALW) -> win.BOOL ---
	CredWriteW :: proc(credential: ^CREDENTIALW, flags: u32) -> win.BOOL ---
	CredDeleteW :: proc(target: win.LPWSTR, type, flags: u32) -> win.BOOL ---
	CredFree :: proc(buffer: rawptr) ---
}

@(private)
GENERIC :: 1
@(private)
LOCAL_MACHINE :: 2

@(private)
windows_error :: proc(code: u32) -> fault.Error {
	if code == 1168 do return not_found()
	buf: [gostd.ERRNO_TEXT_MIN]byte
	return fault.fail(1, gostd.errno_text(i32(code), buf[:]))
}

@(private)
windows_name :: proc(name: string, a: mem.Allocator) -> ([]u16, fault.Error) {
	if strings.index_byte(name, 0) >= 0 do return nil, windows_error(87)
	if len(name) > int(max(c.int)) do return nil, windows_error(87)
	if name == "" {
		empty, ae := make([]u16, 1, a)
		if ae != nil do return nil, fault.out_of_memory()
		return empty, {}
	}
	n := win.MultiByteToWideChar(win.CP_UTF8, win.MB_ERR_INVALID_CHARS, raw_data(name), c.int(len(name)), nil, 0)
	if n == 0 do return nil, windows_error(win.GetLastError())
	wide, ae := make([]u16, int(n) + 1, a)
	if ae != nil do return nil, fault.out_of_memory()
	if win.MultiByteToWideChar(win.CP_UTF8, win.MB_ERR_INVALID_CHARS, raw_data(name), c.int(len(name)), raw_data(wide), n) == 0 {
		code := win.GetLastError()
		delete(wide, a)
		return nil, windows_error(code)
	}
	return wide, {}
}

@(private)
windows_target :: proc(service, account: string, a: mem.Allocator) -> ([]u16, fault.Error) {
	name, ae := strings.concatenate({service, ":", account}, a)
	if ae != nil do return nil, fault.out_of_memory()
	defer delete(name, a)
	return windows_name(name, a)
}

@(private)
free_credential :: proc(credential: ^CREDENTIALW) {
	if credential.CredentialBlob != nil do wipe(credential.CredentialBlob[:int(credential.CredentialBlobSize)])
	CredFree(credential)
}

@(private)
windows_get :: proc(ctx: rawptr, service, account: string, out: ^[STORE_MAX]byte) -> (int, fault.Error) {
	a := (^OS_Store)(ctx).allocator
	target, err := windows_target(service, account, a)
	if err.kind != .None do return 0, err
	defer delete(target, a)
	credential: ^CREDENTIALW
	if CredReadW(raw_data(target), GENERIC, 0, &credential) == false do return 0, windows_error(win.GetLastError())
	defer free_credential(credential)
	n := int(credential.CredentialBlobSize)
	if n > len(out^) do return 0, too_long()
	if n == 0 do return 0, {}
	return copy(out[:], credential.CredentialBlob[:n]), {}
}

@(private)
windows_set :: proc(ctx: rawptr, service, account: string, value: []byte) -> fault.Error {
	if len(value) > STORE_MAX || len(service) >= 512 {
		return fault.fixed(1, "data passed to Set was too big", .Invalid)
	}
	a := (^OS_Store)(ctx).allocator
	target, err := windows_target(service, account, a)
	if err.kind != .None do return err
	defer delete(target, a)
	user, ue := windows_name(account, a)
	if ue.kind != .None do return ue
	defer delete(user, a)
	credential := CREDENTIALW{
		TargetName = raw_data(target), Type = GENERIC, Persist = LOCAL_MACHINE, UserName = raw_data(user),
		CredentialBlobSize = u32(len(value)), CredentialBlob = raw_data(value),
	}
	if CredWriteW(&credential, 0) == false do return windows_error(win.GetLastError())
	return {}
}

@(private)
windows_delete :: proc(ctx: rawptr, service, account: string) -> fault.Error {
	a := (^OS_Store)(ctx).allocator
	target, err := windows_target(service, account, a)
	if err.kind != .None do return err
	defer delete(target, a)
	credential: ^CREDENTIALW
	if CredReadW(raw_data(target), GENERIC, 0, &credential) == false do return windows_error(win.GetLastError())
	free_credential(credential)
	if CredDeleteW(raw_data(target), GENERIC, 0) == false do return windows_error(win.GetLastError())
	return {}
}
