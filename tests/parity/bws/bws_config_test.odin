#+feature dynamic-literals
package parity_bws

import "core:fmt"
import "core:strings"
import "core:testing"
import "../../../src/app"
import "../../../src/bws"
import "../../../src/fault"
import "../../../src/gostd"
import "../../../src/storage"

check_url :: proc(t: ^testing.T, server, base, api, error: string, loopback := false) {
	a := context.allocator
	c, e := bws.resolve_config({server_url = server, allow_test_loopback = loopback}, nil, {}, a)
	defer bws.destroy_config(&c, a)
	defer fault.destroy(&e)
	testing.expect_value(t, e.text, error)
	testing.expect_value(t, c.endpoints.base, base)
	testing.expect_value(t, c.endpoints.api, api)
}

@(test)
TestCanonicalizeBWSEndpointsSecurity :: proc(t: ^testing.T) {
	cases := [?]struct { url, base, api, error: string, loopback: bool }{
		{"HTTPS://Vault.Example.COM:443/", "https://vault.example.com", "https://vault.example.com/api", "", false},
		{"https://h/a%20b/", "https://h/a%2520b", "https://h/a%2520b/api", "", false},
		{"https://h/%2F", "https://h/%252F", "https://h/api", "", false},
		{"https://h/[a]", "https://h/%5Ba%5D", "https://h/%255Ba%255D/api", "", false},
		{"https://[fe80::1%25en0]/", "https://[fe80::1%25en0]", "https://[fe80::1%25en0]/api", "", false},
		{"https://É.example/", "https://%C3%A9.example", "https://%C3%A9.example/api", "", false},
		{"https://h?", "https://h", "https://h/api", "", false},
		{"https://h#", "https://h", "https://h/api", "", false},
		{"https://h:", "https://h", "https://h/api", "", false},
		{"http://localhost:80", "http://localhost", "http://localhost/api", "", true},
		{"http://127.42.13.88:8080", "http://127.42.13.88:8080", "http://127.42.13.88:8080/api", "", true},
		{"http://[::ffff:127.0.0.1]:80", "http://[::ffff:127.0.0.1]", "http://[::ffff:127.0.0.1]/api", "", true},
		{"http://[::1%25en0]", "", "", "BWS base endpoint must use HTTPS", true},
		{"http://127.0.0.1", "", "", "BWS base endpoint must use HTTPS", false},
		{"/relative", "", "", "BWS base endpoint must be an absolute URL", false},
		{"https://u:p@host", "", "", "BWS base endpoint must not contain userinfo, query, or fragment", false},
		{"https://u:p@h:abc", "", "", `parse BWS server URL: parse "https://[REDACTED]@h:abc": invalid port ":abc" after host`, false},
		{"1u:p@h", "", "", `parse BWS server URL: parse "[REDACTED]@h": first path segment in URL cannot contain colon`, false},
		{"https://h:x/a@b", "", "", `parse BWS server URL: parse "https://h:x/a@b": invalid port ":x" after host`, false},
		{"https://u:pass%xx@h", "", "", `parse BWS server URL: parse "https://[REDACTED]@h": invalid URL escape "[REDACTED]"`, false},
		{"https://h/a#%zz", "", "", `parse BWS server URL: parse "https://h/a#%zz": invalid URL escape "%zz"`, false},
	}
	for c in cases do check_url(t, c.url, c.base, c.api, c.error, c.loopback)
}

@(test)
TestDeriveBWSProviderIdentityIsCanonicalAndScoped :: proc(t: ^testing.T) {
	a := context.allocator
	c, e := bws.resolve_config({}, nil, {}, a)
	defer fault.destroy(&e)
	defer bws.destroy_config(&c, a)
	testing.expect_value(t, string(c.identity[:]), "3a5b6fbf238c4dde93c2c7a94d0eb79e660a3289a0031ffc76eb8bf112cef29c")
	digest := bws.derive_identity(c.endpoints, "org", "proj")
	testing.expect_value(t, string(digest[:]), "c24b77e7adf1421cff219f704a199a6bfa39f3c4144da55e84c2dd201826c4b1")
	testing.expect(t, digest != bws.derive_identity(c.endpoints, "org", "other"))
}

@(test)
TestResolveBWSRuntimeConfigPrecedenceAndParentIsolation :: proc(t: ^testing.T) {
	a := context.allocator
	env := app.Environment{vars = {
		"KINKO_BWS_PROFILE= selected ", "KINKO_BWS_SERVER_URL=https://env.example",
		"KINKO_BWS_ORGANIZATION_ID=env-org", "KINKO_BWS_PROJECT_ID=env-project",
		"BWS_CONFIG_FILE=not-a-file", "BWS_PROFILE=ignored", "BWS_SERVER_URL=http://ignored",
	}}
	encrypted := map[string]string{"sync.bws.server_url" = "https://encrypted.example", "sync.bws.organization_id" = "encrypted-org", "sync.bws.project_id" = "encrypted-project"}
	defer delete(encrypted)
	res, e := bws.resolve_config({server_url = "https://flag.example", project_id = "flag-project"}, encrypted, env, a)
	defer bws.destroy_config(&res, a)
	defer fault.destroy(&e)
	testing.expect_value(t, e.kind, fault.Kind.None)
	testing.expect_value(t, res.profile, "selected")
	testing.expect_value(t, res.project_id, "flag-project")
	testing.expect_value(t, res.organization_id, "env-org")
	testing.expect_value(t, res.endpoints.api, "https://flag.example/api")
}

@(test)
TestResolveBWSRuntimeConfigUsesDefaultFileWithoutBWSParentVariables :: proc(t: ^testing.T) {
	a := context.allocator
	root := test_root(t)
	defer drop_root(root)
	dir, _ := storage.join_path(root, ".bws", context.temp_allocator)
	cfg, _ := storage.join_path(dir, "config", context.temp_allocator)
	e := storage.make_dir(nil, dir, a)
	defer fault.destroy(&e)
	testing.expect_value(t, e.kind, fault.Kind.None)
	text := "[default]\nserver_base = \"  https://default.example/  \"\norganization_id = \" org \"\nproject_id = \"   \"\n"
	e = storage.write_private(nil, cfg, transmute([]byte)text, a)
	testing.expect_value(t, e.kind, fault.Kind.None)
	c, ce := bws.resolve_config({}, nil, {vars = {fmt.tprintf("HOME=%s", root), "BWS_PROFILE=ignored"}}, a)
	defer bws.destroy_config(&c, a)
	defer fault.destroy(&ce)
	when ODIN_OS == .Windows {
		testing.expect_value(t, ce.text, "BWS config must be a regular file with mode 0600")
	} else {
		testing.expect_value(t, c.config_file, cfg)
		testing.expect_value(t, c.endpoints.base, "https://default.example")
		testing.expect_value(t, c.project_id, "   ")
		testing.expect_value(t, c.organization_id, " org ")
	}
}

@(test)
go_url_vectors :: proc(t: ^testing.T) {
	raw := #load("../../vectors/bws/urls.tsv", string)
	lines := raw
	n := 0
	for line in strings.split_iterator(&lines, "\n") {
		if line == "" do continue
		parts := strings.split(line, "\t", context.temp_allocator)
		if !testing.expect_value(t, len(parts), 6) do return
		a := context.allocator
		c, e := bws.resolve_config({server_url = parts[0], allow_test_loopback = true}, nil, {}, a)
		defer bws.destroy_config(&c, a)
		defer fault.destroy(&e)
		digest := string(c.identity[:]) if e.kind == .None else ""
		if c.endpoints.base != parts[1] || c.endpoints.api != parts[2] || c.endpoints.identity != parts[3] || digest != parts[4] || e.text != parts[5] {
			q, _ := gostd.quote(parts[0], context.temp_allocator)
			testing.expectf(t, false, "%s inconsistent with Go: got %q %q %q %q %q, expected %q", q, c.endpoints.base, c.endpoints.api, c.endpoints.identity, digest, e.text, parts[1:])
		}
		n += 1
	}
	testing.expect_value(t, n, 2000)
}
