#+test
package parity_cli

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

import "../../../src/cli"
import "../../../src/fault"
import "../../../src/provider"
import "../../../src/storage"
import sync_run "../../../src/sync/run"
import fake "../../fixture/fake_bws"

PEER_ID :: "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a"
FIXTURE_TICKET :: "kinko1ahlvvgabqkyqvn6vjp7nhslea45a5yls6pnkmizfv4bbu2hxa5iruaabaibqibiga4eascqlbqgq4dyqcejbgfavcylrqgi2dmob2hq7aaaqi7yaaaaqcaov63egw"
NO_PROVIDER :: "No sync provider selected. Use --provider or set sync.provider; choices: bws, iroh."
UNKNOWN_PROVIDER :: "Completion sync requires --provider=bws or --provider=iroh."
NO_PEER :: `No allowed peer named "laptop".`

expect_exact :: proc(t: ^testing.T, failure: fault.Error, code: int, message: string, loc := #caller_location) {
	err := failure
	defer fault.destroy(&err)
	testing.expect_value(t, fault.exit_status(err), code, loc = loc)
	testing.expect_value(t, err.text, message, loc = loc)
}

@(test)
peer_leaves :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f, true) do return
	expect_exact(t, invoke(&f, "", "peer", "id"), 0, "")
	public := strings.trim_space(out(&f))
	testing.expect_value(t, len(public), 64)
	for digit in public do testing.expect(t, digit >= '0' && digit <= '9' || digit >= 'a' && digit <= 'f')
	expect_exact(t, invoke(&f, "", "--profile=default", "peer", "allow", "laptop", PEER_ID), 0, "")
	testing.expect_value(t, out(&f), "Allowed peer \"laptop\".\n")
	expect_exact(t, invoke(&f, "", "peer", "list", "--profile=default"), 0, "")
	testing.expect_value(t, out(&f), "laptop " + PEER_ID + "\n")
	expect_exact(t, invoke(&f, "", "peer", "revoke", "laptop"), 0, "")
	testing.expect_value(t, out(&f), "Revoked peer \"laptop\".\n")
	expect_exact(t, invoke(&f, "", "peer", "list"), 0, "")
	testing.expect_value(t, out(&f), "")
}

@(test)
peer_help_completion_and_arity :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) do return
	expect_exact(t, invoke(&f, "", "--help"), 0, "")
	testing.expect(t, strings.contains(out(&f), "  peer        Manage devices that may receive secrets from this vault\n"))
	expect_exact(t, invoke(&f, "", "peer"), 0, "")
	testing.expect(t, strings.contains(out(&f),
		"Available Commands:\n  allow       Allow a device to receive sends\n  id          Print the public id of this device\n  list        List allowed devices\n  revoke      Stop allowing a device\n"))
	expect_exact(t, invoke(&f, "", "__complete", "peer", ""), 0, "")
	testing.expect_value(t, out(&f), "allow\tAllow a device to receive sends\nid\tPrint the public id of this device\nlist\tList allowed devices\nrevoke\tStop allowing a device\n:4\n")
	expect_exact(t, invoke(&f, "", "__completeNoDesc", "peer", ""), 0, "")
	testing.expect_value(t, out(&f), "allow\nid\nlist\nrevoke\n:4\n")
	for name, i in ([?]string{"allow", "id", "list", "revoke"}) {
		uses := [?]string{" NAME ID", "", "", " NAME"}
		expect_exact(t, invoke(&f, "", "peer", name, "--help"), 0, "")
		testing.expect(t, strings.contains(out(&f), fmt.tprintf("  kinko peer %s%s [flags]\n", name, uses[i])))
	}
	for c in ([?]struct { args: []string, text: string }{
		{{"peer", "extra"}, `unknown command "extra" for "kinko peer"`},
		{{"peer", "allow", "laptop"}, "accepts 2 arg(s), received 1"},
		{{"peer", "allow", "laptop", "id", "extra"}, "accepts 2 arg(s), received 3"},
		{{"peer", "id", "extra"}, `unknown command "extra" for "kinko peer id"`},
		{{"peer", "list", "extra"}, `unknown command "extra" for "kinko peer list"`},
		{{"peer", "revoke"}, "accepts 1 arg(s), received 0"},
	}) {
		expect_exact(t, invoke(&f, "", ..c.args), 1, c.text)
		testing.expect(t, !f.input.fired)
	}
}

@(test)
production_provider_selection :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f, true) do return
	testing.expect_value(t, len(cli.PROVIDERS), 2)
	testing.expect_value(t, cli.PROVIDERS[0].name, "bws")
	testing.expect(t, !cli.PROVIDERS[0].exchange)
	row := cli.PROVIDERS[1]
	testing.expect_value(t, row.name, "iroh")
	testing.expect_value(t, row.leaves, provider.Leaves{.Push, .Pull})
	testing.expect(t, row.exchange && row.doctor == nil && row.check_leaf != nil && !row.format.has_metadata)
	expect_exact(t, invoke(&f, "", "sync", "push", "--provider=other"), 11, UNKNOWN_PROVIDER)
	testing.expect(t, !f.input.fired)
	expect_exact(t, invoke(&f, PASSWORD_LINE, "sync", "push", "--dry-run"), 11, NO_PROVIDER)
	testing.expect(t, f.input.fired)
	expect_exact(t, invoke(&f, PASSWORD_LINE, "sync", "status", "--online"), 11,
		"No sync provider selected. Use --provider or set sync.provider; choices: bws.")
	expect_exact(t, invoke(&f, "", "peer", "id"), 0, "")
	expect_exact(t, invoke(&f, PASSWORD_LINE, "sync", "push", "--to=laptop"), 11, NO_PEER)
	testing.expect_value(t, warnings(&f), "Re-enter password: Using sync provider iroh, the only one configured.\n")
	expect_exact(t, invoke(&f, PASSWORD_LINE, "sync", "prune"), 11, "Prune requires --provider=bws.")
	testing.expect_value(t, warnings(&f), "Re-enter password: ")
	expect_exact(t, invoke(&f, "", "config", "set", "sync.bws.project-id", "fixture-project"), 0, "")
	expect_exact(t, invoke(&f, PASSWORD_LINE, "sync", "push", "--to=laptop"), 11, NO_PROVIDER)
	expect_exact(t, invoke(&f, PASSWORD_LINE, "sync", "prune"), 11,
		"No sync provider selected. Use --provider or set sync.provider; choices: bws.")
	expect_exact(t, invoke(&f, "", "config", "set", "sync.provider", " missing "), 0, "")
	expect_exact(t, invoke(&f, PASSWORD_LINE, "sync", "push"), 11,
		`Unsupported sync provider "missing" in sync.provider; choices: bws, iroh.`)
	expect_exact(t, invoke(&f, "", "config", "set", "sync.provider", " iroh "), 0, "")
	expect_exact(t, invoke(&f, PASSWORD_LINE, "sync", "push", "--to=laptop"), 11, NO_PEER)
	testing.expect_value(t, warnings(&f), "Re-enter password: ")
	expect_exact(t, invoke(&f, PASSWORD_LINE, "sync", "prune"), 11, "Prune requires --provider=bws.")
	expect(t, invoke(&f, PASSWORD_LINE, "sync", "push", "--provider=bws"), 11, "BWS access token is required")
	testing.expect(t, !strings.contains(warnings(&f), "Using sync provider"))
	expect_exact(t, invoke(&f, PASSWORD_LINE, "sync", "push", "--provider=iroh", "--to=laptop"), 11, NO_PEER)
	testing.expect(t, !strings.contains(warnings(&f), "Using sync provider"))
}

@(test)
iroh_help_and_refused_options :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f, true) do return
	for c in ([?]struct { leaf, flag, description, help, time_help: string }{
		{"push", "--to", "allowed device that receives the send (iroh)",
			"      --to string                     allowed device that receives the send (iroh)\n",
			"      --timeout duration              how long to wait for the device (iroh) (default 10m0s)\n"},
		{"pull", "--from", "ticket printed by the sending device (iroh)",
			"      --from string                   ticket printed by the sending device (iroh)\n",
			"      --timeout duration              how long to try to reach the sender (iroh) (default 1m0s)\n"},
	}) {
		expect_exact(t, invoke(&f, "", "sync", c.leaf, "--help"), 0, "")
		testing.expect(t, strings.contains(out(&f), c.help))
		testing.expect(t, strings.contains(out(&f), c.time_help))
		testing.expect(t, strings.contains(out(&f), "sync provider (bws|iroh; default: sync.provider or the only configured one)\n"))
		expect_exact(t, invoke(&f, "", "__complete", "sync", c.leaf, c.flag), 0, "")
		testing.expect(t, strings.contains(out(&f), fmt.tprintf("%s\t%s\n", c.flag, c.description)))
	}
	for c in ([?]struct { args: []string, code: int, text: string }{
		{{"sync", "push", "--provider=bws", "--to=x"}, 11, "--to does not apply to --provider=bws."},
		{{"sync", "push", "--provider=bws", "--timeout=0s"}, 11, "--timeout does not apply to --provider=bws."},
		{{"sync", "pull", "--provider=iroh", "--project-id=x"}, 11, "--project-id does not apply to --provider=iroh."},
		{{"sync", "pull", "--provider=iroh"}, 11, "sync pull --provider=iroh requires --from TICKET."},
		{{"sync", "push", "--provider=iroh"}, 11, "sync push --provider=iroh requires --to NAME."},
		{{"sync", "push", "--provider=iroh", `--to=lap"top`}, 11,
			`Peer name must be 1 to 64 letters, digits, ".", "_" or "-" and start with a letter or digit.`},
		{{"sync", "push", "--provider=iroh", "--to=laptop", "--timeout=0s"}, 11, "--timeout must be between 1s and 1h."},
		{{"sync", "prune", "--provider=iroh"}, 11, "Prune requires --provider=bws."},
		{{"doctor", "--provider=iroh"}, 11, "Doctor provider mode requires --provider=bws."},
		{{"sync", "status", "--to=x"}, 1, "unknown flag: --to"},
		{{"sync", "push", "--timeout=5"}, 11, `Invalid sync push flag: invalid argument "5" for "--timeout" flag: time: missing unit in duration "5"`},
	}) {
		expect_exact(t, invoke(&f, "", ..c.args), c.code, c.text)
		testing.expect(t, !f.input.fired)
	}
	expect_exact(t, invoke(&f, "", "config", "set", "sync.provider", "iroh"), 0, "")
	expect_exact(t, invoke(&f, PASSWORD_LINE, "sync", "push", "--to", "laptop", "--timeout=0s"), 11,
		"--timeout must be between 1s and 1h.")
	testing.expect(t, f.input.fired)
	testing.expect_value(t, warnings(&f), "Re-enter password: ")

	for c in ([?]struct { name, value: string }{
		{"force", "false"}, {"on-conflict", "fail"}, {"resolve", "id=skip"}, {"delete", "auto"},
		{"yes", "false"}, {"resume", "auto"}, {"max-retries", "5"}, {"retry-max-delay", "30s"},
	}) {
		flag := fmt.tprintf("--%s=%s", c.name, c.value)
		message := fmt.tprintf("--%s does not apply to --provider=iroh.", c.name)
		expect_exact(t, invoke(&f, "", "sync", "push", "--provider=iroh", "--to=laptop", flag), 11, message)
		testing.expect(t, !f.input.fired)
		expect_exact(t, invoke(&f, PASSWORD_LINE, "sync", "push", "--to=laptop", flag), 11, message)
		testing.expect(t, f.input.fired)
		testing.expect_value(t, warnings(&f), "Re-enter password: ")
	}
}

@(test)
production_push_provider_separation :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f, true, "KINKO_BWS_ACCESS_TOKEN=" + fake.TOKEN,
		"KINKO_BWS_SERVER_URL=https://example.invalid", "KINKO_BWS_PROJECT_ID=fixture-project") {
		return
	}

	a := context.allocator
	bin := subpath(f.bench.root, "bin")
	if !testing.expect_value(t, os.make_directory(bin), nil) do return
	paths, err := fake.fake_bws_paths(bin, a)
	if !expect(t, err, 0) do return
	defer fake.destroy_paths(&paths, a)
	bin_var, bin_err := strings.concatenate({"KINKO_BWS_BIN=", paths.remote}, a)
	if !testing.expect(t, bin_err == nil) do return
	defer delete(bin_var, a)
	env := &f.bench.rt.env
	previous := env.vars
	vars, vars_err := make([]string, len(previous) + 1, a)
	if !testing.expect(t, vars_err == nil) do return
	defer delete(vars, a)
	copy(vars, previous)
	vars[len(previous)] = bin_var
	env.vars = vars
	defer env.vars = previous

	if !expect(t, invoke(&f, "", "config", "set", "sync.iroh.relay", "loopback"), 0) do return
	if !expect(t, invoke(&f, "", "peer", "allow", "laptop", PEER_ID), 0) do return
	if !expect(t, invoke(&f, "", "set", "--shared", "PROVIDER_FIXTURE=fixture-value"), 0) do return

	// The test executable's installation has no helper. iroh must reach
	// helper lookup without running the configured fake BWS.
	expect_exact(t, invoke(&f, PASSWORD_LINE, "sync", "push", "--provider=iroh", "--to=laptop"), 16,
		"The helper program kinko-iroh was not found.")
	testing.expect(t, !os.exists(paths.call_log))

	// The same installation can still plan a BWS push using the fake.
	if !expect(t, invoke(&f, PASSWORD_LINE, "sync", "push", "--provider=bws", "--dry-run"), 0) do return
	testing.expect(t, strings.contains(out(&f), "create"))
	calls, read_err := storage.read_file(nil, paths.call_log, a)
	defer delete(calls, a)
	if !expect(t, read_err, 0) do return
	testing.expect(t, len(calls) > 0)
}

@(test)
direction_records_each_given_flag :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) do return
	f.services.sync_direction = proc(h: ^sync_run.Host, o: sync_run.Direction_Options) -> fault.Error {
		return fault.fail(11, fmt.tprintf("%d", transmute(u8)o.given), "", .Invalid)
	}
	flags := [sync_run.Given]string{
		.Force = "--force=false", .On_Conflict = "--on-conflict=fail", .Resolve = "--resolve=id=skip",
		.Delete = "--delete=auto", .Yes = "--yes=false", .Resume = "--resume=auto",
		.Max_Retries = "--max-retries=5", .Retry_Max_Delay = "--retry-max-delay=30s",
	}
	for leaf in ([?]string{"push", "pull"}) {
		expect_exact(t, invoke(&f, "", "sync", leaf), 11, "0")
		for option in sync_run.Given {
			expect_exact(t, invoke(&f, "", "sync", leaf, flags[option]), 11, fmt.tprintf("%d", u8(1) << u8(option)))
		}
		all: [10]string
		all[0], all[1] = "sync", leaf
		for option in sync_run.Given do all[2 + int(option)] = flags[option]
		expect_exact(t, invoke(&f, "", ..all[:]), 11, "255")
	}
}

@(test)
iroh_pull_refusals_before_and_after_authentication :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f, true) do return
	expect_exact(t, invoke(&f, "", "config", "set", "sync.provider", "iroh"), 0, "")
	ticket := "--from=" + FIXTURE_TICKET
	for c in ([?]struct { flag, text: string }{
		{"--delete=auto", "--delete does not apply to --provider=iroh."},
		{"--yes=false", "--yes does not apply to --provider=iroh."},
		{"--resume=auto", "--resume does not apply to --provider=iroh."},
		{"--max-retries=5", "--max-retries does not apply to --provider=iroh."},
		{"--retry-max-delay=30s", "--retry-max-delay does not apply to --provider=iroh."},
		{"--on-conflict=local", "local does not apply to --provider=iroh. Use skip to keep the local value."},
		{"--resolve=id=delete-local", "delete-local does not apply to --provider=iroh. Use skip to keep the local value."},
		{"--resolve=id=delete-remote", "delete-remote does not apply to --provider=iroh. Use skip to keep the local value."},
	}) {
		expect_exact(t, invoke(&f, "", "sync", "pull", "--provider=iroh", ticket, c.flag), 11, c.text)
		testing.expect(t, !f.input.fired)
		expect_exact(t, invoke(&f, PASSWORD_LINE, "sync", "pull", ticket, c.flag), 11, c.text)
		testing.expect(t, f.input.fired)
		testing.expect_value(t, warnings(&f), "Re-enter password: ")
	}
}
