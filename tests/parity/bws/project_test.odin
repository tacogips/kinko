#+feature dynamic-literals
package parity_bws

import "core:strings"
import "core:testing"
import "../../../src/app"
import "../../../src/bws"
import "../../../src/fault"

@(test)
TestResolveBWSProjectIDPrecedenceAndFallback :: proc(t: ^testing.T) {
	a := context.allocator
	dir := test_root(t)
	defer drop_root(dir)
	s := Script{t = t, stdout = `[{"id":"fallback"}]`}
	client := script_client(&s, dir)
	buf := strings.builder_make()
	defer strings.builder_destroy(&buf)
	out := app.Output{stream = strings.to_stream(&buf)}
	cfg := map[string]string{bws.PROJECT_KEY = " config "}
	defer delete(cfg)
	env := app.Environment{vars = {"KINKO_BWS_PROJECT_ID= env "}}
	for wanted in ([?]string{"flag", "env", "config", "fallback"}) {
		flag := " flag " if wanted == "flag" else ""
		id, e := bws.resolve_project(&client, env, cfg, flag, out, a)
		defer delete(id, a)
		defer fault.destroy(&e)
		testing.expect_value(t, id, wanted)
		if wanted == "env" do env = {}
		if wanted == "config" do delete_key(&cfg, bws.PROJECT_KEY)
	}
	testing.expect_value(t, s.calls, 1)
	testing.expect_value(t, strings.to_string(buf), "NOTICE: using the only accessible BWS project fallback.\n")
}

@(test)
TestResolveBWSProjectIDUnresolvedAndProviderFailure :: proc(t: ^testing.T) {
	dir := test_root(t)
	defer drop_root(dir)
	s := Script{t = t, stdout = "[]"}
	c := script_client(&s, dir)
	_, e := bws.resolve_project(&c, {}, nil, "", {}, context.allocator)
	defer fault.destroy(&e)
	testing.expect_value(t, e.text, bws.BOOTSTRAP_PROJECT)
	testing.expect_value(t, e.code, 11)
	s.code, s.stderr, s.status = 4, "provider refused", "exit status 4"
	_, f := bws.resolve_project(&c, {}, nil, "", {}, context.allocator)
	defer fault.destroy(&f)
	testing.expect_value(t, f.text, "Could not list BWS projects. bws command failed: provider refused: exit status 4")
	testing.expect_value(t, f.code, 16)
}
