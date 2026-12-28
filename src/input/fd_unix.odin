#+build darwin, linux
package input

import "core:c"
import "core:strings"
import "core:sys/posix"
import "core:time"

import "../app"
import "../fault"
import "../gostd"
import "../secret"

@(private)
MAX_PASSWORD_BYTES :: 4096

read_fd :: proc(env: ^app.Environment, fd: int, out: ^secret.Secret) -> fault.Error {
	truncate(out, 0)
	if fd < 0 do return fault.fixed(1, "invalid file descriptor", .Invalid)
	if fd > int(max(c.int)) do return fault.fixed(1, "dup file descriptor: bad file descriptor", .Path_Failed)
	duplicate: posix.FD
	for {
		duplicate = posix.dup(posix.FD(fd))
		if duplicate >= 0 do break
		code := posix.errno()
		if code != .EINTR do return system_error(i32(code), "dup file descriptor")
	}
	read_err := read_fd_nonblocking(duplicate, fd_read_timeout(env), out)
	close_failed := posix.close(duplicate) != nil
	if close_failed && read_err.kind == .None do read_err = system_error(i32(posix.errno()), "close file descriptor")
	if read_err.kind == .None do read_err = normalize(out)
	if read_err.kind != .None do truncate(out, 0)
	return read_err
}

@(private)
read_fd_nonblocking :: proc(fd: posix.FD, timeout: time.Duration, out: ^secret.Secret) -> fault.Error {
	flags: c.int
	for {
		flags = posix.fcntl(fd, .GETFL)
		if flags >= 0 do break
		code := posix.errno()
		if code != .EINTR do return system_error(i32(code), "get fd flags")
	}
	if code := set_fd_flags(fd, flags | posix.O_NONBLOCK); code != nil {
		return system_error(i32(code), "set nonblock on fd")
	}
	err: fault.Error
	restore: posix.Errno
	{
		// The status flags belong to the open file description shared with the caller.
		defer restore = set_fd_flags(fd, flags)
		err = read_fd_until_end(fd, timeout, out)
	}
	if restore != nil && err.kind == .None do return system_error(i32(restore), "restore fd flags")
	return err
}

@(private)
set_fd_flags :: proc(fd: posix.FD, flags: c.int) -> posix.Errno {
	for posix.fcntl(fd, .SETFL, flags) < 0 {
		code := posix.errno()
		if code != .EINTR do return code
	}
	return nil
}

@(private)
read_fd_until_end :: proc(fd: posix.FD, timeout: time.Duration, out: ^secret.Secret) -> fault.Error {
	start := time.tick_now()
	chunk: [512]byte
	defer wipe(chunk[:])
	item := posix.pollfd{fd = fd, events = {.IN, .HUP, .ERR}}
	for {
		remaining := timeout - time.tick_since(start)
		if remaining <= 0 do return fd_timeout_error(timeout)
		ms := max(i64(remaining / time.Millisecond), 1)
		poll_ms := min(ms, i64(max(c.int)))
		n := posix.poll(&item, 1, c.int(poll_ms))
		if n < 0 {
			code := posix.errno()
			if code == .EINTR do continue
			return system_error(i32(code))
		}
		if n == 0 {
			if ms != poll_ms do continue
			return fd_timeout_error(timeout)
		}
		if item.revents & {.ERR, .NVAL} != {} do return fault.fixed(1, "password input fd reported poll error")
		if item.revents & {.IN, .HUP} == {} do continue
		for {
			if time.tick_since(start) >= timeout do return fd_timeout_error(timeout)
			nread := posix.read(fd, raw_data(chunk[:]), len(chunk))
			if nread < 0 {
				code := posix.errno()
				if code == .EINTR do continue
				if code == .EAGAIN || code == .EWOULDBLOCK do break
				return system_error(i32(code))
			}
			if nread == 0 do return {}
			if int(nread) > MAX_PASSWORD_BYTES - out.used {
				return fault.fixed(1, "password input exceeds maximum size (4096 bytes)", .Invalid)
			}
			if secret.add(out, chunk[:int(nread)]) != nil do return fault.out_of_memory()
			wipe(chunk[:])
			if int(nread) < len(chunk) do break
		}
	}
}

@(private)
fd_timeout_error :: proc(timeout: time.Duration) -> fault.Error {
	buffer: [32]byte
	duration := gostd.format_duration(i64(timeout), buffer[:])
	text, err := strings.concatenate({"password input read timed out after ", duration}, context.allocator)
	if err != nil do return fault.out_of_memory()
	return {kind = .Other, code = 1, text = text, allocator = context.allocator}
}
