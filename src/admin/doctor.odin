package admin

import "../fault"
import "../session"
import "../vault"

doctor :: proc(h: ^Host) -> fault.Error {
	meta, err := vault.load_meta(h.env.sys, h.rt.opts.data_dir, context.allocator)
	if err.kind != .None {
		message := "Vault metadata is missing." if err.kind == .Not_Exist else "Failed to load vault metadata."
		return diagnostic(13, message, err)
	}
	defer vault.destroy_meta(&meta)
	out := &h.rt.stdout
	warned := false
	if meta.machine_id == "" {
		quiet(out, "WARNING machine-id: machine_id is missing; run 'kinko migration' to assign it.\n")
		warned = true
	} else if !vault.is_valid_machine_id(meta.machine_id) {
		quiet(out, "WARNING machine-id: machine_id is invalid; restore valid metadata before using sync.\n")
		warned = true
	}
	if vault.uses_legacy_session_key(&meta) {
		quiet(out, "WARNING legacy-session-key: session_key_source is missing; unlock once with this release, rotate the vault password, and treat old meta.v1.json backups as sensitive.\n")
		warned = true
	}
	if warning := session.diagnose(h.env, h.rt.opts.data_dir, &meta); warning != "" {
		quiet(out, warning)
		quiet(out, "\n")
		warned = true
	}
	if !warned {
		quiet(out, "OK session-key-source: vault metadata uses random session key material.\nOK session-token: no corrupt active session diagnostics.\n")
	}
	return {}
}
