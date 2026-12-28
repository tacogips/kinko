#+feature dynamic-literals
package parity_vault

import "core:crypto"
import "core:crypto/ed25519"
import "core:mem"
import "core:strings"
import "core:testing"
import "../../../src/fault"
import "../../../src/storage"
import "../../../src/vault"
import "../../fixture/vaults"

STALE :: `{"pid":1003,"hostname":"test-host","created_at":"1970-01-01T00:00:00Z"}`

@(test)
TestD1OrphanIntentHasBoundedRetries :: proc(t: ^testing.T) {
	root := temp_root(t)
	defer drop_root(root)
	p := join(t, root, "lock")
	defer delete(p, A())
	intent := join(t, root, "lock.takeover")
	defer delete(intent, A())
	gone := map[i64]bool{1003 = true}
	defer delete(gone)
	fake := vaults.Fake_System{pid = 1000, gone = gone}
	sys := vaults.fake_system(&fake)
	write(t, &sys, p, STALE)
	write(t, &sys, intent, "")
	lock: storage.Lock
	err := storage.acquire_lock(&sys, p, &lock, A())
	defer fault.destroy(&err)
	defer storage.release_lock(&lock)
	testing.expect_value(t, err.kind, fault.Kind.Lock_Conflict)
	testing.expect(t, strings.contains(err.text, intent))
	testing.expect_value(t, fake.pauses, storage.LOCK_RETRIES)
}

Fault_Plan :: struct { step: storage.Step, count: int, hits: int }

inject_once :: proc(data: rawptr, step: storage.Step, _: string) -> storage.Os_Code {
	plan := (^Fault_Plan)(data)
	if step == plan.step {
		plan.hits += 1
		if plan.hits == plan.count do return 5
	}
	return 0
}

@(test)
TestD2ReplaceDirectorySyncPlatform :: proc(t: ^testing.T) {
	root := temp_root(t)
	defer drop_root(root)
	p := join(t, root, "target")
	defer delete(p, A())
	plan := Fault_Plan{.Sync_Dir, 1, 0}
	fake := vaults.Fake_System{fault = inject_once, fault_data = &plan}
	sys := vaults.fake_system(&fake)
	out, err := storage.replace_file(&sys, p, bytes("new"), A())
	when ODIN_OS == .Windows {
		expect_kind(t, err, .None)
		testing.expect_value(t, out, storage.Replace_Outcome.Replaced)
		testing.expect_value(t, plan.hits, 0)
	} else {
		expect_kind(t, err, .Path_Failed)
		testing.expect_value(t, out, storage.Replace_Outcome.Replaced_Unsynced)
		testing.expect_value(t, plan.hits, 1)
	}
}

@(test)
TestD3KdfLaneMinimumAndBounds :: proc(t: ^testing.T) {
	for passes in ([6]u32{0, 1, 3, 9, 10, 11}) {
		for lanes in ([6]u8{0, 1, 2, 15, 16, 17}) {
			minimum := 8*u32(lanes)
			for memory in ([6]u32{0, max(1, minimum)-1, minimum, minimum+1, 1048576, 1048577}) {
				for length in ([4]u32{0, 31, 32, 33}) {
					params := vault.Kdf_Params{"ARGON2ID", passes, memory, lanes, length}
					got, err := vault.validate_kdf(params, A())
					allowed := passes >= 1 && passes <= 10 && lanes >= 1 && lanes <= 16 &&
					           memory >= minimum && memory <= 1048576 && (length == 0 || length == 32)
					kind := fault.Kind.None if allowed else fault.Kind.Metadata_Invalid
					expect_kind(t, err, kind)
					if allowed {
						testing.expect_value(t, got.key_len, u32(32))
						testing.expect_value(t, got.algorithm, "ARGON2ID")
						floor, fe := vault.floor_kdf(params, A())
						expect_kind(t, fe, .None)
						testing.expect(t, floor.time >= max(3, passes) && floor.memory >= max(65536, memory) && floor.threads == lanes)
					}
				}
			}
		}
	}
}

@(test)
TestD4RejectNon32ByteDek :: proc(t: ^testing.T) {
	sys := storage.system()
	kek: [32]byte
	defer crypto.zero_explicit(&kek, size_of(kek))
	salt: [16]byte
	if !expect_ok(t, vault.derive_kek("fixture", salt[:], vault.CHEAP_KDF, &kek, A())) do return
	short: [16]byte
	blob, err := vault.seal_blob(&sys, kek[:], short[:], vault.AAD_WRAPPED_DEK_PASS, A())
	if !expect_ok(t, err) do return
	defer delete(blob, A())
	meta := vault.Meta{salt_password_b64 = "AAAAAAAAAAAAAAAAAAAAAA==", has_kdf = true,
		kdf = vault.CHEAP_KDF, wrapped_dek_pass_b64 = blob}
	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	expect_error(t, vault.unwrap_dek(&meta, "fixture", &dek, A()), .Metadata_Invalid, "metadata invalid")
}

@(test)
TestD5RejectInconsistentSessionKey :: proc(t: ^testing.T) {
	sys := storage.system()
	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	// The public half is all zeroes, which cannot match the private seed.
	mismatched: [64]byte
	blob, err := vault.seal_blob(&sys, dek[:], mismatched[:], vault.AAD_SESSION_PRIVATE_KEY, A())
	if !expect_ok(t, err) do return
	defer delete(blob, A())
	meta := vault.Meta{enc_session_priv_key_b64 = blob}
	key: ed25519.Private_Key
	defer ed25519.private_key_clear(&key)
	e := vault.session_private_key(&meta, &dek, &key, A())
	defer fault.destroy(&e)
	testing.expect_value(t, e.text, "invalid session private key")
}

@(test)
TestD6RejectSmallOrderAndNoncanonicalPublicKeys :: proc(t: ^testing.T) {
	identity: [32]byte
	identity[0] = 1
	signature: [64]byte
	signature[0] = 1
	testing.expect(t, !vault.verify_signature(&identity, bytes("fixture"), signature[:]))
	noncanonical: [32]byte
	for &b in noncanonical do b = 0xff
	noncanonical[31] = 0x7f
	testing.expect(t, !vault.verify_signature(&noncanonical, bytes("fixture"), signature[:]))
}

@(test)
TestD7TakeoverRetriesAfterLostRecreateRace :: proc(t: ^testing.T) {
	root := temp_root(t)
	defer drop_root(root)
	path := join(t, root, "lock")
	defer delete(path, A())
	gone := map[i64]bool{1003 = true}
	defer delete(gone)
	fake := vaults.Fake_System{pid = 1000, gone = gone}
	sys := vaults.fake_system(&fake)
	write(t, &sys, path, STALE)
	op: storage.Lock_Attempt
	if !expect_ok(t, storage.begin_lock_attempt(&sys, path, &op, 2, A())) do return
	defer storage.destroy_lock_attempt(&op)
	for _ in 0..<5 do storage.lock_step(&sys, &op)
	if !testing.expect_value(t, op.phase, storage.Lock_Phase.Recreate) do return
	other := vaults.Fake_System{pid = 1001, gone = gone}
	other_sys := vaults.fake_system(&other)
	lock: storage.Lock
	if !expect_ok(t, storage.acquire_lock(&other_sys, path, &lock, A())) do return
	defer storage.release_lock(&lock)
	storage.lock_step(&sys, &op)
	testing.expect(t, op.phase == .Drop && op.after_drop == .Try && op.retries == 1)
	storage.lock_step(&sys, &op)
	storage.lock_step(&sys, &op)
	storage.lock_step(&sys, &op)
	testing.expect(t, op.phase == .Failed && op.err.kind == .Lock_Conflict)
}

Fail_Allocator :: struct { backing: mem.Allocator, fail_at, seen: int }

fail_allocation :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	s := (^Fail_Allocator)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		s.seen += 1
		if s.seen == s.fail_at do return nil, .Out_Of_Memory
	}
	return s.backing.procedure(s.backing.data, mode, size, alignment, old, old_size, loc)
}

@(test)
TestD8AllocationAndRandomFailures :: proc(t: ^testing.T) {
	root := temp_root(t)
	defer drop_root(root)
	p := join(t, root, "target")
	defer delete(p, A())
	fake := vaults.Fake_System{entropy_failure = true}
	sys := vaults.fake_system(&fake)
	write(t, &sys, p, "old")
	out, err := storage.replace_file(&sys, p, bytes("new"), A())
	expect_kind(t, err, .Invalid)
	testing.expect_value(t, out, storage.Replace_Outcome.Not_Replaced)
	fake.entropy_failure = false
	for fail_at in 1..<150 {
		state := Fail_Allocator{backing = A(), fail_at = fail_at}
		allocator := mem.Allocator{fail_allocation, &state}
		outcome, e := storage.replace_file(&sys, p, bytes("new"), allocator)
		kind := e.kind
		fault.destroy(&e)
		names, ne := storage.list_dir(&sys, root, A())
		if !expect_ok(t, ne) do return
		testing.expect(t, len(names) == 1 && names[0] == "target")
		storage.destroy_names(names, A())
		if kind == .None {
			testing.expect_value(t, outcome, storage.Replace_Outcome.Replaced)
			return
		}
		testing.expect_value(t, kind, fault.Kind.Out_Of_Memory)
	}
	testing.expect(t, false, "allocation sweep did not reach success")
}

@(test)
TestD9ReaderDoesNotBlockReleaseOrReplace :: proc(t: ^testing.T) {
	root := temp_root(t)
	defer drop_root(root)
	path := join(t, root, "lock")
	defer delete(path, A())
	sys := storage.system()
	lock: storage.Lock
	if !expect_ok(t, storage.acquire_lock(&sys, path, &lock, A())) do return
	defer storage.release_lock(&lock)
	var_file: storage.File
	if !expect_ok(t, storage.open_append(&sys, path, &var_file, A())) do return
	defer { expect_kind(t, storage.file_close(&sys, &var_file, A()), .None) }
	when ODIN_OS == .Windows {
		expect_kind(t, storage.remove_file(&sys, path, A()), .Path_Failed)
	}
	contender: storage.Lock
	defer storage.release_lock(&contender)
	expect_kind(t, storage.acquire_lock(&sys, path, &contender, A()), .Lock_Conflict)
	storage.release_lock(&lock)
	testing.expect(t, !storage.file_exists(path))
}
