package fixture

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"

import "../../src/app"
import "../../src/secret"

Bench :: struct {
	rt: app.Runtime,
	root: string,
	stdout, stderr: strings.Builder,
	owner: ^Bench_Owner,
}

@(private)
Bench_Owner :: struct {
	root: string,
	backing: mem.Allocator,
	arena: secret.Arena,
	input: Script,
}

@(private)
destroy_bench :: proc(data: rawptr) {
	owner := (^Bench_Owner)(data)
	if owner.root != "" do os.remove_all(owner.root)
	backing := owner.backing
	secret.arena_destroy(&owner.arena)
	free(owner, backing)
}

// b and the passed strings must remain valid for the duration of the test.
make_runtime :: proc(t: ^testing.T, b: ^Bench, vars: ..string) {
	owner, owner_err := new(Bench_Owner, context.allocator)
	testing.expect(t, owner_err == nil)
	if owner_err != nil do return
	owner.backing = context.allocator
	secret.arena_init(&owner.arena, owner.backing)
	testing.cleanup(t, destroy_bench, owner)
	allocator := secret.arena_allocator(&owner.arena)
	root, err := os.make_directory_temp("", "kinko-fixture-*", allocator)
	testing.expect(t, err == nil)
	if err != nil do return
	owner.root = root
	work, data, config, home: string
	suffixes := [4]string{"/work", "/data", "/bootstrap.toml", "/home"}
	for suffix, index in suffixes {
		path, path_err := strings.concatenate({root, suffix}, allocator)
		testing.expect(t, path_err == nil)
		if path_err != nil do return
		switch index {
		case 0: work = path
		case 1: data = path
		case 2: config = path
		case 3: home = path
		}
	}
	directories := [2]string{work, home}
	for path in directories {
		dir_err := os.make_directory(path)
		testing.expect(t, dir_err == nil)
		if dir_err != nil do return
	}
	b^ = {root = root, owner = owner}
	b.stdout.buf.allocator = allocator
	b.stderr.buf.allocator = allocator
	b.rt.stdout.stream = strings.to_stream(&b.stdout)
	b.rt.stderr.stream = strings.to_stream(&b.stderr)
	b.rt.env.cwd = work
	b.rt.opts.data_dir = data
	b.rt.opts.config_path = config
	b.rt.opts.data_dir_explicit = true
	script_input(&owner.input, &b.rt.stdin)

	// Put HOME and PWD first so callers can omit the data and config overrides.
	keys := [?]string{"HOME=", "PWD=", "KINKO_DATA_DIR=", "KINKO_CONFIG="}
	paths := [len(keys)]string{home, work, data, config}
	snapshot, snapshot_err := make([]string, len(keys) + len(vars), allocator)
	testing.expect(t, snapshot_err == nil)
	if snapshot_err != nil do return
	for key, i in keys {
		entry, alloc_err := strings.concatenate({key, paths[i]}, allocator)
		testing.expect(t, alloc_err == nil)
		if alloc_err != nil do return
		snapshot[i] = entry
	}
	copy(snapshot[len(keys):], vars)
	b.rt.env.vars = snapshot
}
