package keys

import "core:strings"

import "../envkey"
import "../../fault"
import "../../gostd"

is_env_key :: proc(key: string) -> bool {
	state := envkey.Key_State.Empty
	for i in 0..<len(key) {
		state = envkey.key_step(state, key[i])
	}
	return state == .Valid
}

validate_env_key :: proc(key: string, allocator := context.allocator) -> fault.Error {
	if len(key) == 0 do return fault.fixed(1, "environment key must not be empty", .Invalid)
	if is_env_key(key) do return {}
	quoted, err := gostd.quote(key, allocator)
	if err != nil do return fault.out_of_memory()
	defer delete(quoted, allocator)
	message, message_err := strings.concatenate({"invalid environment key ", quoted}, allocator)
	if message_err != nil do return fault.out_of_memory()
	return {kind = .Invalid, code = 1, text = message, allocator = allocator}
}
