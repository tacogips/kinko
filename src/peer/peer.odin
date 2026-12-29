package peer

import "core:crypto"
import "core:mem"
import "core:strings"

import "../app"
import "../fault"
import iroh_peers "../iroh/peers"
import "../secret"
import "../session"
import "../storage"
import "../vault"

Host :: struct { rt: ^app.Runtime, env: ^session.Env, backing: mem.Allocator }

@(private)
Settings :: struct {
	dek: vault.Dek,
	config: vault.Config,
	state: iroh_peers.State,
}

@(private)
destroy :: proc(s: ^Settings) {
	iroh_peers.destroy(&s.state)
	vault.destroy_config(&s.config)
	crypto.zero_explicit(&s.dek, size_of(s.dek))
}

@(private)
load :: proc(h: ^Host, s: ^Settings) -> fault.Error {
	dir := h.rt.opts.data_dir
	_, err := session.load_dek(h.env, dir, &s.dek)
	if err.kind != .None do return err
	s.config, err = vault.load_config(h.env.sys, dir, &s.dek, h.backing)
	if err.kind != .None do return err
	sealed := s.config.values[iroh_peers.CONFIG_KEY]
	plain: secret.Secret
	secret.init(&plain, h.backing)
	defer secret.destroy(&plain)
	if sealed != "" {
		err = vault.open_value(&s.dek, iroh_peers.CONFIG_KEY, sealed, &plain)
		if err.kind == .Out_Of_Memory do return err
		if err.kind != .None {
			fault.destroy(&err)
			return fault.fixed(14, iroh_peers.INVALID_STATE, .Invalid)
		}
	}
	return iroh_peers.decode(secret.view(&plain), &s.state, h.backing)
}

@(private)
save :: proc(h: ^Host, s: ^Settings) -> (storage.Replace_Outcome, fault.Error) {
	body: secret.Secret
	secret.init(&body, h.backing)
	defer secret.destroy(&body)
	if err := iroh_peers.encode(&s.state, &body); err.kind != .None do return .Not_Replaced, err
	sys := h.env.sys
	sealed, err := vault.seal_value(sys, &s.dek, iroh_peers.CONFIG_KEY, body.data[:body.used], h.backing)
	if err.kind != .None do return .Not_Replaced, err
	defer delete(sealed, h.backing)
	if vault.put_config(&s.config, iroh_peers.CONFIG_KEY, sealed) != nil do return .Not_Replaced, fault.out_of_memory()
	return vault.save_config(sys, h.rt.opts.data_dir, &s.dek, &s.config, h.backing)
}

@(private)
lock :: proc(h: ^Host, held: ^storage.Lock) -> fault.Error {
	err := storage.acquire_mutation_lock(h.env.sys, h.rt.opts.data_dir, held, h.backing)
	if err.kind == .None do return {}
	defer fault.destroy(&err)
	return fault.fail(12, "Vault mutation in progress.", err.text, err.kind, h.backing)
}

@(private)
generate :: proc(h: ^Host, s: ^iroh_peers.State) -> fault.Error {
	if s.present do return {}
	if !h.env.sys.random(h.env.sys.data, s.key[:]) || !iroh_peers.key_present(&s.key) {
		return fault.fixed(1, "read random bytes", .Invalid)
	}
	s.present = true
	return {}
}

@(private)
print :: proc(h: ^Host, parts: []string) {
	for part in parts do app.write_quiet(&h.rt.stdout, transmute([]byte)part)
}

@(private)
print_id :: proc(h: ^Host, key: ^[32]byte) {
	id := iroh_peers.id_text(iroh_peers.public_id(key))
	print(h, {string(id[:]), "\n"})
}

show_id :: proc(h: ^Host) -> fault.Error {
	{
		s: Settings
		defer destroy(&s)
		if err := load(h, &s); err.kind != .None do return err
		if s.state.present {
			print_id(h, &s.state.key)
			return {}
		}
	}

	held: storage.Lock
	if err := lock(h, &held); err.kind != .None do return err
	defer storage.release_lock(&held)
	s: Settings
	defer destroy(&s)
	if err := load(h, &s); err.kind != .None do return err
	if !s.state.present {
		if err := generate(h, &s.state); err.kind != .None do return err
		if _, err := save(h, &s); err.kind != .None do return err
	}
	print_id(h, &s.state.key)
	return {}
}

allow :: proc(h: ^Host, name, text_id: string) -> fault.Error {
	if !iroh_peers.check_name(name) do return fault.fixed(11, iroh_peers.BAD_NAME)
	id, ok := iroh_peers.parse_id(text_id)
	if !ok do return fault.fixed(11, iroh_peers.BAD_ID)

	held: storage.Lock
	if err := lock(h, &held); err.kind != .None do return err
	defer storage.release_lock(&held)
	s: Settings
	defer destroy(&s)
	if err := load(h, &s); err.kind != .None do return err
	if err := generate(h, &s.state); err.kind != .None do return err
	changed, err := iroh_peers.allow(&s.state, name, id)
	if err.kind != .None do return err
	if !changed {
		print(h, {"Peer \"", name, "\" is already allowed.\n"})
		return {}
	}
	if _, save_err := save(h, &s); save_err.kind != .None do return save_err
	print(h, {"Allowed peer \"", name, "\".\n"})
	return {}
}

list :: proc(h: ^Host) -> fault.Error {
	s: Settings
	defer destroy(&s)
	if err := load(h, &s); err.kind != .None do return err
	for p in s.state.peers {
		id := iroh_peers.id_text(p.id)
		print(h, {p.name, " ", string(id[:]), "\n"})
	}
	return {}
}

revoke :: proc(h: ^Host, name: string) -> fault.Error {
	if !iroh_peers.check_name(name) do return fault.fixed(11, iroh_peers.BAD_NAME)

	held: storage.Lock
	if err := lock(h, &held); err.kind != .None do return err
	defer storage.release_lock(&held)
	s: Settings
	defer destroy(&s)
	if err := load(h, &s); err.kind != .None do return err
	if err := iroh_peers.revoke(&s.state, name); err.kind != .None do return err
	outcome, err := save(h, &s)
	if err.kind != .None {
		if outcome != .Replaced_Unsynced do return err
		defer fault.destroy(&err)
		text, ae := strings.concatenate({"The device may still be allowed: ", err.text}, h.backing)
		if ae != nil do return fault.out_of_memory(err.code)
		defer delete(text, h.backing)
		return fault.fail(err.code, text, err.cause, err.kind, h.backing)
	}
	print(h, {"Revoked peer \"", name, "\".\n"})
	return {}
}
