package main

import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"

main :: proc() {
	args := os.args
	if len(args) < 2 do os.exit(2)
	perm := os.Permissions{.Read_User, .Write_User}
	a := context.temp_allocator
	switch args[1] {
	case "env":
		if len(args) != 4 do os.exit(2)
		value, found := os.lookup_env(args[3], a)
		result := "unset"
		if found {
			joined, err := strings.concatenate({"set:", value}, a)
			if err != nil do os.exit(2)
			result = joined
		}
		if os.write_entire_file(args[2], result, perm) != nil do os.exit(2)
	case "args":
		if len(args) < 3 do os.exit(2)
		file, err := os.open(args[2], {.Write, .Create, .Trunc}, perm)
		if err != nil do os.exit(2)
		write_z(file, args[0])
		for word in args[3:] do write_z(file, word)
		if os.close(file) != nil do os.exit(2)
	case "environ":
		if len(args) != 3 do os.exit(2)
		env, env_err := os.environ(a)
		if env_err != nil do os.exit(2)
		file, err := os.open(args[2], {.Write, .Create, .Trunc}, perm)
		if err != nil do os.exit(2)
		for entry in env do write_z(file, entry)
		if os.close(file) != nil do os.exit(2)
	case "fd":
		if len(args) != 4 do os.exit(2)
		open := fd_open(number(args[3]))
		if os.write_entire_file(args[2], "open" if open else "closed", perm) != nil do os.exit(2)
	case "exit":
		if len(args) != 3 do os.exit(2)
		os.exit(number(args[2]))
	case "signal":
		if len(args) != 3 do os.exit(2)
		raise_signal(number(args[2]))
	case "streams":
		if len(args) != 5 do os.exit(2)
		emit_streams(number(args[2]), number(args[3]))
		os.exit(number(args[4]))
	case "echo":
		// Emit enough stderr to fill a pipe before reading standard input.
		emit_streams(0, 128 << 10)
		buffer: [8192]byte
		for {
			n, err := os.read(os.stdin, buffer[:])
			write_all(os.stdout, buffer[:n])
			if err == .EOF do break
			if err != nil || n == 0 do os.exit(2)
		}
	case "drop-input":
		close_standard(0)
		time.sleep(20 * time.Millisecond)
		os.exit(7)
	case "piped-echo":
		emit_streams(0, 3 << 20)
		buffer: [60_000]byte
		for at := 0; at < len(buffer); {
			n, err := os.read(os.stdin, buffer[at:])
			if err != nil || n <= 0 do os.exit(2)
			at += n
		}
		write_all(os.stdout, buffer[:])
		trailer: [1]byte
		n, err := os.read(os.stdin, trailer[:])
		if n != 0 || err != .EOF do os.exit(2)
		os.exit(7)
	case "piped-drop-input":
		close_standard(0)
		write_all(os.stdout, transmute([]byte)string("readyrest"))
		os.exit(7)
	case "piped-held-output":
		// The finite sleeper keeps stdout open after this process exits.
		_, err := os.process_start({command = {"/bin/sleep", "1"}, stdout = os.stdout})
		os.exit(7 if err == nil else 2)
	case "close-streams":
		close_standard(1)
		close_standard(2)
		time.sleep(2 * time.Second)
	case "sleep":
		time.sleep(2 * time.Second)
	case:
		os.exit(2)
	}
}

number :: proc(s: string) -> int {
	n, ok := strconv.parse_int(s)
	if !ok do os.exit(2)
	return n
}

write_all :: proc(file: ^os.File, bytes: []byte) {
	remaining := bytes
	for len(remaining) > 0 {
		n, err := os.write(file, remaining)
		if err != nil || n <= 0 do os.exit(2)
		remaining = remaining[n:]
	}
}

write_z :: proc(file: ^os.File, word: string) {
	write_all(file, transmute([]byte)word)
	zero := [1]byte{0}
	write_all(file, zero[:])
}

emit_streams :: proc(stdout, stderr: int) {
	out, err := stdout, stderr
	a, b: [8192]byte
	for &byte in a do byte = 'o'
	for &byte in b do byte = 'e'
	for out > 0 || err > 0 {
		n := min(out, len(a))
		m := min(err, len(b))
		write_all(os.stdout, a[:n])
		write_all(os.stderr, b[:m])
		out -= n
		err -= m
	}
}
