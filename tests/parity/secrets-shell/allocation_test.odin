#+test
package parity_secrets_shell

import "core:bytes"
import "core:crypto"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"

import "../../../src/fault"
import "../../../src/secrets"
import "../../../src/session"
import "../../../src/shell"
import "../../../src/storage"
import "../../../src/vault"

Budget :: struct { allocator: mem.Allocator, attempt, fail_at: int }

budget_allocator :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	b := (^Budget)(data)
	if mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed {
		b.attempt += 1
		if b.attempt == b.fail_at do return nil, .Out_Of_Memory
	}
	return b.allocator.procedure(b.allocator.data, mode, size, alignment, old, old_size, loc)
}

Codec_Probe :: struct {
	backing: mem.Allocator,
	plain_size: int,
	plain_releases: int,
	nonzero_plain_releases: int,
	disclosures: int,
}

codec_probe_allocator :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	p := (^Codec_Probe)(data)
	if old != nil && old_size > 0 && (mode == .Free || mode == .Resize || mode == .Resize_Non_Zeroed) {
		block := (cast([^]byte)old)[:old_size]
		if strings.contains(string(block), VALUE) do p.disclosures += 1
		if mode == .Free && old_size == p.plain_size {
			p.plain_releases += 1
			for b in block {
				if b == 0 do continue
				p.nonzero_plain_releases += 1
				break
			}
		}
	}
	return p.backing.procedure(p.backing.data, mode, size, alignment, old, old_size, loc)
}

write_codec_fixture :: proc(t: ^testing.T, r: ^Rig, plain: string) {
	a := context.allocator
	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	_, load_err := session.load_dek(&r.session_env, r.host.rt.opts.data_dir, &dek)
	check(t, load_err)
	blob, err := vault.seal_blob(&r.sys, dek[:], transmute([]byte)plain, vault.AAD_VAULT_DATA, a)
	check(t, err)
	defer delete(blob, a)
	path, ae := storage.vault_path(r.host.rt.opts.data_dir, storage.VAULT_FILE, a)
	assert(ae == nil)
	defer delete(path, a)
	_, replace_err := storage.replace_file(&r.sys, path, transmute([]byte)blob, a)
	check(t, replace_err)
}

@(test)
codec_plaintext_is_wiped_and_reclaimed_before_vault_close :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	a := context.allocator
	// Make the plaintext size distinct from the map and JSON allocations.
	padding, pe := strings.repeat("x", 4099, a)
	assert(pe == nil)
	defer delete(padding, a)
	value, ve := strings.concatenate({VALUE, padding}, a)
	assert(ve == nil)
	defer delete(value, a)
	plain, ae := strings.concatenate({"{\"profiles\":{},\"shared\":{\"A\":\"", value, "\"}}"}, a)
	assert(ae == nil)
	defer delete(plain, a)
	invalid, ie := strings.concatenate({plain[:len(plain)-2], ",\"B\":1}}"}, a)
	assert(ie == nil)
	defer delete(invalid, a)

	for document in ([2]string{plain, invalid}) {
		write_codec_fixture(t, &r, document)
		probe := Codec_Probe{backing = a, plain_size = len(document)}
		r.host.backing = {codec_probe_allocator, &probe}
		defer r.host.backing = a
		opened: secrets.Opened_Vault
		err := secrets.open_vault(&r.host, &opened)
		if document == plain {
			check(t, err)
			testing.expect(t, opened.data.shared["A"] == value, "decoded value must survive plaintext release")
		} else {
			testing.expect_value(t, err.kind, .Syntax)
			fault.destroy(&err)
			testing.expect(t, opened.data.shared == nil, "failed load published vault data")
		}
		testing.expect_value(t, probe.plain_releases, 1)
		secrets.close_vault(&opened)
		testing.expect_value(t, probe.nonzero_plain_releases, 0)
		testing.expect_value(t, probe.disclosures, 0)
	}

	write_codec_fixture(t, &r, plain)
	opened: secrets.Opened_Vault
	defer secrets.close_vault(&opened)
	check(t, secrets.open_vault(&r.host, &opened))
	for fail in ([2]bool{false, true}) {
		probe := Codec_Probe{backing = a, plain_size = len(plain)}
		r.host.backing = {codec_probe_allocator, &probe}
		defer r.host.backing = a
		r.fake.entropy_failure = fail
		err := secrets.save_vault(&r.host, &opened)
		if fail {
			check(t, err, 1, "read random bytes")
		} else {
			check(t, err)
		}
		testing.expect_value(t, probe.plain_releases, 1)
		testing.expect_value(t, probe.nonzero_plain_releases, 0)
		testing.expect_value(t, probe.disclosures, 0)
	}
}

Budget_Command :: enum { Set, Set_Key, Delete, Delete_All, Copy, Move, Import, Prune, Get, Show, All_Scopes, Profile, Export, Direnv, Hook_Enter, Hook_Leave, Exec }

@(test)
allocation_failures_leave_vault_unchanged_or_completely_replaced :: proc(t: ^testing.T) {
	for command in ([8]Budget_Command{.Set, .Set_Key, .Delete, .Delete_All, .Copy, .Move, .Import, .Prune}) {
		sweep_allocations(t, command, true)
	}
}

@(test)
read_handlers_allocation_failures_leave_no_partial_output :: proc(t: ^testing.T) {
	for command in ([9]Budget_Command{.Get, .Show, .All_Scopes, .Profile, .Export, .Direnv, .Hook_Enter, .Hook_Leave, .Exec}) {
		sweep_allocations(t, command, false)
	}
}

sweep_allocations :: proc(t: ^testing.T, command: Budget_Command, mutates: bool) {
	r: Rig
	start(t, &r, "KINKO_HOOK_KEYS=B A")
	defer finish(&r)
	r.host.rt.opts.force = true
	if command == .Prune {
		r.host.rt.opts.path = path_at(&r, "missing")
	}
	defer if command == .Prune do delete(r.host.rt.opts.path)
	seed(t, &r, "A", VALUE)
	seed(t, &r, "B", OTHER)
	a := context.allocator
	path, pe := storage.vault_path(r.host.rt.opts.data_dir, storage.VAULT_FILE, a)
	assert(pe == nil)
	defer delete(path)
	original, read_err := storage.read_file(&r.sys, path, a)
	check(t, read_err)
	defer delete(original)
	lock_path, le := storage.vault_path(r.host.rt.opts.data_dir, storage.MUTATION_LOCK, a)
	assert(le == nil)
	defer delete(lock_path)

	completed := false
	for n in 1..=800 {
		reset_output(&r)
		feed(&r, budget_input(command))
		budget := Budget{a, 0, n}
		fail_a := mem.Allocator{budget_allocator, &budget}
		// Profile and hook leave allocate only in the command allocator. Direnv
		// has an additional fallible path resolution before it opens the vault.
		command_a := command == .Profile || command == .Hook_Leave || command == .Direnv
		r.host.backing = fail_a
		err := run_budget_command(&r, command, fail_a if command_a else a)
		r.host.backing = a
		ok := err.kind == .None
		testing.expect(t, value_free(err.text) && value_free(err.cause))
		fault.destroy(&err)
		testing.expect(t, !os.exists(lock_path), "failed operation leaked its mutation lock")
		audit_output(t, &r, reveal = ok && command in bit_set[Budget_Command]{.Get, .Show, .All_Scopes, .Export, .Direnv, .Hook_Enter})
		if !ok do testing.expect(t, out(&r) == "", "failed command wrote partial output")

		current, current_err := storage.read_file(&r.sys, path, a)
		check(t, current_err)
		changed := !bytes.equal(current, original)
		delete(current)
		testing.expectf(t, !changed || mutates, "%v allocation %d changed the vault", command, n)
		if changed {
			// Storage may report an allocation failure while opening the parent
			// directory for fsync after rename. Verify the entire mutation.
			expect_full_mutation(t, &r, command)
			if n <= budget.attempt {
				_, restore_err := storage.replace_file(&r.sys, path, original, a)
				check(t, restore_err)
			}
		}
		if n > budget.attempt {
			completed = testing.expectf(t, ok, "%v failed without allocation injection", command)
			break
		}
	}
	testing.expectf(t, completed, "%v allocation sweep did not reach success", command)
}

budget_input :: proc(command: Budget_Command) -> string {
	#partial switch command {
	case .Set: return "A=" + OTHER + "\nC=" + VALUE + "\n"
	case .Set_Key: return OTHER + "\n"
	case .Import: return "# kinko:scope=shared\nA=" + OTHER + "\n# kinko:scope=repo\nC=" + VALUE + "\n"
	case .Delete_All, .Prune, .All_Scopes: return PASSWORD + "\n"
	}
	return ""
}

run_budget_command :: proc(r: ^Rig, command: Budget_Command, a: mem.Allocator) -> fault.Error {
	context.allocator = a
	h := &r.host
	switch command {
	case .Set: return secrets.set(h, {})
	case .Set_Key: return secrets.set_key(h, {operands = {"A"}})
	case .Delete: return secrets.delete_secret(h, {operands = {"A"}, yes = true})
	case .Delete_All: return secrets.delete_secret(h, {all = true, yes = true})
	case .Copy: return secrets.copy(h, {.Local_To_Shared, "*", "", false})
	case .Move: return secrets.move(h, {.Local_To_Shared, "A", false, true})
	case .Import: return shell.import_scopes(h, {shell = "posix", yes = true, allow_shared = true})
	case .Prune: return secrets.prune_missing(h, {yes = true, json = true})
	case .Get: return secrets.get(h, {"A", true})
	case .Show: return secrets.show(h, {true, false})
	case .All_Scopes: return secrets.show(h, {true, true})
	case .Profile: return secrets.profile_list(h)
	case .Export: return shell.export_scopes(h, {shell = "posix", scope_comments = true})
	case .Direnv: return shell.direnv_export(h, {shell = "bash", scope_comments = true})
	case .Hook_Enter: return shell.hook_enter(h, {"bash"})
	case .Hook_Leave: return shell.hook_leave(h, {"bash"})
	case .Exec:
		helper := os.get_env("KINKO_TEST_CHILD_HELPER", context.temp_allocator)
		return shell.exec(h, {all = true, cmd_args = {helper, "exit", "0"}})
	}
	return fault.fixed(1, "unknown test command")
}

expect_full_mutation :: proc(t: ^testing.T, r: ^Rig, command: Budget_Command) {
	#partial switch command {
	case .Set:
		expect_secret(t, r, "A", OTHER)
		expect_secret(t, r, "B", OTHER)
		expect_secret(t, r, "C", VALUE)
	case .Set_Key:
		expect_secret(t, r, "A", OTHER)
		expect_secret(t, r, "B", OTHER)
	case .Delete:
		expect_secret(t, r, "A", "", exists = false)
		expect_secret(t, r, "B", OTHER)
		expect_local_scope(t, r, true)
	case .Delete_All, .Prune:
		expect_local_scope(t, r, false)
	case .Copy:
		expect_secret(t, r, "A", VALUE, shared = true)
		expect_secret(t, r, "B", OTHER, shared = true)
		expect_secret(t, r, "A", VALUE)
	case .Move:
		expect_secret(t, r, "A", VALUE, shared = true)
		expect_secret(t, r, "A", "", exists = false)
		expect_secret(t, r, "B", OTHER)
	case .Import:
		expect_secret(t, r, "A", OTHER, shared = true)
		expect_secret(t, r, "A", VALUE)
		expect_secret(t, r, "C", VALUE)
	}
}
