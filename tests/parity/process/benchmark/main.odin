package main

import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:time"

import "../../../../src/bws"
import "../../../../src/fault"
import "../../../../src/process"
import "../../../../src/secret"

RECORDS :: 20_000
FIXTURE_BYTES :: 22_777_781

main :: proc() {
	args := os.args
	if len(args) == 2 && args[1] == "env" {
		for mode in ([3]string{"unique", "inherited", "folded"}) {
			if !bench_env(mode) do os.exit(1)
		}
		return
	}
	if len(args) != 3 do os.exit(2)
	if args[1] == "emit" {
		if !emit(args[2]) do os.exit(1)
		return
	}
	if args[1] != "capture" && args[1] != "decode" && args[1] != "combined" do os.exit(2)
	if !bench_capture(args[1], args[2]) do os.exit(1)
}

Env_Input :: struct {
	pairs: []process.Env_Pair,
	inherited: []string,
	expected: int,
}

prepare_env :: proc(mode: string, count: int, input_a: mem.Allocator) -> (Env_Input, bool) {
	pairs, pair_err := make([]process.Env_Pair, count, input_a)
	if pair_err != nil do return {}, false
	inherited: []string
	if mode == "inherited" {
		list, list_err := make([]string, count, input_a)
		if list_err != nil do return {}, false
		inherited = list
		for &entry, i in inherited do entry = fmt.aprintf("KEY_%05d=inherited", i, allocator = input_a)
	}
	for &pair, i in pairs {
		key := fmt.aprintf("KEY_%05d", i, allocator = input_a)
		if mode == "folded" && i >= count / 2 {
			key = fmt.aprintf("key_%05d", i - count / 2, allocator = input_a)
		}
		pair = {key, "selected"}
	}
	expected := count / 2 + 1 if mode == "folded" else count
	return {pairs, inherited, expected}, true
}

bench_env :: proc(mode: string) -> bool {
	a := context.allocator
	input: secret.Arena
	secret.arena_init(&input, a)
	defer secret.arena_destroy(&input)
	input_a := secret.arena_allocator(&input)
	counts := [?]int{1_000, 2_500, 5_000, 10_000}
	inputs: [len(counts)]Env_Input
	for count, i in counts {
		prepared, ok := prepare_env(mode, count, input_a)
		if !ok do return false
		inputs[i] = prepared
	}
	samples: [len(counts)][11]i64
	// Warm up every size and interleave measurements to limit core scheduling bias.
	for sample := -1; sample < len(samples[0]); sample += 1 {
		for offset in 0..<len(counts) {
			i := (sample + 1 + offset) % len(counts)
			prepared := inputs[i]
			arena: secret.Arena
			secret.arena_init(&arena, a)
			defer secret.arena_destroy(&arena)
			start := time.tick_now()
			env, err := process.merge_env(prepared.inherited, prepared.pairs, mode == "folded",
				secret.arena_allocator(&arena))
			elapsed := i64(time.tick_since(start))
			defer fault.destroy(&err)
			if err.kind != .None || len(env) != prepared.expected do return false
			if sample >= 0 do samples[i][sample] = elapsed
		}
	}
	for count, i in counts {
		slice.sort(samples[i][:])
		fmt.printf("%s %d %.3f ms\n", mode, count, f64(samples[i][len(samples[i]) / 2]) / 1_000_000)
	}
	return true
}

bench_capture :: proc(mode, path: string) -> bool {
	a := context.allocator
	arena: secret.Arena
	secret.arena_init(&arena, a)
	defer secret.arena_destroy(&arena)
	backing := secret.arena_allocator(&arena)
	start := time.tick_now()
	data: []byte
	if mode == "decode" {
		bytes, err := os.read_entire_file(path, backing)
		if err != nil do return false
		data = bytes
	} else {
		exe := os.args[0]
		result := process.run_captured(nil, {path = exe, argv = {exe, "emit", path},
			timeout_ns = 30_000_000_000, stdout_limit = FIXTURE_BYTES}, backing, backing)
		if result.failure != .None || result.code != 0 {
			fmt.eprintln(result.text)
			return false
		}
		data = result.stdout
	}
	if len(data) != FIXTURE_BYTES do return false
	if mode != "capture" {
		rows, err := bws.decode_records(data, .List, "project", "", {}, backing, a)
		defer fault.destroy(&err.err)
		if err.err.kind != .None {
			fmt.eprintln(err.err.text)
			return false
		}
		if len(rows) != RECORDS || rows[RECORDS - 1].id != "19999" || len(rows[0].value) != 1024 do return false
	}
	fmt.printf("%s %d bytes %.3f ms\n", mode, len(data), f64(i64(time.tick_since(start))) / 1_000_000)
	return true
}

emit :: proc(path: string) -> bool {
	f, err := os.open(path)
	if err != nil do return false
	defer os.close(f)
	buffer: [16 << 10]byte
	for {
		n, read_err := os.read(f, buffer[:])
		remaining := buffer[:n]
		for len(remaining) > 0 {
			written, write_err := os.write(os.stdout, remaining)
			if write_err != nil || written <= 0 do return false
			remaining = remaining[written:]
		}
		if read_err == .EOF do return true
		if read_err != nil || n == 0 do return false
	}
}
