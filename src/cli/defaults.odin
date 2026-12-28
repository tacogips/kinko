package cli

import "core:mem"
import "core:os"
import "core:strings"

import "../app"
import "../fault"
import "../gostd"

// Snapshot storage uses the caller's allocator. The process environment is
// read just here, before option parsing starts.
capture_environment :: proc(allocator: mem.Allocator) -> (app.Environment, fault.Error) {
	vars, err := os.environ(allocator)
	if err != nil do return {}, fault.out_of_memory()
	env := app.Environment{vars = vars}
	cwd, cwd_err, failure := getwd(&env, allocator)
	if failure.kind != .None {
		for setting in vars do delete(setting, allocator)
		delete(vars, allocator)
		return {}, failure
	}
	env.cwd, env.cwd_err = cwd, cwd_err
	return env, {}
}

// Explicit values borrow the environment snapshot. Synthesized paths live
// in allocator. The snapshot and the synthesized paths outlive the options.
default_options :: proc(env: ^app.Environment, allocator: mem.Allocator) -> (app.Global_Options, fault.Error) {
	if env.cwd_err != "" {
		return {}, fault.wrap(fault.fail(1, env.cwd_err, allocator = allocator), "resolve cwd", allocator)
	}
	home, home_err := app.home_dir(env)
	if home_err.kind != .None do return {}, fault.wrap(home_err, "resolve home dir", allocator)

	env_or :: proc(env: ^app.Environment, name, fallback: string) -> string {
		value, _ := app.env_lookup(env, name)
		return fallback if value == "" else value
	}
	opts := app.Global_Options{
		profile = env_or(env, "KINKO_PROFILE", "default"),
		path = env_or(env, "KINKO_PATH", env.cwd),
		keychain_preflight = env_or(env, "KINKO_KEYCHAIN_PREFLIGHT", "required"),
		confirm = true,
	}
	data, _ := app.env_lookup(env, "KINKO_DATA_DIR")
	config, _ := app.env_lookup(env, "KINKO_CONFIG")
	opts.data_dir_explicit = data != ""
	if data == "" {
		path, err := home_path(home, "/.local/kinko", allocator)
		if err != nil do return {}, fault.out_of_memory()
		data = path
	}
	if config == "" {
		path, err := home_path(home, "/.config/kinko/bootstrap.toml", allocator)
		if err != nil {
			if !opts.data_dir_explicit do delete(data, allocator)
			return {}, fault.out_of_memory()
		}
		config = path
	}
	opts.data_dir, opts.config_path = data, config
	return opts, {}
}

@(private)
home_path :: proc(home, suffix: string, allocator: mem.Allocator) -> (path: string, err: mem.Allocator_Error) {
	raw := strings.concatenate({home, suffix}, allocator) or_return
	defer delete(raw, allocator)
	return gostd.clean_path(raw, allocator)
}
