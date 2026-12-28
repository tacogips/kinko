package admin

import "core:crypto"
import "core:slice"

import "../fault"
import "../session"
import "../storage"
import "../vault"

config_show :: proc(h: ^Host) -> fault.Error {
	dir := h.rt.opts.data_dir
	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	_, err := session.load_dek(h.env, dir, &dek)
	if err.kind != .None do return err
	config, load_err := vault.load_config(h.env.sys, dir, &dek, h.backing)
	if load_err.kind != .None do return load_err
	defer vault.destroy_config(&config)
	a := context.temp_allocator
	keys, ae := make([]string, len(config.values), a)
	if ae != nil do return fault.out_of_memory()
	defer delete(keys, a)
	i := 0
	for key in config.values {
		keys[i] = key
		i += 1
	}
	slice.sort(keys)
	for key in keys {
		quiet(&h.rt.stdout, key)
		quiet(&h.rt.stdout, "=")
		quiet(&h.rt.stdout, config.values[key])
		quiet(&h.rt.stdout, "\n")
	}
	return {}
}

config_set :: proc(h: ^Host, key, value: string) -> fault.Error {
	dir := h.rt.opts.data_dir
	sys := h.env.sys
	mutation: storage.Lock
	if err := storage.acquire_mutation_lock(sys, dir, &mutation, context.allocator); err.kind != .None {
		return diagnostic(12, "Vault mutation in progress.", err)
	}
	defer storage.release_lock(&mutation)

	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	_, err := session.load_dek(h.env, dir, &dek)
	if err.kind != .None do return err
	config, load_err := vault.load_config(sys, dir, &dek, h.backing)
	if load_err.kind != .None do return load_err
	defer vault.destroy_config(&config)
	if vault.put_config(&config, key, value) != nil do return fault.out_of_memory()
	_, err = vault.save_config(sys, dir, &dek, &config, h.backing)
	return err
}
