package run

import "core:mem"
import sync ".."
import "../model"
import "../../fault"
import "../../input"
import "../../provider"
import "../../secret"
import "../../session"
import "../../storage"
import "../../vault"

Snapshot :: struct {
	meta: vault.Meta,
	data: vault.Vault_Data,
	config: vault.Config,
	dek: vault.Dek,
	lock: storage.Lock,
	stored: model.Stored,
	state_key: string,
}
Texts :: struct { data, config: string }

@(private)
MAINTENANCE_TEXTS :: Texts{"Vault data could not be loaded for sync maintenance.", "Encrypted config could not be loaded for sync maintenance."}

open_snapshot :: proc(h: ^Host, t: Texts, s: ^Snapshot) -> fault.Error {
	if err := lock_snapshot(h, s); err.kind != .None do return err
	return load_snapshot(h, t, s)
}

@(private)
lock_snapshot :: proc(h: ^Host, s: ^Snapshot) -> fault.Error {
	a := context.allocator
	dir := h.rt.opts.data_dir
	password: secret.Secret
	secret.init(&password, h.backing)
	defer secret.destroy(&password)
	reader: input.Line_Reader
	defer input.line_reader_destroy(&reader)
	answers := input.answers(&h.rt.stdin, &reader)
	if err := input.read_answer_secret(&answers, &h.rt.stderr, "Re-enter password: ", &password); err.kind != .None {
		defer fault.destroy(&err)
		return fault.fail(13, "Could not read or verify the vault password.", err.text, err.kind)
	}
	result, err := session.verify_password(h.env, dir, secret.view(&password), &s.dek)
	if result != .Ok {
		if result == .Wrong || result == .Invalid_Metadata do return err
		defer fault.destroy(&err)
		return fault.fail(13, "Could not read or verify the vault password.", err.text, err.kind)
	}
	if lock_err := storage.acquire_mutation_lock(h.env.sys, dir, &s.lock, a); lock_err.kind != .None {
		defer fault.destroy(&lock_err)
		return fault.fail(12, "Vault mutation is already in progress.", lock_err.text, lock_err.kind)
	}
	s.meta, err = vault.load_meta(h.env.sys, dir, h.backing)
	if err.kind != .None do return load_error(err, "Vault metadata could not be loaded for sync.")
	return {}
}

@(private)
load_snapshot :: proc(h: ^Host, t: Texts, s: ^Snapshot, a := context.allocator) -> fault.Error {
	dir := h.rt.opts.data_dir
	err: fault.Error
	s.data, err = vault.load_vault(h.env.sys, dir, &s.dek, h.backing)
	if err.kind != .None do return load_error(err, t.data, a)
	s.config, err = vault.load_config(h.env.sys, dir, &s.dek, h.backing)
	if err.kind != .None do return load_error(err, t.config, a)
	return {}
}

open_state :: proc(s: ^Snapshot, d: ^provider.Descriptor, key: string) -> fault.Error {
	s.state_key = key
	s.stored = {}
	if key == "" || s.config.values[key] == "" do return {}
	stored, err := d.format.open_state(s.config.values[key], context.allocator)
	if err.kind != .None {
		defer fault.destroy(&err)
		if err.kind == .Out_Of_Memory do return fault.out_of_memory()
		label := provider.message(14, {"Encrypted ", d.label, " sync state is invalid."}, context.allocator)
		defer fault.destroy(&label)
		return fault.fail(14, label.text, err.text, .Sync_State_Invalid)
	}
	s.stored = stored
	return {}
}

save_entry :: proc(h: ^Host, s: ^Snapshot, key, text: string, a: mem.Allocator) -> fault.Error {
	assert(key != "")
	values, ae := make(map[string]string, len(s.config.values) + 1, a)
	if ae != nil do return fault.out_of_memory()
	defer delete(values)
	for name, value in s.config.values {
		_, slot, _, err := map_entry(&values, name)
		if err != nil do return fault.out_of_memory()
		slot^ = value
	}
	_, slot, _, err := map_entry(&values, key)
	if err != nil do return fault.out_of_memory()
	slot^ = text
	borrowed := vault.Config{values = values}
	_, save_err := vault.save_config(h.env.sys, h.rt.opts.data_dir, &s.dek, &borrowed, h.backing)
	return move_save_error(save_err, a)
}

@(private)
save_snapshot_vault :: proc(h: ^Host, s: ^Snapshot, a: mem.Allocator) -> (storage.Replace_Outcome, fault.Error) {
	outcome, err := vault.save_vault(h.env.sys, h.rt.opts.data_dir, &s.dek, &s.data, h.backing)
	return outcome, move_save_error(err, a)
}

@(private)
move_save_error :: proc(err: fault.Error, a: mem.Allocator) -> fault.Error {
	if err.kind == .None || err.allocator == a do return err
	source := err
	defer fault.destroy(&source)
	return fault.clone(err, a)
}

close_snapshot :: proc(s: ^Snapshot) {
	vault.destroy_meta(&s.meta)
	vault.destroy_vault(&s.data)
	vault.destroy_config(&s.config)
	mem.zero_explicit(&s.dek, size_of(s.dek))
	storage.release_lock(&s.lock)
	s^ = {}
}

@(private)
Doctor_Data :: struct { host: ^Host, desc: ^provider.Descriptor, allocator: mem.Allocator }

@(private)
Doctor_View :: struct {
	view: provider.Doctor_Snapshot,
	snapshot: Snapshot,
	allocator: mem.Allocator,
}

doctor_host :: proc(h: ^Host, d: ^provider.Descriptor, a: mem.Allocator) -> provider.Doctor_Host {
	data, ae := new(Doctor_Data, a)
	if ae == nil do data^ = {h, d, a}
	return {
		data = data, open = doctor_open, close = doctor_close, path_map_count = doctor_path_map_count,
		runner = h.runner, random = h.env.sys.random, random_data = h.env.sys.data,
		stdout = h.rt.stdout, stderr = h.rt.stderr, env = h.rt.env, backing = h.backing,
	}
}

@(private)
doctor_open :: proc(data: rawptr) -> (^provider.Doctor_Snapshot, fault.Error) {
	if data == nil do return nil, fault.out_of_memory()
	d := cast(^Doctor_Data)data
	v, ae := new(Doctor_View, d.allocator)
	if ae != nil do return nil, fault.out_of_memory()
	v.allocator = d.allocator
	published := false
	defer if !published {
		close_snapshot(&v.snapshot)
		free(v, d.allocator)
	}
	if err := open_snapshot(d.host, MAINTENANCE_TEXTS, &v.snapshot); err.kind != .None do return nil, err
	if err := open_state(&v.snapshot, d.desc, d.desc.state_key); err.kind != .None do return nil, err
	v.view = {v.snapshot.config.values, v.snapshot.data.shared, i64(v.snapshot.stored.format)}
	published = true
	return &v.view, {}
}

@(private)
doctor_close :: proc(_: rawptr, view: ^provider.Doctor_Snapshot) {
	if view == nil do return
	v := cast(^Doctor_View)view
	close_snapshot(&v.snapshot)
	free(v, v.allocator)
}

@(private)
doctor_path_map_count :: proc(view: ^provider.Doctor_Snapshot) -> (int, fault.Error) {
	maps, err := sync.resolve_path_maps(view.config, nil, context.allocator)
	return len(maps), err
}
