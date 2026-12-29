package admin

import "core:fmt"
import "core:strings"

import "../app"
import "../fault"
import "../gostd"
import "../storage"

// is_within reports whether the cleaned path equals the cleaned base or lies below it, as Go's filepath.Rel decides.
is_within :: proc(path, base: string) -> bool {
	if path == base do return true
	p, b := path, base
	if b == "." do b = ""
	if gostd.is_abs_path(p) != gostd.is_abs_path(b) do return false
	next :: proc(s: ^string) -> string {
		i := strings.index_byte(s^, '/')
		if i < 0 { i = len(s) }
		word := s[:i]
		s^ = s[min(i + 1, len(s)):]
		return word
	}
	for b != "" {
		if next(&p) != next(&b) do return false
	}
	return !strings.has_prefix(p, "..")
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
