package storage

import "core:mem"
import "../fault"

VAULT_DIR :: "vault"
LOCK_DIR :: "lock"
FOLDER_ROOT :: "folders"
META_FILE :: "meta.v1.json"
VAULT_FILE :: "vault.v1.bin"
CONFIG_FILE :: "config.v1.bin"
VAULT_MARKER :: ".kinko-vault-marker"
MUTATION_LOCK :: ".mutation.lock"
SESSION_TOKEN :: "session.token"
SESSION_LOCK :: ".session.lock"

vault_path :: proc(data_dir, name: string, a: mem.Allocator) -> (path: string, err: mem.Allocator_Error) {
	dir := join_path(data_dir, VAULT_DIR, a) or_return
	defer delete(dir, a)
	return join_path(dir, name, a)
}

file_exists :: proc(path: string) -> bool {
	info, code := native_stat(path, true, context.allocator)
	return code == 0 && info.kind != .Directory
}

@(private)
has_artifact :: proc(data_dir, name: string) -> bool {
	a := context.allocator
	p, ae := vault_path(data_dir, name, a)
	if ae != nil do return false
	defer delete(p, a)
	return file_exists(p)
}

is_initialized :: proc(data_dir: string) -> bool {
	return has_artifact(data_dir, META_FILE) && has_artifact(data_dir, VAULT_FILE) && has_artifact(data_dir, CONFIG_FILE)
}

any_artifact :: proc(data_dir: string) -> bool {
	return has_artifact(data_dir, META_FILE) || has_artifact(data_dir, VAULT_FILE) ||
	       has_artifact(data_dir, CONFIG_FILE) || has_artifact(data_dir, VAULT_MARKER)
}

ensure_layout :: proc(sys: ^System, data_dir: string, allocator: mem.Allocator) -> Error {
	err := make_dirs(sys, data_dir, allocator)
	if err.kind != .None do return wrap_path(err, "create dir", data_dir, allocator)
	for name in ([2]string{VAULT_DIR, LOCK_DIR}) {
		path, ae := join_path(data_dir, name, allocator)
		if ae != nil do return fault.out_of_memory()
		defer delete(path, allocator)
		err = make_dirs(sys, path, allocator)
		if err.kind != .None do return wrap_path(err, "create dir", path, allocator)
	}
	return {}
}

@(private)
checked_purge_dir :: proc(sys: ^System, path: string, optional: bool, a: mem.Allocator) -> Error {
	info, err := lstat(sys, path, a)
	if err.kind == .Out_Of_Memory do return err
	if err.kind != .None {
		if optional {
			if err.kind != .Not_Exist do return fault.wrap(err, "stat folder storage root", a)
			fault.destroy(&err)
			return {}
		}
		fault.destroy(&err)
		return message_error({"refusing explosion: missing required dir ", path}, .Invalid, a)
	}
	if info.kind == .Symlink do return message_error({"refusing explosion: ", path, " must not be a symlink"}, .Invalid, a)
	if info.kind != .Directory do return message_error({"refusing explosion: ", path, " must be a directory"}, .Invalid, a)
	return {}
}

@(private)
validate_contents :: proc(sys: ^System, dir, label: string, allowed: []string, a: mem.Allocator) -> Error {
	names, err := list_dir(sys, dir, a)
	if err.kind != .None {
		prefix := "read vault dir" if label == VAULT_DIR else "read lock dir"
		return fault.wrap(err, prefix, a)
	}
	defer destroy_names(names, a)
	for name in names {
		path, ae := join_path(dir, name, a)
		if ae != nil do return fault.out_of_memory()
		defer delete(path, a)
		info, info_err := lstat(sys, path, a)
		if info_err.kind != .None do return info_err
		if info.kind == .Directory do return message_error({"refusing explosion: unexpected subdirectory in ", label, " dir: ", path}, .Invalid, a)
		if label == LOCK_DIR && (name == SESSION_LOCK || name == SESSION_LOCK + ".takeover") && info.kind != .Regular {
			return message_error({"refusing explosion: invalid session lock file: ", path}, .Invalid, a)
		}
		valid := false
		for item in allowed {
			if item == name {
				valid = true
				break
			}
		}
		if !valid do return message_error({"refusing explosion: unexpected file in ", label, " dir: ", path}, .Invalid, a)
	}
	return {}
}

validate_purge_layout :: proc(sys: ^System, data_dir: string, allocator: mem.Allocator) -> Error {
	a := allocator
	names, err := list_dir(sys, data_dir, a)
	if err.kind != .None do return fault.wrap(err, "read data dir", a)
	defer destroy_names(names, a)
	for name in names {
		if name != VAULT_DIR && name != LOCK_DIR && name != FOLDER_ROOT {
			path, ae := join_path(data_dir, name, a)
			if ae != nil do return fault.out_of_memory()
			defer delete(path, a)
			return message_error({"refusing explosion: unexpected entry in data dir: ", path}, .Invalid, a)
		}
	}
	for dir in ([3]string{VAULT_DIR, LOCK_DIR, FOLDER_ROOT}) {
		path, ae := join_path(data_dir, dir, a)
		if ae != nil do return fault.out_of_memory()
		defer delete(path, a)
		err = checked_purge_dir(sys, path, dir == FOLDER_ROOT, a)
		if err.kind != .None do return err
	}
	v, ve := join_path(data_dir, VAULT_DIR, a)
	if ve != nil do return fault.out_of_memory()
	defer delete(v, a)
	err = validate_contents(sys, v, VAULT_DIR, {META_FILE, VAULT_FILE, CONFIG_FILE, VAULT_MARKER, MUTATION_LOCK}, a)
	if err.kind != .None do return err
	l, le := join_path(data_dir, LOCK_DIR, a)
	if le != nil do return fault.out_of_memory()
	defer delete(l, a)
	return validate_contents(sys, l, LOCK_DIR, {SESSION_TOKEN, SESSION_LOCK, SESSION_LOCK + ".takeover"}, a)
}

purge_data_files :: proc(sys: ^System, data_dir: string, allocator: mem.Allocator) -> Error {
	a := allocator
	for name in ([5]string{META_FILE, VAULT_FILE, CONFIG_FILE, VAULT_MARKER, SESSION_TOKEN}) {
		dir, ae := join_path(data_dir, LOCK_DIR if name == SESSION_TOKEN else VAULT_DIR, a)
		if ae != nil do return fault.out_of_memory()
		defer delete(dir, a)
		p, pe := join_path(dir, name, a)
		if pe != nil do return fault.out_of_memory()
		defer delete(p, a)
		err := remove_file(sys, p, a)
		if err.kind != .None && err.kind != .Not_Exist do return wrap_path(err, "remove", p, a)
		fault.destroy(&err)
	}
	folders, ae := join_path(data_dir, FOLDER_ROOT, a)
	if ae != nil do return fault.out_of_memory()
	defer delete(folders, a)
	info, err := lstat(sys, folders, a)
	if err.kind == .Not_Exist {
		fault.destroy(&err)
		return {}
	}
	if err.kind != .None do return fault.wrap(err, "stat folder storage root", a)
	if info.kind == .Symlink do return message_error({"folder storage root must not be a symlink: ", folders}, .Invalid, a)
	if info.kind != .Directory do return message_error({"folder storage root exists and is not a directory: ", folders}, .Invalid, a)
	return fault.wrap(remove_tree(sys, folders, a), "remove folder storage root", a)
}
