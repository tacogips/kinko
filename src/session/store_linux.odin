package session

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:sys/linux"

import "../app"
import "../fault"
import "../gostd"
import "../process"
import "../secret"
import "../storage"
import "dbus"

OS_Store :: struct {
	env: ^app.Environment,
	allocator: mem.Allocator,
	client: dbus.Client,
	socket: linux.Fd,
	connected: bool,
}

os_store_init :: proc(s: ^OS_Store, env: ^app.Environment, allocator := context.allocator) -> Store {
	s^ = {env = env, allocator = allocator}
	return {s, linux_get, linux_set, linux_delete}
}

os_store_destroy :: proc(s: ^OS_Store) {
	disconnect(s)
	s^ = {}
}

@(private)
disconnect :: proc(s: ^OS_Store) {
	dbus.destroy(&s.client)
	if s.connected do _ = linux.close(s.socket)
	s.connected = false
	s.socket = 0
}

@(private)
linux_error :: proc(code: linux.Errno) -> fault.Error {
	buf: [gostd.ERRNO_TEXT_MIN]byte
	return fault.fail(1, gostd.errno_text(i32(code), buf[:]))
}

@(private)
read_socket :: proc(ctx: rawptr, dst: []byte) -> (int, fault.Error) {
	s := (^OS_Store)(ctx)
	for {
		n, err := linux.recv(s.socket, dst, {})
		if err == .EINTR do continue
		if err != nil do return 0, linux_error(err)
		return n, {}
	}
}

@(private)
write_socket :: proc(ctx: rawptr, src: []byte) -> fault.Error {
	s := (^OS_Store)(ctx)
	for at := 0; at < len(src); {
		n, err := linux.send(s.socket, src[at:], {.NOSIGNAL})
		if err == .EINTR do continue
		if err != nil do return linux_error(err)
		if n == 0 do return fault.fixed(1, "dbus: connection closed")
		at += n
	}
	return {}
}

@(private)
bus_address_error :: proc() -> fault.Error {
	return fault.fixed(1, "dbus: couldn't determine address of session bus")
}

@(private)
bus_address :: proc(s: ^OS_Store, a: mem.Allocator) -> (string, fault.Error) {
	vars: []string
	if s.env != nil {
		vars = s.env.vars
		value, _ := app.env_lookup(s.env, "DBUS_SESSION_BUS_ADDRESS")
		if value != "" && value != "autolaunch:" do return value, {}
	}
	buf: [96]byte
	uid := linux.getuid()
	bus := fmt.bprintf(buf[:], "/run/user/%d/bus", uid)
	if storage.file_exists(bus) {
		address, ae := strings.concatenate({"unix:path=", bus}, a)
		if ae != nil do return "", fault.out_of_memory()
		return address, {}
	}
	record := fmt.bprintf(buf[:], "/run/user/%d/dbus-session", uid)
	bytes, err := storage.read_file(nil, record, a)
	if err.kind == .None {
		prefix :: "DBUS_SESSION_BUS_ADDRESS="
		value := string(bytes)
		if strings.has_prefix(value, prefix) {
			address := value[len(prefix):]
			for len(address) > 0 && (address[len(address)-1] == '\n' || address[len(address)-1] == '\r') {
				address = address[:len(address)-1]
			}
			return address, {}
		}
	}
	fault.destroy(&err)
	launcher, look_err := process.look_path("dbus-launch", vars, a)
	if look_err.kind != .None {
		fault.destroy(&look_err)
		return "", bus_address_error()
	}
	r := process.run_captured(nil, {path = launcher, argv = {launcher}, env = vars, stdout_limit = 8192}, a, a)
	if r.failure != .None || r.code != 0 do return "", bus_address_error()
	combined, ae := strings.concatenate({string(r.stdout), string(r.stderr)}, a)
	if ae != nil do return "", fault.out_of_memory()
	i := strings.index_byte(combined, '=')
	j := strings.index_byte(combined, '\n')
	if i < 0 || j <= i + 1 do return "", bus_address_error()
	return combined[i+1:j], {}
}

@(private)
percent_digit :: proc(b: byte) -> int {
	switch b {
	case '0'..='9': return int(b - '0')
	case 'a'..='f': return int(b - 'a') + 10
	case 'A'..='F': return int(b - 'A') + 10
	}
	return -1
}

@(private)
decode_address :: proc(dst: []byte, value: string, allow_nul: bool) -> (int, bool) {
	n := 0
	for i := 0; i < len(value); i += 1 {
		b := value[i]
		if b == '%' {
			if len(value)-i < 3 do return 0, false
			hi, lo := percent_digit(value[i+1]), percent_digit(value[i+2])
			if hi < 0 || lo < 0 do return 0, false
			b = byte(hi * 16 + lo)
			i += 2
		}
		if n == len(dst) || (b == 0 && !allow_nul) do return 0, false
		dst[n] = b
		n += 1
	}
	return n, n != 0
}

@(private)
unix_address :: proc(entry: string, addr: ^linux.Sock_Addr_Un) -> (int, bool) {
	if !strings.has_prefix(entry, "unix:") do return 0, false
	vars := entry[len("unix:"):]
	path, abstract: string
	for vars != "" {
		pair, rest := split_at(vars, ',')
		vars = rest
		key, value := split_at(pair, '=')
		switch key {
		case "path": path = value
		case "abstract": abstract = value
		}
	}
	addr^ = {sun_family = .UNIX}
	if path != "" && abstract != "" do return 0, false
	if path != "" {
		n, ok := decode_address(addr.sun_path[:len(addr.sun_path)-1], path, false)
		return size_of(addr.sun_family) + n + 1, ok
	}
	n, ok := decode_address(addr.sun_path[1:], abstract, true)
	return size_of(addr.sun_family) + n + 1, ok
}

@(private)
ensure_connection :: proc(s: ^OS_Store) -> fault.Error {
	if s.connected do return {}
	arena: secret.Arena
	secret.arena_init(&arena, s.allocator)
	defer secret.arena_destroy(&arena)
	addresses, err := bus_address(s, secret.arena_allocator(&arena))
	if err.kind != .None do return err
	last := fault.fixed(1, "dbus: no usable session bus address")
	for addresses != "" {
		entry, rest := split_at(addresses, ';')
		addresses = rest
		addr: linux.Sock_Addr_Un
		length, usable := unix_address(entry, &addr)
		if !usable do continue
		fd, e := linux.socket(.UNIX, .STREAM, {.CLOEXEC}, {})
		if e != nil {
			fault.destroy(&last)
			last = linux_error(e)
			continue
		}
		ret := linux.syscall(linux.SYS_connect, fd, &addr, length)
		if ret < 0 {
			_ = linux.close(fd)
			fault.destroy(&last)
			last = linux_error(linux.Errno(-ret))
			continue
		}
		s.socket, s.connected = fd, true
		auth := dbus.connect(&s.client, {s, read_socket, write_socket}, int(linux.geteuid()), s.allocator)
		fault.destroy(&last)
		if auth.kind == .None do return {}
		disconnect(s)
		last = auth
	}
	return last
}

@(private)
linux_get :: proc(ctx: rawptr, service, account: string, out: ^[STORE_MAX]byte) -> (int, fault.Error) {
	s := (^OS_Store)(ctx)
	if err := ensure_connection(s); err.kind != .None do return 0, err
	n, err := dbus.get_secret(&s.client, service, account, out[:])
	if dbus.needs_reconnect(&s.client) do disconnect(s)
	return n, err
}

@(private)
linux_set :: proc(ctx: rawptr, service, account: string, value: []byte) -> fault.Error {
	s := (^OS_Store)(ctx)
	if err := ensure_connection(s); err.kind != .None do return err
	err := dbus.set_secret(&s.client, service, account, value)
	if dbus.needs_reconnect(&s.client) do disconnect(s)
	return err
}

@(private)
linux_delete :: proc(ctx: rawptr, service, account: string) -> fault.Error {
	s := (^OS_Store)(ctx)
	if err := ensure_connection(s); err.kind != .None do return err
	err := dbus.delete_secret(&s.client, service, account)
	if dbus.needs_reconnect(&s.client) do disconnect(s)
	return err
}

@(private)
split_at :: proc(s: string, b: byte) -> (string, string) {
	i := strings.index_byte(s, b)
	if i < 0 do return s, ""
	return s[:i], s[i+1:]
}
