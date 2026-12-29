#+vet explicit-allocators
package vault

import "core:mem"
import "core:strings"
import "../fault"
import "../secret"
import "../storage"

@(private)
CONFIG_VALUE_AAD_PREFIX :: "kinko.config_value.v1:"

// The caller owns the returned ciphertext string. Plaintext is borrowed for the call.
seal_value :: proc(sys: ^storage.System, dek: ^Dek, key: string, plain: []byte, allocator: mem.Allocator) -> (string, fault.Error) {
	aad, ae := strings.concatenate({CONFIG_VALUE_AAD_PREFIX, key}, allocator)
	if ae != nil do return "", fault.out_of_memory()
	defer delete(aad, allocator)
	return seal_blob(sys, dek[:], plain, aad, allocator)
}

// out must be initialized and empty. It owns the plaintext on success.
open_value :: proc(dek: ^Dek, key, sealed: string, out: ^secret.Secret) -> fault.Error {
	allocator := out.allocator
	aad, ae := strings.concatenate({CONFIG_VALUE_AAD_PREFIX, key}, allocator)
	if ae != nil do return fault.out_of_memory()
	defer delete(aad, allocator)

	plain, err := open_bound(dek[:], sealed, aad, true, allocator)
	if err.kind != .None do return err
	defer {
		wipe(plain)
		delete(plain, allocator)
	}
	if secret.add(out, plain) != nil {
		secret.destroy(out)
		return fault.out_of_memory()
	}
	return {}
}
