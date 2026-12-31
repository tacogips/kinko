package vaults

import "core:mem"
import "core:strings"
import "core:testing"
import "../../../src/fault"
import "../../../src/storage"
import "../../../src/vault"

Fake_System :: struct {
	now, pid: i64,
	gone: map[i64]bool,
	random: []byte,
	fault: proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code,
	fault_data: rawptr,
	pauses: int,
	on_pause: proc(data: rawptr),
	host: string,
	random_offset: int,
	entropy_failure: bool,
}

// The real system without the wait for the disk. Replays check the order and
// the failures of a flush, and nothing survives them.
quick_system :: proc() -> storage.System {
	sys := storage.system()
	sys.flush = no_flush
	return sys
}

@(private)
no_flush :: proc(_: rawptr, _: storage.Handle) -> storage.Os_Code { return 0 }

fake_system :: proc(f: ^Fake_System) -> storage.System {
	return {
		flush = no_flush,
		data = f,
		random = proc(data: rawptr, out: []byte) -> bool {
			f := (^Fake_System)(data)
			if f.entropy_failure do return false
			if len(f.random) == 0 {
				real := storage.system()
				return real.random(real.data, out)
			}
			for &b in out {
				b = f.random[f.random_offset]
				f.random_offset = (f.random_offset+1) % len(f.random)
			}
			return true
		},
		now_unix_ns = proc(data: rawptr) -> i64 { return (^Fake_System)(data).now },
		pause = proc(data: rawptr, _: i64) {
			f := (^Fake_System)(data)
			f.pauses += 1
			if f.on_pause != nil do f.on_pause(f.fault_data)
		},
		process_id = proc(data: rawptr) -> i64 {
			pid := (^Fake_System)(data).pid
			return pid if pid != 0 else 1000
		},
		process_state = proc(data: rawptr, pid: i64) -> storage.Process_State {
			return .Gone if (^Fake_System)(data).gone[pid] else .Running
		},
		hostname = proc(data: rawptr, a: mem.Allocator) -> (string, fault.Error) {
			f := (^Fake_System)(data)
			host, ae := strings.clone(f.host if f.host != "" else "test-host", a)
			if ae != nil do return "", fault.out_of_memory()
			return host, {}
		},
		fault = proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
			f := (^Fake_System)(data)
			return f.fault(f.fault_data, step, path) if f.fault != nil else 0
		},
	}
}

make_vault :: proc(t: ^testing.T, sys: ^storage.System, data_dir, password: string) {
	a := context.allocator
	err := storage.ensure_layout(sys, data_dir, a)
	testing.expectf(t, err.kind == .None, "%s", err.text)
	if err.kind == .None {
		err = vault.init_vault(sys, data_dir, password, a, vault.CHEAP_KDF)
		testing.expectf(t, err.kind == .None, "%s", err.text)
	}
	fault.destroy(&err)
}
