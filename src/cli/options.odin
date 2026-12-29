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
	paths := [?]^string{&opts.path, &opts.data_dir, &opts.config_path}
	for path in paths {
		absolute, err := absolute_option(rt.env.cwd, path^, a)
		if err.kind != .None do return err
		path^ = absolute
	}
	switch opts.keychain_preflight {
	case "required", "best-effort", "off":
	case: return fault.fixed(1, "--keychain-preflight must be one of: required, best-effort, off")
	}
	rt.opts = opts
	return {}
}

@(private)
absolute_option :: proc(cwd, raw: string, a: mem.Allocator) -> (string, fault.Error) {
	path, err := gostd.abs_path(cwd, raw, a)
	if err != nil do return "", fault.out_of_memory()
	return path, {}
}
