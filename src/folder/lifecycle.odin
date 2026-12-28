package folder

import "core:mem"
import "core:strings"

import "../app"
import "../fault"
import "../gostd"
import "../input"
import "../session"
import "../storage"
import "../vault"

Host :: struct { rt: ^app.Runtime, env: ^session.Env, deps: Deps, backing: mem.Allocator }
Remove_Options :: struct { name: string, keep_storage, yes: bool }
Hold :: struct {
	record: Record,
	mountpoint: string,
	created, armed: bool,
	allocator: mem.Allocator,
	mountpoint_identity: storage.Stat,
}

exit_code :: proc(err: fault.Error) -> int {
	if err.kind == .None do return 0
	if err.code != 0 && err.code != fault.EXIT_FAILURE do return err.code
	if strings.contains(err.text, "vault mutation in progress") || strings.contains(err.text, "folder lifecycle in progress") do return fault.EXIT_LOCK
	for fragment in ([?]string{
		"requires", "unknown folder subcommand", "invalid folder", "folder already registered", "folder not registered",
		"folder already mounted", "folder is mounted", "folder is not mounted", "mountpoint",
	}) {
		if strings.contains(err.text, fragment) do return fault.EXIT_POLICY
	}
	return fault.EXIT_IO
}

@(private)
classify :: proc(err: fault.Error) -> fault.Error {
	return fault.recode(err, exit_code(err))
}

@(private)
Loaded :: struct { dek: vault.Dek, config: vault.Config, records: Records }

@(private)
destroy_loaded :: proc(state: ^Loaded) {
	wipe(state.dek[:])
	vault.destroy_config(&state.config)
	destroy_records(&state.records)
}

@(private)
move_error :: proc(err: fault.Error, a: mem.Allocator) -> fault.Error {
	old := err
	defer fault.destroy(&old)
	if old.kind == .None do return {}
	if old.kind == .Out_Of_Memory do return fault.out_of_memory(old.code)
	return fault.fail(old.code, old.text, old.cause, old.kind, a)
}

@(private)
load :: proc(h: ^Host, into: ^Loaded, a: mem.Allocator) -> fault.Error {
	dir := h.rt.opts.data_dir
	context.allocator = h.backing
	_, err := session.load_dek(h.env, dir, &into.dek)
	if err.kind != .None do return move_error(err, a)
	into.config, err = vault.load_config(h.env.sys, dir, &into.dek, h.backing)
	if err.kind != .None do return move_error(err, a)
	into.records, err = load_records(&into.config, h.backing)
	return move_error(err, a)
}

@(private)
lookup :: proc(h: ^Host, state: ^Loaded, name: string, a: mem.Allocator) -> (int, fault.Error) {
	opts := &h.rt.opts
	index, err := find(&state.records, opts.profile, opts.path, name, a)
	if err.kind != .None do return -1, err
	if index < 0 do return -1, message(a, "folder not registered: ", name)
	return index, {}
}

@(private)
target :: proc(h: ^Host, r: ^Record, point: string) -> Target {
	return {h.env.sys, h.rt.opts.data_dir, r, point, h.backing}
}

@(private)
acquire_lifecycle :: proc(t: ^Target, lock: ^storage.Lock, a: mem.Allocator) -> fault.Error {
	err := check_storage_id(t.record.folder_id, a)
	if err.kind != .None do return err
	dir, ae := storage.join_path(t.data_dir, storage.LOCK_DIR, a)
	if ae != nil do return fault.out_of_memory()
	defer delete(dir, a)
	name, ne := strings.concatenate({"folder-", t.record.folder_id, ".lifecycle.lock"}, a)
	if ne != nil do return fault.out_of_memory()
	defer delete(name, a)
	path, pe := storage.join_path(dir, name, a)
	if pe != nil do return fault.out_of_memory()
	defer delete(path, a)
	return storage.acquire_lock(t.sys, path, lock, a)
}

@(private)
lifecycle_error :: proc(err: fault.Error, a: mem.Allocator) -> fault.Error {
	return fault.wrap(err, "folder lifecycle in progress", a)
}

@(private)
write_line :: proc(out: ^app.Output, a: mem.Allocator, parts: ..string, quiet := false) {
	text, ae := strings.concatenate(parts, a)
	if ae != nil do return
	defer delete(text, a)
	if quiet {
		app.write_quiet(out, transmute([]byte)text)
	} else {
		err := app.write(out, transmute([]byte)text)
		fault.destroy(&err)
	}
}

@(private)
check_mountpoint :: proc(sys: ^storage.System, point: string, a: mem.Allocator) -> (bool, fault.Error) {
	info, err := storage.lstat(sys, point, a)
	if err.kind == .Not_Exist {
		fault.destroy(&err)
		return false, {}
	}
	if err.kind != .None do return false, fault.wrap(err, "stat folder mountpoint", a)
	if info.kind != .Directory do return false, message(a, "folder mountpoint exists and is not a directory: ", point)
	return true, {}
}

@(private)
prepare_mountpoint :: proc(t: ^Target, a: mem.Allocator) -> (storage.Stat, fault.Error) {
	exists, err := check_mountpoint(t.sys, t.mountpoint, a)
	if err.kind != .None do return {}, err
	if !exists {
		parent, ae := gostd.dir_path(t.mountpoint, a)
		if ae != nil do return {}, fault.out_of_memory()
		defer delete(parent, a)
		err = storage.make_dirs(t.sys, parent, a)
		if err.kind != .None do return {}, fault.wrap(err, "create folder mountpoint", a)
		err = storage.make_dir(t.sys, t.mountpoint, a)
		if err.kind == .None {
			identity, stat_err := storage.lstat(t.sys, t.mountpoint, a)
			if stat_err.kind != .None do return {}, fault.wrap(stat_err, "stat created folder mountpoint", a)
			if identity.kind != .Directory || identity.inode == 0 {
				return {}, message(a, "cannot identify created folder mountpoint: ", t.mountpoint)
			}
			return identity, {}
		}
		if err.kind != .Exist do return {}, fault.wrap(err, "create folder mountpoint", a)
		fault.destroy(&err)
		// A directory created by another process is pre-existing from the owner's perspective.
		_, err = check_mountpoint(t.sys, t.mountpoint, a)
		if err.kind != .None do return {}, err
	}
	entries, e := storage.list_dir(t.sys, t.mountpoint, a)
	if e.kind != .None do return {}, fault.wrap(e, "read folder mountpoint", a)
	defer {
		for entry in entries do delete(entry, a)
		delete(entries, a)
	}
	if len(entries) != 0 do return {}, message(a, "folder mountpoint is not empty: ", t.mountpoint)
	return {}, {}
}

@(private)
save :: proc(h: ^Host, state: ^Loaded, a: mem.Allocator) -> (storage.Replace_Outcome, fault.Error) {
	err := store_records(&state.config, &state.records, h.backing)
	if err.kind != .None do return .Not_Replaced, move_error(err, a)
	outcome, e := vault.save_config(h.env.sys, h.rt.opts.data_dir, &state.dek, &state.config, h.backing)
	return outcome, fault.wrap(move_error(e, a), "write encrypted folder config", a)
}

add :: proc(h: ^Host, name: string) -> fault.Error {
	return classify(add_impl(h, name, context.allocator))
}

@(private)
add_impl :: proc(h: ^Host, name: string, a: mem.Allocator) -> fault.Error {
	err := require_name("add", name, a)
	if err.kind != .None do return err
	opts := &h.rt.opts
	sys := h.env.sys
	info, e := storage.stat(sys, opts.path, a)
	if e.kind != .None do return fault.wrap(e, "stat folder scope path", a)
	if info.kind != .Directory do return message(a, "folder scope path is not a directory: ", opts.path)
	point, pe := storage.join_path(opts.path, name, a)
	if pe != nil do return fault.out_of_memory()
	defer delete(point, a)
	_, err = check_mountpoint(sys, point, a)
	if err.kind != .None do return err
	lock: storage.Lock
	err = storage.acquire_mutation_lock(sys, opts.data_dir, &lock, a)
	if err.kind != .None do return fault.wrap(err, "vault mutation in progress", a)
	defer storage.release_lock(&lock)
	state: Loaded
	defer destroy_loaded(&state)
	err = load(h, &state, a)
	if err.kind != .None do return err
	index, find_err := find(&state.records, opts.profile, opts.path, name, a)
	if find_err.kind != .None do return find_err
	if index >= 0 do return message(a, "folder already registered: ", name)

	profile := gostd.trim_space(opts.profile)
	if profile == "" do return fault.fixed(1, "profile must not be empty")
	clean, ce := gostd.clean_path(opts.path, a)
	if ce != nil do return fault.out_of_memory()
	defer delete(clean, a)
	id: [64]byte
	err = derive_id(profile, clean, name, &id, a)
	if err.kind != .None do return err
	stamp: [35]byte
	now := gostd.format_rfc3339(sys.now_unix_ns(sys.data), true, stamp[:])
	view := Record{name, profile, clean, BACKEND_NAME, string(id[:]), now, now}
	err = check_ignore(sys, opts.path, a)
	if err.kind != .None do return err
	created, storage_err := prepare_storage(sys, opts.data_dir, &view, a)
	if storage_err.kind != .None do return storage_err
	keep_storage := false
	defer if created && !keep_storage {
		cleanup := remove_storage(sys, opts.data_dir, &view, a)
		fault.destroy(&cleanup)
	}

	err = ensure_image(h, &state.dek, &view, point, a)
	if err.kind != .None do return err
	err = write_metadata(sys, opts.data_dir, &view, a)
	if err.kind != .None do return err
	err = append_record(&state.records, &view)
	if err.kind != .None do return err

	ignore: Gitignore
	defer close_ignore(sys, &ignore, a)
	err = ignore_folder(sys, opts.path, name, &ignore, a)
	if err.kind != .None do return err
	outcome, save_err := save(h, &state, a)
	keep_storage = outcome != .Not_Replaced
	if save_err.kind != .None {
		if ignore.changed && outcome == .Not_Replaced do return combine_undo(save_err, undo_ignore(sys, &ignore, a), a)
		return save_err
	}
	write_line(&h.rt.stdout, a, "folder added: ", name, "\n")
	return {}
}

@(private)
append_record :: proc(records: ^Records, view: ^Record) -> fault.Error {
	a := records.allocator
	if records.items == nil {
		items, ae := make([dynamic]Record, 0, 1, a)
		if ae != nil do return fault.out_of_memory()
		records.items = items
	} else if reserve(&records.items, len(records.items)+1) != nil {
		return fault.out_of_memory()
	}
	item, e := clone_record(view, a)
	if e.kind != .None do return e
	_, ae := append(&records.items, item)
	if ae != nil {
		destroy_record(&item, a)
		return fault.out_of_memory()
	}
	return {}
}

@(private)
ensure_image :: proc(h: ^Host, dek: ^vault.Dek, r: ^Record, point: string, a: mem.Allocator) -> fault.Error {
	password: [44]byte
	defer wipe(password[:])
	err := derive_secret(dek, r, &password, h.backing)
	if err.kind != .None do return move_error(err, a)
	t := target(h, r, point)
	return h.deps.backend.ensure(h.deps.backend.ctx, &t, string(password[:]), a)
}

remove :: proc(h: ^Host, o: Remove_Options) -> fault.Error {
	return classify(remove_impl(h, o, context.allocator))
}

@(private)
remove_impl :: proc(h: ^Host, o: Remove_Options, a: mem.Allocator) -> fault.Error {
	err := require_name("remove", o.name, a)
	if err.kind != .None do return err
	state: Loaded
	defer destroy_loaded(&state)
	err = load(h, &state, a)
	if err.kind != .None do return err
	index, find_err := lookup(h, &state, o.name, a)
	if find_err.kind != .None do return find_err
	sys, dir := h.env.sys, h.rt.opts.data_dir
	mutation, lifecycle: storage.Lock
	err = storage.acquire_mutation_lock(sys, dir, &mutation, a)
	if err.kind != .None do return fault.wrap(err, "vault mutation in progress", a)
	defer storage.release_lock(&mutation)
	t := target(h, &state.records.items[index], "")
	err = acquire_lifecycle(&t, &lifecycle, a)
	if err.kind != .None do return lifecycle_error(err, a)
	defer storage.release_lock(&lifecycle)
	destroy_loaded(&state)
	err = load(h, &state, a)
	if err.kind != .None do return err
	index, err = lookup(h, &state, o.name, a)
	if err.kind != .None do return err
	r := &state.records.items[index]
	mounted, status_err := mount_state(h, r, a)
	if status_err.kind != .None do return status_err
	if mounted.mounted do return message(a, "folder is mounted: ", r.name)
	if !o.keep_storage && !o.yes {
		ok, confirm_err := confirm_remove(h, r.name, a)
		if confirm_err.kind != .None do return confirm_err
		if !ok {
			write_line(&h.rt.stdout, a, "aborted\n")
			return {}
		}
	}
	removed, clone_err := clone_record(r, state.records.allocator)
	if clone_err.kind != .None do return move_error(clone_err, a)
	defer destroy_record(&removed, state.records.allocator)
	err = remove_matching(&state.records, &removed, a)
	if err.kind != .None do return err
	_, err = save(h, &state, a)
	if err.kind != .None do return err
	if !o.keep_storage {
		err = remove_storage(sys, dir, &removed, a)
		if err.kind != .None {
			prefix :: "folder registration removed but storage deletion failed; remove leftover storage manually"
			leftover, path_err := storage_dir(dir, &removed, a)
			fault.destroy(&path_err)
			if leftover == "" do return fault.wrap(err, prefix, a)
			defer delete(leftover, a)
			return wrap_parts(err, a, prefix, " at ", leftover)
		}
	}
	write_line(&h.rt.stdout, a, "folder removed: ", o.name, "\n")
	return {}
}

@(private)
remove_matching :: proc(records: ^Records, target: ^Record, a: mem.Allocator) -> fault.Error {
	clean, ae := gostd.clean_path(target.path, a)
	if ae != nil do return fault.out_of_memory()
	defer delete(clean, a)
	for i := len(records.items)-1; i >= 0; i -= 1 {
		r := &records.items[i]
		if r.name != target.name do continue
		match, e := scope_matches(r, target.profile, clean, a)
		if e.kind != .None do return e
		if match {
			destroy_record(r, records.allocator)
			ordered_remove(&records.items, i)
		}
	}
	return {}
}

@(private)
confirm_remove :: proc(h: ^Host, name: string, a: mem.Allocator) -> (bool, fault.Error) {
	quoted, ae := gostd.quote(name, a)
	if ae != nil do return false, fault.out_of_memory()
	defer delete(quoted, a)
	prompt, pe := strings.concatenate({"Remove folder ", quoted, " and delete encrypted storage? [y/N]: "}, a)
	if pe != nil do return false, fault.out_of_memory()
	defer delete(prompt, a)
	reader := input.Line_Reader{input = &h.rt.stdin}
	defer input.line_reader_destroy(&reader)
	return input.confirm(&reader, &h.rt.stderr, prompt)
}
