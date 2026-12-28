package main

import "core:crypto"
import "core:fmt"
import "core:os"
import "core:strconv"
import "../../../../src/fault"
import "../../../../src/storage"
import "../../../../src/vault"

PASSWORD :: "vault-parity-fixture"
VALUE :: "fixture<&>\u2028"
CONFIG_VALUE :: `{"unknown":"kept"}`

main :: proc() {
	if len(os.args) != 6 || os.args[1] != "--kinko-dir" || os.args[3] != "--config" do os.exit(2)
	dir, config := os.args[2], os.args[4]
	a := context.allocator
	if dir == "" || config == "" do os.exit(2)
	data_env := os.get_env("KINKO_DATA_DIR", a)
	config_env := os.get_env("KINKO_CONFIG", a)
	if data_env != dir || config_env != config do os.exit(2)
	delete(data_env, a)
	delete(config_env, a)
	sys := storage.system()
	err := run(&sys, dir, config, os.args[5])
	code := fault.exit_status(err)
	if code != 0 do fmt.eprintln(err.text)
	fault.destroy(&err)
	os.exit(code)
}

run :: proc(sys: ^storage.System, dir, config, command: string) -> fault.Error {
	a := context.allocator
	if command == "publish-lock-fixture" {
		buf: [24]byte
		pid, ok := strconv.parse_i64_of_base(os.get_env(buf[:], "KINKO_VAULT_TEST_PID"), 10)
		if !ok || pid <= 0 do return fault.fixed(1, "expected the live fixture owner PID")
		owner := sys^
		owner.data = &pid
		owner.process_id = proc(data: rawptr) -> i64 { return (^i64)(data)^ }
		path, ae := storage.vault_path(dir, storage.MUTATION_LOCK, a)
		if ae != nil do return fault.out_of_memory()
		defer delete(path, a)
		op: storage.Lock_Attempt
		err := storage.begin_lock_attempt(&owner, path, &op, 0, a)
		if err.kind != .None do return err
		defer storage.destroy_lock_attempt(&op)
		storage.lock_step(&owner, &op)
		storage.lock_step(&owner, &op)
		if op.phase == .Hold do return {}
		if op.err.kind != .None do return fault.clone(op.err, a)
		return fault.fixed(1, "could not publish fixture lock")
	}
	if command == "create" {
		err := storage.ensure_layout(sys, dir, a)
		if err.kind != .None do return err
		err = vault.init_vault(sys, dir, PASSWORD, a, vault.CHEAP_KDF)
		if err.kind != .None do return err
		err = storage.write_bootstrap(sys, config, dir, a)
		if err.kind != .None do return err
	}
	lock: storage.Lock
	err := storage.acquire_mutation_lock(sys, dir, &lock, a)
	if command == "expect-lock" {
		if err.kind == .Lock_Conflict {
			fault.destroy(&err)
			return {}
		}
		storage.release_lock(&lock)
		if err.kind != .None do return err
		return fault.fixed(1, "expected lock conflict")
	}
	if err.kind != .None do return err
	defer storage.release_lock(&lock)

	meta, me := vault.load_meta(sys, dir, a)
	if me.kind != .None do return me
	defer vault.destroy_meta(&meta)
	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	err = vault.unwrap_dek(&meta, PASSWORD, &dek, a)
	if err.kind != .None do return err
	data, de := vault.load_vault(sys, dir, &dek, a)
	if de.kind != .None do return de
	defer vault.destroy_vault(&data)
	cfg, ce := vault.load_config(sys, dir, &dek, a)
	if ce.kind != .None do return ce
	defer vault.destroy_config(&cfg)

	ref := vault.Scope_Ref{profile = "default", path = "/fixture"}
	switch command {
	case "verify", "verify-migrated":
		scope := vault.find_scope(&data, ref)
		if scope == nil || scope^["VALUE"] != VALUE || data.shared["SHARED"] != "" || len(data.shared) != 1 ||
		   cfg.values["unrecognized"] != CONFIG_VALUE {
			return fault.fixed(1, "vault exchange data differs")
		}
		if command == "verify-migrated" && !vault.is_valid_machine_id(meta.machine_id) {
			return fault.fixed(1, "oracle migration did not set the machine ID")
		}
	case "empty":
		if len(data.profiles) != 0 || len(data.shared) != 0 || len(cfg.values) != 0 {
			return fault.fixed(1, "new vault is not empty")
		}
	case "create", "populate":
		if vault.put_secret(&data, ref, "VALUE", VALUE) != nil ||
		   vault.put_secret(&data, {shared = true}, "SHARED", "") != nil ||
		   vault.put_config(&cfg, "unrecognized", CONFIG_VALUE) != nil {
			return fault.out_of_memory()
		}
		_, err = vault.save_vault(sys, dir, &dek, &data, a)
		if err.kind != .None do return err
		_, err = vault.save_config(sys, dir, &dek, &cfg, a)
		if err.kind != .None do return err
	case "legacy":
		if vault.set_meta_text(&meta, &meta.session_key_source, "") != nil ||
		   vault.set_meta_text(&meta, &meta.machine_id, "") != nil {
			return fault.out_of_memory()
		}
		_, err = vault.save_meta(sys, dir, &meta, a)
		if err.kind != .None do return err
	case "migrate-session":
		if !vault.uses_legacy_session_key(&meta) do return fault.fixed(1, "expected legacy session metadata")
		before := meta.updated_at
		outcome, mig := vault.migrate_legacy_session_key(sys, dir, &meta, &dek, a)
		if mig.kind != .None do return mig
		if outcome != .Replaced || vault.uses_legacy_session_key(&meta) || before == "" {
			return fault.fixed(1, "session migration did not replace metadata")
		}
	case "reencode":
		_, err = vault.save_meta(sys, dir, &meta, a)
		if err.kind != .None do return err
	case:
		return fault.fixed(1, "unknown fixture operation")
	}
	return {}
}
