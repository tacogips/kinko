package kinko_archive

import "core:crypto"
import "core:mem"
import "core:strings"

import "../fault"
import "../gostd"
import "../secret"
import "../storage"
import "../vault"

restore :: proc(h: ^Host, o: Restore_Options) -> fault.Error {
	a := context.allocator
	rt := h.rt
	dir, dir_err := absolute(rt, rt.opts.data_dir, "Failed to resolve kinko data directory.", a)
	if dir_err.kind != .None do return dir_err
	defer delete(dir, a)
	if err := check_archive_path(h.sys, o.archive, a); err.kind != .None do return err

	password: secret.Secret
	secret.init(&password, h.backing)
	defer secret.destroy(&password)
	if err := read_password(rt, o.password, true, &password, a); err.kind != .None do return err
	if err := secret.sanitize_password(secret.view(&password), &password); err.kind != .None {
		return replace_error(a, err, fault.EXIT_AUTH, "Backup password is invalid.")
	}
	z, zip_err := load_zip(h.sys, o.archive, secret.view(&password), h.backing)
	if zip_err.kind != .None do return move_error(a, zip_err)
	defer destroy_zip(&z)
	r, manifest_err := check_manifest(&z, h.backing)
	if manifest_err.kind != .None do return move_error(a, manifest_err)
	legacy, verify_err := verify_restored(&r, secret.view(&password), h.backing)
	if verify_err.kind == .Decrypt_Failed {
		return replace_error(a, verify_err, fault.EXIT_AUTH, "Backup password does not unlock the archived vault.")
	}
	if verify_err.kind != .None {
		return replace_error(a, verify_err, fault.EXIT_METADATA, "Restored vault metadata failed safety validation.")
	}
	if err := storage.ensure_layout(h.sys, dir, a); err.kind != .None {
		return replace_error(a, err, fault.EXIT_IO, "Failed to prepare kinko data directory layout.")
	}

	lock: storage.Lock
	if err := storage.acquire_mutation_lock(h.sys, dir, &lock, a); err.kind != .None {
		return replace_error(a, err, fault.EXIT_LOCK, "Restore could not acquire mutation lock.")
	}
	defer storage.release_lock(&lock)
	if err := check_target(h.sys, dir, a); err.kind != .None do return err
	if err := check_bootstrap(h.sys, rt.opts.config_path, o.include_bootstrap, a); err.kind != .None do return err
	if err := commit_restored(h.sys, dir, &r, a); err.kind != .None do return err
	if o.include_bootstrap {
		if err := write_bootstrap(h.sys, rt.opts.config_path, r.bootstrap, a); err.kind != .None do return err
	}

	print_parts(&rt.stdout, "restore complete; restored files:\n")
	for name in VAULT_FILES do print_parts(&rt.stdout, "  vault/", name, "\n")
	if o.include_bootstrap {
		clean, ae := gostd.clean_path(rt.opts.config_path, a)
		if ae == nil {
			print_parts(&rt.stdout, "  ", base_name(clean), "\n")
			delete(clean, a)
		}
	}
	print_parts(&rt.stdout, "vault is restored in LOCKED state; run `kinko unlock` to begin a session.\n")
	if legacy {
		print_parts(&rt.stdout, "hint: restored vault uses a legacy session key derivation; run `kinko doctor` after unlocking.\n")
	}
	return {}
}

@(private)
check_archive_path :: proc(sys: ^storage.System, path: string, a: mem.Allocator) -> fault.Error {
	info, err := storage.lstat(sys, path, a)
	if err.kind != .None {
		defer fault.destroy(&err)
		outer := message(a, fault.EXIT_IO, {"Failed to stat archive path: ", path, "."}, err.kind)
		defer fault.destroy(&outer)
		if outer.kind == .Out_Of_Memory do return fault.out_of_memory(fault.EXIT_IO)
		return fault.fail(fault.EXIT_IO, outer.text, err.text, err.kind, a)
	}
	switch info.kind {
	case .Regular: return {}
	case .Directory: return entry_error(a, "archive path is a directory: ", path)
	case .Symlink: return entry_error(a, "archive path must not be a symlink: ", path)
	case .Other: return entry_error(a, "archive path must be a regular file: ", path)
	}
	return {}
}

@(private)
load_zip :: proc(sys: ^storage.System, path, password: string, backing: mem.Allocator) -> (Zip, fault.Error) {
	raw, err := storage.read_file(sys, path, backing)
	if err.kind != .None do return {}, wrap_path(backing, err, fault.EXIT_IO, "read backup archive ", path)
	defer delete(raw, backing)
	return read_zip(raw, password, backing)
}

check_restorable :: proc(r: ^Restored, password: string, allocator: mem.Allocator) -> fault.Error {
	_, err := verify_restored(r, password, allocator)
	return err
}

@(private)
verify_restored :: proc(r: ^Restored, password: string, a: mem.Allocator) -> (bool, fault.Error) {
	arena: secret.Arena
	secret.arena_init(&arena, a)
	defer secret.arena_destroy(&arena)
	private := secret.arena_allocator(&arena)
	meta, err := vault.parse_meta(r.meta, private, "unsupported restored vault version")
	if err.kind != .None {
		defer fault.destroy(&err)
		if err.kind == .Syntax do return false, message(a, fault.EXIT_METADATA, {"parse restored vault metadata: ", err.text}, err.kind)
		return false, fault.fail(err.code, err.text, err.cause, err.kind, a)
	}
	defer vault.destroy_meta(&meta)
	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	err = vault.unwrap_dek(&meta, password, &dek, a)
	if err.kind != .None do return false, err
	for blob, i in ([2][]byte{r.vault, r.config}) {
		aad := vault.AAD_VAULT_DATA if i == 0 else vault.AAD_CONFIG
		// The JSON parser may copy archive plaintext, including unknown keys.
		plain, open_err := vault.open_blob(dek[:], string(blob), aad, private)
		if open_err.kind != .None {
			defer fault.destroy(&open_err)
			return false, fault.fail(open_err.code, open_err.text, open_err.cause, open_err.kind, a)
		}
		wipe(plain)
		delete(plain, private)
	}
	return vault.uses_legacy_session_key(&meta), {}
}

@(private)
check_target :: proc(sys: ^storage.System, dir: string, a: mem.Allocator) -> fault.Error {
	for name in VAULT_FILES {
		path, ae := storage.vault_path(dir, name, a)
		if ae != nil do return fault.out_of_memory(fault.EXIT_POLICY)
		defer delete(path, a)
		if err := check_final(sys, path, a); err.kind != .None do return err
	}
	// The archived metadata can make a residual session token valid again.
	token, ae := storage.join_path(dir, storage.LOCK_DIR + storage.PATH_SEPARATOR + storage.SESSION_TOKEN, a)
	if ae != nil do return fault.out_of_memory(fault.EXIT_POLICY)
	defer delete(token, a)
	return check_final(sys, token, a)
}

@(private)
check_final :: proc(sys: ^storage.System, path: string, a: mem.Allocator) -> fault.Error {
	_, err := storage.lstat(sys, path, a)
	#partial switch err.kind {
	case .None:
		return message(a, fault.EXIT_POLICY, {
			"restore target already contains vault state at ", path, "; use a different --kinko-dir or run kinko explosion first",
		})
	case .Not_Exist:
		fault.destroy(&err)
		return {}
	case:
		return wrap_path(a, err, fault.EXIT_POLICY, "check restore target state at ", path)
	}
}

@(private)
check_bootstrap :: proc(sys: ^storage.System, path: string, include: bool, a: mem.Allocator) -> fault.Error {
	if !include do return {}
	_, err := storage.lstat(sys, path, a)
	#partial switch err.kind {
	case .None:
		return message(a, fault.EXIT_POLICY, {"restore target bootstrap config already exists at ", path, "; refusing to overwrite"})
	case .Not_Exist:
		fault.destroy(&err)
		return {}
	case:
		return wrap_path(a, err, fault.EXIT_POLICY, "check restore target bootstrap config at ", path)
	}
}

commit_restored :: proc(sys: ^storage.System, data_dir: string, r: ^Restored, allocator: mem.Allocator) -> fault.Error {
	a := allocator
	dir, ae := storage.join_path(data_dir, storage.VAULT_DIR, a)
	if ae != nil do return fault.out_of_memory(fault.EXIT_IO)
	defer delete(dir, a)
	staged, final: [4]string
	replaced: [4]bool
	success := false
	defer {
		if !success do rollback(sys, dir, &final, &staged, &replaced, a)
		for path in staged do delete(path, a)
		for path in final do delete(path, a)
	}
	bodies := [4][]byte{r.meta, r.vault, r.config, r.marker}
	for name, i in VAULT_FILES {
		path, pe := storage.join_path(dir, name, a)
		if pe != nil do return fault.out_of_memory(fault.EXIT_IO)
		final[i] = path
		// Callers normally checked under the mutation lock. Preserve a file
		// already at the destination when this operation is used directly.
		if err := check_final(sys, path, a); err.kind != .None do return fault.recode(err, fault.EXIT_IO)
		stem, se := strings.concatenate({name, "."}, a)
		if se != nil do return fault.out_of_memory(fault.EXIT_IO)
		defer delete(stem, a)
		tmp, err := storage.stage_file(sys, dir, stem, ".restore-tmp", bodies[i], a)
		if err.kind != .None do return wrap_path(a, err, fault.EXIT_IO, "stage restore file ", name)
		staged[i] = tmp
	}
	marker :: len(VAULT_FILES) - 1
	files := VAULT_FILES
	data_outcomes: [marker]storage.Replace_Outcome
	data_err := storage.commit_files(sys, dir, staged[:marker], final[:marker], data_outcomes[:], a)
	for outcome, i in data_outcomes do replaced[i] = outcome != .Not_Replaced
	if data_err.kind != .None {
		name := files[marker - 1]
		for outcome, i in data_outcomes {
			if outcome == .Not_Replaced {
				name = files[i]
				break
			}
		}
		return wrap_path(a, data_err, fault.EXIT_IO, "commit restore file ", name)
	}
	marker_outcome, marker_err := storage.commit_file(sys, staged[marker], final[marker], a)
	replaced[marker] = marker_outcome != .Not_Replaced
	if marker_err.kind != .None do return wrap_path(a, marker_err, fault.EXIT_IO, "commit restore file ", files[marker])
	success = true
	return {}
}

@(private)
rollback :: proc(sys: ^storage.System, dir: string, final, staged: ^[4]string, replaced: ^[4]bool, a: mem.Allocator) {
	for i := len(final^) - 1; i >= 0; i -= 1 {
		if !replaced[i] do continue
		err := storage.remove_file(sys, final[i], a)
		blocked := err.kind != .None && err.kind != .Not_Exist
		fault.destroy(&err)
		if i == len(final^) - 1 {
			// Before removing data, make sure the marker is gone and its
			// removal is durable. Otherwise keep the complete vault.
			if blocked do break
			sync_err := sync_directory(sys, dir, a)
			unsynced := sync_err.kind != .None
			fault.destroy(&sync_err)
			if unsynced do break
		}
	}
	for path, i in staged^ {
		if path != "" && !replaced[i] do remove_quiet(sys, path, a)
	}
}

@(private)
write_bootstrap :: proc(sys: ^storage.System, path: string, data: []byte, a: mem.Allocator) -> fault.Error {
	file: storage.File
	err := storage.create_new(sys, path, &file, a)
	if err.kind != .None do return wrap_path(a, err, fault.EXIT_IO, "create restored bootstrap config ", path)
	err = wrap_path_if_error(a, storage.file_write(sys, &file, data, a), "write restored bootstrap config ", path)
	if err.kind == .None {
		err = wrap_path_if_error(a, storage.file_sync(sys, &file, a), "sync restored bootstrap config ", path)
	}
	close_err := storage.file_close(sys, &file, a)
	if err.kind == .None {
		err = wrap_path_if_error(a, close_err, "close restored bootstrap config ", path)
	} else {
		fault.destroy(&close_err)
	}
	if err.kind != .None do remove_quiet(sys, path, a)
	else do sync_parent_quiet(sys, path, a)
	return err
}

@(private)
wrap_path_if_error :: proc(a: mem.Allocator, err: fault.Error, prefix, path: string) -> fault.Error {
	if err.kind == .None do return {}
	return wrap_path(a, err, fault.EXIT_IO, prefix, path)
}
