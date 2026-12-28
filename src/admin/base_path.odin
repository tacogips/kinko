package admin

import "core:fmt"
import "core:strings"

import "../app"
import "../fault"
import "../gostd"
import "../storage"

// is_within reports whether the cleaned path equals the cleaned base or lies below it, as Go's filepath.Rel decides.
is_within :: proc(path, base: string, path_volume, base_volume: int, windows: bool) -> bool {
	same :: proc(a, b: string, fold: bool) -> bool { return strings.equal_fold(a, b) if fold else a == b }
	sep := byte('\\') if windows else byte('/')
	if same(path, base, windows) {
		return true
	}
	if !same(path[:path_volume], base[:base_volume], windows) {
		return false
	}
	p, b := path[path_volume:], base[base_volume:]
	if b == "." || b == "" && base_volume <= 2 {
		b = ""
	} else if b == "" {
		b = "\\" // \\host\share
	}
	rooted :: proc(s: string, sep: byte) -> bool { return s != "" && s[0] == sep }
	if rooted(p, sep) != rooted(b, sep) {
		return false
	}
	next :: proc(s: ^string, sep: byte) -> string { // one element, and the separator after it
		i := strings.index_byte(s^, sep)
		if i < 0 { i = len(s) }
		word := s[:i]
		s^ = s[min(i + 1, len(s)):]
		return word
	}
	for b != "" {
		if !same(next(&p, sep), next(&b, sep), windows) {
			return false
		}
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
	tmp, te := temp_base(env, home)
	if te.kind != .None do return te
	defer delete(tmp, a)
	windows :: ODIN_OS == .Windows
	volume := gostd.volume_name_len(clean)
	if !is_within(clean, local, volume, gostd.volume_name_len(local), windows) &&
	   !is_within(clean, tmp, volume, gostd.volume_name_len(tmp), windows) {
		return fault.fail(1, fmt.tprintf("refusing explosion for data dir outside allowed bases: %s", clean))
	}
	clean_home, he := gostd.clean_path(home, a)
	if he != nil do return fault.out_of_memory()
	defer delete(clean_home, a)
	parent, pe := gostd.dir_path(home, a)
	if pe != nil do return fault.out_of_memory()
	defer delete(parent, a)
	root :: "\\" when windows else "/"
	denied := [?]string{root, clean_home, parent, tmp, "/bin", "/boot", "/dev", "/etc", "/home", "/lib",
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
temp_base :: proc(env: ^app.Environment, home: string) -> (string, fault.Error) {
	a := context.allocator
	when ODIN_OS == .Windows {
		tmp, _ := app.env_lookup(env, "TMP")
		if tmp == "" do tmp, _ = app.env_lookup(env, "TEMP")
		if tmp == "" do tmp = home
		path, err := gostd.abs_path(env.cwd, tmp, a)
		switch err {
		case .None: return path, {}
		case .Out_Of_Memory: return "", fault.out_of_memory()
		case .Invalid: return "", fault.fixed(1, "resolve temp dir: invalid path")
		}
		unreachable()
	} else {
		tmp, _ := app.env_lookup(env, "TMPDIR")
		if tmp == "" do tmp = "/tmp"
		path, err := gostd.clean_path(tmp, a)
		if err != nil do return "", fault.out_of_memory()
		return path, {}
	}
}
