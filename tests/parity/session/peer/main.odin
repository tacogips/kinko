package main

import "core:fmt"
import "core:os"

import "../../../../src/fault"
import "../../../../src/session"
import "../../../../src/storage"
import "../../../../src/vault"
import "../../../fixture/stores"

main :: proc() {
	code := run()
	if code != 0 do os.exit(code)
}

run :: proc() -> int {
	if len(os.args) != 7 || os.args[1] != "--kinko-dir" || os.args[3] != "--config" || os.args[5] != "--keychain-preflight=off" {
		return 2
	}
	dir := os.args[2]
	sys := storage.system()
	fake: stores.Fake_Store
	defer stores.destroy(&fake)
	env := session.Env{stores.fake_store(&fake), &sys}
	meta, err := vault.load_meta(&sys, dir, context.allocator)
	defer fault.destroy(&err)
	if err.kind != .None {
		fmt.eprintln(err.text)
		return 1
	}
	defer vault.destroy_meta(&meta)
	switch os.args[6] {
	case "doctor":
		warning := session.diagnose(&env, dir, &meta)
		if warning != "" {
			fmt.println(warning)
		} else {
			fmt.println("OK session-key-source: vault metadata uses random session key material.")
			fmt.println("OK session-token: no corrupt active session diagnostics.")
		}
	case "unlock":
		account, ae := session.wrap_key_account(dir, &meta)
		defer fault.destroy(&ae)
		if ae.kind != .None do return 1
		defer delete(account, context.allocator)
		wrap := "fn5+fn5+fn5+fn5+fn5+fn5+fn5+fn5+fn5+fn5+fn4="
		set := env.store.set(env.store.ctx, session.WRAP_SERVICE, account, transmute([]byte)wrap)
		defer fault.destroy(&set)
		if set.kind != .None do return 1
		unlock := session.unlock(&env, dir, 0, true, "session-vector-password")
		defer fault.destroy(&unlock)
		if unlock.kind != .None {
			fmt.eprintln(unlock.text)
			return 1
		}
	case: return 2
	}
	return 0
}
