#+vet explicit-allocators
package shell

import "core:crypto"
import "core:mem"
import "core:strconv"
import "core:strings"
@(require) import "core:sys/posix"
@(require) import win "core:sys/windows"
@(require) import "core:unicode/utf16"

import "../app"
import "../fault"
import "../gostd"
import "../input"
import "../secret"
import "../secrets"
import "../storage"
import "../vault"

Export_Options :: struct { shell: string, scope_comments, shared_only: bool, exclude: []string }
Import_Options :: struct { shell, file: string, yes, confirm_with_values, allow_shared: bool }

export_scopes :: proc(h: ^secrets.Host, o: Export_Options) -> fault.Error {
	answers := input.Answers{input = &h.rt.stdin}
	if err := secrets.guard_sensitive_output(h, &answers, "export secrets"); err.kind != .None do return fault.recode(err, 11)
	return export_at(h, o, secrets.current_scope(h))
}

@(private)
export_at :: proc(h: ^secrets.Host, o: Export_Options, ref: vault.Scope_Ref) -> fault.Error {
	a := context.allocator
	shell, err := normalize_shell(o.shell, a)
	if err.kind != .None do return err
	opened: secrets.Opened_Vault
	defer secrets.close_vault(&opened)
	if load_err := secrets.open_vault(h, &opened); load_err.kind != .None do return fault.recode(load_err, 13)
	excluded, exclude_err := parse_excluded_keys(o.exclude, a)
	if exclude_err.kind != .None do return exclude_err
	defer delete(excluded)
	rendered: secret.Arena
	secret.arena_init(&rendered, h.backing)
	defer secret.arena_destroy(&rendered)
	out, ae := strings.builder_make(secret.arena_allocator(&rendered))
	if ae != nil do return fault.out_of_memory(13)
	if render_err := render_exports(&opened.data, &out, shell, o, ref, excluded); render_err.kind != .None do return render_err
	if write_err := app.write(&h.rt.stdout, out.buf[:]); write_err.kind != .None {
		return fault.recode(fault.wrap(write_err, "write output", a), 13)
	}
	return {}
}

@(private)
render_exports :: proc(data: ^vault.Vault_Data, out: ^strings.Builder, shell: Shell, o: Export_Options, ref: vault.Scope_Ref, excluded: map[string]struct{}) -> fault.Error {
	if err := export_block(out, &data.shared, shell, .Shared, o.scope_comments, ref.profile, ref.path, excluded); err.kind != .None {
		return err
	}
	if o.shared_only do return {}
	repo := vault.find_scope(data, ref)
	return export_block(out, repo, shell, .Repo, o.scope_comments, ref.profile, ref.path, excluded)
}

@(private)
export_block :: proc(out: ^strings.Builder, scope: ^vault.Scope, shell: Shell, kind: Scope, comments: bool, profile, path: string, excluded: map[string]struct{}) -> fault.Error {
	a := out.buf.allocator
	entries, alloc_err := secrets.scope_view(scope, a)
	if alloc_err != nil do return fault.out_of_memory(13)
	defer delete(entries, a)
	started := false
	for entry in entries {
		if entry.key in excluded do continue
		if comments && !started {
			if err := render_scope_comments(out, kind, profile, path); err.kind != .None do return err
			started = true
		}
		if err := render_assignment(out, shell, entry.key, entry.value, context.allocator); err.kind != .None do return err
		if _, ae := strings.write_byte(out, '\n'); ae != nil do return fault.out_of_memory(13)
	}
	return {}
}

import_scopes :: proc(h: ^secrets.Host, o: Import_Options) -> fault.Error {
	a := context.allocator
	shell, err := normalize_shell(o.shell, a)
	if err.kind != .None do return err
	incoming: secret.Arena
	secret.arena_init(&incoming, h.backing)
	defer secret.arena_destroy(&incoming)
	private_a := secret.arena_allocator(&incoming)
	content: secret.Secret
	secret.init(&content, private_a)
	defer secret.destroy(&content)
	if read_err := read_import(h, o.file, &content); read_err.kind != .None do return read_err
	parsed, parse_err := parse_import(shell, secret.view(&content), o.allow_shared, private_a, a)
	if parse_err.kind != .None do return parse_err
	total := len(parsed.shared) + len(parsed.repo)
	if total == 0 do return fault.fixed(11, "import input contains no assignments", .Invalid)
	stderr_tty := app.is_terminal(h.rt.stderr.file)
	policy := import_prompt_policy(o.confirm_with_values, o.yes, stderr_tty, h.rt.opts.force)
	if policy.blocked {
		return fault.fixed(11, "sensitive output blocked for non-tty/redirection (use --force)", .Invalid)
	}
	if policy.confirm_mutation {
		if confirm_err := confirm_import(h, shell, &parsed, o.confirm_with_values, policy.confirm_values); confirm_err.kind != .None {
			return fault.recode(confirm_err, 11)
		}
	}
	lock: storage.Lock
	if lock_err := secrets.acquire_lock(h, &lock); lock_err.kind != .None {
		return fault.recode(fault.wrap(lock_err, "vault mutation in progress", a), 12)
	}
	defer storage.release_lock(&lock)
	opened: secrets.Opened_Vault
	defer secrets.close_vault(&opened)
	if load_err := secrets.open_vault(h, &opened); load_err.kind != .None do return fault.recode(load_err, 13)
	for key, value in parsed.shared {
		if vault.put_secret(&opened.data, secrets.current_scope(h, true), key, value) != nil do return fault.out_of_memory(13)
	}
	for key, value in parsed.repo {
		if vault.put_secret(&opened.data, secrets.current_scope(h), key, value) != nil do return fault.out_of_memory(13)
	}
	if save_err := secrets.save_vault(h, &opened); save_err.kind != .None do return fault.recode(save_err, 13)
	buffer: [64]byte
	offset := copy(buffer[:], "imported ")
	digits: [24]byte
	offset += copy(buffer[offset:], number(&digits, total))
	offset += copy(buffer[offset:], " keys\n")
	app.write_quiet(&h.rt.stdout, buffer[:offset])
	return {}
}

@(private)
read_import :: proc(h: ^secrets.Host, path: string, content: ^secret.Secret) -> fault.Error {
	tty := app.is_terminal(h.rt.stdin.file)
	a := context.allocator
	if path == "" {
		if tty do return fault.fixed(11, "import requires --file or stdin pipe input", .Invalid)
		return fault.recode(fault.wrap(slurp_import(&h.rt.stdin, content), "read stdin", a), 13)
	}
	if !tty {
		probe: [4096]byte
		defer crypto.zero_explicit(&probe, size_of(probe))
		n, err := app.read(&h.rt.stdin, probe[:])
		if err.kind != .None do return fault.recode(fault.wrap(err, "read stdin", a), 13)
		for b in probe[:n] {
			if !is_ascii_space(b) do return fault.fixed(11, "import accepts either --file or stdin pipe input, not both", .Invalid)
		}
	}
	if strings.index_byte(path, 0) >= 0 do return import_file_error("open", path, "invalid argument")
	file, open_err := open_import_file(path, a)
	if open_err.kind != .None do return open_err
	err := slurp_import_file(file, path, content)
	close_code := close_import_file(file)
	if err.kind != .None do return err
	if close_code != 0 do return import_file_os_error("close", path, close_code)
	return {}
}

@(private)
import_file_error :: proc(operation, path, reason: string) -> fault.Error {
	a := context.allocator
	text, err := strings.concatenate({"read --file: ", operation, " ", path, ": ", reason}, a)
	if err != nil do return fault.out_of_memory(13)
	return {kind = .Path_Failed, code = 13, text = text, allocator = a}
}

@(private)
import_file_os_error :: proc(operation, path: string, code: i32) -> fault.Error {
	buffer: [gostd.ERRNO_TEXT_MIN]byte
	return import_file_error(operation, path, gostd.errno_text(code, buffer[:]))
}

@(private)
slurp_import_file :: proc(file: Import_File, path: string, content: ^secret.Secret) -> fault.Error {
	buf: [8192]byte
	defer crypto.zero_explicit(&buf, size_of(buf))
	for {
		n, code := read_import_file_chunk(file, buf[:])
		if code != 0 do return import_file_os_error("read", path, code)
		if n == 0 do return {}
		if secret.add(content, buf[:n]) != nil do return fault.out_of_memory(13)
	}
}

when ODIN_OS == .Windows {
	@(private)
	Import_File :: win.HANDLE

	@(private)
	open_import_file :: proc(path: string, a: mem.Allocator) -> (Import_File, fault.Error) {
		if len(path) == max(int) do return nil, fault.out_of_memory(13)
		wide, ae := make([]u16, len(path) + 1, a)
		if ae != nil do return nil, fault.out_of_memory(13)
		defer delete(wide, a)
		utf16.encode_string(wide, path)
		extended, ee := extended_import_path(wide, a)
		if ee != nil do return nil, fault.out_of_memory(13)
		defer delete(extended, a)
		name := cstring16(raw_data(extended if extended != nil else wide))
		file := win.CreateFileW(name, win.GENERIC_READ, win.FILE_SHARE_READ | win.FILE_SHARE_WRITE, nil,
			win.OPEN_EXISTING, win.FILE_FLAG_BACKUP_SEMANTICS, nil)
		if file == win.INVALID_HANDLE_VALUE do return nil, import_file_os_error("open", path, i32(win.GetLastError()))
		return file, {}
	}

	@(private)
	extended_import_path :: proc(wide: []u16, a: mem.Allocator) -> ([]u16, mem.Allocator_Error) {
		// Resolve long paths before adding the verbatim prefix. Keep device paths verbatim.
		if len(wide) >= 4 && wide[0] == '\\' &&
			((wide[1] == '\\' && (wide[2] == '?' || wide[2] == '.')) || (wide[1] == '?' && wide[2] == '?')) &&
			wide[3] == '\\' {
			return nil, nil
		}
		name := cstring16(raw_data(wide))
		needed := win.GetFullPathNameW(name, 0, nil, nil)
		if needed < 248 do return nil, nil
		prefix := [8]u16{'\\', '\\', '?', '\\', 'U', 'N', 'C', '\\'}
		full, ae := make([]u16, len(prefix) + int(needed), a)
		if ae != nil do return nil, ae
		n := win.GetFullPathNameW(name, needed, cstring16(raw_data(full[len(prefix):])), nil)
		if n == 0 || n >= needed {
			delete(full, a)
			return nil, nil
		}
		path := full[len(prefix):][:n + 1]
		if n >= 2 && path[0] == '\\' && path[1] == '\\' {
			copy(full[:], prefix[:])
			copy(full[len(prefix):], path[2:])
		} else {
			copy(full[:], prefix[:4])
			copy(full[4:], path)
		}
		return full, nil
	}

	@(private)
	read_import_file_chunk :: proc(file: Import_File, buf: []byte) -> (int, i32) {
		n: win.DWORD
		if win.ReadFile(file, raw_data(buf), win.DWORD(len(buf)), &n, nil) do return int(n), 0
		code := win.GetLastError()
		if code == win.ERROR_HANDLE_EOF || code == win.ERROR_BROKEN_PIPE do return 0, 0
		return 0, i32(code)
	}

	@(private)
	close_import_file :: proc(file: Import_File) -> i32 {
		if !win.CloseHandle(file) do return i32(win.GetLastError())
		return 0
	}
} else {
	@(private)
	Import_File :: posix.FD

	@(private)
	open_import_file :: proc(path: string, a: mem.Allocator) -> (Import_File, fault.Error) {
		name, ae := strings.clone_to_cstring(path, a)
		if ae != nil do return -1, fault.out_of_memory(13)
		defer delete(name, a)
		for {
			file := posix.open(name, {.CLOEXEC})
			if file >= 0 do return file, {}
			code := posix.errno()
			if code != .EINTR do return -1, import_file_os_error("open", path, i32(code))
		}
	}

	@(private)
	read_import_file_chunk :: proc(file: Import_File, buf: []byte) -> (int, i32) {
		for {
			n := posix.read(file, raw_data(buf), uint(len(buf)))
			if n >= 0 do return int(n), 0
			code := posix.errno()
			if code != .EINTR do return 0, i32(code)
		}
	}

	@(private)
	close_import_file :: proc(file: Import_File) -> i32 {
		// After EINTR the descriptor may already have been closed and reused.
		if posix.close(file) != .OK do return i32(posix.errno())
		return 0
	}
}

@(private)
slurp_import :: proc(src: ^app.Input, content: ^secret.Secret) -> fault.Error {
	buf: [8192]byte
	defer crypto.zero_explicit(&buf, size_of(buf))
	for {
		n, err := app.read(src, buf[:])
		if err.kind != .None do return err
		if n == 0 do return {}
		if secret.add(content, buf[:n]) != nil do return fault.out_of_memory()
	}
}

Import_Prompt_Policy :: struct { blocked, confirm_values, confirm_mutation: bool }

import_prompt_policy :: proc(with_values, yes, stderr_tty, force: bool) -> Import_Prompt_Policy {
	if yes do return {}
	return {with_values && !stderr_tty && !force, with_values && stderr_tty, true}
}

@(private)
confirm_import :: proc(h: ^secrets.Host, shell: Shell, parsed: ^Import_Scopes, with_values, confirm_values: bool) -> fault.Error {
	reveal := with_values
	if confirm_values {
		yes, err := input.confirm_tty(&h.rt.stdin, &h.rt.stderr, "Show values in confirmation summary? [y/N]: ")
		if err.kind != .None do return err
		reveal = yes
	}
	rendered: secret.Arena
	secret.arena_init(&rendered, h.backing)
	defer secret.arena_destroy(&rendered)
	private_a := secret.arena_allocator(&rendered)
	out, ae := strings.builder_make(private_a)
	if ae != nil do return fault.out_of_memory()
	rt := h.rt
	if write_parts(&out, "Planned import:\n  shell: ", shell_name(shell), "\n  profile: ", rt.opts.profile, "\n  path: ", rt.opts.path, "\n") != nil {
		return fault.out_of_memory()
	}
	shared, shared_err := secrets.scope_view(&parsed.shared, private_a)
	if shared_err != nil do return fault.out_of_memory()
	repo, repo_err := secrets.scope_view(&parsed.repo, private_a)
	if repo_err != nil do return fault.out_of_memory()
	if write_import_keys(&out, "shared", shared) != nil || write_import_keys(&out, "repository-specific", repo) != nil do return fault.out_of_memory()
	if reveal {
		if write_import_values(&out, "shared", shared) != nil || write_import_values(&out, "repository", repo) != nil do return fault.out_of_memory()
	}
	app.write_quiet(&rt.stderr, out.buf[:])
	a := context.allocator
	profile, pe := gostd.quote(rt.opts.profile, a)
	if pe != nil do return fault.out_of_memory()
	defer delete(profile, a)
	path, qe := gostd.quote(rt.opts.path, a)
	if qe != nil do return fault.out_of_memory()
	defer delete(path, a)
	total_buf, shared_buf, repo_buf: [24]byte
	prompt, err := strings.concatenate({
		"Import ", number(&total_buf, len(shared) + len(repo)), " assignments (shared=", number(&shared_buf, len(shared)),
		", repository-specific=", number(&repo_buf, len(repo)), ") into profile=", profile, " path=", path, "? [y/N]: ",
	}, a)
	if err != nil do return fault.out_of_memory()
	defer delete(prompt, a)
	yes, confirm_err := input.confirm_tty(&rt.stdin, &rt.stderr, prompt)
	if confirm_err.kind != .None do return confirm_err
	if !yes do return fault.fixed(11, "aborted")
	return {}
}

@(private)
number :: proc(buffer: ^[24]byte, n: int) -> string {
	return strconv.write_int(buffer[:], i64(n), 10)
}

@(private)
write_parts :: proc(out: ^strings.Builder, parts: ..string) -> mem.Allocator_Error {
	for part in parts {
		if _, ae := strings.write_string(out, part); ae != nil do return ae
	}
	return nil
}

@(private)
write_import_keys :: proc(out: ^strings.Builder, label: string, entries: []secrets.Entry) -> mem.Allocator_Error {
	buf: [24]byte
	write_parts(out, "  ", label, " keys (", number(&buf, len(entries)), "): ") or_return
	for entry, i in entries {
		if i != 0 do write_parts(out, ", ") or_return
		write_parts(out, entry.key) or_return
	}
	return write_parts(out, "\n")
}

@(private)
write_import_values :: proc(out: ^strings.Builder, label: string, entries: []secrets.Entry) -> mem.Allocator_Error {
	for entry in entries do write_parts(out, "  [", label, "] ", entry.key, "=", entry.value, "\n") or_return
	return nil
}
