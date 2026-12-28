package cli

import "core:mem"

import "../app"
import "../fault"
import "../gostd"
import "../storage"

@(private)
finalize :: proc(rt: ^app.Runtime, p: ^Parsed, explicit_dir: bool, sys: ^storage.System) -> fault.Error {
	g := p.globals
	opts := app.Global_Options{
		profile = g.profile, path = g.path, data_dir = g.kinko_dir, config_path = g.config,
		keychain_preflight = g.keychain_preflight, force = g.force, confirm = g.confirm,
		data_dir_explicit = explicit_dir || flag_changed(p, "kinko-dir"),
	}
	a := context.allocator
	if !opts.data_dir_explicit {
		dir, found, err := storage.load_bootstrap_data_dir(sys, opts.config_path, a)
		if err.kind != .None do return err
		if found do opts.data_dir = dir
	}
	if gostd.trim_space(opts.profile) == "" do return fault.fixed(1, "--profile must not be empty")
	opts.path = app.normalize_path_input(opts.path)
	paths := [?]struct { value: ^string, label: string }{
		{&opts.path, "resolve --path"},
		{&opts.data_dir, "resolve --kinko-dir"},
		{&opts.config_path, "resolve --config"},
	}
	for path in paths {
		absolute, err := absolute_option(rt.env.cwd, path.value^, path.label, a)
		if err.kind != .None do return err
		path.value^ = absolute
	}
	switch opts.keychain_preflight {
	case "required", "best-effort", "off":
	case: return fault.fixed(1, "--keychain-preflight must be one of: required, best-effort, off")
	}
	rt.opts = opts
	return {}
}

@(private)
absolute_option :: proc(cwd, raw, label: string, a: mem.Allocator) -> (string, fault.Error) {
	path, err := gostd.abs_path(cwd, raw, a)
	switch err {
	case .None: return path, {}
	case .Out_Of_Memory: return "", fault.out_of_memory()
	case .Invalid: return "", fault.wrap(fault.fixed(1, "invalid argument", .Invalid), label, a)
	}
	unreachable()
}
