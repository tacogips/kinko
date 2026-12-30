package session

import "core:mem"
import "core:mem/virtual"
import "../fault"
import "../vault"

Password_Result :: enum u8 { Ok, Unreadable, Wrong, Invalid_Metadata }

verify_password :: proc(env: ^Env, dir, password: string, dek: ^vault.Dek) -> (result: Password_Result, err: fault.Error) {
	scratch: virtual.Arena
	if virtual.arena_init_growing(&scratch) != nil {
		wipe(dek[:])
		return .Unreadable, fault.out_of_memory()
	}
	defer virtual.arena_destroy(&scratch)
	return verify_password_in(env, dir, password, dek, virtual.arena_allocator(&scratch))
}

// Scratch is used only by unwrap_dek. Returned errors use the caller's allocator.
verify_password_in :: proc(env: ^Env, dir, password: string, dek: ^vault.Dek, scratch: mem.Allocator) -> (result: Password_Result, err: fault.Error) {
	wipe(dek[:])
	meta, read_err := vault.load_meta(env.sys, dir, context.allocator)
	if read_err.kind != .None do return .Unreadable, fault.wrap(read_err, "cannot verify password")
	defer vault.destroy_meta(&meta)
	unwrap_err := vault.unwrap_dek(&meta, password, dek, scratch)
	defer fault.destroy(&unwrap_err)
	#partial switch unwrap_err.kind {
	case .None: return .Ok, {}
	case .Out_Of_Memory: return .Unreadable, fault.out_of_memory()
	case .Decrypt_Failed: return .Wrong, fault.fail(10, "password verification failed", unwrap_err.text, .Credential)
	case: return .Invalid_Metadata, fault.fail(14, "vault password metadata is invalid", unwrap_err.text, .Metadata_Invalid)
	}
}
