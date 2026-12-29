#+test
package parity_cli_parser

import "base:intrinsics"
import "core:fmt"
import "core:mem"
import "core:mem/virtual"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:time"

import "../../../slap"
import "../../../src/app"
import "../../../src/cli"
import "../../../src/fault"
import "../../../src/gostd"

@(private)
check_leaf_types :: proc(t: ^testing.T, $i: int) {
	when i < intrinsics.type_union_variant_count(cli.Command) {
		T :: intrinsics.type_variant_type_of(cli.Command, i)
		testing.expect_value(t, slap.check(T), "")
		check_leaf_types(t, i + 1)
	}
}

@(test)
slap_definitions :: proc(t: ^testing.T) {
	check_leaf_types(t, 0)
	testing.expect_value(t, slap.check(cli.Global_Flags), "")
	testing.expect_value(t, slap.check(cli.Sync_Common), "")
}

@(private)
parse_args :: proc(t: ^testing.T, args: []string, parsed: ^cli.Parsed, want := cli.Next.Run) {
	env := app.Environment{}
	opts := app.Global_Options{profile = "default", path = "/work", confirm = true}
	invocation := cli.Invocation{args = args, defaults = opts, env = &env}
	next, err := cli.parse(&invocation, parsed, nil, nil)
	defer fault.destroy(&err)
	testing.expect(t, err.kind == .None, err.text)
	testing.expect_value(t, next, want)
}

@(test)
canonical_values_and_presence :: proc(t: ^testing.T) {
	arena: virtual.Arena
	if !testing.expect(t, virtual.arena_init_growing(&arena) == nil) do return
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	p: cli.Parsed

	parse_args(t, {"--profile", "initial", "set-key", "K", "--value=", "--profile=\x00", "--confirm=false"}, &p)
	if value, ok := p.command.(cli.Set_Key); testing.expect(t, ok) {
		testing.expect_value(t, value.value, "")
		testing.expect(t, slice.equal(value.overflow[:], []string{"K"}))
	}
	testing.expect(t, cli.flag_changed(&p, "value") && cli.flag_changed(&p, "profile"))
	testing.expect(t, !cli.flag_changed(&p, "path") && !p.globals.confirm)
	testing.expect_value(t, p.globals.profile, "\x00")
	testing.expect_value(t, p.globals.path, "/work")

	parse_args(t, {"get", "", "--reveal", "--force"}, &p)
	if value, ok := p.command.(cli.Get); testing.expect(t, ok) {
		testing.expect(t, value.key == "" && value.reveal && p.globals.force)
	}
	parse_args(t, {"get", "--", "--help"}, &p)
	if value, ok := p.command.(cli.Get); testing.expect(t, ok) do testing.expect_value(t, value.key, "--help")

	parse_args(t, {"set", "--", "", "--value", "=K=V", "\x00"}, &p)
	if value, ok := p.command.(cli.Set); testing.expect(t, ok) {
		testing.expect(t, slice.equal(value.overflow[:], []string{"", "--value", "=K=V", "\x00"}))
	}
	parse_args(t, {"unlock"}, &p)
	if value, ok := p.command.(cli.Unlock); testing.expect(t, ok) {
		testing.expect_value(t, value.timeout, 9 * time.Hour)
		testing.expect(t, !cli.flag_changed(&p, "timeout"))
	}
	parse_args(t, {"backup", "--current-fd=0x_10", "--dest-path==", ""}, &p)
	if value, ok := p.command.(cli.Backup); testing.expect(t, ok) {
		testing.expect_value(t, value.current_fd, 16)
		testing.expect_value(t, value.dest_path, "=")
		testing.expect(t, cli.flag_changed(&p, "dest-path") && len(p.operands) == 1)
	}
	parse_args(t, {"folder", "unlock", "--hold", "vault"}, &p)
	if value, ok := p.command.(cli.Folder_Unlock); testing.expect(t, ok) {
		testing.expect(t, value.hold && value.name == "vault")
	}
}

@(test)
csv_and_shell_defaults :: proc(t: ^testing.T) {
	arena: virtual.Arena
	if !testing.expect(t, virtual.arena_init_growing(&arena) == nil) do return
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	p: cli.Parsed
	parse_args(t, {"export", "--exclude=", "--exclude=\"A,B\",C", "--exclude=\"\"", "--with-scope-comments=false", ""}, &p)
	if value, ok := p.command.(cli.Export); testing.expect(t, ok) {
		testing.expect_value(t, value.shell, "")
		testing.expect(t, !value.with_scope_comments && cli.flag_changed(&p, "exclude"))
		testing.expect(t, slice.equal(value.exclude[:], []cli.Csv_Item{"A,B", "C", ""}))
	}
	parse_args(t, {"export", "--exclude="}, &p)
	if value, ok := p.command.(cli.Export); testing.expect(t, ok) {
		testing.expect(t, len(value.exclude) == 0 && cli.flag_changed(&p, "exclude"))
		testing.expect_value(t, value.shell, "posix")
	}
	parse_args(t, {"direnv", "export"}, &p)
	if value, ok := p.command.(cli.Direnv_Export); testing.expect(t, ok) do testing.expect_value(t, value.shell, "bash")
	parse_args(t, {"hook", "leave", "=bash"}, &p)
	if value, ok := p.command.(cli.Hook_Leave); testing.expect(t, ok) do testing.expect_value(t, value.shell, "=bash")
}

@(test)
verbatim_exec_and_sync_flags :: proc(t: ^testing.T) {
	arena: virtual.Arena
	if !testing.expect(t, virtual.arena_init_growing(&arena) == nil) do return
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	p: cli.Parsed
	args := [?]string{"exec", "--env", "--", "tool", "--force", "--help", "", "--"}
	parse_args(t, args[:], &p)
	if value, ok := p.command.(cli.Exec); testing.expect(t, ok) {
		testing.expect_value(t, value.env, "--")
		testing.expect(t, !p.globals.force && raw_data(p.operands) == raw_data(args[3:]))
		testing.expect(t, slice.equal(p.operands, args[3:]))
	}

	parse_args(t, {"--force", "sync", "--profile", "local", "push", "--force=false", "--max-retries=010",
		"--retry-max-delay=2.5s", "--select-key=A,B", "--select-key=", "--provider=other", "-yy"}, &p)
	if value, ok := p.command.(cli.Sync_Push); testing.expect(t, ok) {
		testing.expect(t, value.yes && value.provider == "other" && !p.globals.force)
		testing.expect(t, cli.flag_changed(&p, "force") && p.globals.profile == "local")
		testing.expect_value(t, p.sync.max_retries, 8)
		testing.expect_value(t, p.sync.retry_max_delay, 2500 * time.Millisecond)
		testing.expect_value(t, p.sync.bws_transport, "auto")
		testing.expect_value(t, p.sync.shared, "include")
		testing.expect(t, slice.equal(p.sync.select_key[:], []string{"A,B", ""}))
	}
}

@(test)
early_parse_errors :: proc(t: ^testing.T) {
	Case :: struct { args: []string, code: int, text, cause: string }
	cases := [?]Case{
		{{"migration", "--bad", "--help"}, 11, "Invalid migration arguments.", "unknown flag: --bad"},
		{{"migration", "x"}, 11, "migration does not accept positional arguments", ""},
		{{"--bad=x", "migration"}, 1, "unknown flag: --bad", ""},
		{{"--help=true", "get"}, 1, "pflag: help requested", ""},
		{{"sync", "push", "--help", "--bad"}, 11, "Invalid sync push flag: unknown flag: --bad", "unknown flag: --bad"},
		{{"sync", "pull", "x"}, 11, "sync pull does not accept positional arguments.", ""},
		{{"sync", "bootstrap", "--bad"}, 1, "unknown flag: --bad", ""},
		{{"--", "x", "sync", "--force", "push", "y"}, 1, "unknown command \"push\" for \"kinko sync\"", ""},
		{{"version", "--not-a-version-flag"}, 1, "unknown flag: --not-a-version-flag", ""},
		{{"export", "--exclude=\n", "--help"}, 1, "invalid argument \"\\n\" for \"--exclude\" flag: EOF", ""},
		{{"export", "--exclude=\r", "--help"}, 1, "invalid argument \"\\r\" for \"--exclude\" flag: EOF", ""},
		{{"export", "--exclude=\r\n", "--help"}, 1, "invalid argument \"\\r\\n\" for \"--exclude\" flag: EOF", ""},
		{{"direnv", "export", "--exclude=\n", "--help"}, 1, "invalid argument \"\\n\" for \"--exclude\" flag: EOF", ""},
	}
	for case_ in cases {
		invocation := cli.Invocation{args = case_.args}
		p: cli.Parsed
		next, err := cli.parse(&invocation, &p, nil, nil)
		testing.expect_value(t, next, cli.Next.Done)
		testing.expect_value(t, err.code, case_.code)
		testing.expect_value(t, err.text, case_.text)
		testing.expect_value(t, err.cause, case_.cause)
		testing.expect(t, p.command == nil && !p.globals.force && len(p.operands) == 0)
		fault.destroy(&err)
	}
}

@(test)
completion_with_another_provider :: proc(t: ^testing.T) {
	out: strings.Builder
	defer strings.builder_destroy(&out)
	_, init_err := strings.builder_init(&out)
	if !testing.expect(t, init_err == nil) do return
	stdout := app.Output{stream = strings.to_stream(&out)}
	env: app.Environment
	invocation := cli.Invocation{args = {"__complete", "sync", "push", "--pro"},
		names = {push = "bws|second"}, env = &env}
	p: cli.Parsed
	sink: app.Output
	next, err := cli.parse(&invocation, &p, &stdout, &sink)
	defer fault.destroy(&err)
	testing.expect(t, next == .Done && err.kind == .None && p.command == nil)
	testing.expect(t, strings.contains(strings.to_string(out),
		"--provider\tsync provider (bws|second; default: sync.provider or the only configured one)\n"))
}

@(test)
completion_without_environment :: proc(t: ^testing.T) {
	Case :: struct { args: []string, stdout, stderr: string }
	no_file :: "Completion ended with directive: ShellCompDirectiveNoFileComp\n"
	cases := [?]Case{
		{{"__complete", "get", "--help"}, "--help\thelp for get\n:4\n", no_file},
		{{"__completeNoDesc", "get", "--help"}, "--help\n:4\n", no_file},
		{{"__complete", "get", "--bogus="}, ":0\n",
			"[Debug] [Error] Subcommand 'get' does not support flag 'bogus'\n" +
			"Completion ended with directive: ShellCompDirectiveDefault\n"},
		{{"__complete", "export", "--exclude=\n", ""}, ":0\n",
			"[Debug] [Error] Error while parsing flags from args [--exclude=\n]: " +
			"invalid argument \"\\n\" for \"--exclude\" flag: EOF\n" +
			"Completion ended with directive: ShellCompDirectiveDefault\n"},
	}
	for case_ in cases {
		expect_parse_output(t, case_.args, {}, case_.stdout, case_.stderr)
	}
}

@(private)
expect_parse_output :: proc(t: ^testing.T, args: []string, names: cli.Usage_Names,
	want_stdout: string, want_stderr := "", loc := #caller_location) {
	out, diagnostic: strings.Builder
	defer strings.builder_destroy(&out)
	defer strings.builder_destroy(&diagnostic)
	_, out_err := strings.builder_init(&out)
	_, diagnostic_err := strings.builder_init(&diagnostic)
	if !testing.expect(t, out_err == nil && diagnostic_err == nil, loc = loc) do return
	stdout := app.Output{stream = strings.to_stream(&out)}
	stderr := app.Output{stream = strings.to_stream(&diagnostic)}
	invocation := cli.Invocation{args = args, names = names}
	p: cli.Parsed
	next, err := cli.parse(&invocation, &p, &stdout, &stderr)
	defer fault.destroy(&err)
	testing.expect(t, next == .Done && err.kind == .None && p.command == nil, err.text, loc = loc)
	testing.expect_value(t, strings.to_string(out), want_stdout, loc = loc)
	testing.expect_value(t, strings.to_string(diagnostic), want_stderr, loc = loc)
}

@(test)
peer_and_sync_help_goldens :: proc(t: ^testing.T) {
	arena: virtual.Arena
	if !testing.expect(t, virtual.arena_init_growing(&arena) == nil) do return
	defer virtual.arena_destroy(&arena)
	names, err := cli.provider_names(cli.PROVIDERS[:], virtual.arena_allocator(&arena))
	if !testing.expect(t, err == nil) do return

	globals :: `
Global Flags:
      --config string               bootstrap config path
      --confirm                     confirm sensitive tty output
      --force                       override non-tty/redirection guardrails; for sync, make the command direction authoritative on conflicts
      --keychain-preflight string   keychain preflight mode: required|best-effort|off
      --kinko-dir string            kinko data dir
      --path string                 path
      --profile string              profile
`
	peer_group :: `Manage devices that may receive secrets from this vault

Usage:
  kinko peer [flags]
  kinko peer [command]

Available Commands:
  allow       Allow a device to receive sends
  id          Print the public id of this device
  list        List allowed devices
  revoke      Stop allowing a device

Flags:
  -h, --help   help for peer
` + globals + "\nUse \"kinko peer [command] --help\" for more information about a command.\n"
	expect_parse_output(t, {"peer", "--help"}, names, peer_group)

	for leaf in ([?]struct { name, args, help: string }{
		{"allow", " NAME ID", "Allow a device to receive sends"},
		{"id", "", "Print the public id of this device"},
		{"list", "", "List allowed devices"},
		{"revoke", " NAME", "Stop allowing a device"},
	}) {
		want := fmt.tprintf("%s\n\nUsage:\n  kinko peer %s%s [flags]\n\nFlags:\n  -h, --help   help for %s\n%s",
			leaf.help, leaf.name, leaf.args, leaf.name, globals)
		expect_parse_output(t, {"peer", leaf.name, "--help"}, names, want)
	}
	push :: #load("golden/sync-push-help.txt", string) + globals
	pull :: #load("golden/sync-pull-help.txt", string) + globals
	expect_parse_output(t, {"sync", "push", "--help"}, names, push)
	expect_parse_output(t, {"sync", "pull", "--help"}, names, pull)
}

@(test)
peer_and_sync_completion_goldens :: proc(t: ^testing.T) {
	arena: virtual.Arena
	if !testing.expect(t, virtual.arena_init_growing(&arena) == nil) do return
	defer virtual.arena_destroy(&arena)
	names, err := cli.provider_names(cli.PROVIDERS[:], virtual.arena_allocator(&arena))
	if !testing.expect(t, err == nil) do return

	no_file :: "Completion ended with directive: ShellCompDirectiveNoFileComp\n"
	provider_usage :: "--provider\tsync provider (bws|iroh; default: sync.provider or the only configured one)\n:4\n"
	for c in ([?]struct { args: []string, stdout: string }{
		{{"__complete", "pe"}, "peer\tManage devices that may receive secrets from this vault\n:4\n"},
		{{"__complete", "peer", ""}, "allow\tAllow a device to receive sends\nid\tPrint the public id of this device\n" +
			"list\tList allowed devices\nrevoke\tStop allowing a device\n:4\n"},
		{{"__completeNoDesc", "peer", ""}, "allow\nid\nlist\nrevoke\n:4\n"},
		{{"__complete", "peer", "allow", "--h"}, "--help\thelp for allow\n:4\n"},
		{{"__complete", "peer", "id", "--h"}, "--help\thelp for id\n:4\n"},
		{{"__complete", "peer", "list", "--h"}, "--help\thelp for list\n:4\n"},
		{{"__complete", "peer", "revoke", "--h"}, "--help\thelp for revoke\n:4\n"},
		{{"__complete", "sync", "push", "--t"}, "--timeout\thow long to wait for the device (iroh)\n" +
			"--to\tallowed device that receives the send (iroh)\n:4\n"},
		{{"__completeNoDesc", "sync", "push", "--t"}, "--timeout\n--to\n:4\n"},
		{{"__complete", "sync", "pull", "--t"}, "--timeout\thow long to try to reach the sender (iroh)\n:4\n"},
		{{"__complete", "sync", "pull", "--fr"}, "--from\tticket printed by the sending device (iroh)\n:4\n"},
		{{"__completeNoDesc", "sync", "pull", "--fr"}, "--from\n:4\n"},
		{{"__complete", "sync", "push", "--prov"}, provider_usage},
		{{"__complete", "sync", "pull", "--prov"}, provider_usage},
	}) {
		expect_parse_output(t, c.args, names, c.stdout, no_file)
	}
}

@(test)
go_integer_vectors :: proc(t: ^testing.T) {
	spec :: #load("../../vectors/cli-parser/go1.27.3-int.json", string)
	doc: gostd.Json_Document
	defer gostd.json_destroy(&doc)
	err := gostd.json_parse(&doc, transmute([]byte)string(spec), context.allocator)
	defer gostd.json_error_destroy(&err)
	if !testing.expect(t, err.kind == .None, err.text) do return
	for entry in doc.root.members {
		value, status := cli.parse_int(entry.name)
		if entry.value.kind == .Number {
			expected, ok := strconv.parse_i64(entry.value.raw, 10)
			testing.expect(t, ok && status == .None && value == expected, entry.name)
		} else {
			want := cli.Number_Error.Range if entry.value.text == "value out of range" else .Syntax
			testing.expect(t, status == want, entry.name)
		}
	}
}

@(test)
environment_default_order :: proc(t: ^testing.T) {
	arena: virtual.Arena
	if !testing.expect(t, virtual.arena_init_growing(&arena) == nil) do return
	defer virtual.arena_destroy(&arena)
	a := virtual.arena_allocator(&arena)

	env := app.Environment{vars = {"KINKO_PROFILE=testing", "KINKO_PATH=/replacement"}, cwd_err = "getwd: no such file or directory"}
	_, cwd_err := cli.default_options(&env, a)
	defer fault.destroy(&cwd_err)
	testing.expect_value(t, cwd_err.text, "resolve cwd: getwd: no such file or directory")
	env.cwd_err = ""
	_, home_err := cli.default_options(&env, a)
	defer fault.destroy(&home_err)
	testing.expect(t, strings.has_prefix(home_err.text, "resolve home dir: "))

	env = {cwd = "/cwd", vars = {"HOME=/home/user", "KINKO_PROFILE=testing",
		"KINKO_PATH=", "KINKO_DATA_DIR=/explicit", "KINKO_CONFIG=relative.toml", "KINKO_KEYCHAIN_PREFLIGHT=off"}}
	opts, err := cli.default_options(&env, a)
	defer fault.destroy(&err)
	testing.expect(t, err.kind == .None && opts.data_dir_explicit && opts.confirm && !opts.force)
	testing.expect_value(t, opts.profile, "testing")
	testing.expect_value(t, opts.path, "/cwd")
	testing.expect_value(t, opts.data_dir, "/explicit")
	testing.expect_value(t, opts.config_path, "relative.toml")
	testing.expect_value(t, opts.keychain_preflight, "off")
}

@(private)
Failure_Probe :: struct {
	backing: mem.Allocator,
	fail_at, calls: int,
}

@(private)
fail_one :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	probe := (^Failure_Probe)(data)
	if mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed {
		probe.calls += 1
		if probe.calls == probe.fail_at do return nil, .Out_Of_Memory
	}
	return probe.backing.procedure(probe.backing.data, mode, size, alignment, old, old_size, loc)
}

@(test)
allocation_failure_keeps_payload_private :: proc(t: ^testing.T) {
	for fail_at in 1..<100 {
		arena: virtual.Arena
		if !testing.expect(t, virtual.arena_init_growing(&arena) == nil) do return
		defer virtual.arena_destroy(&arena)
		probe := Failure_Probe{virtual.arena_allocator(&arena), fail_at, 0}
		context.allocator = mem.Allocator{fail_one, &probe}
		invocation := cli.Invocation{args = {"sync", "push", "--select-key=A", "--path=elsewhere"}}
		p: cli.Parsed
		next, err := cli.parse(&invocation, &p, nil, nil)
		defer fault.destroy(&err)
		if probe.calls < fail_at {
			testing.expect(t, next == .Run && err.kind == .None)
			return
		}
		testing.expect(t, next == .Done && err.kind == .Out_Of_Memory)
		testing.expect(t, p.command == nil && p.node == nil && p.changed == nil)
	}
	testing.expect(t, false, "allocation probe never reached a successful parse")
}

@(test)
raw_profile_flag_presence :: proc(t: ^testing.T) {
	testing.expect(t, cli.explicit_long_flag({"path", "prune-missing", "--path", "--profile"}, "profile"))
	testing.expect(t, cli.explicit_long_flag({"--profile=", "path", "prune-missing"}, "profile"))
	testing.expect(t, !cli.explicit_long_flag({"path", "prune-missing", "--", "--profile=p"}, "profile"))
	testing.expect(t, !cli.explicit_long_flag({"--profiles=p"}, "profile"))
}
