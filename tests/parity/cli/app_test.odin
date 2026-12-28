package parity_cli

import "core:fmt"
import "core:testing"

import "../../../src/fault"
import sync_run "../../../src/sync/run"

@(test)
finalized_options_reach_handlers :: proc(t: ^testing.T) {
	// T02:22, :40, :58, :76, :94. CWD is the injected directory, which
	// differs from the process directory. None of the target paths exist.
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) do return
	f.services.sync_direction = proc(h: ^sync_run.Host, _: sync_run.Direction_Options) -> fault.Error {
		rt := h.rt
		expected_path := subpath(rt.env.cwd, "target", context.allocator)
		expected_data := subpath(rt.env.cwd, "new-vault", context.allocator)
		expected_config := subpath(rt.env.cwd, "config.toml", context.allocator)
		if rt.opts.path != expected_path || rt.opts.data_dir != expected_data || rt.opts.config_path != expected_config ||
			!rt.opts.data_dir_explicit || rt.opts.profile != "custom" || rt.opts.confirm ||
			rt.opts.keychain_preflight != "best-effort" {
			return fault.fixed(1, "global options did not reach handler")
		}
		return {}
	}
	expect(t, invoke(&f, "", "--profile=custom", "--kinko-dir", "./new-vault", "sync", "push", "--path", " ./tmp/../target//\u2003",
		"--config", "./unused/../config.toml", "--confirm=false", "--keychain-preflight=best-effort"), 0)
	rooted := subpath(f.bench.rt.env.cwd, "target")
	prefixed := fmt.tprintf(" -%s/ ", rooted)
	expect(t, invoke(&f, "", "--profile=custom", "sync", "pull", "--path", prefixed, "--kinko-dir", "new-vault",
		"--config", "config.toml", "--confirm=false", "--keychain-preflight=best-effort"), 0)
}
