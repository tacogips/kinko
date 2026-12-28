package main

import "core:os"
import "core:strconv"
import "core:strings"

import "../../../../src/app"
import "../../../../src/fault"

main :: proc() {
	if len(os.args) < 2 do os.exit(2)
	switch os.args[1] {
	case "read":
		in_ := app.Input{file = os.stdin, name = "/dev/stdin"}
		defer app.destroy_input(&in_)
		out := app.Output{file = os.stdout, name = "/dev/stdout"}
		buffer: [4096]byte
		for {
			n, err := app.read(&in_, buffer[:])
			if err.kind != .None do fail(err)
			if n == 0 do break
			if error := app.write(&out, buffer[:n]); error.kind != .None do fail(error)
		}
	case "write":
		if len(os.args) != 5 do os.exit(2)
		fd, fd_ok := strconv.parse_int(os.args[2], 10)
		n, n_ok := strconv.parse_int(os.args[4], 10)
		if !fd_ok || !n_ok || n < 0 || n > 1 << 20 do os.exit(2)
		when ODIN_OS != .Windows do prepare_signal(os.args[3])
		out := app.Output{file = os.stdout, name = "/dev/stdout"}
		owned := false
		if fd == 2 {
			out = {file = os.stderr, name = "/dev/stderr"}
		} else if fd != 1 {
			reader, writer, pipe_err := os.pipe()
			if pipe_err != nil do os.exit(2)
			if os.close(reader) != nil do os.exit(2)
			out = {file = writer, name = "other"}
			owned = true
		}
		defer if owned do os.close(out.file)
		bytes, alloc_err := make([]byte, n, context.allocator)
		if alloc_err != nil do os.exit(2)
		defer delete(bytes, context.allocator)
		for i in 0..<n do bytes[i] = 'x'
		if os.args[3] == "quiet" {
			app.write_quiet(&out, bytes)
		} else if err := app.write(&out, bytes); err.kind != .None {
			fail(err)
		}
	case:
		os.exit(2)
	}
}

fail :: proc(err: fault.Error) -> ! {
	message, alloc_err := strings.concatenate({err.text, "\n"}, context.allocator)
	if alloc_err == nil {
		os.write(os.stderr, transmute([]byte)message)
		delete(message, context.allocator)
	}
	owned := err
	fault.destroy(&owned)
	os.exit(1)
}
