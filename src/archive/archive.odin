package kinko_archive

import "core:crypto"
import "core:mem"
import "core:strings"

import "../app"
import "../fault"
import "../gostd"
import "../input"
import "../secret"
import "../storage"

Password_Options :: struct { stdin, force_tty: bool, fd: int }
Backup_Options :: struct { destination: string, password: Password_Options }
Restore_Options :: struct { archive: string, include_bootstrap: bool, password: Password_Options }
Host :: struct { rt: ^app.Runtime, sys: ^storage.System, backing: mem.Allocator }

@(private)
ROOT :: "kinko-backup/"
@(private)
MANIFEST_NAME :: ROOT + "manifest.json"
@(private)
BOOTSTRAP_PREFIX :: ROOT + "config/"
@(private)
VAULT_FILES :: [4]string{storage.META_FILE, storage.VAULT_FILE, storage.CONFIG_FILE, storage.VAULT_MARKER}
@(private)
VAULT_ENTRIES :: [4]string{
	ROOT + "vault/" + storage.META_FILE,
	ROOT + "vault/" + storage.VAULT_FILE,
	ROOT + "vault/" + storage.CONFIG_FILE,
	ROOT + "vault/" + storage.VAULT_MARKER,
}

@(private)
wipe :: proc(bytes: []byte) {
	if len(bytes) > 0 do crypto.zero_explicit(raw_data(bytes), len(bytes))
}

@(private)
message :: proc(a: mem.Allocator, code: int, parts: []string, kind := fault.Kind.Invalid) -> fault.Error {
	text, ae := strings.concatenate(parts, a)
	if ae != nil do return fault.out_of_memory(code)
	return {kind = kind, code = code, text = text, allocator = a}
}

@(private)
wrap_path :: proc(a: mem.Allocator, e: fault.Error, code: int, prefix, path: string, suffix := "") -> fault.Error {
	err := e
	defer fault.destroy(&err)
	if e.kind == .Out_Of_Memory do return fault.out_of_memory(code)
	return message(a, code, {prefix, path, suffix, ": ", e.text}, e.kind)
}

// Replaces the public text while retaining the underlying diagnostic.
@(private)
replace_error :: proc(a: mem.Allocator, e: fault.Error, code: int, text: string) -> fault.Error {
	err := e
	defer fault.destroy(&err)
	return fault.fail(code, text, e.text, e.kind, a)
}

// Move a handler diagnostic from the secret backing allocator to the run arena.
@(private)
move_error :: proc(a: mem.Allocator, e: fault.Error) -> fault.Error {
	err := e
	defer fault.destroy(&err)
	return fault.clone(err, a)
}

@(private)
absolute :: proc(rt: ^app.Runtime, path: string, $failure: string, a: mem.Allocator) -> (string, fault.Error) {
	if !gostd.is_abs_path(path) && rt.env.cwd_err != "" {
		return "", fault.fail(fault.EXIT_IO, failure, rt.env.cwd_err, .Path_Failed, a)
	}
	result, ae := gostd.abs_path(rt.env.cwd, path, a)
	switch ae {
	case .None: return result, {}
	case .Out_Of_Memory: return "", fault.out_of_memory(fault.EXIT_IO)
	case .Invalid: return "", fault.fixed(fault.EXIT_IO, failure, .Invalid)
	}
	unreachable()
}

// Borrows a cleaned path.
@(private)
base_name :: proc(input: string) -> string {
	separators :: "/\\" when ODIN_OS == .Windows else "/"
	path := input
	when ODIN_OS == .Windows do path = path[gostd.volume_name_len(path):]
	if path == "" do return "."
	end := len(path)
	for end > 0 && strings.contains_rune(separators, rune(path[end - 1])) do end -= 1
	if end == 0 do return storage.PATH_SEPARATOR
	return path[strings.last_index_any(path[:end], separators) + 1:end]
}

@(private)
read_password :: proc(rt: ^app.Runtime, o: Password_Options, restoring: bool, out: ^secret.Secret, a: mem.Allocator) -> fault.Error {
	if o.fd >= 0 && o.stdin {
		return fault.fixed(1, "mixed stdin/fd password input modes are not supported", .Invalid)
	}
	prompt := "Backup password: " if restoring else "Current password: "
	tty := app.is_terminal(rt.stdin.file)
	if o.fd >= 0 do return input.read_fd(&rt.env, o.fd, out)
	if !o.stdin && tty do return input.read_no_trim(&rt.stdin, &rt.stderr, prompt, out)
	if o.stdin && tty do return fault.fixed(1, "stdin is a TTY; non-interactive stdin mode is not allowed", .Invalid)
	if !o.stdin {
		if !o.force_tty {
			return fault.fixed(1, "interactive password prompts require a TTY; use --current-stdin or --current-fd", .Invalid)
		}
		if err := app.write(&rt.stderr, transmute([]byte)prompt); err.kind != .None do return err
	}
	reader := input.Line_Reader{input = &rt.stdin}
	defer input.line_reader_destroy(&reader)
	err := input.read_password_line(&reader, out)
	if o.stdin do return fault.wrap(err, "read backup password" if restoring else "read current password", a)
	return err
}

@(private)
remove_quiet :: proc(sys: ^storage.System, path: string, a: mem.Allocator) {
	err := storage.remove_file(sys, path, a)
	fault.destroy(&err)
}

// Uses the directory phase shared with storage.commit_file.
@(private)
sync_directory :: proc(sys: ^storage.System, dir: string, a: mem.Allocator) -> fault.Error {
	when ODIN_OS != .Windows {
		op := storage.Replace_Op{dir = dir, allocator = a, phase = .Open_Dir, outcome = .Replaced_Unsynced}
		for op.phase == .Open_Dir || op.phase == .Sync_Dir do storage.replace_step(sys, &op)
		err := op.err
		op.err = {}
		storage.abandon_replace(&op)
		return err
	} else {
		return {}
	}
}

@(private)
sync_parent_quiet :: proc(sys: ^storage.System, path: string, a: mem.Allocator) {
	dir, ae := gostd.dir_path(path, a)
	if ae != nil do return
	defer delete(dir, a)
	err := sync_directory(sys, dir, a)
	fault.destroy(&err)
}
