package bws

import "core:fmt"
import "base:runtime"

import "core:mem"
import "core:strings"
import "../app"
import "../fault"
import "../gostd"
import "../storage"

isolated_config_contents :: proc(endpoints: Endpoints, a: mem.Allocator) -> (string, mem.Allocator_Error) {
	names := [?]string{"server_base", "server_api", "server_identity"}
	values := [?]string{endpoints.base, endpoints.api, endpoints.identity}
	quoted: [3]string
	parts: [14]string
	parts[0] = "[profiles.default]\n"
	count := 1
	defer for q in quoted do delete(q, a)
	for value, i in values {
		if value == "" do continue
		q, ae := gostd.quote(value, a)
		if ae != nil do return "", ae
		quoted[i] = q
		parts[count], parts[count + 1], parts[count + 2], parts[count + 3] = names[i], " = ", q, "\n"
		count += 4
	}
	parts[count] = "state_opt_out = \"true\"\n"
	return strings.concatenate(parts[:count + 1], a)
}

make_home :: proc(env: app.Environment, a: mem.Allocator) -> (string, fault.Error) {
	parent := env_get(env, "TMPDIR")
	when ODIN_OS == .Windows {
		temp, e := bws_temp_directory(a)
		if e != nil || temp == "" do return "", fault.fixed(1, "could not resolve the temporary directory")
		parent = temp
	} else {
		if parent == "" do parent = "/tmp"
	}
	sys := storage.system()
	for _ in 0..<10_000 {
		random: u32
		if !sys.random(sys.data, (cast([^]byte)&random)[:size_of(random)]) {
			return "", fault.fixed(1, "could not generate a temporary directory name")
		}
		buf: [40]byte
		path, pe := storage.join_path(parent, fmt.bprintf(buf[:], "kinko-bws-%d", random), a)
		if pe != nil do return "", fault.out_of_memory()
		e := storage.make_dir(nil, path, a)
		if e.kind == .None do return path, {}
		if e.kind != .Exist do return "", e
	}
	return "", fault.fixed(1, "temporary directory name already exists")
}

remove_home :: proc(path: string) {
	// Cleanup can run after the request allocator runs out of memory.
	e := storage.remove_tree(nil, path, runtime.heap_allocator())
	fault.destroy(&e)
}

// Registers cleanup by publishing home before any other fallible operation.
isolated_environment :: proc(c: ^Client, home: ^string, a: mem.Allocator) -> ([]string, fault.Error) {
	path, e := make_home(c.env, a)
	if e.kind != .None do return nil, e
	home^ = path
	if e = secure_home_mode(path, a); e.kind != .None do return nil, e
	dir, de := storage.join_path(path, ".bws", a)
	if de != nil do return nil, fault.out_of_memory()
	e = storage.make_dir(nil, dir, a)
	if e.kind != .None do return nil, e
	config_file, ce := storage.join_path(dir, "config", a)
	if ce != nil do return nil, fault.out_of_memory()
	contents, ae := isolated_config_contents(c.endpoints, a)
	if ae != nil do return nil, fault.out_of_memory()
	e = write_child_config(config_file, contents, a)
	if e.kind != .None do return nil, e
	names := [?]string{"BWS_ACCESS_TOKEN", "HOME", "BWS_CONFIG_FILE", "BWS_PROFILE", "PATH", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "SSL_CERT_FILE", "SSL_CERT_DIR", "SYSTEMROOT"}
	values := [len(names)]string{0 = c.token, 1 = path, 2 = config_file, 3 = "default"}
	n := len(names) - 1
	when ODIN_OS == .Windows do n += 1
	count := 4 + (1 when ODIN_OS == .Windows else 0)
	for i in 4..<n {
		values[i] = env_get(c.env, names[i])
		if values[i] != "" && i != len(names) - 1 do count += 1
	}
	result, re := make([]string, count, a)
	if re != nil do return nil, fault.out_of_memory()
	at := 0
	for i in 0..<n {
		if i >= 4 && i != len(names) - 1 && values[i] == "" do continue
		entry, ee := strings.concatenate({names[i], "=", values[i]}, a)
		if ee != nil do return nil, fault.out_of_memory()
		result[at] = entry
		at += 1
	}
	return result, {}
}
