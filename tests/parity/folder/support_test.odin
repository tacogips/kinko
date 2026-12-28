#+test
package parity_folder

import "core:crypto"
import "core:log"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"

import "../../../src/fault"
import "../../../src/folder"
import "../../../src/session"
import "../../../src/storage"
import "../../../src/vault"
import "../../fixture/folders"

A :: proc() -> mem.Allocator { return context.allocator }
bytes :: proc(s: string) -> []byte { return transmute([]byte)s }
NAME :: folders.NAME

ok :: proc(t: ^testing.T, e: fault.Error) -> bool {
	err := e
	defer fault.destroy(&err)
	return testing.expectf(t, err.kind == .None, "%s", err.text)
}

expect_error :: proc(t: ^testing.T, e: fault.Error, contains: string, code := 0) {
	err := e
	defer fault.destroy(&err)
	testing.expectf(t, err.kind != .None && strings.contains(err.text, contains),
		"expected %q, got %q", contains, err.text)
	if code != 0 do testing.expect_value(t, fault.exit_status(err), code)
}

setup :: proc(t: ^testing.T, w: ^folders.Workspace) -> bool {
	return ok(t, folders.setup(w, A()))
}

add :: proc(t: ^testing.T, w: ^folders.Workspace) -> bool {
	return setup(t, w) && ok(t, folder.add(&w.host, NAME))
}

read :: proc(t: ^testing.T, path: string, want: string) {
	data, err := storage.read_file(nil, path, A())
	defer delete(data, A())
	if ok(t, err) do testing.expect_value(t, string(data), want)
}

exists :: proc(t: ^testing.T, path: string, want: bool) {
	_, err := storage.lstat(nil, path, A())
	defer fault.destroy(&err)
	testing.expect_value(t, err.kind, .None if want else fault.Kind.Not_Exist)
}

check_records :: proc(t: ^testing.T, w: ^folders.Workspace, want: int) {
	records, err := folders.read_records(w, A())
	defer folder.destroy_records(&records)
	if ok(t, err) do testing.expect_value(t, len(records.items), want)
}

save_hook :: proc(_: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
	if step == .Rename && strings.has_suffix(path, storage.CONFIG_FILE) do return 28
	return 0
}

set_config :: proc(t: ^testing.T, w: ^folders.Workspace, raw: string) {
	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	_, err := session.load_dek(&w.env, w.rt.opts.data_dir, &dek)
	if !ok(t, err) do return
	cfg, e := vault.load_config(&w.sys, w.rt.opts.data_dir, &dek, A())
	defer vault.destroy_config(&cfg)
	if !ok(t, e) || !testing.expect(t, vault.put_config(&cfg, folder.CONFIG_KEY, raw) == nil) do return
	_, save_err := vault.save_config(&w.sys, w.rt.opts.data_dir, &dek, &cfg, A())
	ok(t, save_err)
}

mode :: proc(t: ^testing.T, path: string, want: os.Permissions) {
	when ODIN_OS != .Windows {
		info, err := os.stat(path, A())
		if testing.expect(t, err == nil) {
			defer os.file_info_delete(info, A())
			testing.expect_value(t, info.mode, want)
		}
	}
}

symlink :: proc(t: ^testing.T, target, link: string) -> bool {
	e := os.symlink(target, link)
	when ODIN_OS == .Windows {
		if e != nil {
			skip_case("creating Windows symlinks requires Developer Mode or the appropriate privilege")
			return false
		}
	}
	return testing.expectf(t, e == nil, "%v", e)
}

skip_case :: proc(reason: string) { log.info("Skipped folder test", reason) }

make_read_only :: proc(t: ^testing.T, path: string) {
	when ODIN_OS != .Windows do testing.expect(t, os.chmod(path, {.Read_User}) == nil)
}

expect_exact_error :: proc(t: ^testing.T, e: fault.Error, text: string) {
	err := e
	defer fault.destroy(&err)
	testing.expect_value(t, err.text, text)
}
