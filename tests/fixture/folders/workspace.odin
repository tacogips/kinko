package folders

import "core:crypto"
import "core:mem"
import "core:os"
import "core:strings"

import "../../../src/app"
import "../../../src/fault"
import "../../../src/folder"
import "../../../src/session"
import "../../../src/storage"
import "../../../src/vault"
import "../stores"
import "../vaults"

NAME :: "private"
PASSWORD :: "folder-fixture-password"

// This fixture owns paths under its temporary root and uses only an in-memory store.
Workspace :: struct {
	root, point, ignore, storage_dir, lifecycle, config: string,
	record: folder.Record,
	sys: storage.System,
	fake_sys: vaults.Fake_System,
	store: stores.Fake_Store,
	env: session.Env,
	rt: app.Runtime,
	backend: Fake_Folders,
	exit: Exit_Script,
	host: folder.Host,
	allocator: mem.Allocator,
	id: [64]byte,
}

setup :: proc(w: ^Workspace, allocator: mem.Allocator, parent := "", random: []byte = nil) -> fault.Error {
	a := allocator
	w.allocator = a
	root, err := os.make_directory_temp(parent, "kinko-folder-test-*", a)
	if err != nil do return fault.fail(1, os.error_string(err), allocator = a)
	w.root = root
	w.fake_sys = {pid = 1001, now = 1_767_225_600_750_000_000, random = random}
	w.sys = vaults.fake_system(&w.fake_sys)
	w.store.allocator = a
	w.backend.allocator = a
	w.env = {stores.fake_store(&w.store), &w.sys}
	data, de := storage.join_path(root, "data", a)
	if de != nil do return fault.out_of_memory()
	w.rt.opts.data_dir = data
	project, pe := storage.join_path(root, "project", a)
	if pe != nil do return fault.out_of_memory()
	w.rt.opts.path = project
	w.rt.opts.profile = "default"
	config, ce := storage.join_path(root, "bootstrap.toml", a)
	if ce != nil do return fault.out_of_memory()
	w.rt.opts.config_path = config
	point, me := storage.join_path(project, NAME, a)
	if me != nil do return fault.out_of_memory()
	w.point = point
	ignore, ie := storage.join_path(project, ".gitignore", a)
	if ie != nil do return fault.out_of_memory()
	w.ignore = ignore
	e := folder.derive_id("default", project, NAME, &w.id, a)
	if e.kind != .None do return e
	w.record = {name = NAME, profile = "default", path = project, folder_id = string(w.id[:]), backend = folder.BACKEND_NAME}
	w.storage_dir, e = folder.storage_dir(data, &w.record, a)
	if e.kind != .None do return e
	lock, le := strings.concatenate({data, "/lock/folder-", w.record.folder_id, ".lifecycle.lock"}, a)
	if le != nil do return fault.out_of_memory()
	w.lifecycle = lock
	w.config, ce = storage.vault_path(data, storage.CONFIG_FILE, a)
	if ce != nil do return fault.out_of_memory()
	w.host = {&w.rt, &w.env, {fake_backend(&w.backend), scripted_exit(&w.exit)}, a}
	e = storage.make_dir(&w.sys, project, a)
	if e.kind != .None do return e
	e = storage.ensure_layout(&w.sys, data, a)
	if e.kind != .None do return e
	e = vault.init_vault(&w.sys, data, PASSWORD, a, vault.CHEAP_KDF)
	if e.kind != .None do return e
	return session.unlock(&w.env, data, 0, true, PASSWORD)
}

teardown :: proc(w: ^Workspace) {
	a := w.allocator
	destroy(&w.backend)
	stores.destroy(&w.store)
	if w.root != "" {
		e := storage.remove_tree(nil, w.root, a)
		fault.destroy(&e)
	}
	for path in ([?]string{w.root, w.point, w.ignore, w.storage_dir, w.lifecycle, w.config,
		w.rt.opts.path, w.rt.opts.data_dir, w.rt.opts.config_path}) {
		delete(path, a)
	}
	w^ = {}
}

read_records :: proc(w: ^Workspace, a: mem.Allocator) -> (folder.Records, fault.Error) {
	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	_, err := session.load_dek(&w.env, w.rt.opts.data_dir, &dek)
	if err.kind != .None do return {}, err
	cfg, e := vault.load_config(&w.sys, w.rt.opts.data_dir, &dek, a)
	if e.kind != .None do return {}, e
	defer vault.destroy_config(&cfg)
	return folder.load_records(&cfg, a)
}
