package main

import "core:crypto"
import "core:fmt"
import "core:os"
import "core:time"

import "../../../src/fault"
import "../../../src/session"
import "../../../src/storage"
import "../../../src/vault"
import "../../fixture/stores"

main :: proc() {
	if !run() do os.exit(1)
}

ok :: proc(e: fault.Error) -> bool {
	err := e
	defer fault.destroy(&err)
	if err.kind == .None do return true
	fmt.eprintln(err.text)
	return false
}

run :: proc() -> bool {
	a := context.allocator
	dir, err := os.make_directory_temp("", "kinko-bench-session-*", a)
	if err != nil do return false
	defer {
		e := storage.remove_tree(nil, dir, a)
		fault.destroy(&e)
		delete(dir, a)
	}
	sys := storage.system()
	fake: stores.Fake_Store
	defer stores.destroy(&fake)
	env := session.Env{stores.fake_store(&fake), &sys}
	if !ok(storage.ensure_layout(&sys, dir, a)) ||
	   !ok(vault.init_vault(&sys, dir, "bench-password", a, vault.CHEAP_KDF)) ||
	   !ok(session.unlock(&env, dir, 0, true, "bench-password")) {
		return false
	}
	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	for _ in 0..<100 {
		_, err := session.load_dek(&env, dir, &dek)
		if !ok(err) do return false
	}
	start := time.tick_now()
	for _ in 0..<10000 {
		_, err := session.load_dek(&env, dir, &dek)
		if !ok(err) do return false
	}
	fmt.printf("load-dek-10000\t%d\n", i64(time.tick_since(start)))
	return true
}
