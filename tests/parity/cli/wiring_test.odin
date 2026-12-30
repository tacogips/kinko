package parity_cli

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"

import "../../../src/storage"
import "../../../src/vault"
import "../../fixture/folders"

@(test)
command_tree_and_arity :: proc(t: ^testing.T) {
	// T11:14 and T12:85, :98, :109, :132, :142, :152, :162, :199,
	// :206, :213, :220. T13:195, T26:274, T37:230 and :242, T44:121.
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) do return
	expect(t, invoke(&f, ""), 0)
	for name in ([?]string{
		"version", "init", "unlock", "lock", "status", "set", "set-key", "get", "show", "delete",
		"config", "profile", "path", "copy", "move", "export", "import", "exec", "direnv", "hook",
		"folder", "backup", "restore", "doctor", "migration", "password", "explosion", "sync",
	}) {
		testing.expectf(t, strings.contains(out(&f), fmt.tprintf("  %s", name)), "root help missing %s", name)
	}
	testing.expect(t, !strings.contains(out(&f), "completion"))
	for c in ([?]struct { args: []string, contains: []string, absent: string }{
		{{"copy", "--help"}, {"local-to-local", "local-to-shared", "shared-to-local"}, ""},
		{{"move", "--help"}, {"local-to-shared", "shared-to-local"}, "local-to-local"},
		{{"profile", "--help"}, {"list"}, ""},
		{{"folder", "unlock", "--help"}, {"Unlock and mount"}, "--hold"},
		{{"migration", "--help"}, {"--yes", "-y,", "--json"}, ""},
	}) {
		expect(t, invoke(&f, "", ..c.args), 0)
		for text in c.contains do testing.expect(t, strings.contains(out(&f), text))
		if c.absent != "" do testing.expect(t, !strings.contains(out(&f), c.absent))
	}
	for c in ([?]struct { args: []string, code: int, message: string }{
		{{"completion"}, 1, "unknown command"},
		{{"bogus"}, 1, "unknown command"},
		{{"folder", "bogus"}, 1, "unknown command"},
		{{"copy", "bogus"}, 1, "unknown command"},
		{{"copy", "local-to-local"}, 1, "accepts 1 arg"},
		{{"copy", "local-to-shared", "A", "B"}, 1, "accepts 1 arg"},
		{{"move", "bogus"}, 1, "unknown command"},
		{{"move", "local-to-shared"}, 1, "accepts 1 arg"},
		{{"move", "shared-to-local", "A", "B"}, 1, "accepts 1 arg"},
		{{"profile", "list", "extra"}, 1, "unknown command"},
		{{"profile", "bogus"}, 1, "unknown command"},
		{{"set", "--value=new", "KEY"}, 1, "unknown flag: --value"},
		{{"migration", "--unknown"}, 11, "Invalid migration arguments."},
		{{"migration", "extra"}, 11, "migration does not accept positional arguments"},
	}) {
		expect(t, invoke(&f, "", ..c.args), c.code, c.message)
		testing.expect(t, !f.input.fired)
	}
}

@(test)
shell_and_child_dispatch :: proc(t: ^testing.T) {
	// T10:18; T11:387, :427, :438; T12:247; T14:114; T22:224; T40:11, :40, :79.
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f, true) do return
	rt := &f.bench.rt
	repo := subpath(f.bench.root, "project")
	testing.expect_value(t, os.make_directory(repo), nil)
	direnv := fmt.tprintf("DIRENV_DIR=-%s", repo)
	vars := [?]string{rt.env.vars[0], rt.env.vars[1], rt.env.vars[2], rt.env.vars[3], rt.env.vars[4], direnv}
	rt.env.vars = vars[:]
	expect(t, invoke(&f, "", "set", "LOCAL=one", "OMIT=hidden"), 0)
	expect(t, invoke(&f, "", "set", "REPO=two", "--path", repo), 0)
	expect(t, invoke(&f, "", "set", "--shared", "SHARED=three"), 0)
	if expect(t, invoke(&f, "", "direnv", "export"), 0) {
		testing.expect(t, strings.contains(out(&f), "export REPO='two'"))
		testing.expect(t, !strings.contains(out(&f), "LOCAL"))
	}
	if expect(t, invoke(&f, "", "direnv", "export", "bash", "--path=.", "--nope"), 1, "unknown flag") {
		testing.expect_value(t, out(&f), "")
	}
	if expect(t, invoke(&f, "", "direnv", "export", "bash", "--path=."), 0) {
		testing.expect(t, strings.contains(out(&f), "export LOCAL='one'"))
		testing.expect(t, !strings.contains(out(&f), "REPO"))
	}
	if expect(t, invoke(&f, "", "export", "bash", "--force", "--shared-only"), 0) {
		testing.expect(t, strings.contains(out(&f), "export SHARED='three'"))
		testing.expect(t, !strings.contains(out(&f), "LOCAL"))
	}
	if expect(t, invoke(&f, "", "export", "bash", "--exclude", "\"OMIT,SHARED\"", "--force"), 0) {
		testing.expect(t, strings.contains(out(&f), "export LOCAL='one'"))
		testing.expect(t, !strings.contains(out(&f), "OMIT") && !strings.contains(out(&f), "SHARED"))
		command_out, ae := strings.clone(out(&f), context.allocator)
		if !testing.expect(t, ae == nil) do return
		defer delete(command_out)
		expect(t, invoke(&f, command_out, "import", "bash", "--yes", "--path=destination"), 0)
		expect(t, invoke(&f, "", "get", "LOCAL", "--path=destination", "--force", "--reveal"), 0)
		testing.expect_value(t, out(&f), "one\n")
	}
	if expect(t, invoke(&f, "", "hook", "enter", " BASH "), 0) {
		testing.expect(t, strings.contains(out(&f), "KINKO_HOOK_KEYS"))
		testing.expect(t, strings.contains(out(&f), "export LOCAL='one'"))
	}
	expect(t, invoke(&f, "", "exec", "--env", "LOCAL", "/bin/sh", "-c",
		"test \"$LOCAL\" = one && test \"$1\" = --env && test \"$2\" = OMIT", "fixture", "--env", "OMIT"), 0)
	expect(t, invoke(&f, "", "exec", "--all", "--", "/bin/sh", "-c", "exit 7"), 7, "exit status 7")
	expect(t, invoke(&f, "", "exec", "--all", "--", "/bin/sh", "-c", "kill -TERM $$"), 255, "signal: terminated")
	expect(t, invoke(&f, "", "get", "MISSING"), 1, "secret not found")
	marker := subpath(f.bench.root, "not-started")
	expect(t, invoke(&f, "", "exec", "--env=MISSING", "/usr/bin/touch", marker), 1, "")
	exists := os.exists(marker)
	testing.expect(t, !exists)
	expect(t, invoke(&f, "", "exec", "--env=SHARED", "/bin/sh", "-c", "test \"$SHARED\" = three"), 0)
}

@(test)
folder_hold_and_admin_mount_guard :: proc(t: ^testing.T) {
	// T12:176, T21:772, :942 and session-admin 14.
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f, true) do return
	if !expect(t, invoke(&f, "", "folder", "add", folders.NAME), 0) do return
	expect(t, invoke(&f, "", "folder", "status", folders.NAME), 0)
	testing.expect(t, strings.contains(out(&f), folders.NAME))
	sync.sema_post(&f.exit.release)
	expect(t, invoke(&f, "", "folder", "unlock", folders.NAME, "--hold"), 0)
	testing.expect_value(t, f.backend.mounts, 1)
	testing.expect_value(t, f.backend.unmounts, 1)
	testing.expect(t, !f.exit.armed)
	point := subpath(f.bench.rt.env.cwd, folders.NAME)
	expect(t, folders.set_mounted(&f.backend, point, true), 0)
	if expect(t, invoke(&f, "", "folder", "path", folders.NAME), 0) {
		testing.expect_value(t, strings.trim_space(out(&f)), point)
	}
	rt := &f.bench.rt
	old_env := rt.env.vars
	env := [?]string{old_env[0], old_env[1], old_env[2], old_env[3], old_env[4], fmt.tprintf("TMPDIR=%s", f.bench.root)}
	rt.env.vars = env[:]
	expect(t, invoke(&f, PASSWORD_LINE, "explosion"), 1, "folder is mounted")
	rt.env.vars = old_env
	expect(t, invoke(&f, "", "folder", "lock", folders.NAME), 0)
	expect(t, invoke(&f, "", "folder", "remove", folders.NAME, "--yes"), 0)
	testing.expect_value(t, out(&f), "folder removed: private\n")
	testing.expect_value(t, f.backend.mounts, 1)
}

@(test)
admin_password_migration_and_doctor :: proc(t: ^testing.T) {
	// T11:477, :491, :509; T15:266.
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f, true) do return
	expect(t, invoke(&f, "wrong\n", "explosion"), 1, "password is invalid")
	expect(t, invoke(&f, PASSWORD_LINE + PASSWORD_LINE, "password", "change", "--current-stdin", "--new-stdin"), 11, "New password must differ from current password.")
	next :: "cli-rotated-password\n"
	if !expect(t, invoke(&f, PASSWORD_LINE + next, "password", "change", "--current-stdin", "--new-stdin"), 0) do return
	expect(t, invoke(&f, PASSWORD_LINE + PASSWORD_LINE + PASSWORD_LINE, "unlock"), 10, "")
	if !expect(t, invoke(&f, next, "unlock"), 0) do return
	expect(t, invoke(&f, "", "doctor"), 0)
	testing.expect(t, strings.contains(out(&f), "session-key-source"))

	a := context.allocator
	dir := f.bench.rt.opts.data_dir
	meta, err := vault.load_meta(&f.sys, dir, a)
	if !expect(t, err, 0) do return
	defer vault.destroy_meta(&meta)
	if !testing.expect_value(t, vault.set_meta_text(&meta, &meta.machine_id, ""), nil) do return
	_, err = vault.save_meta(&f.sys, dir, &meta, a)
	if !expect(t, err, 0) do return
	expect(t, invoke(&f, next, "migration", "-y", "--json"), 0)
}

@(test)
migration_and_damaged_metadata :: proc(t: ^testing.T) {
	// T25:70, :97, :110.
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f, true) do return

	a := context.allocator
	dir := f.bench.rt.opts.data_dir
	meta, err := vault.load_meta(&f.sys, dir, a)
	if !expect(t, err, 0) do return
	defer vault.destroy_meta(&meta)
	if !testing.expect_value(t, vault.set_meta_text(&meta, &meta.machine_id, ""), nil) do return
	_, err = vault.save_meta(&f.sys, dir, &meta, a)
	if !expect(t, err, 0) do return
	expect(t, invoke(&f, "", "migration", "--json"), 0)
	testing.expect(t, strings.contains(out(&f), "\"mode\": \"preview\"") || strings.contains(out(&f), "\"mode\":\"preview\""))
	testing.expect(t, strings.contains(out(&f), "assign-machine-id"))
	expect(t, invoke(&f, "wrong\n", "migration", "-y", "--json"), 10, "")
	lock: storage.Lock
	if !expect(t, storage.acquire_mutation_lock(&f.sys, dir, &lock, a), 0) do return
	expect(t, invoke(&f, PASSWORD_LINE, "migration", "-y", "--json"), 12, "")
	storage.release_lock(&lock)
	for edit in 0..<4 {
		changed, clone_err := vault.clone_meta(&meta, a)
		if !expect(t, clone_err, 0) do return
		defer vault.destroy_meta(&changed)
		switch edit {
		case 0: testing.expect_value(t, vault.set_meta_text(&changed, &changed.kdf.algorithm, "unsupported"), nil)
		case 1: testing.expect_value(t, vault.set_meta_text(&changed, &changed.salt_password_b64, "not-valid-base64"), nil)
		case 2: testing.expect_value(t, vault.set_meta_text(&changed, &changed.wrapped_dek_pass_b64, "not-valid-wrapped-dek"), nil)
		case 3: testing.expect_value(t, vault.set_meta_text(&changed, &changed.machine_id, "invalid"), nil)
		}
		_, err = vault.save_meta(&f.sys, dir, &changed, a)
		if !expect(t, err, 0) do return
		expect(t, invoke(&f, PASSWORD_LINE, "migration", "-y", "--json"), 14, "")
	}
	_, err = vault.save_meta(&f.sys, dir, &meta, a)
	if !expect(t, err, 0) do return
	expect(t, invoke(&f, PASSWORD_LINE, "migration", "-y", "--json"), 0)
	testing.expect(t, strings.contains(out(&f), "apply") && strings.contains(out(&f), "assign-machine-id"))
}
