#+build darwin, linux
package parity_bws

import "core:os"
import "core:strings"
import "core:testing"
import "../../../src/app"
import "../../../src/bws"
import "../../../src/secret"
import "../../../src/fault"
import "../../../src/storage"

@(test)
TestReadSecureBWSConfigRejectsUnsafeFilesAndDuplicates :: proc(t: ^testing.T) {
	a := context.allocator
	root := test_root(t)
	defer drop_root(root)
	cfg, _ := storage.join_path(root, "config", context.temp_allocator)
	link, _ := storage.join_path(root, "link", context.temp_allocator)
	vectors := [?]struct { source, profile, error: string }{
		{"server_base=https://h\nserver_base=https://i", "default", `parse BWS config line 2: duplicate key "server_base" in profile "default"`},
		{"=x\n=y", "default", `parse BWS config line 2: duplicate key "" in profile "default"`},
		{"[other]\nmalformed", "default", "parse BWS config line 2: expected key=value"},
		{"[default", "default", "parse BWS config line 1: expected key=value"},
		{"project_id='a\"", "default", ""},
		{"[profiles.\"default\"]\nproject_id=q", "default", ""},
	}
	for row in vectors {
		we := storage.write_private(nil, cfg, transmute([]byte)row.source, a)
		defer fault.destroy(&we)
		testing.expect_value(t, we.kind, fault.Kind.None)
		c, e := bws.resolve_config({config_file = cfg, profile = row.profile}, nil, {}, a)
		defer bws.destroy_config(&c, a)
		defer fault.destroy(&e)
		testing.expect_value(t, e.text, row.error)
	}
	testing.expect(t, os.chmod(cfg, {.Read_User, .Write_User, .Read_Group}) == nil)
	_, e := bws.resolve_config({config_file = cfg}, nil, {}, a)
	defer fault.destroy(&e)
	testing.expect_value(t, e.text, "BWS config must be a regular file with mode 0600")
	testing.expect(t, os.symlink(cfg, link) == nil)
	_, le := bws.resolve_config({config_file = link}, nil, {}, a)
	defer fault.destroy(&le)
	testing.expect_value(t, le.text, "BWS config must not be a symlink")
}

@(test)
config_scanner_limits :: proc(t: ^testing.T) {
	a := context.allocator
	root := test_root(t)
	defer drop_root(root)
	cfg, _ := storage.join_path(root, "config", context.temp_allocator)
	for size in ([?]int{65535, 65536}) {
		for ending in ([?]string{"", "\n"}) {
			long := strings.repeat("x", size - 1, context.temp_allocator)
			line := strings.concatenate({"#", long, ending}, context.temp_allocator)
			we := storage.write_private(nil, cfg, transmute([]byte)line, a)
			defer fault.destroy(&we)
			testing.expect_value(t, we.kind, fault.Kind.None)
			c, e := bws.resolve_config({config_file = cfg}, nil, {}, a)
			defer bws.destroy_config(&c, a)
			defer fault.destroy(&e)
			testing.expect_value(t, e.text, "" if size == 65535 else "read BWS config: bufio.Scanner: token too long")
		}
	}
}


@(test)
isolated_environment_counts_certificate_directory :: proc(t: ^testing.T) {
	root := test_root(t)
	defer drop_root(root)
	tmpdir, ae := strings.concatenate({"TMPDIR=", root}, context.temp_allocator)
	if !testing.expect(t, ae == nil) do return
	for with_cert_dir in ([2]bool{false, true}) {
		inherited := [?]string{tmpdir, "SYSTEMROOT=/unused", "SSL_CERT_DIR=/certs"}
		count := len(inherited) if with_cert_dir else len(inherited) - 1
		client := bws.Client{env = app.Environment{vars = inherited[:count]}}
		arena: secret.Arena
		secret.arena_init(&arena)
		defer secret.arena_destroy(&arena)
		home: string
		env, err := bws.isolated_environment(&client, &home, secret.arena_allocator(&arena))
		defer bws.remove_home(home)
		defer fault.destroy(&err)
		if !testing.expect(t, err.kind == .None, err.text) do return
		testing.expect_value(t, len(env), 5 + int(with_cert_dir))
		found := false
		for entry in env {
			testing.expect(t, entry != "")
			testing.expect(t, !strings.has_prefix(entry, "SYSTEMROOT="))
			if entry == "SSL_CERT_DIR=/certs" do found = true
		}
		testing.expect_value(t, found, with_cert_dir)
	}
}
