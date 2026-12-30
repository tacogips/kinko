package main

import "core:crypto"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:slice"
import "core:time"

import app "../../../src/app"
import archive "../../../src/archive"
import fault "../../../src/fault"
import input "../../../src/input"
import secret "../../../src/secret"
import storage "../../../src/storage"
import vault "../../../src/vault"

MIB :: 1024 * 1024
SIZE :: 64 * MIB

main :: proc() {
	args := os.args
	if len(args) < 5 || args[1] != "--kinko-dir" || args[2] == "" ||
	   args[3] != "--config" || args[4] == "" {
		os.exit(2)
	}
	if len(args) == 5 {
		zipcrypto()
		return
	}
	if len(args) != 10 || args[5] != "fixture" do os.exit(2)
	os.exit(make_fixture(args[2], args[6:]))
}

decimal :: proc(text: string, maximum: u64) -> (u64, bool) {
	end: int
	n, ok := strconv.parse_u64_of_base(text, 10, &end)
	return n, ok && len(text) > 0 && end == len(text) && n <= maximum
}

fixture_ok :: proc(err: fault.Error) -> bool {
	owned := err
	defer fault.destroy(&owned)
	if owned.kind == .None do return true
	fmt.eprintln(owned.text)
	return false
}

make_fixture :: proc(dir: string, args: []string) -> int {
	count, count_ok := decimal(args[0], u64(max(int)))
	size, size_ok := decimal(args[1], u64(max(int)))
	passes, passes_ok := decimal(args[2], u64(max(u32)))
	memory, memory_ok := decimal(args[3], u64(max(u32)))
	if !count_ok || !size_ok || !passes_ok || !memory_ok || size % 16 != 0 do return 2

	a := context.allocator
	params := vault.Kdf_Params{"argon2id", u32(passes), u32(memory), 1, 32}
	if _, err := vault.validate_kdf(params, a); !fixture_ok(err) do return 2

	sys := storage.system()
	meta_path, path_err := storage.vault_path(dir, storage.META_FILE, a)
	if path_err != nil do return 1
	defer delete(meta_path, a)
	_, stat_err := storage.lstat(&sys, meta_path, a)
	kind := stat_err.kind
	fault.destroy(&stat_err)
	if kind == .None do return 2
	if kind != .Not_Exist do return 1

	password: secret.Secret
	secret.init(&password, a)
	defer secret.destroy(&password)
	stdin := app.Input{file = os.stdin}
	reader := input.Line_Reader{input = &stdin}
	defer input.line_reader_destroy(&reader)
	if !fixture_ok(input.read_password_line(&reader, &password)) do return 1
	if !fixture_ok(secret.sanitize_password(secret.view(&password), &password)) do return 1
	if !fixture_ok(storage.ensure_layout(&sys, dir, a)) do return 1
	if !fixture_ok(vault.init_vault(&sys, dir, secret.view(&password), a, params)) do return 1
	meta, meta_err := vault.load_meta(&sys, dir, a)
	if !fixture_ok(meta_err) do return 1
	defer vault.destroy_meta(&meta)
	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	if !fixture_ok(vault.unwrap_dek(&meta, secret.view(&password), &dek, a)) do return 1

	value, value_err := make([]byte, int(size), a)
	if value_err != nil do return 1
	defer delete(value, a)
	pattern :: "0123456789abcdef"
	for offset := 0; offset < len(value); offset += len(pattern) {
		copy(value[offset:offset + len(pattern)], pattern)
	}
	data := vault.Vault_Data{allocator = a}
	defer vault.destroy_vault(&data)
	for i in 0..<int(count) {
		buf: [48]byte
		key := fmt.bprintf(buf[:], "ARCHIVE_KEY_%d", i)
		ref := vault.Scope_Ref{profile = "default", path = "/fixture"}
		if vault.put_secret(&data, ref, key, string(value)) != nil do return 1
	}
	_, err := vault.save_vault(&sys, dir, &dek, &data, a)
	return 0 if fixture_ok(err) else 1
}

zipcrypto :: proc() {
	a := context.allocator
	data, d_err := make([]byte, SIZE, a)
	if d_err != nil do os.exit(1)
	defer delete(data, a)
	buffer, b_err := make([]byte, SIZE, a)
	if b_err != nil do os.exit(1)
	defer {
		crypto.zero_explicit(raw_data(buffer), len(buffer))
		delete(buffer, a)
	}
	for &value, i in data do value = byte(i)
	password := "archive-benchmark-fixture"
	start := time.tick_now()
	archive.encrypt(password, data, buffer)
	encrypt_ns := time.tick_since(start)
	start = time.tick_now()
	archive.decrypt(password, buffer, buffer)
	decrypt_ns := time.tick_since(start)
	if !slice.equal(buffer, data) do os.exit(1)
	fmt.printf("zipcrypto-encrypt-mib\t%d\nzipcrypto-decrypt-mib\t%d\n", i64(encrypt_ns) / 64, i64(decrypt_ns) / 64)
}
