#+vet explicit-allocators
package secrets

import "core:strings"

import "../app"
import "../fault"

profile_list :: proc(h: ^Host) -> fault.Error {
	opened: Opened_Vault
	defer close_vault(&opened)
	if err := open_vault(h, &opened); err.kind != .None do return err
	a := context.allocator
	profiles, ae := stored_profiles(&opened.data, a)
	if ae != nil do return fault.out_of_memory()
	defer delete(profiles, a)
	if len(profiles) == 0 do return {}
	out, build_err := strings.builder_make(a)
	if build_err != nil do return fault.out_of_memory()
	defer strings.builder_destroy(&out)
	for profile in profiles {
		if append_text(&out, profile, "\n") != nil do return fault.out_of_memory()
	}
	app.write_quiet(&h.rt.stdout, out.buf[:])
	return {}
}
