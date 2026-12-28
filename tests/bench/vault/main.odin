package main

import "core:crypto"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:time"
import "../../../src/fault"
import "../../../src/storage"
import "../../../src/vault"

main :: proc() {
	if !run() do os.exit(1)
}

check :: proc(err: fault.Error) -> bool {
	e := err
	defer fault.destroy(&e)
	if e.kind == .None do return true
	fmt.eprintln(e.text)
	return false
}

run :: proc() -> bool {
	a := context.allocator
	root, err := os.make_directory_temp("", "kinko-bench-vault-*", a)
	if err != nil do return false
	defer {
		remove_err := storage.remove_tree(nil, root, a)
		fault.destroy(&remove_err)
		delete(root, a)
	}
	sys := storage.system()
	if !check(storage.ensure_layout(&sys, root, a)) do return false
	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	if !sys.random(sys.data, dek[:]) do return false
	for count in ([3]int{10, 1000, 100000}) {
		if !bench_codec(&sys, root, &dek, count, a) do return false
	}
	target, ae := storage.join_path(root, "replace", a)
	if ae != nil do return false
	defer delete(target, a)
	for n in ([2]int{1024, 10*1024*1024}) {
		data, me := make([]byte, n, a)
		if me != nil do return false
		defer delete(data, a)
		mem.set(raw_data(data), 'x', n)
		start := time.tick_now()
		_, replace_err := storage.replace_file(&sys, target, data, a)
		elapsed := time.tick_since(start)
		if !check(replace_err) do return false
		fmt.printf("replace-%d\t%d\n", n, i64(elapsed))
	}
	return true
}

bench_codec :: proc(sys: ^storage.System, dir: string, dek: ^vault.Dek, count: int, a: mem.Allocator) -> bool {
	data := vault.Vault_Data{allocator = a}
	defer vault.destroy_vault(&data)
	ref := vault.Scope_Ref{profile = "default", path = "/fixture"}
	for i in 0..<count {
		buf: [20]byte
		key, _ := strconv.write_uint(buf[:], u64(i), 10)
		if vault.put_secret(&data, ref, key, "benchmark-value") != nil do return false
	}
	start := time.tick_now()
	_, save_err := vault.save_vault(sys, dir, dek, &data, a)
	save_elapsed := time.tick_since(start)
	if !check(save_err) do return false
	vault.destroy_vault(&data)
	start = time.tick_now()
	loaded, load_err := vault.load_vault(sys, dir, dek, a)
	load_elapsed := time.tick_since(start)
	if !check(load_err) do return false
	defer vault.destroy_vault(&loaded)
	scope := vault.find_scope(&loaded, ref)
	if scope == nil || len(scope^) != count do return false
	fmt.printf("save-%d\t%d\nload-%d\t%d\n", count, i64(save_elapsed), count, i64(load_elapsed))
	vault.destroy_vault(&loaded)
	if count == 100000 do return bench_plaintext(sys, dir, dek, ref, count, a)
	return true
}

bench_plaintext :: proc(sys: ^storage.System, dir: string, dek: ^vault.Dek, ref: vault.Scope_Ref, count: int, a: mem.Allocator) -> bool {
	path, ae := storage.vault_path(dir, storage.VAULT_FILE, a)
	if ae != nil do return false
	defer delete(path, a)
	blob, read_err := storage.read_file(sys, path, a)
	if !check(read_err) do return false
	plain, decrypt_err := vault.open_blob(dek[:], string(blob), vault.AAD_VAULT_DATA, a)
	delete(blob, a)
	if !check(decrypt_err) do return false
	defer { crypto.zero_explicit(raw_data(plain), len(plain)); delete(plain, a) }
	start := time.tick_now()
	loaded, load_err := vault.decode_vault(plain, a)
	elapsed := time.tick_since(start)
	if !check(load_err) do return false
	defer vault.destroy_vault(&loaded)
	scope := vault.find_scope(&loaded, ref)
	if scope == nil || len(scope^) != count do return false
	fmt.printf("decode-%d\t%d\n", count, i64(elapsed))
	return true
}
