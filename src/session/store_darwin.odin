package session

import "core:fmt"
import "core:mem"
import "core:strings"

import "../app"
import "../fault"
import "../gostd"
import "../process"
import "../secret"

OS_Store :: struct {
	env: ^app.Environment,
	allocator: mem.Allocator,
	runner: process.Runner,
}

os_store_init :: proc(s: ^OS_Store, env: ^app.Environment, allocator := context.allocator) -> Store {
	return os_store_init_with_runner(s, env, process.RUNNER, allocator)
}

// Tests inject the runner before any operation can start security.
os_store_init_with_runner :: proc(s: ^OS_Store, env: ^app.Environment, runner: process.Runner, allocator := context.allocator) -> Store {
	s^ = {env, allocator, runner}
	return {s, mac_get, mac_set, mac_delete}
}

os_store_destroy :: proc(s: ^OS_Store) { s^ = {} }

@(private)
SECURITY :: "/usr/bin/security"
@(private)
MAC_BASE64 :: "go-keyring-base64:"
@(private)
MAC_HEX :: "go-keyring-encoded:"

@(private)
mac_args_safe :: proc(service, account: string) -> bool {
	allowed := "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_@%+=:,./-"
	names := [2]string{service, account}
	for name in names {
		if name == "" do return false
		for b in transmute([]byte)name {
			if strings.index_byte(allowed, b) < 0 do return false
		}
	}
	return true
}

@(private)
mac_run :: proc(s: ^OS_Store, argv: []string, input: []byte, a: mem.Allocator, limit := 1 << 20) -> (process.Result, fault.Error) {
	req := process.Request{path = SECURITY, argv = argv, stdin = input, stdout_limit = limit}
	if s.env != nil do req.env = s.env.vars
	// The runner's message allocator shares the wiping arena with its IO.
	result := s.runner.run(s.runner.data, req, a, a)
	if result.failure != .None {
		text := result.text if result.text != "" else "security command failed"
		return result, fault.fail(1, text)
	}
	return result, {}
}

@(private)
mac_output :: proc(r: process.Result, a: mem.Allocator) -> (string, mem.Allocator_Error) {
	return strings.concatenate({string(r.stdout), string(r.stderr)}, a)
}

@(private)
mac_status :: proc(r: process.Result, combined: string, check_missing: bool) -> fault.Error {
	if check_missing && strings.contains(combined, "could not be found") do return not_found()
	if r.code == 0 do return {}
	if r.text != "" do return fault.fail(1, r.text)
	buf: [48]byte
	return fault.fail(1, fmt.bprintf(buf[:], "exit status %d", r.code))
}

@(private)
hex_digit :: proc(b: byte) -> (byte, bool) {
	switch b {
	case '0'..='9': return b - '0', true
	case 'A'..='F': return b - 'A' + 10, true
	case 'a'..='f': return b - 'a' + 10, true
	}
	return 0, false
}

@(private)
mac_get :: proc(ctx: rawptr, service, account: string, out: ^[STORE_MAX]byte) -> (int, fault.Error) {
	if !mac_args_safe(service, account) do return 0, fault.fixed(1, "invalid keychain service or account", .Invalid)
	s := (^OS_Store)(ctx)
	arena: secret.Arena
	secret.arena_init(&arena, s.allocator)
	defer secret.arena_destroy(&arena)
	a := secret.arena_allocator(&arena)
	r, err := mac_run(s, {SECURITY, "find-generic-password", "-s", service, "-wa", account}, nil, a)
	if r.failure == .Too_Large {
		fault.destroy(&err)
		return 0, too_long()
	}
	if err.kind != .None do return 0, err
	combined, ae := mac_output(r, a)
	if ae != nil do return 0, fault.out_of_memory()
	if status := mac_status(r, combined, r.code != 0); status.kind != .None do return 0, status
	if r.stderr_truncated do return 0, too_long()
	value := gostd.trim_space(combined)
	if strings.has_prefix(value, MAC_BASE64) {
		b, bad, de := gostd.base64_decode(value[len(MAC_BASE64):], a)
		if de == .Out_Of_Memory do return 0, fault.out_of_memory()
		if de != .None {
			buf: [80]byte
			return 0, fault.fail(1, fmt.bprintf(buf[:], "illegal base64 data at input byte %d", bad), kind = .Invalid)
		}
		if len(b) > len(out^) do return 0, too_long()
		return copy(out[:], b), {}
	}
	if strings.has_prefix(value, MAC_HEX) {
		hex := value[len(MAC_HEX):]
		if len(hex) / 2 > len(out^) do return 0, too_long()
		decoded: [STORE_MAX]byte
		defer wipe(decoded[:])
		for i := 0; i < len(hex); i += 1 {
			n, ok := hex_digit(hex[i])
			if !ok do return 0, fault.fixed(1, "encoding/hex: invalid byte", .Invalid)
			if i % 2 == 0 {
				if i == len(hex) - 1 do return 0, fault.fixed(1, "encoding/hex: odd length hex string", .Invalid)
				decoded[i / 2] = n << 4
			} else {
				decoded[i / 2] |= n
			}
		}
		return copy(out[:], decoded[:len(hex) / 2]), {}
	}
	if len(value) > len(out^) do return 0, too_long()
	return copy(out[:], value), {}
}

@(private)
mac_set :: proc(ctx: rawptr, service, account: string, value: []byte) -> fault.Error {
	if !mac_args_safe(service, account) do return fault.fixed(1, "invalid keychain service or account", .Invalid)
	prefix :: "add-generic-password -U -s "
	user :: " -a "
	pass :: " -w " + MAC_BASE64
	fixed := len(prefix) + len(user) + len(pass) + 1
	if len(service) > 4096 - fixed || len(account) > 4096 - fixed - len(service) ||
	   len(value) > 4096 || ((len(value) + 2) / 3) * 4 > 4096 - fixed - len(service) - len(account) {
		return fault.fixed(1, "data passed to Set was too big", .Invalid)
	}

	s := (^OS_Store)(ctx)
	arena: secret.Arena
	secret.arena_init(&arena, s.allocator)
	defer secret.arena_destroy(&arena)
	a := secret.arena_allocator(&arena)
	encoded, ee := gostd.base64_encode(value, a)
	if ee != nil do return fault.out_of_memory()
	line, ae := strings.concatenate({prefix, service, user, account, pass, encoded, "\n"}, a)
	if ae != nil do return fault.out_of_memory()
	r, err := mac_run(s, {SECURITY, "-i"}, transmute([]byte)line, a, max(int))
	if err.kind != .None do return err
	return mac_status(r, "", false)
}

@(private)
mac_delete :: proc(ctx: rawptr, service, account: string) -> fault.Error {
	if !mac_args_safe(service, account) do return fault.fixed(1, "invalid keychain service or account", .Invalid)
	s := (^OS_Store)(ctx)
	arena: secret.Arena
	secret.arena_init(&arena, s.allocator)
	defer secret.arena_destroy(&arena)
	a := secret.arena_allocator(&arena)
	r, err := mac_run(s, {SECURITY, "delete-generic-password", "-s", service, "-a", account}, nil, a)
	if err.kind != .None do return err
	combined, ae := mac_output(r, a)
	if ae != nil do return fault.out_of_memory()
	return mac_status(r, combined, r.code != 0)
}
