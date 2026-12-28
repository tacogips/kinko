#+test
package parity_archive

import "core:bytes"
import "core:crypto"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"

import archive "../../../src/archive"
import "../../../src/app"
import "../../../src/fault"
import "../../../src/storage"
import "../../../src/vault"
import "../../fixture/vaults"

A :: proc() -> mem.Allocator { return context.allocator }
b :: proc(s: string) -> []byte { return transmute([]byte)s }
PASSWORD :: "archive-fixture-pw"
STDIN_PASSWORD :: archive.Password_Options{stdin = true, fd = -1}
FILES :: [4]string{storage.META_FILE, storage.VAULT_FILE, storage.CONFIG_FILE, storage.VAULT_MARKER}
NAMES :: [5]string{
	"kinko-backup/manifest.json",
	"kinko-backup/vault/meta.v1.json",
	"kinko-backup/vault/vault.v1.bin",
	"kinko-backup/vault/config.v1.bin",
	"kinko-backup/vault/.kinko-vault-marker",
}
BOOTSTRAP :: "kinko-backup/config/bootstrap.toml"

expect_code :: proc(t: ^testing.T, received: fault.Error, expected: int, text := "") -> bool {
	err := received
	defer fault.destroy(&err)
	code := fault.exit_status(err)
	testing.expectf(t, code == expected, "expected %d, got %d: %s", expected, code, err.text)
	if text != "" do testing.expect_value(t, err.text, text)
	return code == expected
}

temp :: proc(t: ^testing.T) -> string {
	path, err := os.make_directory_temp("", "kinko-archive-test-*", A())
	testing.expect(t, err == nil)
	return path
}

drop :: proc(path: string) {
	if path == "" do return
	err := storage.remove_tree(nil, path, A())
	fault.destroy(&err)
	delete(path, A())
}

join :: proc(t: ^testing.T, root, name: string) -> string {
	path, err := storage.join_path(root, name, A())
	testing.expect(t, err == nil)
	return path
}

vpath :: proc(t: ^testing.T, data, name: string) -> string {
	path, err := storage.vault_path(data, name, A())
	testing.expect(t, err == nil)
	return path
}

write :: proc(t: ^testing.T, path, value: string) {
	_ = expect_code(t, storage.write_private(nil, path, b(value), A()), 0)
}

read :: proc(t: ^testing.T, path: string) -> []byte {
	raw, err := storage.read_file(nil, path, A())
	_ = expect_code(t, err, 0)
	return raw
}

absent :: proc(t: ^testing.T, path: string) {
	_, err := storage.lstat(nil, path, A())
	defer fault.destroy(&err)
	testing.expect_value(t, err.kind, fault.Kind.Not_Exist)
}

no_vault :: proc(t: ^testing.T, data: string) {
	for name in FILES {
		path := vpath(t, data, name)
		absent(t, path)
		delete(path, A())
	}
}

Fixture :: struct {
	root, data, config, out: string,
	sys: storage.System,
	fake: vaults.Fake_System,
}

prepare :: proc(t: ^testing.T, f: ^Fixture, create := true, password := PASSWORD) {
	f.root = temp(t)
	f.data = join(t, f.root, "data")
	f.config = join(t, f.root, "bootstrap.toml")
	f.out = join(t, f.root, "out")
	f.fake = {now = 1798352047000000000}
	f.sys = vaults.fake_system(&f.fake)
	if !create do return
	vaults.make_vault(t, &f.sys, f.data, password)
	_ = expect_code(t, storage.write_bootstrap(&f.sys, f.config, f.data, A()), 0)
}

finish :: proc(f: ^Fixture) {
	delete(f.data, A())
	delete(f.config, A())
	delete(f.out, A())
	drop(f.root)
}

invoke :: proc(
	f: ^Fixture, password_line: string, stdout, stderr: ^bytes.Buffer,
	operation: union{archive.Backup_Options, archive.Restore_Options},
	backing := context.allocator,
) -> fault.Error {
	reader: bytes.Reader
	rt := app.Runtime{
		stdin = {stream = bytes.reader_init(&reader, b(password_line))},
		stdout = {stream = bytes.buffer_to_stream(stdout)},
		stderr = {stream = bytes.buffer_to_stream(stderr)},
		env = {cwd = f.root},
		opts = {data_dir = f.data, config_path = f.config},
	}
	host := archive.Host{rt = &rt, sys = &f.sys, backing = backing}
	switch opts in operation {
	case archive.Backup_Options: return archive.backup(&host, opts)
	case archive.Restore_Options: return archive.restore(&host, opts)
	}
	return fault.fixed(1, "unknown archive test operation")
}

backup_to :: proc(t: ^testing.T, f: ^Fixture, destination: string, password := PASSWORD + "\n", code := 0) -> string {
	stdout, stderr: bytes.Buffer
	bytes.buffer_init_allocator(&stdout, 0, 0, A())
	defer bytes.buffer_destroy(&stdout)
	bytes.buffer_init_allocator(&stderr, 0, 0, A())
	defer bytes.buffer_destroy(&stderr)
	err := invoke(f, password, &stdout, &stderr, archive.Backup_Options{destination, STDIN_PASSWORD})
	if !expect_code(t, err, code) || code != 0 do return ""
	text := bytes.buffer_to_string(&stdout)
	testing.expect(t, strings.has_prefix(text, "backup written: "))
	path, ae := strings.clone(strings.trim_space(strings.trim_prefix(text, "backup written: ")), A())
	testing.expect(t, ae == nil)
	return path
}

restore_from :: proc(t: ^testing.T, f: ^Fixture, path: string, include := false, password := PASSWORD + "\n", code := 0) -> bool {
	stdout, stderr: bytes.Buffer
	bytes.buffer_init_allocator(&stdout, 0, 0, A())
	defer bytes.buffer_destroy(&stdout)
	bytes.buffer_init_allocator(&stderr, 0, 0, A())
	defer bytes.buffer_destroy(&stderr)
	err := invoke(f, password, &stdout, &stderr, archive.Restore_Options{path, include, STDIN_PASSWORD})
	if code == 0 && err.kind == .None {
		out := bytes.buffer_to_string(&stdout)
		testing.expect(t, strings.contains(out, "restore complete; restored files:"))
		testing.expect(t, strings.contains(out, "vault is restored in LOCKED state"))
	}
	return expect_code(t, err, code)
}

open_zip :: proc(t: ^testing.T, path: string) -> archive.Zip {
	raw := read(t, path)
	defer delete(raw, A())
	z, err := archive.read_zip(raw, PASSWORD, A())
	_ = expect_code(t, err, 0)
	return z
}

expect_entry :: proc(t: ^testing.T, z: ^archive.Zip, name, value: string) {
	entry, err := archive.zip_entry(z, name)
	if expect_code(t, err, 0) do testing.expect_value(t, string(entry), value)
}

unwrap :: proc(t: ^testing.T, f: ^Fixture, password: string, dek: ^vault.Dek) -> bool {
	meta, err := vault.load_meta(&f.sys, f.data, A())
	if !expect_code(t, err, 0) do return false
	defer vault.destroy_meta(&meta)
	return expect_code(t, vault.unwrap_dek(&meta, password, dek, A()), 0)
}

fixture_values :: proc(t: ^testing.T, f: ^Fixture, save: bool, password := PASSWORD, value := "one") {
	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	if !unwrap(t, f, password, &dek) do return
	data, err := vault.load_vault(&f.sys, f.data, &dek, A())
	if !expect_code(t, err, 0) do return
	defer vault.destroy_vault(&data)
	ref := vault.Scope_Ref{profile = "default", path = "/project"}
	if save {
		testing.expect(t, vault.put_secret(&data, ref, "A", value) == nil)
		testing.expect(t, vault.put_secret(&data, ref, "B", "two") == nil)
		testing.expect(t, vault.put_secret(&data, {shared = true}, "SHARED", "shared") == nil)
		_, se := vault.save_vault(&f.sys, f.data, &dek, &data, A())
		_ = expect_code(t, se, 0)
		return
	}
	scope := vault.find_scope(&data, ref)
	if testing.expect(t, scope != nil) {
		testing.expect_value(t, scope^["A"], value)
		testing.expect_value(t, scope^["B"], "two")
	}
	testing.expect_value(t, data.shared["SHARED"], "shared")
}

fake_restored :: proc() -> archive.Restored {
	return {meta = b("meta\n"), vault = b("vault\n"), config = b("config\n"), marker = b("marker\n")}
}

expect_private :: proc(t: ^testing.T, path: string, mode := os.Permissions{.Read_User, .Write_User}) {
	when ODIN_OS != .Windows {
		info, err := os.lstat(path, A())
		if testing.expect(t, err == nil) {
			defer os.file_info_delete(info, A())
			testing.expect_value(t, info.mode & os.Permissions_All, mode)
		}
	}
}
