package sync_engine

import "core:encoding/json"
import "core:mem"
import "core:strings"
import "../../../src/fault"
import "../../../src/provider"
import "../../../src/storage"
import "../../../src/sync/model"
import "../../../src/sync/run"
import "../../../src/vault"

PASSWORD :: "fixture-sync-password"

prepare_disk :: proc(sys: ^storage.System, dir: string, a: mem.Allocator) -> fault.Error {
	if err := storage.ensure_layout(sys, dir, a); err.kind != .None do return err
	if err := vault.init_vault(sys, dir, PASSWORD, a, vault.CHEAP_KDF); err.kind != .None do return err
	meta, err := vault.load_meta(sys, dir, a)
	if err.kind != .None do return err
	defer vault.destroy_meta(&meta)
	id, ae := strings.clone(MACHINE, a)
	if ae != nil do return fault.out_of_memory()
	delete(meta.machine_id, a)
	meta.machine_id = id
	_, save := vault.save_meta(sys, dir, &meta, a)
	return save
}

load_disk :: proc(sys: ^storage.System, dir: string, s: ^run.Snapshot, a: mem.Allocator) -> fault.Error {
	err: fault.Error
	s.meta, err = vault.load_meta(sys, dir, a)
	if err.kind != .None do return err
	if unwrap_err := vault.unwrap_dek(&s.meta, PASSWORD, &s.dek, a); unwrap_err.kind != .None do return unwrap_err
	s.data, err = vault.load_vault(sys, dir, &s.dek, a)
	if err.kind != .None do return err
	s.config, err = vault.load_config(sys, dir, &s.dek, a)
	return err
}

set_local :: proc(v: ^vault.Vault_Data, entry, value: int) -> fault.Error {
	if value == 0 {
		vault.remove_secret(v, {shared = true}, KEYS[entry])
	} else if vault.put_secret(v, {shared = true}, KEYS[entry], VALUES[value]) != nil {
		return fault.out_of_memory()
	}
	return {}
}

seed_state :: proc(h: ^run.Host, p: ^Remote, s: ^run.Snapshot, state_key: string, values: [3]int, a: mem.Allocator) -> fault.Error {
	rows: [3]model.Change
	n := 0
	for value, i in values {
		if value == 0 do continue
		original := p.there[i]
		p.there[i] = value
		batch, problem := one_record(p, i, h.backing)
		defer provider.destroy_batch(&batch)
		p.there[i] = original
		if problem.err.kind != .None do return problem.err
		observed, err := p.format.observe(&p.ctx, batch.records, a)
		if err.kind != .None do return err
		row := observed[0]
		rows[n] = {
			id = row.id, what = .Record,
			baseline = {
				id = row.id, identity = row.identity, boundary = row.pin.boundary, record_id = row.pin.id,
				name = row.pin.name, revision = row.pin.revision, value_sha256 = row.pin.value_sha256,
			},
		}
		n += 1
	}
	if n == 0 do return {}
	edit := model.Edit{ctx = &p.ctx, changes = rows[:n]}
	text, err := p.format.write_state(&s.stored, &edit, a)
	if err.kind != .None do return err
	defer delete(text, a)
	return run.save_entry(h, s, state_key, text, a)
}

// Encode one known legacy entry using the same field names and order as the
// reference. Only a content hash goes into the fixture state.
legacy_state :: proc(format: ^model.Format, id: model.Identity, record, rev, value: string, a: mem.Allocator) -> (string, fault.Error) {
	name, _, err := format.intended(id, a)
	if err.kind != .None do return "", err
	Legacy_Entry :: struct {
		secret_id, name, scope, key, revision_date, value_sha256: string,
	}
	Legacy_State :: struct { format: int, machine_id, project_id: string, entries: map[string]Legacy_Entry }
	hash := model.sha256_hex(value)
	entries, ae := make(map[string]Legacy_Entry, 1, a)
	if ae != nil do return "", fault.out_of_memory()
	defer delete(entries)
	if _, insert_err := map_insert(&entries, name, {record, name, id.scope, id.key, rev, model.digest_text(&hash)}); insert_err != nil {
		return "", fault.out_of_memory()
	}
	buf, encode_err := json.marshal(Legacy_State{1, id.machine, id.realm, entries}, allocator = a)
	if encode_err != nil do return "", fault.fixed(1, "could not encode legacy state fixture")
	return string(buf), {}
}
