package folder

import "core:mem"
import "core:strings"

import "../fault"
import "../gostd"
import "../storage"

check_storage_id :: proc(id: string, allocator: mem.Allocator) -> fault.Error {
	a := allocator
	if id == "" do return fault.fixed(1, "folder storage id must not be empty")
	clean, ae := gostd.clean_path(id, a)
	if ae != nil do return fault.out_of_memory()
	defer delete(clean, a)
	if gostd.is_abs_path(id) || id == "." || id == ".." || clean != id || strings.index_byte(id, 0) >= 0 {
		return quoted_error(a, "folder storage id must be one relative path element: ", id)
	}
	if strings.contains_any(id, "/\\") {
		return quoted_error(a, "folder storage id must not contain path separators: ", id)
	}
	when ODIN_OS == .Windows {
		// Win32 folds trailing dots and whitespace, and treats ':' as a stream selector.
		if strings.has_suffix(id, ".") || strings.has_suffix(id, " ") || strings.index_byte(id, ':') >= 0 {
			return quoted_error(a, "folder storage id must be one relative path element: ", id)
		}
	}
	return {}
}

storage_dir :: proc(data_dir: string, record: ^Record, allocator: mem.Allocator) -> (string, fault.Error) {
	a := allocator
	err := check_storage_id(record.folder_id, a)
	if err.kind != .None do return "", err
	root, ae := storage.join_path(data_dir, FOLDER_ROOT, a)
	if ae != nil do return "", fault.out_of_memory()
	defer delete(root, a)
	dir, de := storage.join_path(root, record.folder_id, a)
	if de != nil do return "", fault.out_of_memory()
	return dir, {}
}

@(private)
check_dir :: proc(sys: ^storage.System, path, label: string, a: mem.Allocator, after_create := false) -> (bool, fault.Error) {
	info, err := storage.lstat(sys, path, a)
	if err.kind == .Not_Exist && !after_create {
		fault.destroy(&err)
		return false, {}
	}
	if err.kind != .None {
		suffix := " after create" if after_create else ""
		return false, wrap_parts(err, a, "stat ", label, suffix)
	}
	path_label := "folder storage path" if label == "folder storage" else label
	if info.kind == .Symlink do return false, message(a, path_label, " must not be a symlink: ", path)
	if info.kind != .Directory do return false, message(a, path_label, " exists and is not a directory: ", path)
	return true, {}
}

@(private)
wrap_parts :: proc(err: fault.Error, a: mem.Allocator, parts: ..string) -> fault.Error {
	if err.kind == .None do return {}
	prefix, ae := strings.concatenate(parts, a)
	if ae != nil {
		dropped := err
		fault.destroy(&dropped)
		return fault.out_of_memory()
	}
	defer delete(prefix, a)
	return fault.wrap(err, prefix, a)
}

storage_exists :: proc(sys: ^storage.System, data_dir: string, record: ^Record, allocator: mem.Allocator) -> (bool, fault.Error) {
	a := allocator
	dir, err := storage_dir(data_dir, record, a)
	if err.kind != .None do return false, err
	defer delete(dir, a)
	root, ae := storage.join_path(data_dir, FOLDER_ROOT, a)
	if ae != nil do return false, fault.out_of_memory()
	defer delete(root, a)
	exists, e := check_dir(sys, root, "folder storage root", a)
	if !exists do return false, e
	return check_dir(sys, dir, "folder storage", a)
}

ensure_storage :: proc(sys: ^storage.System, data_dir: string, record: ^Record, allocator: mem.Allocator) -> fault.Error {
	_, err := prepare_storage(sys, data_dir, record, allocator)
	return err
}

@(private)
prepare_storage :: proc(sys: ^storage.System, data_dir: string, record: ^Record, a: mem.Allocator) -> (created: bool, err: fault.Error) {
	dir, e := storage_dir(data_dir, record, a)
	if e.kind != .None do return false, e
	defer delete(dir, a)
	root, ae := storage.join_path(data_dir, FOLDER_ROOT, a)
	if ae != nil do return false, fault.out_of_memory()
	defer delete(root, a)
	exists, root_err := check_dir(sys, root, "folder storage root", a)
	if root_err.kind != .None do return false, root_err
	if !exists {
		e = storage.make_dirs(sys, root, a)
		if e.kind != .None do return false, fault.wrap(e, "create folder storage root", a)
		_, e = check_dir(sys, root, "folder storage root", a, after_create = true)
		if e.kind != .None do return false, e
	}
	exists, e = check_dir(sys, dir, "folder storage", a)
	if exists || e.kind != .None do return false, e
	e = storage.make_dir(sys, dir, a)
	if e.kind != .None do return false, fault.wrap(e, "create folder storage", a)
	return true, {}
}

@(private)
metadata_json :: proc(out: ^gostd.Json_Out, r: ^Record) {
	gostd.json_append_raw(out, "{\n  \"format_version\": 1,\n  \"backend\": ")
	gostd.json_append_string(out, r.backend)
	gostd.json_append_raw(out, ",\n  \"folder_id\": ")
	gostd.json_append_string(out, r.folder_id)
	gostd.json_append_raw(out, ",\n  \"created_at\": ")
	gostd.json_append_string(out, time_text(r.created_at))
	gostd.json_append_raw(out, ",\n  \"updated_at\": ")
	gostd.json_append_string(out, time_text(r.updated_at))
	gostd.json_append_raw(out, "\n}\n")
}

write_metadata :: proc(sys: ^storage.System, data_dir: string, record: ^Record, allocator: mem.Allocator) -> fault.Error {
	a := allocator
	e := ensure_storage(sys, data_dir, record, a)
	if e.kind != .None do return e
	if !valid_saved_time(record.created_at) || !valid_saved_time(record.updated_at) {
		return fault.fixed(1, "encode folder storage metadata: timezone hour outside of range [0,23]")
	}
	dir, err := storage_dir(data_dir, record, a)
	if err.kind != .None do return err
	defer delete(dir, a)
	path, ae := storage.join_path(dir, "meta.json", a)
	if ae != nil do return fault.out_of_memory()
	defer delete(path, a)
	info, stat_err := storage.lstat(sys, path, a)
	if stat_err.kind == .None {
		if info.kind == .Symlink do return message(a, "folder storage metadata must not be a symlink: ", path)
		if info.kind != .Regular do return message(a, "folder storage metadata path exists and is not a regular file: ", path)
	} else if stat_err.kind != .Not_Exist {
		return fault.wrap(stat_err, "stat folder storage metadata", a)
	}
	fault.destroy(&stat_err)
	out: gostd.Json_Out
	metadata_json(&out, record)
	bytes, be := make([]byte, out.used, a)
	if be != nil do return fault.out_of_memory()
	defer delete(bytes, a)
	out = {buffer = bytes}
	metadata_json(&out, record)
	_, e = storage.replace_file(sys, path, bytes, a)
	return fault.wrap(e, "write folder storage metadata", a)
}

remove_storage :: proc(sys: ^storage.System, data_dir: string, record: ^Record, allocator: mem.Allocator) -> fault.Error {
	exists, err := storage_exists(sys, data_dir, record, allocator)
	if !exists do return err
	dir, e := storage_dir(data_dir, record, allocator)
	if e.kind != .None do return e
	defer delete(dir, allocator)
	return fault.wrap(storage.remove_tree(sys, dir, allocator), "remove folder storage", allocator)
}

@(private)
missing_storage :: proc(data_dir: string, r: ^Record, a: mem.Allocator) -> fault.Error {
	dir, err := storage_dir(data_dir, r, a)
	if err.kind != .None do return err
	defer delete(dir, a)
	return message(a, "folder storage path does not exist: ", dir)
}
