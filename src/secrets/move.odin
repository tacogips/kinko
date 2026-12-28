#+vet explicit-allocators
package secrets

import "core:strings"

import "../app"
import "../fault"
import "../gostd"
import "../input"
import "../storage"
import "../vault"

Move_Options :: struct { direction: Direction, key: string, overwrite, yes: bool }

move :: proc(h: ^Host, o: Move_Options) -> fault.Error {
	if o.direction != .Local_To_Shared && o.direction != .Shared_To_Local {
		return fault.fixed(1, "move requires a direction", .Invalid)
	}
	if o.key == "" do return fault.fixed(1, "move requires a key", .Invalid)
	a := context.allocator
	if err := validate_env_key(o.key, a); err.kind != .None do return err
	source, target := transfer_scopes(h, o.direction)
	{
		preview: Opened_Vault
		defer close_vault(&preview)
		if err := open_vault(h, &preview); err.kind != .None do return err
		if _, err := prepare_move(&preview.data, source, target, o); err.kind != .None do return err
	}
	from, from_err := scope_title(source, a)
	if from_err != nil do return fault.out_of_memory()
	defer delete(from, a)
	to, to_err := scope_title(target, a)
	if to_err != nil do return fault.out_of_memory()
	defer delete(to, a)
	if !o.yes {
		quoted, quote_err := gostd.quote(o.key, a)
		if quote_err != nil do return fault.out_of_memory()
		defer delete(quoted, a)
		prompt, alloc_err := strings.concatenate({"Move key ", quoted, " from ", from, " to ", to, "? [y/N]: "}, a)
		if alloc_err != nil do return fault.out_of_memory()
		defer delete(prompt, a)
		reader: input.Line_Reader
		defer input.line_reader_destroy(&reader)
		answers := input.answers(&h.rt.stdin, &reader)
		yes, err := input.confirm_answer(&answers, &h.rt.stderr, prompt)
		if err.kind != .None do return err
		if !yes {
			app.write_quiet(&h.rt.stdout, transmute([]byte)string("aborted\n"))
			return {}
		}
	}
	success, alloc_err := strings.concatenate({o.key, " moved from ", from, " to ", to, "\n"}, a)
	if alloc_err != nil do return fault.out_of_memory()
	defer delete(success, a)

	lock: storage.Lock
	if err := mutation_lock(h, &lock); err.kind != .None do return err
	defer storage.release_lock(&lock)
	opened: Opened_Vault
	defer close_vault(&opened)
	if err := open_vault(h, &opened); err.kind != .None do return err
	value, err := prepare_move(&opened.data, source, target, o)
	if err.kind != .None {
		return fault.wrap(err, "move aborted: source/destination state changed since confirmation, please retry", a)
	}
	if vault.put_secret(&opened.data, target, o.key, value) != nil do return fault.out_of_memory()
	vault.remove_secret(&opened.data, source, o.key)
	if save_err := save_vault(h, &opened); save_err.kind != .None do return save_err
	return app.write(&h.rt.stdout, transmute([]byte)success)
}

@(private)
prepare_move :: proc(data: ^vault.Vault_Data, source, target: vault.Scope_Ref, o: Move_Options) -> (string, fault.Error) {
	value, exists := scope_value(data, source, o.key)
	if !exists do return "", transfer_missing()
	if _, occupied := scope_value(data, target, o.key); occupied && !o.overwrite do return "", transfer_conflict()
	return value, {}
}
