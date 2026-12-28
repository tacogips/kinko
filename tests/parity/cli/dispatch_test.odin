package parity_cli

import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

import "../../../src/app"
import "../../../src/cli"
import "../../../src/fault"
import "../../../src/gostd"

@(test)
version_and_error_status :: proc(t: ^testing.T) {
	// T01:5, T10:10. Real child statuses are exercised below and in exec-child.
	testing.expect_value(t, cli.version(), gostd.trim_space(#load("../../../VERSION", string)))
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) do return
	if expect(t, invoke(&f, "", "version", "ignored", "--keychain-preflight=bad"), 0) {
		testing.expect_value(t, strings.trim_suffix(out(&f), "\n"), cli.version())
	}
	err := fault.wrap(fault.fixed(11, "policy"), "context")
	defer fault.destroy(&err)
	testing.expect_value(t, fault.exit_status(err), 11)
	testing.expect_value(t, err.text, "context: policy")
}

@(test)
session_lifecycle_and_refresh :: proc(t: ^testing.T) {
	// T11:82, :114, :522, :543 and T30:157.
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) do return
	data, cfg := f.bench.rt.opts.data_dir, f.bench.rt.opts.config_path
	if !expect(t, invoke(&f, PASSWORD_LINE + PASSWORD_LINE, "init", "--kinko-dir", data), 0) do return
	// Remove the data directory environment default so status must use bootstrap.
	vars := f.bench.rt.env.vars
	f.bench.rt.env.vars = vars[:2]
	if expect(t, invoke(&f, "", "--config", cfg, "status", "--keychain-preflight=off"), 0) {
		testing.expect(t, strings.contains(out(&f), "locked"))
	}
	f.bench.rt.env.vars = vars
	if !expect(t, invoke(&f, PASSWORD_LINE, "unlock", "--timeout", "5m"), 0) do return
	f.clock.now += i64(time.Minute)
	if !expect(t, invoke(&f, "", "unlock"), 0) do return
	testing.expect(t, !f.input.fired)
	if !expect(t, invoke(&f, PASSWORD_LINE, "unlock", "--timeout=20m"), 0) do return
	testing.expect(t, f.input.fired)
	f.clock.now += 5 * i64(time.Minute)
	if expect(t, invoke(&f, "", "status"), 0) do testing.expect(t, strings.contains(out(&f), "unlocked"))
	if !expect(t, invoke(&f, PASSWORD_LINE, "unlock", "--permanent"), 0) do return
	f.clock.now += 100 * i64(time.Hour)
	if expect(t, invoke(&f, "", "status"), 0) do testing.expect(t, strings.contains(out(&f), "permanent"))
	expect(t, invoke(&f, "", "lock"), 0)
	if expect(t, invoke(&f, "", "status"), 0) do testing.expect(t, strings.contains(out(&f), "locked"))
}

@(test)
preflight_order :: proc(t: ^testing.T) {
	// T02:14-125 and :553, T22:178, :256, T30:195, T11:599.
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) do return
	cfg := f.bench.rt.opts.config_path
	if !put(t, &f, cfg, "unsupported=1\n") do return
	cases := [?]struct { args: []string, code: int, message: string }{
		{{"version", "--profile= "}, 0, ""},
		{{"version", "--keychain-preflight=unknown"}, 0, ""},
		{{"unlock", "--timeout=bad"}, 1, "invalid duration"},
		{{"unlock", "--permanent", "--timeout=1m"}, 11, "mutually exclusive"},
		{{"backup", "--dest-path=one", "two"}, 1, "not both"},
		{{"hook", "enter", "zsh"}, 11, "unsupported hook shell"},
		{{"hook", "leave", " BaSh "}, 0, ""},
		{{"hook", "enter", "bash"}, 1, "unsupported"},
		{{"set-key"}, 1, "unsupported"},
		{{"status", "--profile= \u2003"}, 1, "--profile must not be empty"},
		{{"status", "--keychain-preflight=unknown"}, 1, "--keychain-preflight must be one of"},
		{{"path", "prune-missing", "--all-profiles", "--profile=other"}, 1, "unsupported"},
	}
	for c in cases do expect(t, invoke(&f, "", ..c.args), c.code, c.message)
	testing.expect_value(t, os.remove(cfg), nil)
	expect(t, invoke(&f, "", "path", "prune-missing", "--all-profiles", "--profile=other"), 1, "cannot combine")
	expect(t, invoke(&f, "", "path", "prune-missing", "--all-profiles", "--path", "--profile"), 1, "cannot combine")
	expect(t, invoke(&f, "", "get", "KEY", "--"), 1, "meta.v1.json")
	env := f.bench.rt.env
	defer f.bench.rt.env = env
	f.bench.rt.env = app.Environment{cwd_err = "injected failure"}
	expect(t, invoke(&f, "", "version"), 1, "resolve cwd: injected failure")
	f.bench.rt.env = app.Environment{cwd = "/injected"}
	expect(t, invoke(&f, "", "version"), 1, "resolve home dir: $HOME is not defined")
}

@(test)
secrets_and_config_dispatch :: proc(t: ^testing.T) {
	// T11:132, :164, :180, :200, :215, :581; T12:16, :46;
	// T37:39, :55; T42:502, :519; T44:183, :211.
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f, true) do return
	cases := [?]struct { args: []string, input, contains: string }{
		{{"set", "ONE=one", "TWO=two"}, "", ""},
		{{"set-key", "THREE", "--value", "=three"}, "", ""},
		{{"get", "THREE", "--reveal", "--force"}, "", "=three\n"},
		{{"set-key", "EMPTY", "--value="}, "", ""},
		{{"get", "EMPTY", "--reveal", "--force"}, "", "\n"},
		{{"set", "SHARED=shared", "--shared"}, "", ""},
		{{"get", "SHARED", "--reveal", "--force"}, "", "shared\n"},
		{{"show", "ignored", "--reveal", "--force"}, "", "THREE==three"},
		{{"show", "--all-scopes", "ignored", "--reveal", "--force"}, PASSWORD_LINE, "THREE==three"},
		{{"config", "set", "editor", "vim"}, "", ""},
		{{"config", "show"}, "", "editor=vim"},
		{{"copy", "local-to-shared", "ONE"}, "", ""},
		{{"move", "shared-to-local", "SHARED", "-y"}, "", ""},
		{{"copy", "local-to-local", "--from-path=.", "ONE", "--profile=default", "--path=other"}, "", ""},
		{{"copy", "shared-to-local", "ONE", "--profile=prod"}, "", ""},
		{{"move", "local-to-shared", "TWO", "-y"}, "", ""},
		{{"set", "STALE=value", "--path=missing"}, "", ""},
		{{"profile", "list"}, "", "default\nprod"},
		{{"path", "prune-missing"}, PASSWORD_LINE, "missing"},
		{{"delete", "THREE", "--yes"}, "", ""},
	}
	for c in cases {
		if expect(t, invoke(&f, c.input, ..c.args), 0) {
			testing.expectf(t, strings.contains(out(&f), c.contains), "argv %v, stdout %q lacks %q", c.args, out(&f), c.contains)
		}
	}
	for args in ([?][]string{{"get", "MISSING"}, {"exec", "--env=MISSING", "/bin/false"}}) {
		expect(t, invoke(&f, "", ..args), 1, "")
	}
}

@(test)
delete_and_sensitive_output_require_authentication :: proc(t: ^testing.T) {
	// T11:619, :657, :693, :725, :767.
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f, true) do return
	expect(t, invoke(&f, "", "set", "LOCAL=value"), 0)
	expect(t, invoke(&f, "", "set", "SHARED=value", "--shared"), 0)
	expect(t, invoke(&f, "wrong\n", "show", "--all-scopes", "--reveal", "--force"), 10, "")
	for args in ([?][]string{{"delete", "--all"}, {"delete", "--shared", "--all"}}) {
		expect(t, invoke(&f, "n\n", ..args), 0, "")
		expect(t, invoke(&f, "y\nwrong\n", ..args), 10, "")
	}
	expect(t, invoke(&f, "", "get", "LOCAL"), 0)
	expect(t, invoke(&f, "", "get", "SHARED"), 0)
	expect(t, invoke(&f, PASSWORD_LINE, "delete", "--all", "--yes"), 0)
	expect(t, invoke(&f, PASSWORD_LINE, "delete", "--shared", "--all", "--yes"), 0)
}

@(test)
archive_dispatch :: proc(t: ^testing.T) {
	// T03:353, T11:231, :246, :264, :301, :319, :329, :339, :378, T35:12.
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f, true) do return
	rt := &f.bench.rt
	dest := subpath(f.bench.root, "backups")
	expect(t, invoke(&f, "", "backup", "one", "two"), 1, "accepts at most 1")
	expect(t, invoke(&f, "", "backup", "one", "--dest-path=two"), 1, "not both")
	expect(t, invoke(&f, "", "restore"), 1, "accepts 1 arg")
	expect(t, invoke(&f, "", "restore", "one", "two"), 1, "accepts 1 arg")
	expect(t, invoke(&f, "", "restore", "--current-fd=no", "one"), 1, "invalid syntax")
	if !expect(t, invoke(&f, PASSWORD_LINE, "backup", "--current-stdin", dest), 0) do return
	path := strings.trim_space(out(&f))
	prefix := "backup written: "
	testing.expect(t, strings.has_prefix(path, prefix))
	if !strings.has_prefix(path, prefix) do return
	path = path[len(prefix):]
	target, cfg := subpath(f.bench.root, "restored"), subpath(f.bench.root, "restored.toml")
	if expect(t, invoke(&f, PASSWORD_LINE, "restore", path, "--current-stdin", "--kinko-dir", target, "--config", cfg), 0) {
		if expect(t, invoke(&f, "", "status", "--kinko-dir", target, "--config", cfg), 0) {
			testing.expect(t, strings.contains(out(&f), "locked"))
		}
	}
	if expect(t, invoke(&f, PASSWORD_LINE, "backup", "--current-stdin"), 0) {
		testing.expect(t, strings.contains(out(&f), rt.env.cwd))
	}
	if expect(t, invoke(&f, PASSWORD_LINE, "backup", "--current-stdin", "--dest-path", subpath(f.bench.root, "flag-backup")), 0) {
		testing.expect(t, strings.contains(out(&f), "/flag-backup/"))
	}
}

@(test)
archive_target_and_size_guardrails :: proc(t: ^testing.T) {
	// V17 rejects a residual token before publishing restored vault files.
	// V18 rejects a source entry too large for the restore reader.
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f, true) do return
	dest := subpath(f.bench.root, "backup")
	if !expect(t, invoke(&f, PASSWORD_LINE, "backup", "--current-stdin", dest), 0) do return
	line := strings.trim_space(out(&f))
	if !testing.expect(t, strings.has_prefix(line, "backup written: ")) do return
	path, ae := strings.clone(line[len("backup written: "):], context.allocator)
	if !testing.expect(t, ae == nil) do return
	defer delete(path)
	target := subpath(f.bench.root, "target")
	token := subpath(target, "lock/session.token")
	if !testing.expect_value(t, os.make_directory_all(token), nil) do return
	expect(t, invoke(&f, PASSWORD_LINE, "restore", "--current-stdin", path, "--kinko-dir", target), 11, "restore target already contains vault state")
	testing.expect(t, os.exists(token) && !os.exists(subpath(target, "vault/meta.v1.json")))

	large := subpath(f.bench.rt.opts.data_dir, "large.dat")
	file, err := os.create(large)
	if !testing.expect_value(t, err, nil) do return
	truncate_err := os.truncate(file, (64 << 20) + 1)
	close_err := os.close(file)
	if !testing.expect_value(t, truncate_err, nil) || !testing.expect_value(t, close_err, nil) do return
	invalid := subpath(f.bench.root, "oversized-backup")
	expect(t, invoke(&f, PASSWORD_LINE, "backup", "--current-stdin", invalid), 13, "exceeds maximum allowed size")
	testing.expect(t, !os.exists(invalid))
}
