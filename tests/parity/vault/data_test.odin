#+feature dynamic-literals
package parity_vault

import "core:crypto"
import "core:crypto/ed25519"
import "core:fmt"
import "core:mem"
import "core:testing"
import "../../../src/fault"
import "../../../src/gostd"
import "../../../src/storage"
import "../../../src/vault"
import "../../fixture"
import "../../fixture/vaults"

@(test)
TestScopeMutationsAndWiping :: proc(t: ^testing.T) {
	needle := bytes("fixture-value-with-wipe-marker")
	w: fixture.Wiping
	a := fixture.wiping_allocator(&w, {needle})
	data := vault.Vault_Data{allocator = a}
	defer vault.destroy_vault(&data)
	config := vault.Config{allocator = a}
	defer vault.destroy_config(&config)
	ref := vault.Scope_Ref{profile = "one", path = "/fixture"}
	shared := vault.Scope_Ref{shared = true}
	if !testing.expect(t, vault.put_secret(&data, ref, "KEY", string(needle)) == nil) do return
	if !testing.expect(t, vault.put_secret(&data, ref, "KEY", "replacement") == nil) do return
	if !testing.expect(t, vault.put_secret(&data, shared, "KEY", string(needle)) == nil) do return
	if !testing.expect(t, vault.put_config(&config, "embedded", string(needle)) == nil) do return
	testing.expect(t, vault.remove_secret(&data, ref, "KEY"))
	scope := vault.find_scope(&data, ref)
	testing.expect(t, scope != nil && len(scope^) == 0)
	testing.expect(t, vault.remove_scope(&data, ref))
	testing.expect(t, vault.find_scope(&data, ref) == nil)
	_, kept := data.profiles[ref.profile]
	testing.expect(t, kept && vault.remove_profile(&data, ref.profile))
	testing.expect(t, vault.remove_config(&config, "embedded"))
	testing.expect(t, !vault.remove_config(&config, "embedded"))
	vault.destroy_vault(&data)
	vault.destroy_config(&config)
	testing.expect(t, !w.failed && w.freed > 0)
}

@(test)
TestVaultLifecycleWipesHeapSecrets :: proc(t: ^testing.T) {
	root := temp_root(t)
	defer drop_root(root)
	password :: "fixture-password-with-wipe-marker"
	value :: "fixture-value-with-wipe-marker"
	dek_marker :: "0123456789abcdefFEDCBA9876543210"
	random: [256]byte
	for &b, i in random do b = byte(i)
	copy(random[16:], bytes(dek_marker)) // init_vault draws a 16-byte salt first.
	fake := vaults.Fake_System{random = random[:]}
	sys := vaults.fake_system(&fake)
	w: fixture.Wiping
	a := fixture.wiping_allocator(&w, {bytes(password), bytes(dek_marker), bytes(value)})
	if !expect_ok(t, storage.ensure_layout(&sys, root, A())) do return
	if !expect_ok(t, vault.init_vault(&sys, root, password, a, vault.CHEAP_KDF)) do return
	testing.expect(t, !w.failed && w.freed > 0)

	meta, me := vault.load_meta(&sys, root, a)
	if !expect_ok(t, me) do return
	defer vault.destroy_meta(&meta)
	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	if !expect_ok(t, vault.unwrap_dek(&meta, password, &dek, a)) do return
	testing.expect_value(t, string(dek[:]), dek_marker)
	wrapped, we := vault.wrap_dek(&sys, password, random[:16], vault.CHEAP_KDF, &dek, a)
	if !expect_ok(t, we) do return
	delete(wrapped, a)

	public, private, ke := vault.new_session_keys(&sys, &dek, a)
	if !expect_ok(t, ke) do return
	defer delete(public, a)
	defer delete(private, a)
	session_meta := vault.Meta{enc_session_priv_key_b64 = private}
	key: ed25519.Private_Key
	defer ed25519.private_key_clear(&key)
	if !expect_ok(t, vault.session_private_key(&session_meta, &dek, &key, a)) do return

	data := vault.Vault_Data{allocator = a}
	defer vault.destroy_vault(&data)
	config := vault.Config{allocator = a}
	defer vault.destroy_config(&config)
	ref := vault.Scope_Ref{profile = "fixture", path = "/"}
	if !testing.expect(t, vault.put_secret(&data, ref, "KEY", value) == nil) do return
	if !testing.expect(t, vault.put_config(&config, "KEY", value) == nil) do return
	_, ve := vault.save_vault(&sys, root, &dek, &data, a)
	if !expect_ok(t, ve) do return
	_, ce := vault.save_config(&sys, root, &dek, &config, a)
	if !expect_ok(t, ce) do return
	vault.destroy_vault(&data)
	vault.destroy_config(&config)

	data, ve = vault.load_vault(&sys, root, &dek, a)
	if !expect_ok(t, ve) do return
	config, ce = vault.load_config(&sys, root, &dek, a)
	if !expect_ok(t, ce) do return
	scope := vault.find_scope(&data, ref)
	if !testing.expect(t, scope != nil) do return
	testing.expect_value(t, scope^["KEY"], value)
	testing.expect_value(t, config.values["KEY"], value)
	vault.destroy_vault(&data)
	vault.destroy_config(&config)
	testing.expect(t, !w.failed)
}

@(test)
TestLegacyAndDuplicateJson :: proc(t: ^testing.T) {
	root := temp_root(t)
	defer drop_root(root)
	a := A()
	sys := storage.system()
	if !expect_ok(t, storage.ensure_layout(&sys, root, a)) do return
	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	plain := `{"Profiles": {"replaced":{"/first":{"KEY":"first"}}},
"profiles":{"replaced":{"old":null,"keep":{"X":"yes","X":null}},"empty":null},
"shared":{"z":"drop"},"shared":null,"shared":{"last":"<&>"}}`
	blob, err := vault.seal_blob(&sys, dek[:], bytes(plain), vault.AAD_VAULT_DATA, a)
	if !expect_ok(t, err) do return
	defer delete(blob, a)
	path, pe := storage.vault_path(root, storage.VAULT_FILE, a)
	if !testing.expect(t, pe == nil) do return
	defer delete(path, a)
	write(t, &sys, path, blob)
	data, de := vault.load_vault(&sys, root, &dek, a)
	if !expect_ok(t, de) do return
	defer vault.destroy_vault(&data)
	_, first := data.profiles["replaced"]["/first"]
	testing.expect(t, !first)
	testing.expect_value(t, data.profiles["replaced"]["keep"]["X"], "")
	testing.expect_value(t, data.shared["last"], "<&>")
	_, gone := data.shared["z"]
	testing.expect(t, !gone)
	_, se := vault.save_vault(&sys, root, &dek, &data, a)
	if !expect_ok(t, se) do return
	raw, re := storage.read_file(&sys, path, a)
	if !expect_ok(t, re) do return
	defer delete(raw, a)
	payload, oe := vault.open_blob(dek[:], string(raw), vault.AAD_VAULT_DATA, a)
	if !expect_ok(t, oe) do return
	defer { crypto.zero_explicit(raw_data(payload), len(payload)); delete(payload, a) }
	testing.expect_value(t, string(payload), `{"profiles":{"empty":{},"replaced":{"keep":{"X":""},"old":{}}},"shared":{"last":"\u003c\u0026\u003e"}}`)
}

@(test)
TestTypedVaultInputOwnershipAndDiagnostics :: proc(t: ^testing.T) {
	a := A()
	marker :: "fixture-typed-decoding-wipe-marker"
	w: fixture.Wiping
	owned := fixture.wiping_allocator(&w, {bytes(marker)})
	for source in ([2]string{
		`{"shared":{"same":"dropped","s\u0061me":null,"kept":"fixture-typed-decoding-wipe-marker","utf":"\ud800"}}`,
		`{"ignored":{"array":[1,true]},"shared":{"same":null,"kept":"fixture-typed-decoding-wipe-marker","utf":"\ud800"}}`,
	}) {
		raw, ae := make([]byte, len(source), a)
		if !testing.expect(t, ae == nil) do return
		copy(raw, source)
		data, err := vault.decode_vault(raw, owned)
		crypto.zero_explicit(raw_data(raw), len(raw))
		delete(raw, a)
		if !expect_ok(t, err) do return
		_, present := data.shared["same"]
		testing.expect(t, present && data.shared["same"] == "")
		testing.expect_value(t, data.shared["kept"], marker)
		testing.expect_value(t, data.shared["utf"], "\ufffd")
		vault.destroy_vault(&data)
	}

	for row in ([3]struct { raw, message: string }{
		{`{"profiles":{"p/x":{"~path":{"BAD":1}}}}`, `json: cannot unmarshal number into Go struct field vaultData.profiles.p~1x.~0path.BAD of type string`},
		{`{"shared":{"BAD":1},"ignored":[,]}`, `invalid character ',' looking for beginning of value`},
		{`{"shared":{"first":"fixture-typed-decoding-wipe-marker","bad":"\q"}}`, "invalid escape sequence `\\q` in string"},
	}) {
		data, err := vault.decode_vault(bytes(row.raw), owned)
		defer vault.destroy_vault(&data)
		expect_error(t, err, .Syntax, row.message)
		testing.expect(t, data.shared == nil && data.profiles == nil)
	}
	testing.expect(t, !w.failed && w.freed > 0)
}

@(test)
TestVaultDecodeDoesNotRetainAGenericDocument :: proc(t: ^testing.T) {
	count :: 1024
	buf: [32 * 1024]byte
	out := gostd.Json_Out{buffer = buf[:]}
	gostd.json_append_raw(&out, `{"profiles":{"profile":{"/":{`)
	for i in 0..<count {
		if i != 0 do gostd.json_append_raw(&out, ",")
		member: [32]byte
		gostd.json_append_raw(&out, fmt.bprintf(member[:], `"k%d":"fixture-value"`, i))
	}
	gostd.json_append_raw(&out, `}}}}`)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, A(), A())
	defer mem.tracking_allocator_destroy(&track)
	data, err := vault.decode_vault(buf[:out.used], mem.tracking_allocator(&track))
	if !expect_ok(t, err) do return
	defer vault.destroy_vault(&data)
	testing.expect_value(t, len(data.profiles["profile"]["/"]), count)
	// The retained maps and strings account for nearly all peak allocations.
	// Concurrent JSON nodes or a growing scope map exceed this scratch budget.
	scratch := track.peak_memory_allocated - track.current_memory_allocated
	testing.expectf(t, scratch < track.current_memory_allocated/8, "decode retained %d transient bytes", scratch)
	vault.destroy_vault(&data)
	testing.expect_value(t, track.current_memory_allocated, 0)
}

@(test)
TestVaultAndConfigSizingDoNotAllocateKeys :: proc(t: ^testing.T) {
	a := A()
	data := vault.Vault_Data{allocator = a}
	defer vault.destroy_vault(&data)
	config := vault.Config{allocator = a}
	defer vault.destroy_config(&config)
	ref := vault.Scope_Ref{profile = "p", path = "/"}
	if !testing.expect(t, vault.put_secret(&data, ref, "z", "<") == nil) do return
	if !testing.expect(t, vault.put_secret(&data, ref, "a", "\n") == nil) do return
	if !testing.expect(t, vault.put_secret(&data, {shared = true}, "x", "\"") == nil) do return
	if !testing.expect(t, vault.put_config(&config, "z", "<") == nil) do return
	if !testing.expect(t, vault.put_config(&config, "a", "\n") == nil) do return

	// The first allocation should be the exact plaintext size. Any allocation
	// for key extraction during sizing appears before it and fails this check.
	requested := 0
	probe := mem.Allocator{proc(data: rawptr, _: mem.Allocator_Mode, size, _: int, _: rawptr, _: int, _ := #caller_location) -> ([]byte, mem.Allocator_Error) {
		(^int)(data)^ = size
		return nil, .Out_Of_Memory
	}, &requested}
	dek: vault.Dek
	_, err := vault.save_vault(nil, "", &dek, &data, probe)
	expect_kind(t, err, .Out_Of_Memory)
	testing.expect_value(t, requested, len(`{"profiles":{"p":{"/":{"a":"\n","z":"\u003c"}}},"shared":{"x":"\""}}`))
	requested = 0
	_, err = vault.save_config(nil, "", &dek, &config, probe)
	expect_kind(t, err, .Out_Of_Memory)
	testing.expect_value(t, requested, len(`{"a":"\n","z":"\u003c"}`))
}

@(test)
TestMetaKdfDefaults :: proc(t: ^testing.T) {
	root := temp_root(t)
	defer drop_root(root)
	a := A()
	sys := storage.system()
	if !expect_ok(t, storage.ensure_layout(&sys, root, a)) do return
	path, pe := storage.vault_path(root, storage.META_FILE, a)
	if !testing.expect(t, pe == nil) do return
	defer delete(path, a)
	tests := [?]struct { raw: string, after: vault.Kdf_Params, accepted: bool }{
		{`{"version":1}`, vault.DEFAULT_KDF, true},
		{`{"version":1,"kdf_params_password":null}`, vault.DEFAULT_KDF, true},
		{`{"version":1,"kdf_params_password":{"time":1},"kdf_params_password":null}`, vault.DEFAULT_KDF, true},
		{`{"version":1,"kdf_params_password":{}}`, {"",0,0,0,32}, false},
		{`{"version":1,"Kdf_params_password":{"time":1,"memory":8,"threads":1}}`, {"",1,8,1,32}, true},
		{`{"version":1,"kdf_params_password":{"algorithm":"ARGON2ID","time":1,"memory":8,"threads":1,"key_len":0}}`, {"ARGON2ID",1,8,1,32}, true},
		{`{"version":1,"kdf_params_password":{"algorithm":"","time":1},"kdf_params_password":{"memory":15,"threads":2}}`, {"",1,15,2,32}, false},
	}
	for row in tests {
		parsed, parse_err := vault.parse_meta(bytes(row.raw), a, "unsupported restored vault version")
		if !expect_ok(t, parse_err) do return
		defer vault.destroy_meta(&parsed)
		testing.expect(t, parsed.has_kdf)
		testing.expect_value(t, parsed.kdf, row.after)
		_, validation := vault.validate_kdf(parsed.kdf, a)
		expect_kind(t, validation, .None if row.accepted else .Metadata_Invalid)

		write(t, &sys, path, row.raw)
		meta, me := vault.load_meta(&sys, root, a)
		if !expect_ok(t, me) do return
		defer vault.destroy_meta(&meta)
		testing.expect(t, meta.has_kdf)
		testing.expect_value(t, meta.kdf, row.after)
		_, e := vault.floor_kdf(meta.kdf, a)
		expect_kind(t, e, .None if row.accepted else .Metadata_Invalid)
	}
}

@(test)
TestMigrationPublishesOnlyVisibleMetadata :: proc(t: ^testing.T) {
	root := temp_root(t)
	defer drop_root(root)
	a := A()
	plan := Fault_Plan{.Rename, 1, 0}
	fake := vaults.Fake_System{fault_data = &plan}
	sys := vaults.fake_system(&fake)
	vaults.make_vault(t, &sys, root, "fixture")
	lock: storage.Lock
	if !expect_ok(t, storage.acquire_mutation_lock(&sys, root, &lock, a)) do return
	defer storage.release_lock(&lock)
	meta, me := vault.load_meta(&sys, root, a)
	if !expect_ok(t, me) do return
	defer vault.destroy_meta(&meta)
	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	if !expect_ok(t, vault.unwrap_dek(&meta, "fixture", &dek, a)) do return
	if !testing.expect(t, vault.set_meta_text(&meta, &meta.session_key_source, "") == nil) do return
	_, before := vault.save_meta(&sys, root, &meta, a)
	if !expect_ok(t, before) do return
	fake.fault = inject_once
	out, failure := vault.migrate_legacy_session_key(&sys, root, &meta, &dek, a)
	expect_kind(t, failure, .Path_Failed)
	testing.expect(t, out == .Not_Replaced && vault.uses_legacy_session_key(&meta))
	plan = {.Sync_Dir, 1, 0}
	out, failure = vault.migrate_legacy_session_key(&sys, root, &meta, &dek, a)
	when ODIN_OS == .Windows {
		expect_kind(t, failure, .None)
		testing.expect_value(t, out, storage.Replace_Outcome.Replaced)
	} else {
		expect_kind(t, failure, .Path_Failed)
		testing.expect_value(t, out, storage.Replace_Outcome.Replaced_Unsynced)
	}
	actual, e := vault.load_meta(&sys, root, a)
	if !expect_ok(t, e) do return
	defer vault.destroy_meta(&actual)
	testing.expect_value(t, meta.session_pub_key_b64, actual.session_pub_key_b64)
	testing.expect(t, !vault.uses_legacy_session_key(&meta) && !vault.uses_legacy_session_key(&actual))
}

Alloc_Operation :: enum {
	Parse, Parse_Legacy, Clone, Set_Meta_Text, Load_Meta, Save_Meta, Load_Vault, Save_Vault,
	Load_Config, Save_Config, Seal, Open, Derive, Init, Wrap, Unwrap, New_Keys, Private_Key, Public_Key,
	Migrate, Ensure_Scope, Put_Secret, Put_Config, Lock, Stale_Lock, Layout, Validate_Purge, Purge,
	Load_Bootstrap, Validate_Bootstrap, Write_Bootstrap, After_Init_Write, After_Init_Notice,
}

Alloc_Fixture :: struct {
	root: string,
	sys: ^storage.System,
	meta: ^vault.Meta,
	dek: ^vault.Dek,
	data: ^vault.Vault_Data,
	config: ^vault.Config,
	blob: string,
}

attempt_allocation :: proc(t: ^testing.T, c: Alloc_Fixture, op: Alloc_Operation, a: mem.Allocator) -> fault.Error {
	err: fault.Error
	switch op {
	case .Parse, .Parse_Legacy, .Clone, .Load_Meta:
		meta: vault.Meta
		#partial switch op {
		case .Parse:
			meta, err = vault.parse_meta(bytes(`{"version":1,"machine_id":"0123456789abcdef","kdf_params_password":{"algorithm":"argon2id","time":1,"memory":8,"threads":1}}`), a)
		case .Parse_Legacy:
			meta, err = vault.parse_meta(bytes(`{"version":1,"machine_id":"0123456789abcdef"}`), a)
		case .Clone: meta, err = vault.clone_meta(c.meta, a)
		case .Load_Meta: meta, err = vault.load_meta(c.sys, c.root, a)
		case:
		}
		vault.destroy_meta(&meta)
	case .Set_Meta_Text:
		meta := vault.Meta{allocator = a}
		defer vault.destroy_meta(&meta)
		if vault.set_meta_text(&meta, &meta.machine_id, "0123456789abcdef") != nil do return fault.out_of_memory()
	case .Save_Meta:
		_, err = vault.save_meta(c.sys, c.root, c.meta, a)
	case .Load_Vault:
		data: vault.Vault_Data
		data, err = vault.load_vault(c.sys, c.root, c.dek, a)
		vault.destroy_vault(&data)
	case .Save_Vault:
		_, err = vault.save_vault(c.sys, c.root, c.dek, c.data, a)
	case .Load_Config:
		config: vault.Config
		config, err = vault.load_config(c.sys, c.root, c.dek, a)
		vault.destroy_config(&config)
	case .Save_Config:
		_, err = vault.save_config(c.sys, c.root, c.dek, c.config, a)
	case .Seal:
		blob: string
		blob, err = vault.seal_blob(c.sys, c.dek[:], bytes("fixture"), vault.AAD_CONFIG, a)
		delete(blob, a)
	case .Open:
		plain: []byte
		plain, err = vault.open_blob(c.dek[:], c.blob, vault.AAD_CONFIG, a)
		if len(plain) != 0 do crypto.zero_explicit(raw_data(plain), len(plain))
		delete(plain, a)
	case .Derive:
		kek: [32]byte
		defer crypto.zero_explicit(&kek, size_of(kek))
		err = vault.derive_kek("fixture", bytes("fixed salt value"), vault.CHEAP_KDF, &kek, a)
	case .Init, .Layout, .Purge:
		root := temp_root(t)
		defer drop_root(root)
		path := join(t, root, "data")
		defer delete(path, A())
		if op == .Layout do return storage.ensure_layout(c.sys, path, a)
		if op == .Init {
			if !expect_ok(t, storage.ensure_layout(c.sys, path, A())) do return fault.fixed(1, "test setup failed")
			return vault.init_vault(c.sys, path, "fixture", a, vault.CHEAP_KDF)
		}
		vaults.make_vault(t, c.sys, path, "fixture")
		folders := join(t, path, storage.FOLDER_ROOT)
		defer delete(folders, A())
		if !expect_ok(t, storage.make_dir(c.sys, folders, A())) do return fault.fixed(1, "test setup failed")
		file := join(t, folders, "fixture")
		defer delete(file, A())
		write(t, c.sys, file, "fixture")
		return storage.purge_data_files(c.sys, path, a)
	case .Wrap:
		blob: string
		blob, err = vault.wrap_dek(c.sys, "fixture", bytes("fixed salt value"), vault.CHEAP_KDF, c.dek, a)
		delete(blob, a)
	case .Unwrap:
		dek: vault.Dek
		defer crypto.zero_explicit(&dek, size_of(dek))
		err = vault.unwrap_dek(c.meta, "fixture", &dek, a)
	case .New_Keys:
		public, private: string
		public, private, err = vault.new_session_keys(c.sys, c.dek, a)
		delete(public, a)
		delete(private, a)
	case .Private_Key:
		key: ed25519.Private_Key
		defer ed25519.private_key_clear(&key)
		err = vault.session_private_key(c.meta, c.dek, &key, a)
	case .Public_Key:
		_, err = vault.session_public_key(c.meta, a)
	case .Migrate:
		legacy, clone_err := vault.clone_meta(c.meta, a)
		if clone_err.kind != .None do return clone_err
		defer vault.destroy_meta(&legacy)
		if vault.set_meta_text(&legacy, &legacy.session_key_source, "") != nil do return fault.out_of_memory()
		outcome: storage.Replace_Outcome
		outcome, err = vault.migrate_legacy_session_key(c.sys, c.root, &legacy, c.dek, a)
		testing.expect_value(t, vault.uses_legacy_session_key(&legacy), outcome == .Not_Replaced)
	case .Ensure_Scope, .Put_Secret:
		data := vault.Vault_Data{allocator = a}
		defer vault.destroy_vault(&data)
		ref := vault.Scope_Ref{profile = "one", path = "/"}
		ae: mem.Allocator_Error
		if op == .Ensure_Scope {
			_, ae = vault.ensure_scope(&data, ref)
		} else {
			ae = vault.put_secret(&data, ref, "key", "value")
		}
		if ae != nil {
			testing.expect(t, ae == .Out_Of_Memory && len(data.profiles) == 0 && vault.find_scope(&data, ref) == nil)
			return fault.out_of_memory()
		}
	case .Put_Config:
		config := vault.Config{allocator = a}
		defer vault.destroy_config(&config)
		if ae := vault.put_config(&config, "key", "value"); ae != nil {
			testing.expect(t, ae == .Out_Of_Memory && len(config.values) == 0)
			return fault.out_of_memory()
		}
	case .Lock:
		lock: storage.Lock
		defer storage.release_lock(&lock)
		err = storage.acquire_mutation_lock(c.sys, c.root, &lock, a)
	case .Stale_Lock:
		root := temp_root(t)
		defer drop_root(root)
		path := join(t, root, "lock")
		defer delete(path, A())
		write(t, c.sys, path, STALE)
		gone := map[i64]bool{1003 = true}
		defer delete(gone)
		fake := vaults.Fake_System{gone = gone}
		sys := vaults.fake_system(&fake)
		lock: storage.Lock
		defer storage.release_lock(&lock)
		err = storage.acquire_lock(&sys, path, &lock, a)
	case .Validate_Purge:
		err = storage.validate_purge_layout(c.sys, c.root, a)
	case .Load_Bootstrap, .Validate_Bootstrap, .Write_Bootstrap, .After_Init_Write, .After_Init_Notice:
		root := temp_root(t)
		defer drop_root(root)
		path := join(t, root, "bootstrap")
		defer delete(path, A())
		#partial switch op {
		case .Load_Bootstrap:
			write(t, c.sys, path, "kinko_dir=\"old\"\n")
			dir, found, load_err := storage.load_bootstrap_data_dir(c.sys, path, a)
			defer delete(dir, a)
			if load_err.kind == .None do testing.expect(t, found && dir == "old")
			return load_err
		case .Validate_Bootstrap:
			write(t, c.sys, path, "password=fixture\n")
			return storage.validate_bootstrap(c.sys, path, a)
		case .Write_Bootstrap:
			return storage.write_bootstrap(c.sys, path, c.root, a)
		case .After_Init_Write, .After_Init_Notice:
			if op == .After_Init_Notice do write(t, c.sys, path, "kinko_dir=\"old\"\n")
			notice, notice_err := storage.write_bootstrap_after_init(c.sys, path, c.root, true, a)
			defer delete(notice, a)
			if notice_err.kind == .None do testing.expect_value(t, notice != "", op == .After_Init_Notice)
			return notice_err
		}
	}
	return err
}

@(test)
TestVaultAllocationFailureSweep :: proc(t: ^testing.T) {
	root := temp_root(t)
	defer drop_root(root)
	a := A()
	sys := storage.system()
	vaults.make_vault(t, &sys, root, "fixture")
	meta, me := vault.load_meta(&sys, root, a)
	if !expect_ok(t, me) do return
	defer vault.destroy_meta(&meta)
	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	if !expect_ok(t, vault.unwrap_dek(&meta, "fixture", &dek, a)) do return
	data := vault.Vault_Data{allocator = a}
	defer vault.destroy_vault(&data)
	config := vault.Config{allocator = a}
	defer vault.destroy_config(&config)
	if !testing.expect(t, vault.put_config(&config, "key", "value") == nil) do return
	if !testing.expect(t, vault.put_secret(&data, {profile = "one", path = "/"}, "key", "value") == nil) do return
	_, ve := vault.save_vault(&sys, root, &dek, &data, a)
	if !expect_ok(t, ve) do return
	_, ce := vault.save_config(&sys, root, &dek, &config, a)
	if !expect_ok(t, ce) do return
	blob, be := vault.seal_blob(&sys, dek[:], bytes("fixture"), vault.AAD_CONFIG, a)
	if !expect_ok(t, be) do return
	defer delete(blob, a)
	c := Alloc_Fixture{root, &sys, &meta, &dek, &data, &config, blob}

	for op in Alloc_Operation {
		terminal := fault.Kind.Syntax if op == .Validate_Bootstrap else fault.Kind.None
		success := false
		for fail_at in 1..<180 {
			state := Fail_Allocator{backing = a, fail_at = fail_at}
			injected := mem.Allocator{fail_allocation, &state}
			e := attempt_allocation(t, c, op, injected)
			kind := e.kind
			fault.destroy(&e)
			if state.seen < fail_at {
				testing.expectf(t, kind == terminal, "%v baseline returned %v, expected %v", op, kind, terminal)
				success = true
				break
			}
			testing.expectf(t, kind == .Out_Of_Memory, "%v allocation %d returned %v", op, fail_at, kind)
		}
		testing.expectf(t, success, "%v did not reach the successful allocation path", op)
	}
}
