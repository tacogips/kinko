#+test
package parity_iroh_transfer

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"

import "../../../src/iroh"
import peers "../../../src/iroh/peers"
import "../../../src/provider"
import "../../../src/session"
import "../../../src/storage"
import "../../../src/sync/run"
import "../../../src/vault"
import fixture "../../fixture"
import wire "../../fixture/iroh_link"
import engine "../../fixture/sync_engine"

@(test)
pull_without_peer_id_preserves_real_config_including_dry_run :: proc(t: ^testing.T) {
	a := context.allocator
	b: fixture.Bench
	fixture.make_runtime(t, &b)
	sys := storage.system()
	env := session.Env{sys = &sys}
	dir := b.rt.opts.data_dir
	check_error(t, engine.prepare_disk(&sys, dir, a), 0, "")
	path, path_err := storage.vault_path(dir, storage.CONFIG_FILE, a)
	if !testing.expect(t, path_err == nil) do return
	defer delete(path, a)

	c: Conversation
	init(&c, nil)
	defer cleanup(&c)
	ticket := the_ticket(t, &c.ticket)
	defer delete(ticket, a)
	row := [1]provider.Descriptor{iroh.DESCRIPTOR}
	row[0].open = proc(s: ^provider.Settings, _: provider.Purpose, a: mem.Allocator) -> (provider.Provider, provider.Fault) {
		return iroh.open_with(s, wire.starter((^wire.Script)(s.runner.data)), wire.SEND_ID, a)
	}
	host := run.Host{rt = &b.rt, env = &env, providers = row[:], backing = a, runner = {data = &c.link}}
	args := [1]provider.Option{{"from", ticket, true}}

	for present in ([2]bool{false, true}) {
		if present {
			s: run.Snapshot
			defer run.close_snapshot(&s)
			check_error(t, storage.acquire_mutation_lock(&sys, dir, &s.lock, a), 0, "")
			check_error(t, engine.load_disk(&sys, dir, &s, a), 0, "")
			if !testing.expect(t, vault.put_config(&s.config, peers.CONFIG_KEY, "") == nil) do return
			_, err := vault.save_config(&sys, dir, &s.dek, &s.config, a)
			check_error(t, err, 0, "")
		}
		before, be := os.read_entire_file(path, a)
		defer delete(before, a)
		if present && !testing.expect(t, be == nil) do return
		for dry in ([2]bool{false, true}) {
			input := fixture.Script{bytes = engine.PASSWORD + "\n"}
			fixture.script_input(&input, &b.rt.stdin)
			opts := run.Direction_Options{common = {provider = "iroh", args = args[:]}, operation = .Pull, dry_run = dry}
			check_error(t, run.sync_direction(&host, opts), 11, MISSING_ID)
			after, ae := os.read_entire_file(path, a)
			defer delete(after, a)
			testing.expect(t, ae == be && string(before) == string(after))
			testing.expect(t, c.link.starts == 0 && strings.to_string(b.stdout) == "")
			testing.expect(t, !strings.contains(strings.to_string(b.stderr), ticket))
		}
	}
}
