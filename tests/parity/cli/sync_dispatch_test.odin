package parity_cli

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"

import "../../../src/cli"
import "../../../src/fault"
import "../../../src/provider"
import sync_run "../../../src/sync/run"
import fake "../../fixture/fake_bws"

@(test)
sync_help_and_preflight :: proc(t: ^testing.T) {
	// T48:11, :49, :67 and T55:157.
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) do return
	expect(t, invoke(&f, "", "sync", "--help"), 0)
	for leaf in ([?]string{"push", "pull", "bootstrap", "status", "reset", "reconcile", "prune"}) {
		testing.expect(t, strings.contains(out(&f), leaf))
	}
	for leaf in ([?]string{"push", "pull", "bootstrap", "status", "reset", "reconcile", "prune"}) {
		expect(t, invoke(&f, "", "sync", leaf, "--help"), 0)
		for name in ([?]string{"--provider", "--select-profile", "--select-path", "--select-key",
			"--exclude-profile", "--exclude-path", "--exclude-key", "--shared", "--map-path",
			"--bws-config-file", "--bws-profile", "--bws-server-url", "--bws-transport",
			"--max-retries", "--resume", "--progress"}) {
			testing.expectf(t, strings.contains(out(&f), name), "sync %s help missing %s", leaf, name)
		}
		if leaf == "push" || leaf == "pull" {
			for name in ([?]string{"--dry-run", "--project-id", "--json", "make the command direction authoritative on conflicts"}) {
				testing.expect(t, strings.contains(out(&f), name))
			}
			expect(t, invoke(&f, "", "sync", leaf, "--prune"), 11, "unknown flag: --prune")
		}
	}
	for c in ([?]struct { args: []string, message: string }{
		{{"sync", "status", "--online", "--provider=other"}, "Online status requires --provider=bws."},
		{{"sync", "status", "--provider=other"}, "Online status requires --provider=bws."},
		{{"sync", "bootstrap", "--provider=bws", "--from-machine-id=bad"}, "Bootstrap requires --provider=bws and a valid --from-machine-id."},
		{{"sync", "prune", "--provider=other"}, "Prune requires --provider=bws."},
		{{"sync", "reconcile", "--provider=other"}, "Reconcile requires --provider=bws."},
		{{"sync", "reset", "--provider=other"}, "Reset supports only --provider=bws."},
		{{"doctor", "--online"}, "Doctor provider flags require --provider=bws."},
		{{"sync", "push", "--provider=bws", "extra"}, "does not accept positional arguments"},
		{{"sync", "push", "--provider=bws", "--unknown-sync-flag"}, "unknown flag: --unknown-sync-flag"},
		{{"sync", "push", "--provider=other"}, "Completion sync requires --provider=bws or --provider=iroh."},
		{{"sync", "push", "--force", "--on-conflict=remote"}, "cannot be combined"},
		{{"sync", "pull", "--select-key=", "--bws-transport=bad"}, "Invalid sync options."},
	}) {
		expect(t, invoke(&f, "", ..c.args), 11, c.message)
		testing.expect(t, !f.input.fired)
	}
}

@(test)
direction_forwarding :: proc(t: ^testing.T) {
	// T48:78, :107, :133. The hook checks the views before their arena ends.
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) do return
	f.services.sync_direction = proc(h: ^sync_run.Host, o: sync_run.Direction_Options) -> fault.Error {
		if o.provider != "bws" || o.policy != .Fail || h.backing.procedure == context.allocator.procedure {
			return fault.fixed(1, "bad forwarded host or policy")
		}
		if o.dry_run {
			if o.operation != .Pull || !o.json || !o.yes || len(o.selector.include_keys) != 1 ||
				o.selector.include_keys[0] != "ONLY" || o.progress != .None ||
				len(o.path_maps) != 1 || o.retry.retries != 2 || o.resume != .Never || o.delete_mode != .Keep {
				return fault.fixed(1, "bad forwarded pull options")
			}
		} else if o.retry != sync_run.DEFAULT_RETRY || !o.selector.is_default {
			return fault.fixed(1, "bad default direction options")
		}
		legacy := o.progress == .Plain
		transport, acknowledged: provider.Option
		for arg in o.args {
			switch arg.name {
			case "bws-transport": transport = arg
			case "allow-secret-argv": acknowledged = arg
			}
		}
		if transport.value != ("cli-legacy" if legacy else "auto") || transport.changed != legacy ||
			acknowledged.value != ("true" if legacy else "false") || acknowledged.changed != legacy {
			return fault.fixed(1, "bad forwarded transport")
		}
		return {}
	}
	for direction in ([?]string{"push", "pull"}) {
		expect(t, invoke(&f, "", "sync", direction, "--provider=bws"), 0)
	}
	expect(t, invoke(&f, "", "sync", "push", "--provider=bws", "--bws-transport=cli-legacy", "--allow-secret-argv", "--progress=plain"), 0)
	expect(t, invoke(&f, "", "sync", "pull", "--provider=bws", "--dry-run", "--json", "-y",
		"--select-key=ONLY", "--progress=none", "--map-path=anchor=/tmp", "--max-retries=2", "--resume=never", "--delete=keep"), 0)
	err := invoke(&f, "", "sync", "push", "--provider=bws", "--bws-transport=cli-legacy")
	defer fault.destroy(&err)
	testing.expect_value(t, fault.exit_status(err), 11)
	testing.expect_value(t, err.text, "Invalid sync options.")
	testing.expect_value(t, err.kind, fault.Kind.Secure_Mutation_Unavailable)
}

@(private)
configured_peer :: proc(_: ^provider.Settings) -> bool { return true }

@(private)
open_peer :: proc(_: ^provider.Settings, _: provider.Purpose, _: mem.Allocator) -> (provider.Provider, provider.Fault) {
	return {}, {err = fault.fixed(16, "synthetic provider selected")}
}

@(test)
provider_selection_through_dispatch :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f, true) do return
	table := [2]provider.Descriptor{cli.PROVIDERS[0], {
		name = "peer", label = "Peer", flags = {"select-profile"}, leaves = {.Push, .Pull},
		configured = configured_peer, open = open_peer,
	}}
	f.services.providers = table[:1]
	for leaf in ([?]string{"push", "status"}) {
		args := [?]string{"sync", leaf, "--online"} if leaf == "status" else [?]string{"sync", leaf, "--dry-run"}
		expect(t, invoke(&f, PASSWORD_LINE, ..args[:]), 11, "No sync provider selected. Use --provider or set sync.provider; choices: bws.")
	}
	f.services.providers = table[:]
	expect(t, invoke(&f, "", "sync", "push", "--help"), 0)
	testing.expect(t, strings.contains(out(&f), "bws|peer"))
	expect(t, invoke(&f, "", "__complete", "sync", "push", "--prov"), 0)
	testing.expect(t, strings.contains(out(&f), "bws|peer"))
	expect(t, invoke(&f, "", "sync", "status", "--help"), 0)
	testing.expect(t, !strings.contains(out(&f), "bws|peer"))
	expect(t, invoke(&f, "", "doctor", "--provider=peer"), 11, "Doctor provider mode requires --provider=bws.")
	expect(t, invoke(&f, "", "doctor", "--provider=peer", "--json"), 11, "Doctor provider flags require --provider=bws.")
	expect(t, invoke(&f, PASSWORD_LINE, "sync", "push", "--dry-run"), 16, "synthetic provider selected")
	testing.expect_value(t, warnings(&f), "Re-enter password: Using sync provider peer, the only one configured.\n")
	expect(t, invoke(&f, PASSWORD_LINE, "sync", "prune"), 11, "Prune requires --provider=bws.")
	testing.expect(t, !strings.contains(warnings(&f), "Using sync provider"))
	expect(t, invoke(&f, "", "config", "set", "sync.bws.project-id", "synthetic-project"), 0)
	expect(t, invoke(&f, PASSWORD_LINE, "sync", "prune"), 11, "choices: bws.")
	expect(t, invoke(&f, "", "config", "set", "sync.provider", "missing"), 0)
	expect(t, invoke(&f, PASSWORD_LINE, "sync", "push"), 11, "Unsupported sync provider \"missing\" in sync.provider; choices: bws, peer.")
	expect(t, invoke(&f, "", "config", "set", "sync.provider", " peer "), 0)
	expect(t, invoke(&f, PASSWORD_LINE, "sync", "push"), 16, "synthetic provider selected")
	testing.expect(t, !strings.contains(warnings(&f), "Using sync provider"))
	expect(t, invoke(&f, PASSWORD_LINE, "sync", "push", "--provider=bws"), 11, "BWS")
	testing.expect(t, !strings.contains(warnings(&f), "Using sync provider"))
	expect(t, invoke(&f, PASSWORD_LINE, "sync", "push", "--provider=peer"), 16, "synthetic provider selected")
	testing.expect(t, !strings.contains(warnings(&f), "Using sync provider"))
	for leaf in ([?]string{"push", "pull", "bootstrap", "status", "reset", "reconcile", "prune"}) {
		args := [?]string{"sync", leaf, "--provider=bws", "--select-profile=default", "--from-machine-id=0000000000000001"}
		words := args[:] if leaf == "bootstrap" else args[:4]
		expect(t, invoke(&f, "", ..words), 11, "--select-profile does not apply to --provider=bws.")
		testing.expect(t, !f.input.fired)
	}
	// Omitting --provider keeps both commands offline, even with a stored
	// provider that would not own these flags or support these leaves.
	for leaf in ([?]string{"status", "reset"}) {
		expect(t, invoke(&f, PASSWORD_LINE, "sync", leaf, "--select-profile=default", "--json"), 0)
		testing.expect(t, strings.has_prefix(out(&f), "{"))
		testing.expect(t, !strings.contains(warnings(&f), "Using sync provider"))
	}
	for row in table {
		for name in row.flags {
			owners := 0
			for candidate in table {
				for flag in candidate.flags do if flag == name do owners += 1
			}
			testing.expect_value(t, owners, 1)
			expect(t, invoke(&f, "", "sync", "push", "--help"), 0)
			testing.expect(t, strings.contains(out(&f), fmt.tprintf("--%s", name)))
		}
	}
}

@(test)
direction_checks_provider_after_bootstrap_preflight :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f) do return
	if !put(t, &f, f.bench.rt.opts.config_path, "unsupported=1\n") do return
	expect(t, invoke(&f, "", "sync", "push", "--provider=other"), 1, "unsupported")
	expect(t, invoke(&f, "", "sync", "pull", "--provider=other"), 1, "unsupported")
	expect(t, invoke(&f, "", "sync", "status", "--provider=other"), 11, "Online status requires --provider=bws.")
	expect(t, invoke(&f, "", "sync", "push", "--provider=other", "--progress=bad"), 11, "Invalid sync options.")
	expect(t, invoke(&f, "", "doctor", "--provider=other", "--profile= "), 1, "--profile must not be empty")
	expect(t, invoke(&f, "", "doctor", "--provider=other", "--profile= ", "--json"), 11, "Doctor provider flags require --provider=bws.")
}

@(test)
configured_bws_runs_online_status :: proc(t: ^testing.T) {
	f: Fixture
	defer destroy(&f)
	if !setup(t, &f, true) do return
	bin := subpath(f.bench.root, "bin")
	if !testing.expect_value(t, os.make_directory(bin), nil) do return
	a := context.allocator
	paths, err := fake.fake_bws_paths(bin, a)
	if !expect(t, err, 0) do return
	defer fake.destroy_paths(&paths, a)

	rt := &f.bench.rt
	vars := rt.env.vars
	static_vars := [?]string{
		fmt.tprintf("KINKO_BWS_BIN=%s", paths.remote),
		"KINKO_BWS_ACCESS_TOKEN=" + fake.TOKEN,
		"KINKO_BWS_SERVER_URL=https://example.invalid",
		"KINKO_BWS_PROJECT_ID=fixture-project",
	}
	env := make([]string, len(vars) + len(static_vars), a) or_else nil
	if !testing.expect(t, env != nil) do return
	defer delete(env, a)
	copy(env, vars)
	copy(env[len(vars):], static_vars[:])
	rt.env.vars = env
	defer rt.env.vars = vars
	if expect(t, invoke(&f, PASSWORD_LINE, "sync", "status", "--online", "--json"), 0) {
		testing.expect(t, strings.contains(warnings(&f), "Using sync provider bws, the only one configured."))
		testing.expect(t, strings.contains(out(&f), "\"drift\""))
		testing.expect(t, os.exists(paths.call_log))
	}
	if expect(t, invoke(&f, PASSWORD_LINE, "sync", "status", "--online", "--json", "--provider=bws"), 0) {
		testing.expect(t, !strings.contains(warnings(&f), "Using sync provider"))
	}
}
