#+test
package parity_secrets_shell

import "core:os"
import "core:strings"
import "core:testing"

import "../../../src/secrets"
import "../../../src/shell"
import "../../../src/vault"

@(test)
TestSelectExecSecrets :: proc(t: ^testing.T) {
	entries := [2]secrets.Entry{{"BAR", OTHER}, {"FOO", VALUE}}
	all, err := shell.select_exec(entries[:], true, "", context.allocator)
	check(t, err)
	defer delete(all)
	if testing.expect_value(t, len(all), 2) {
		testing.expect(t, all[0].key == "BAR" && all[0].value == OTHER)
		testing.expect(t, all[1].key == "FOO" && all[1].value == VALUE)
	}
	subset, subset_err := shell.select_exec(entries[:], false, " , FOO, FOO ", context.allocator)
	check(t, subset_err)
	defer delete(subset)
	if testing.expect_value(t, len(subset), 1) do testing.expect(t, subset[0].key == "FOO" && subset[0].value == VALUE)
}

@(test)
TestSelectExecSecrets_RequiresSelection :: proc(t: ^testing.T) {
	entries := [1]secrets.Entry{{"FOO", VALUE}}
	for args in ([3]struct {all: bool, env, error: string}{
		{false, "", "exec requires secret selection"},
		{false, " , ", "exec --env resolved to no keys"},
		{true, "FOO", "exec flags --all and --env cannot be combined"},
	}) {
		result, err := shell.select_exec(entries[:], args.all, args.env, context.allocator)
		defer delete(result)
		testing.expect(t, result == nil)
		check(t, err, 1, args.error)
	}
}

child_path :: proc(t: ^testing.T) -> string {
	path := os.get_env("KINKO_TEST_CHILD_HELPER", context.temp_allocator)
	testing.expect(t, path != "", "package_checks must build child_helper")
	return path
}

@(test)
exec_all_reports_first_invalid_key_in_order :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	helper := child_path(t)
	if helper == "" do return
	// The normal vault writer sorts maps. Seal the fixture in its original order.
	write_codec_fixture(t, &r, `{"profiles":{},"shared":{"2BAD":"second","1BAD":"first","GOOD":"valid"}}`)
	marker := path_at(&r, "exec-marker", context.temp_allocator)
	check(t, shell.exec(&r.host, {all = true, cmd_args = {helper, "env", marker, "GOOD"}}),
		1, "invalid environment key \"1BAD\"")
	testing.expect(t, !os.exists(marker))
}

@(test)
exec_passes_values_only_in_selected_child_environment :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r, "FOO=parent-value", "PARENT_ONLY=parent-kept")
	defer finish(&r)
	helper := child_path(t)
	if helper == "" do return
	seed(t, &r, "FOO", VALUE, shared = true)
	seed(t, &r, "FOO", OTHER)
	seed(t, &r, "BAR", VALUE)
	env_path := path_at(&r, "env")
	defer delete(env_path)
	args_path := path_at(&r, "args")
	defer delete(args_path)
	check(t, shell.exec(&r.host, {env = " FOO,FOO ", cmd_args = {helper, "environ", env_path}}))
	env, ee := os.read_entire_file(env_path, context.allocator)
	if !testing.expect(t, ee == nil) do return
	defer delete(env)
	text := string(env)
	testing.expect(t, strings.contains(text, "FOO=" + OTHER + "\x00"))
	testing.expect(t, strings.contains(text, "PARENT_ONLY=parent-kept\x00"))
	testing.expect(t, !strings.contains(text, "FOO=parent-value") && !strings.contains(text, "BAR=") && !strings.contains(text, VALUE))
	check(t, shell.exec(&r.host, {all = true, cmd_args = {helper, "args", args_path, "", "--env", "FOO", "--"}}))
	args, ae := os.read_entire_file(args_path, context.allocator)
	if !testing.expect(t, ae == nil) do return
	defer delete(args)
	testing.expect(t, strings.has_suffix(string(args), "\x00\x00--env\x00FOO\x00--\x00"), "child words changed")
	testing.expect(t, value_free(string(args)), "fixture value reached argv")
	testing.expect_value(t, out(&r), "")
	audit_output(t, &r)
}

@(test)
exec_missing_or_invalid_selection_does_not_start_the_child :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r, "MISSING=parent-only")
	defer finish(&r)
	helper := child_path(t)
	if helper == "" do return
	marker := path_at(&r, "marker")
	defer delete(marker)
	args := []string{helper, "env", marker, "GOOD"}
	check(t, shell.exec(&r.host, {env = "MISSING", cmd_args = args}), 1, "secret not found for --env key \"MISSING\"")
	seed(t, &r, "GOOD", VALUE)
	seed(t, &r, "1BAD", OTHER)
	check(t, shell.exec(&r.host, {all = true, cmd_args = args}), 1, "invalid environment key \"1BAD\"")
	{
		opened: secrets.Opened_Vault
		defer secrets.close_vault(&opened)
		check(t, secrets.open_vault(&r.host, &opened))
		ref := secrets.current_scope(&r.host)
		testing.expect(t, vault.remove_secret(&opened.data, ref, "1BAD"))
		testing.expect(t, vault.put_secret(&opened.data, ref, "BAD=KEY", OTHER) == nil)
		check(t, secrets.save_vault(&r.host, &opened))
	}
	check(t, shell.exec(&r.host, {all = true, cmd_args = args}), 1, "invalid environment key \"BAD=KEY\"")
	testing.expect(t, !os.exists(marker))
	check(t, shell.exec(&r.host, {env = "GOOD", cmd_args = args}))
	testing.expect(t, os.exists(marker))
	audit_output(t, &r)
}

@(test)
exec_checks_child_words_and_reports_child_status :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	helper := child_path(t)
	if helper == "" do return
	seed(t, &r, "GOOD", VALUE)
	check(t, shell.exec(&r.host, {all = true}), 1, "exec requires command after flags")
	check(t, shell.exec(&r.host, {all = true, cmd_args = {""}}), 1, "exec: no command")
	check(t, shell.exec(&r.host, {all = true, cmd_args = {helper, "exit", "1\x00"}}), 1, "invalid argument")
	check(t, shell.exec(&r.host, {all = true, cmd_args = {helper, "exit", "0"}}))
	check(t, shell.exec(&r.host, {all = true, cmd_args = {helper, "exit", "1"}}), 1, "exit status 1")
	check(t, shell.exec(&r.host, {all = true, cmd_args = {helper, "exit", "127"}}), 127, "exit status 127")
	check(t, shell.exec(&r.host, {all = true, cmd_args = {helper, "exit", "255"}}), 255, "exit status 255")
	check(t, shell.exec(&r.host, {all = true, cmd_args = {helper, "signal", "15"}}), 255, "signal: terminated")
	seed(t, &r, "NUL_VALUE", "value\x00suffix")
	check(t, shell.exec(&r.host, {env = "NUL_VALUE", cmd_args = {helper, "exit", "0"}}), 1, "environment variable contains NUL")
	audit_output(t, &r)
}
