#+build darwin, linux
package process

import "core:c"
import "core:mem"
import "core:sync"
import "core:sys/posix"

import "../fault"
import "../gostd"

when ODIN_OS == .Darwin {
	@(private)
	Spawn_Actions :: distinct rawptr
} else {
	@(private)
	Spawn_Actions :: struct { opaque: [10]u64 }
}

// Serialize spawns so pipe() and CLOEXEC setup on Darwin are atomic
// with respect to other child creation in this package.
@(private)
spawn_mutex: sync.Mutex

foreign import libc "system:c"

@(private, default_calling_convention = "c")
foreign libc {
	posix_spawn_file_actions_init :: proc(actions: ^Spawn_Actions) -> posix.Errno ---
	posix_spawn_file_actions_destroy :: proc(actions: ^Spawn_Actions) -> posix.Errno ---
	posix_spawn_file_actions_addopen :: proc(actions: ^Spawn_Actions, fd: posix.FD, path: cstring, flags: c.int, mode: posix.mode_t) -> posix.Errno ---
	posix_spawn_file_actions_adddup2 :: proc(actions: ^Spawn_Actions, from, to: posix.FD) -> posix.Errno ---
}

when ODIN_OS == .Linux {
	@(private, default_calling_convention = "c")
	foreign libc {
		pipe2 :: proc(fds: ^[2]posix.FD, flags: c.int) -> c.int ---
	}
}

@(private)
make_pipe :: proc(fds: ^[2]posix.FD) -> posix.Errno {
	when ODIN_OS == .Linux {
		if pipe2(fds, posix.O_CLOEXEC) != 0 do return posix.errno()
	} else {
		if posix.pipe(fds) != .OK do return posix.errno()
		for fd in fds {
			if posix.fcntl(fd, .SETFD, c.int(posix.FD_CLOEXEC)) == -1 do return posix.errno()
		}
	}
	for &fd in fds {
		if fd >= 3 do continue
		moved := posix.fcntl(fd, .DUPFD_CLOEXEC, c.int(3))
		if moved == -1 do return posix.errno()
		posix.close(fd)
		fd = posix.FD(moved)
	}
	return nil
}

@(private)
close_pipe :: proc(fds: [2]posix.FD) {
	for fd in fds {
		if fd != -1 do posix.close(fd)
	}
}

// All C strings and their pointers use one bounded secret allocation each.
@(private)
Native_Args :: struct {
	vec: []cstring,
	bytes: []byte,
}

@(private)
native_args :: proc(args: []string, allocator: mem.Allocator) -> (Native_Args, posix.Errno) {
	size := 0
	for arg in args {
		if len(arg) >= max(int) - size do return {}, .ENOMEM
		size += len(arg) + 1
	}
	vec, err := make([]cstring, len(args) + 1, allocator)
	if err != nil do return {}, .ENOMEM
	bytes, bytes_err := make([]byte, size, allocator)
	if bytes_err != nil {
		delete(vec, allocator)
		return {}, .ENOMEM
	}
	at := 0
	for arg, i in args {
		vec[i] = cstring(&bytes[at])
		copy(bytes[at:], arg)
		at += len(arg) + 1
	}
	return {vec, bytes}, nil
}

@(private)
free_native :: proc(args: Native_Args, allocator: mem.Allocator) {
	wipe(args.bytes)
	delete(args.bytes, allocator)
	delete(args.vec, allocator)
}

@(private)
spawn_unix :: proc(r: ^Request, actions: ^Spawn_Actions, pid: ^posix.pid_t, allocator: mem.Allocator) -> posix.Errno {
	path, path_err := native_args({r.path}, allocator)
	if path_err != nil do return path_err
	defer free_native(path, allocator)
	argv, argv_err := native_args(r.argv, allocator)
	if argv_err != nil do return argv_err
	defer free_native(argv, allocator)
	env, env_err := native_args(r.env, allocator)
	if env_err != nil do return env_err
	defer free_native(env, allocator)
	return posix.posix_spawn(pid, path.vec[0], actions, nil, raw_data(argv.vec), raw_data(env.vec))
}

@(private)
spawn_captured :: proc(_: rawptr, r: ^Request, child: ^Unix_Child, secret: mem.Allocator) -> posix.Errno {
	return spawn_pipes(r, child, r.stdin != nil, true, secret)
}

@(private)
spawn_piped :: proc(_: rawptr, r: ^Request, child: ^Unix_Child, secret: mem.Allocator) -> posix.Errno {
	return spawn_pipes(r, child, true, false, secret)
}

@(private)
spawn_pipes :: proc(r: ^Request, child: ^Unix_Child, input, errors: bool, secret: mem.Allocator) -> posix.Errno {
	sync.lock(&spawn_mutex)
	defer sync.unlock(&spawn_mutex)
	in_, out, err := [2]posix.FD{-1, -1}, [2]posix.FD{-1, -1}, [2]posix.FD{-1, -1}
	defer close_pipe(in_)
	defer close_pipe(out)
	defer close_pipe(err)
	if code := make_pipe(&out); code != nil do return code
	if errors {
		if code := make_pipe(&err); code != nil do return code
	} else {
		if posix.fcntl(out[0], .SETFL, c.int(posix.O_NONBLOCK)) == -1 do return posix.errno()
	}
	actions: Spawn_Actions
	if code := posix_spawn_file_actions_init(&actions); code != nil do return code
	defer posix_spawn_file_actions_destroy(&actions)

	if input {
		if code := make_pipe(&in_); code != nil do return code
		if posix.fcntl(in_[1], .SETFL, c.int(posix.O_NONBLOCK)) == -1 do return posix.errno()
		when ODIN_OS == .Darwin {
			F_SETNOSIGPIPE :: posix.FCNTL_Cmd(73)
			if posix.fcntl(in_[1], F_SETNOSIGPIPE, c.int(1)) == -1 do return posix.errno()
		}
		if code := posix_spawn_file_actions_adddup2(&actions, in_[0], 0); code != nil do return code
	} else {
		if code := posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", posix.O_RDONLY, {}); code != nil do return code
	}
	if code := posix_spawn_file_actions_adddup2(&actions, out[1], 1); code != nil do return code
	if errors {
		if code := posix_spawn_file_actions_adddup2(&actions, err[1], 2); code != nil do return code
	} else {
		if code := posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", posix.O_WRONLY, {}); code != nil do return code
	}
	pid: posix.pid_t
	if code := spawn_unix(r, &actions, &pid, secret); code != nil do return code
	child^ = {pid, in_[1], out[0], err[0]}
	in_[1], out[0], err[0] = -1, -1, -1
	return nil
}

start_child :: proc(path: string, argv, env: []string, secret, allocator: mem.Allocator) -> (Child, fault.Error) {
	if err := validate_start(path, argv, env, allocator); err.kind != .None do return {}, err
	sync.lock(&spawn_mutex)
	defer sync.unlock(&spawn_mutex)
	r := Request{path = path, argv = argv, env = env}
	pid: posix.pid_t
	code := spawn_unix(&r, nil, &pid, secret)
	if code != nil {
		buffer: [1024]byte
		return {}, start_error(path, gostd.errno_text(i32(code), buffer[:]), allocator)
	}
	return {uintptr(pid)}, {}
}

wait_child :: proc(child: Child, allocator: mem.Allocator) -> (Child_Status, fault.Error) {
	ops := os_ops()
	_, status, code := wait_unix(&ops, posix.pid_t(child.handle), false)
	if code != nil do return {}, system_fault("wait: ", i32(code), allocator)
	exit := decode_status(status)
	if exit.signal == 0x7f do return {}, fault.fixed(1, "wait: invalid child status")
	text, err := unix_status_text(exit, allocator)
	if err != nil do return {}, fault.out_of_memory()
	return {255 if exit.signal != 0 else exit.code, text}, {}
}
