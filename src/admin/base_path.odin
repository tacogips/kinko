package admin

import "core:fmt"

import "../app"
import "../fault"
import "../gostd"
import "../storage"
import "kernel"

// See kernel.is_within. Both paths must be cleaned.
is_within :: proc(path, base: string) -> bool {
	return kernel.is_within(transmute([]byte)path, transmute([]byte)base)
}

@(private)
validate_explosion_target :: proc(h: ^Host, clean: string) -> fault.Error {
	env := &h.rt.env
	a := context.allocator
	home, err := app.home_dir(env)
	if err.kind != .None do return fault.wrap(err, "resolve home dir")
	local, le := storage.join_path(home, ".local", a)
	if le != nil do return fault.out_of_memory()
	defer delete(local, a)
	tmp, te := temp_base(env)
	if te.kind != .None do return te
	defer delete(tmp, a)
	if !is_within(clean, local) && !is_within(clean, tmp) {
		return fault.fail(1, fmt.tprintf("refusing explosion for data dir outside allowed bases: %s", clean))
	}
	clean_home, he := gostd.clean_path(home, a)
	if he != nil do return fault.out_of_memory()
	defer delete(clean_home, a)
	parent, pe := gostd.dir_path(home, a)
	if pe != nil do return fault.out_of_memory()
	defer delete(parent, a)
	denied := [?]string{"/", clean_home, parent, tmp, "/bin", "/boot", "/dev", "/etc", "/home", "/lib",
		"/lib64", "/media", "/mnt", "/opt", "/proc", "/root", "/run", "/sbin", "/srv", "/sys", "/usr", "/var"}
	for path in denied {
		if clean == path do return fault.fail(1, fmt.tprintf("refusing explosion for denied path: %s", clean))
	}
	marker, me := storage.vault_path(clean, storage.VAULT_MARKER, a)
	if me != nil do return fault.out_of_memory()
	defer delete(marker, a)
	if !storage.file_exists(marker) {
		return fault.fail(1, fmt.tprintf("refusing explosion: missing vault marker %s", marker))
	}
	return storage.validate_purge_layout(h.env.sys, clean, a)
}

// Returns the owned clean temporary base using only the runtime snapshot.
@(private)
temp_base :: proc(env: ^app.Environment) -> (string, fault.Error) {
	a := context.allocator
	tmp, _ := app.env_lookup(env, "TMPDIR")
	if tmp == "" do tmp = "/tmp"
	path, err := gostd.clean_path(tmp, a)
	if err != nil do return "", fault.out_of_memory()
	return path, {}
}
