package kinko_archive

import "core:crypto"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"

import "../app"
import "../fault"
import "../gostd"
import "../secret"
import "../storage"
import "../vault"

backup :: proc(h: ^Host, o: Backup_Options) -> fault.Error {
	a := context.allocator
	rt := h.rt
	dest, dest_err := absolute(rt, o.destination, "Failed to resolve backup destination.", a)
	if dest_err.kind != .None do return dest_err
	defer delete(dest, a)
	dir, dir_err := absolute(rt, rt.opts.data_dir, "Failed to resolve kinko data directory.", a)
	if dir_err.kind != .None do return dir_err
	defer delete(dir, a)

	password: secret.Secret
	secret.init(&password, h.backing)
	defer secret.destroy(&password)
	if err := read_password(rt, o.password, false, &password, a); err.kind != .None do return err
	if err := secret.sanitize_password(secret.view(&password), &password); err.kind != .None {
		return replace_error(a, err, fault.EXIT_AUTH, "current password is invalid")
	}

	lock: storage.Lock
	if err := storage.acquire_mutation_lock(h.sys, rt.opts.data_dir, &lock, a); err.kind != .None {
		return replace_error(a, err, fault.EXIT_LOCK, "Backup could not acquire mutation lock.")
	}
	defer storage.release_lock(&lock)
	if err := verify_backup(h, secret.view(&password), a); err.kind != .None do return err

	has_bootstrap: bool
	entries, collect_err := collect_entries(h.sys, rt.opts.data_dir, rt.opts.config_path, h.backing, &has_bootstrap)
	if collect_err.kind != .None do return move_error(a, fault.recode(collect_err, fault.EXIT_IO))
	defer destroy_entries(entries, h.backing)
	if err := make_destination(h.sys, dir, dest, a); err.kind != .None do return err

	file, ae := backup_name(h.sys, dest, a)
	if ae != nil do return fault.out_of_memory(fault.EXIT_IO)
	defer delete(file, a)
	_, stat_err := storage.stat(h.sys, file, a)
	#partial switch stat_err.kind {
	case .None:
		return message(a, fault.EXIT_POLICY, {"backup archive already exists: ", file})
	case .Not_Exist:
		fault.destroy(&stat_err)
	case:
		return replace_error(a, stat_err, fault.EXIT_IO, "Failed to check backup archive path.")
	}
	if err := write_archive(h.sys, file, secret.view(&password), entries, h.backing); err.kind != .None {
		return move_error(a, err)
	}
	print_parts(&rt.stdout, "backup written: ", file, "\n")
	// A normal backup has one entry for each required file plus the manifest.
	// The optional bootstrap entry is always written last.
	warn_backup(&rt.stderr, entries[1:len(entries) - int(has_bootstrap)], a)
	return {}
}

@(private)
print_parts :: proc(out: ^app.Output, parts: ..string) {
	for part in parts do app.write_quiet(out, transmute([]byte)part)
}

@(private)
verify_backup :: proc(h: ^Host, password: string, a: mem.Allocator) -> fault.Error {
	meta, err := vault.load_meta(h.sys, h.rt.opts.data_dir, a)
	if err.kind != .None do return fault.recode(fault.wrap(err, "load vault metadata", a), fault.EXIT_AUTH)
	defer vault.destroy_meta(&meta)
	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	err = vault.unwrap_dek(&meta, password, &dek, h.backing)
	#partial switch err.kind {
	case .None: return {}
	case .Metadata_Invalid:
		return fault.recode(fault.wrap(err, "metadata/KDF parameters rejected by safety validation", a), fault.EXIT_AUTH)
	case .Decrypt_Failed:
		return replace_error(a, err, fault.EXIT_AUTH, "current password is invalid")
	case:
		return fault.recode(fault.wrap(err, "verify current password", a), fault.EXIT_AUTH)
	}
}

@(private)
make_destination :: proc(sys: ^storage.System, dir, dest: string, a: mem.Allocator) -> fault.Error {
	inside, err := storage.contains(sys, dir, dest, a)
	if err.kind != .None do return replace_error(a, err, fault.EXIT_IO, "Failed to create backup destination directory.")
	if inside do return message(a, fault.EXIT_POLICY, {"destination directory must not be inside kinko data dir: ", dest})
	if mkdir_err := storage.make_dirs(sys, dest, a); mkdir_err.kind != .None {
		return replace_error(a, mkdir_err, fault.EXIT_IO, "Failed to create backup destination directory.")
	}
	return {}
}

@(private)
backup_name :: proc(sys: ^storage.System, dest: string, a: mem.Allocator) -> (string, mem.Allocator_Error) {
	stamp: [35]byte
	utc := gostd.format_rfc3339(sys.now_unix_ns(sys.data), false, stamp[:])
	// RFC3339 at nanosecond-clock dates always has a four-digit year.
	name: [33]byte
	out := gostd.Json_Out{buffer = name[:]}
	for part in ([8]string{"kinko-backup-", utc[:4], utc[5:7], utc[8:13], utc[14:16], utc[17:19], "Z", ".zip"}) {
		gostd.json_append_raw(&out, part)
	}
	return storage.join_path(dest, string(name[:out.used]), a)
}

@(private)
Source :: struct { name, path: string }

@(private)
drop_sources :: proc(sources: []Source, a: mem.Allocator) {
	for source in sources {
		delete(source.name, a)
		delete(source.path, a)
	}
}

@(private)
append_source :: proc(sources: ^[dynamic]Source, path, prefix, name: string, a: mem.Allocator) -> fault.Error {
	owned_path, pe := strings.clone(path, a)
	if pe != nil do return fault.out_of_memory()
	entry, ae := strings.concatenate({prefix, name}, a)
	if ae != nil {
		delete(owned_path, a)
		return fault.out_of_memory()
	}
	if _, err := append(sources, Source{entry, owned_path}); err != nil {
		drop_sources({Source{entry, owned_path}}, a)
		return fault.out_of_memory()
	}
	return {}
}

@(private)
walk_backup :: proc(sys: ^storage.System, path, relative: string, sources: ^[dynamic]Source, a: mem.Allocator) -> fault.Error {
	names, list_err := storage.list_dir(sys, path, a)
	if list_err.kind != .None do return fault.wrap(list_err, "walk backup source tree", a)
	defer {
		for name in names do delete(name, a)
		delete(names, a)
	}
	for name in names {
		child, pe := storage.join_path(path, name, a)
		if pe != nil do return fault.out_of_memory()
		defer delete(child, a)
		if relative == "vault/" && name == storage.MUTATION_LOCK do continue
		info, err := storage.lstat(sys, child, a)
		if err.kind != .None do return fault.wrap(err, "walk backup source tree", a)
		switch info.kind {
		case .Symlink:
			return message(a, fault.EXIT_IO, {"backup source must not contain symlinks: ", child})
		case .Other:
			return message(a, fault.EXIT_IO, {"backup source must be a regular file: ", child})
		case .Regular:
			prefix, ae := strings.concatenate({ROOT, relative}, a)
			if ae != nil do return fault.out_of_memory()
			defer delete(prefix, a)
			if append_err := append_source(sources, child, prefix, name, a); append_err.kind != .None do return append_err
		case .Directory:
			if relative == "" && (name == storage.FOLDER_ROOT || name == storage.LOCK_DIR) do continue
			rel, ae := strings.concatenate({relative, name, "/"}, a)
			if ae != nil do return fault.out_of_memory()
			defer delete(rel, a)
			if walk_err := walk_backup(sys, child, rel, sources, a); walk_err.kind != .None do return walk_err
		}
	}
	return {}
}

@(private)
regular_source :: proc(a: mem.Allocator, path: string, kind: storage.File_Kind, bootstrap: bool) -> fault.Error {
	label := "bootstrap config" if bootstrap else "backup source"
	switch kind {
	case .Regular: return {}
	case .Symlink: return message(a, fault.EXIT_IO, {label, " must not be a symlink: ", path})
	case .Directory: return message(a, fault.EXIT_IO, {label, " path is a directory: " if bootstrap else " is a directory: ", path})
	case .Other: return message(a, fault.EXIT_IO, {label, " must be a regular file: ", path})
	}
	return {}
}

@(private)
read_source :: proc(sys: ^storage.System, source: Source, a: mem.Allocator) -> ([]byte, i64, fault.Error) {
	path := source.path
	info, stat_err := storage.lstat(sys, path, a)
	if stat_err.kind != .None do return nil, 0, wrap_path(a, stat_err, fault.EXIT_IO, "stat backup source ", path)
	if kind_err := regular_source(a, path, info.kind, false); kind_err.kind != .None do return nil, 0, kind_err

	file: storage.File
	if err := storage.open_regular(sys, path, &file, a); err.kind != .None {
		return nil, 0, wrap_path(a, err, fault.EXIT_IO, "read backup source ", path)
	}
	data, seconds, err := read_open_source(sys, &file, source, info, a)
	close_err := storage.file_close(sys, &file, a)
	if err.kind != .None {
		fault.destroy(&close_err)
		return nil, 0, err
	}
	if close_err.kind != .None {
		wipe(data)
		delete(data, a)
		return nil, 0, wrap_path(a, close_err, fault.EXIT_IO, "read backup source ", path)
	}
	return data, seconds, {}
}

@(private)
read_open_source :: proc(sys: ^storage.System, file: ^storage.File, source: Source, expected: storage.Stat, a: mem.Allocator) -> ([]byte, i64, fault.Error) {
	path := source.path
	info, stat_err := storage.file_stat(sys, file, a)
	if stat_err.kind != .None do return nil, 0, wrap_path(a, stat_err, fault.EXIT_IO, "stat backup source ", path)
	if info.kind != .Regular || info.device != expected.device || info.inode != expected.inode {
		return nil, 0, message(a, fault.EXIT_IO, {"backup source changed while it was read: ", path})
	}
	if info.size > MAX_ENTRY_SIZE do return nil, 0, entry_size_error(source.name, a)
	data, end, read_err := storage.file_read_sized(sys, file, int(info.size), a)
	if read_err.kind != .None do return nil, 0, wrap_path(a, read_err, fault.EXIT_IO, "read backup source ", path)
	if end != .Exact do return nil, 0, message(a, fault.EXIT_IO, {"backup source changed while it was read: ", path})
	return data, info.mtime_seconds, {}
}

collect :: proc(sys: ^storage.System, data_dir, config_path: string, allocator: mem.Allocator) -> ([]Entry, fault.Error) {
	has_bootstrap: bool
	return collect_entries(sys, data_dir, config_path, allocator, &has_bootstrap)
}

@(private)
collect_entries :: proc(sys: ^storage.System, data_dir, config_path: string, allocator: mem.Allocator, has_bootstrap: ^bool) -> ([]Entry, fault.Error) {
	a := allocator
	sources, sources_err := make([dynamic]Source, a)
	if sources_err != nil do return nil, fault.out_of_memory()
	defer {
		drop_sources(sources[:], a)
		delete(sources)
	}
	root, root_err := storage.lstat(sys, data_dir, a)
	if root_err.kind != .None do return nil, fault.wrap(root_err, "walk backup source tree", a)
	if root.kind == .Directory {
		if err := walk_backup(sys, data_dir, "", &sources, a); err.kind != .None do return nil, err
	}
	required: [4]bool
	canonical := VAULT_ENTRIES
	for source in sources {
		if index, found := slice.linear_search(canonical[:], source.name); found do required[index] = true
	}
	for name, i in VAULT_FILES {
		if required[i] do continue
		path, ae := storage.vault_path(data_dir, name, a)
		if ae != nil do return nil, fault.out_of_memory()
		defer delete(path, a)
		return nil, message(a, fault.EXIT_IO, {"backup required source missing: ", path})
	}
	slice.sort_by(sources[:], proc(x, y: Source) -> bool { return x.name < y.name })
	bootstrap := false
	cfg, cfg_err := storage.lstat(sys, config_path, a)
	#partial switch cfg_err.kind {
	case .None:
		if err := regular_source(a, config_path, cfg.kind, true); err.kind != .None do return nil, err
		clean, ce := gostd.clean_path(config_path, a)
		if ce != nil do return nil, fault.out_of_memory()
		defer delete(clean, a)
		if err := append_source(&sources, config_path, BOOTSTRAP_PREFIX, base_name(clean), a); err.kind != .None do return nil, err
		bootstrap = true
	case .Not_Exist:
		fault.destroy(&cfg_err)
	case:
		return nil, fault.wrap(cfg_err, "stat bootstrap config", a)
	}

	entries, ae := make([]Entry, len(sources) + 1, a)
	if ae != nil do return nil, fault.out_of_memory()
	published := false
	defer if !published do destroy_entries(entries, a)
	for &source, i in sources {
		data, seconds, err := read_source(sys, source, a)
		if err.kind != .None do return nil, err
		entries[i + 1] = {source.name, data, seconds}
		source.name = ""
	}
	now := sys.now_unix_ns(sys.data)
	out: gostd.Json_Out
	encode_manifest(&out, entries[1:], bootstrap, now)
	body, be := make([]byte, out.used, a)
	if be != nil do return nil, fault.out_of_memory()
	name, ne := strings.clone(MANIFEST_NAME, a)
	if ne != nil {
		delete(body, a)
		return nil, fault.out_of_memory()
	}
	out = {buffer = body}
	encode_manifest(&out, entries[1:], bootstrap, now)
	entries[0] = {name, body, now / 1000000000}
	has_bootstrap^ = bootstrap
	published = true
	return entries, {}
}

destroy_entries :: proc(entries: []Entry, allocator: mem.Allocator) {
	for entry in entries {
		delete(entry.name, allocator)
		wipe(entry.data)
		delete(entry.data, allocator)
	}
	delete(entries, allocator)
}

@(private)
warn_backup :: proc(out: ^app.Output, entries: []Entry, a: mem.Allocator) {
	warned := false
	canonical := VAULT_ENTRIES
	for entry in entries {
		if _, required := slice.linear_search(canonical[:], entry.name); required do continue
		name := entry.name[len(ROOT):]
		if !warned {
			print_parts(out, "warning: this backup cannot be restored until these files are removed from the data directory: ")
			warned = true
		} else {
			print_parts(out, ", ")
		}
		printable := utf8.valid_string(name)
		for r in name do printable = printable && gostd.is_print(r)
		if printable {
			print_parts(out, name)
		} else {
			quoted, ae := gostd.quote(name, a)
			if ae == nil {
				print_parts(out, quoted)
				delete(quoted, a)
			} else {
				print_parts(out, "<unprintable name>")
			}
		}
	}
	if warned do print_parts(out, "\n")
}
