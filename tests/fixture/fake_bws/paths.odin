package fake_bws

import "core:mem"
import "core:os"
import "core:strings"
import "../../../src/fault"
import "../../../src/storage"

TOKEN :: "fixture-kinko-token"
Paths :: struct {
	success, stateful, garbage, nonzero, slow, remote, partial, partial_delete: string,
	journal, call_log, remote_data, state_data, mode: string,
}

// The caller owns dir and its contents. The returned strings use allocator.
fake_bws_paths :: proc(dir: string, allocator: mem.Allocator, remote_payload := "[]") -> (Paths, fault.Error) {
	binary := os.get_env("KINKO_TEST_FAKE_BWS", allocator)
	defer delete(binary, allocator)
	if binary == "" do return {}, fault.fixed(1, "KINKO_TEST_FAKE_BWS is not set")
	paths: Paths
	fields := [?]^string{&paths.success, &paths.stateful, &paths.garbage, &paths.nonzero, &paths.slow, &paths.remote, &paths.partial, &paths.partial_delete,
		&paths.journal, &paths.call_log, &paths.remote_data, &paths.state_data, &paths.mode}
	names := [?]string{"stub-success", "stub-stateful", "stub-garbage", "stub-nonzero", "stub-slow", "stub-remote", "stub-partial", "stub-partial-delete",
		"mutations.log", "calls.log", "remote.json", "state.json", "mode"}
	ok := false
	defer if !ok do destroy_paths(&paths, allocator)
	for name, i in names {
		path, ae := storage.join_path(dir, name, allocator)
		if ae != nil do return {}, fault.out_of_memory()
		when ODIN_OS == .Windows {
			if i < 8 {
				defer delete(path, allocator)
				full, fe := strings.concatenate({path, ".exe"}, allocator)
				if fe != nil do return {}, fault.out_of_memory()
				fields[i]^ = full
			} else {
				fields[i]^ = path
			}
		} else {
			fields[i]^ = path
		}
	}
	for field, i in fields[:8] {
		e: os.Error
		when ODIN_OS == .Windows {
			e = os.copy_file(field^, binary) if i == 0 else os.link(paths.success, field^)
		} else {
			_ = i
			e = os.symlink(binary, field^)
		}
		if e != nil do return {}, fault.fixed(1, "could not create fake BWS executable alias")
	}
	e := storage.write_private(nil, paths.remote_data, transmute([]byte)remote_payload, allocator)
	if e.kind != .None do return {}, e
	ok = true
	return paths, {}
}

destroy_paths :: proc(p: ^Paths, allocator: mem.Allocator) {
	for path in ([?]string{p.success, p.stateful, p.garbage, p.nonzero, p.slow, p.remote, p.partial, p.partial_delete,
		p.journal, p.call_log, p.remote_data, p.state_data, p.mode}) {
		delete(path, allocator)
	}
	p^ = {}
}

assert_no_fixture_leak :: proc(output: string) -> bool {
	for marker in ([?]string{TOKEN, "fixture-parent-token", "fixture-shared", "fixture-local", "fixture-second", "fixture-remote", "fixture-updated", "fixture-divergent"}) {
		if strings.contains(output, marker) do return false
	}
	return true
}
