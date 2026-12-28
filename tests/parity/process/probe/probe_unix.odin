#+build darwin, linux
package main

import "core:fmt"
import "core:sys/posix"
import "core:time"

import "../../../../src/process"

open_fds :: proc() -> bit_set[0..=127; u128] {
	fds: bit_set[0..=127; u128]
	for fd in 0..<128 {
		if posix.fcntl(posix.FD(fd), .GETFD) != -1 do fds += {fd}
	}
	return fds
}

closed_streams :: proc(helper: string, mask: int) -> int {
	for fd in 0..<3 {
		if mask & (1 << uint(fd)) != 0 do posix.close(posix.FD(fd))
	}
	before := open_fds()
	a := context.temp_allocator
	request := process.Request{
		path = helper, argv = {helper, "streams", "4", "3", "0"},
		timeout_ns = 5_000_000_000, stdout_limit = 4,
	}
	result := process.run_captured(nil, request, a, a)
	if result.failure != .None || result.code != 0 || string(result.stdout) != "oooo" || string(result.stderr) != "eee" do return 3
	if open_fds() != before do return 4
	request.stdout_limit = 3
	result = process.run_captured(nil, request, a, a)
	if result.failure != .Too_Large || open_fds() != before do return 9
	status: i32
	reaped_before := posix.waitpid(-1, &status, {.NOHANG})
	if reaped_before != -1 || posix.errno() != .ECHILD {
		if mask & 4 == 0 do fmt.eprintfln("unexpected waitpid result before failed spawn: pid=%d", reaped_before)
		return 8
	}
	request.path = "no-such-kinko-test-program"
	result = process.run_captured(nil, request, a, a)
	if result.failure != .Start do return 5
	if open_fds() != before do return 6
	// Darwin can briefly report 0 while the kernel discards a failed
	// spawn. The child must become absent without returning a waitable PID.
	for _ in 0..<1000 {
		reaped := posix.waitpid(-1, &status, {.NOHANG})
		err := posix.errno()
		if reaped < 0 && err == .ECHILD do return 0
		if reaped != 0 {
			if mask & 4 == 0 do fmt.eprintfln("unexpected waitpid result: pid=%d status=%x errno=%v", reaped, status, err)
			return 7
		}
		time.sleep(time.Millisecond)
	}
	return 10
}
