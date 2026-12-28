package admin

import "core:fmt"
import "core:time"

import "../app"
import "../fault"
import "../input"
import "../secret"
import "../session"
import "../storage"
import "../vault"

Unlock_Options :: struct {
	timeout: time.Duration,
	timeout_given, permanent: bool,
}
DEFAULT_TIMEOUT :: 9 * time.Hour

init :: proc(h: ^Host) -> fault.Error {
	if err := require_mount_guard(h); err.kind != .None do return err
	rt := h.rt
	dir := rt.opts.data_dir
	sys := h.env.sys
	a := context.allocator
	reader := input.Line_Reader{input = &rt.stdin}
	defer input.line_reader_destroy(&reader)
	shared: ^input.Line_Reader
	if storage.is_initialized(dir) {
		quiet(&rt.stderr, fmt.tprintf("WARNING: kinko is already initialized in %s.\n", dir))
		quiet(&rt.stderr, "Re-initializing requires the same authorization as 'kinko explosion': verified password re-entry, explicit confirmation, and the confirmation token.\n")
		destroyed, err := explosion_flow(h, &reader)
		if err.kind != .None || !destroyed do return err
		if !app.is_terminal(rt.stdin.file) do shared = &reader
	}
	if storage.any_artifact(dir) {
		return existing_vault_artifact(dir)
	}
	if err := preflight(h, false); err.kind != .None do return err
	if err := storage.ensure_layout(sys, dir, a); err.kind != .None do return err
	quiet(&rt.stderr, "Initialization will create an encrypted local vault.\nYou must remember your password.\nWARNING: If you lose your password, vault data cannot be restored.\n")

	password: secret.Secret
	secret.init(&password, h.backing)
	defer secret.destroy(&password)
	for remaining := 2; remaining >= 0; remaining -= 1 {
		err := input.read_with_confirm(&rt.stdin, shared, &rt.stderr, &password)
		if err.kind == .None do break
		if remaining == 0 do return fault.wrap(err, "password setup failed after 3 attempts")
		quiet(&rt.stderr, fmt.tprintf("Password setup failed: %s. Try again (%d attempts left).\n", err.text, remaining))
		fault.destroy(&err)
	}

	mutation: storage.Lock
	if err := storage.acquire_mutation_lock(sys, dir, &mutation, a); err.kind != .None {
		return diagnostic(12, "Initialization could not acquire mutation lock.", err)
	}
	defer storage.release_lock(&mutation)
	for name in ([4]string{storage.META_FILE, storage.VAULT_FILE, storage.CONFIG_FILE, storage.VAULT_MARKER}) {
		path, ae := storage.vault_path(dir, name, a)
		if ae != nil do return fault.out_of_memory()
		defer delete(path, a)
		_, err := storage.lstat(sys, path, a)
		if err.kind == .None do return existing_vault_artifact(dir)
		if err.kind != .Not_Exist do return fault.wrap(err, "inspect vault artifacts before initialization")
		fault.destroy(&err)
	}
	if err := vault.init_vault(sys, dir, secret.view(&password), h.backing); err.kind != .None do return err
	notice, err := storage.write_bootstrap_after_init(sys, rt.opts.config_path, dir, rt.opts.data_dir_explicit, a)
	if err.kind != .None do return err
	defer delete(notice, a)
	quiet(&rt.stderr, notice)
	quiet(&rt.stdout, "initialized\n")
	return {}
}

@(private)
existing_vault_artifact :: proc(dir: string) -> fault.Error {
	return fault.fail(1, fmt.tprintf("data dir %s contains partial or complete vault data; move it aside or run 'kinko explosion' first", dir))
}

unlock :: proc(h: ^Host, o: Unlock_Options) -> fault.Error {
	if o.permanent && o.timeout_given {
		return fault.fixed(11, "--permanent and --timeout are mutually exclusive")
	}
	rt := h.rt
	dir := rt.opts.data_dir
	active, state, err := session.status(h.env, dir)
	if err.kind != .None do return diagnostic(13, "Failed to inspect session status.", err)
	if active {
		if !o.timeout_given && !o.permanent {
			print_unlocked(rt, state)
			return {}
		}
		err = session.lock(h.env, dir, &rt.stderr)
		if err.kind != .None do return diagnostic(13, "Lock existing session before unlock refresh failed.", err)
	}
	if err = preflight(h, true); err.kind != .None do return err

	timeout := o.timeout
	if !o.timeout_given && timeout == 0 do timeout = DEFAULT_TIMEOUT
	if err = unlock_with_retries(h, timeout, o.permanent); err.kind != .None do return err
	active, state, err = session.status(h.env, dir)
	if err.kind != .None do return diagnostic(13, "Failed to inspect session status after unlock.", err)
	if !active do return fault.fail(13, "locked", "session remained locked after unlock", .Locked)
	print_unlocked(rt, state)
	return {}
}

@(private)
unlock_with_retries :: proc(h: ^Host, timeout: time.Duration, permanent: bool) -> fault.Error {
	rt := h.rt
	reader: input.Line_Reader
	defer input.line_reader_destroy(&reader)
	answers := input.answers(&rt.stdin, &reader)
	password: secret.Secret
	secret.init(&password, h.backing)
	defer secret.destroy(&password)
	for remaining := 2; remaining >= 0; remaining -= 1 {
		err := input.read_answer_secret(&answers, &rt.stderr, "Password: ", &password)
		if err.kind != .None {
			if remaining == 0 do return fault.recode(fault.wrap(err, "unlock failed after 3 attempts"), 13)
			quiet(&rt.stderr, fmt.tprintf("Credential input failed: %s. Try again (%d attempts left).\n", err.text, remaining))
			fault.destroy(&err)
			continue
		}
		err = session.unlock(h.env, rt.opts.data_dir, timeout, permanent, secret.view(&password))
		if err.kind == .None do return {}
		if err.kind != .Credential do return fault.recode(fault.wrap(err, "unlock failed"), 13)
		fault.destroy(&err)
		if remaining == 0 {
			return fault.fixed(10, "unlock failed after 3 attempts: credential mismatch or wrapped-key integrity failure", .Credential)
		}
		quiet(&rt.stderr, fmt.tprintf("Unlock failed. Try again (%d attempts left).\n", remaining))
	}
	return fault.fixed(13, "unlock failed")
}

@(private)
preflight :: proc(h: ^Host, unlocking: bool) -> fault.Error {
	mode := h.rt.opts.keychain_preflight
	stderr := &h.rt.stderr
	if mode == "off" {
		if !unlocking do quiet(stderr, "WARNING: keychain preflight is disabled; init may succeed even if unlock later fails due to keychain unavailability.\n")
		return {}
	}
	err := session.preflight(h.env)
	if err.kind == .None do return {}
	if mode == "" || mode == "required" {
		if unlocking do return diagnostic(13, "keychain unavailable for unlock", err)
		return fault.wrap(err, "keychain preflight failed")
	}
	defer fault.destroy(&err)
	operation := " for unlock" if unlocking else ""
	quiet(stderr, fmt.tprintf("WARNING: keychain preflight failed%s, continuing due to --keychain-preflight=best-effort: %s\n", operation, err.text))
	if !unlocking do quiet(stderr, "WARNING: unlock/session may fail later until keychain backend access is restored.\n")
	return {}
}

lock :: proc(h: ^Host) -> fault.Error {
	return session.lock(h.env, h.rt.opts.data_dir, &h.rt.stderr)
}

status :: proc(h: ^Host) -> fault.Error {
	active, state, err := session.status(h.env, h.rt.opts.data_dir)
	if err.kind != .None do return err
	if active {
		print_unlocked(h.rt, state)
	} else {
		quiet(&h.rt.stdout, "locked\n")
	}
	return {}
}

@(private)
print_unlocked :: proc(rt: ^app.Runtime, state: session.State) {
	if state.permanent {
		quiet(&rt.stdout, "unlocked (permanent)\n")
		return
	}
	zone := local_zone(&rt.env, state.expires_at)
	quiet(&rt.stdout, fmt.tprintf("unlocked (auto-lock at %s)\n", format_local(state.expires_at, zone)))
}
