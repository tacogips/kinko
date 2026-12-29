package main

import "core:fmt"
import "core:os"
import "core:strings"

import "../../../src/fault"
import "../../../src/storage"
import "../../../src/vault"

main :: proc() {
	code := seed_race_vault()
	if code != 0 do os.exit(code)
}

seed_race_vault :: proc() -> int {
	a := context.temp_allocator
	if len(os.args) != 6 || os.args[1] != "--kinko-dir" || os.args[3] != "--config" || os.args[5] != "seed" {
		fmt.eprintln("Expected a peer CLI race fixture invocation.")
		return 1
	}
	data, config := os.args[2], os.args[4]
	tmp := os.get_env("TMPDIR", a)
	if !strings.has_suffix(tmp, "/tmp") do return 1
	root := tmp[:len(tmp) - len("/tmp")]
	if !strings.contains(root, "/kinko-oracle-") ||
	   data != fmt.tprintf("%s/data", root) || config != fmt.tprintf("%s/bootstrap.toml", root) ||
	   data != os.get_env("KINKO_DATA_DIR", a) || config != os.get_env("KINKO_CONFIG", a) ||
	   !storage.file_exists(fmt.tprintf("%s/accounts.txt", root)) || storage.any_artifact(data) {
		fmt.eprintln("Expected a fresh oracle root for the peer CLI race fixture.")
		return 1
	}
	sys := storage.system()
	layout := storage.ensure_layout(&sys, data, a)
	defer fault.destroy(&layout)
	if layout.kind != .None {
		fmt.eprintln(layout.text)
		return fault.exit_status(layout)
	}
	// Only temporary CLI test fixtures use the cheap KDF.
	err := vault.init_vault(&sys, data, "peer-loopback-fixture-password", a, vault.CHEAP_KDF)
	defer fault.destroy(&err)
	if err.kind != .None do fmt.eprintln(err.text)
	return fault.exit_status(err)
}
