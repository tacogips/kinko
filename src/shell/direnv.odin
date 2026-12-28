#+vet explicit-allocators
package shell

import "core:mem"
import "core:strings"

import "../app"
import "../fault"
import "../gostd"
import "../secrets"
import "../storage"

direnv_export :: proc(h: ^secrets.Host, o: Export_Options) -> fault.Error {
	if gostd.trim_space(o.shell) == "" do return fault.fixed(1, "shell name must not be empty", .Invalid)
	a := context.allocator
	dir, _ := app.env_lookup(&h.rt.env, "DIRENV_DIR")
	path, err := resolve_direnv_scope(h.env.sys, h.rt.env.cwd, h.rt.opts.path, dir, h.path_explicit, a)
	if err != nil do return fault.out_of_memory()
	defer delete(path, a)
	// Direnv authorizes redirected output and skips confirmation.
	ref := secrets.current_scope(h)
	ref.path = path
	return export_at(h, o, ref)
}

// The result is owned by the caller, including when the fallback is used.
resolve_direnv_scope :: proc(sys: ^storage.System, cwd, fallback, dir: string, explicit: bool, a: mem.Allocator) -> (result: string, err: mem.Allocator_Error) {
	raw := gostd.trim_space(dir)
	if !explicit && raw != "" {
		if raw[0] == '-' do raw = gostd.trim_space(raw[1:])
		if raw != "" {
			target := app.normalize_path_input(raw)
			info, stat_err := storage.stat(sys, target, a)
			defer fault.destroy(&stat_err)
			if stat_err.kind == .Out_Of_Memory do return "", .Out_Of_Memory
			if stat_err.kind == .None {
				scope := target
				if info.kind != .Directory do scope = gostd.dir_path(target, a) or_return
				defer if info.kind != .Directory do delete(scope, a)
				absolute, ae := gostd.abs_path(cwd, scope, a)
				switch ae {
				case .None: return absolute, nil
				case .Out_Of_Memory: return "", .Out_Of_Memory
				case .Invalid: return gostd.clean_path(scope, a)
				}
			}
		}
	}
	return strings.clone(fallback, a)
}
