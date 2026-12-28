#+build darwin, linux
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/posix"

import "../../src/fault"
import "../../src/folder"
import "../../src/storage"
import "../fixture/folders"

Script :: struct {
	exit: folder.Owner_Exit,
	stage: string,
	signal: posix.Signal,
	sent: bool,
}

send :: proc(s: ^Script) {
	s.sent = posix.raise(s.signal) == .OK
}

arm :: proc(ctx: rawptr) -> fault.Error {
	s := (^Script)(ctx)
	e := s.exit.arm(s.exit.ctx)
	if e.kind == .None && s.stage == "before" do send(s)
	return e
}

wait :: proc(ctx: rawptr) {
	s := (^Script)(ctx)
	if s.stage == "after" do send(s)
	s.exit.wait(s.exit.ctx)
}

disarm :: proc(ctx: rawptr) {
	s := (^Script)(ctx)
	s.exit.disarm(s.exit.ctx)
}

hook :: proc(ctx: rawptr, op: string) {
	s := (^Script)(ctx)
	if op == "mount" && s.stage == "during" do send(s)
}

break_stdout :: proc() -> bool {
	fds: [2]posix.FD
	if posix.pipe(&fds) != .OK do return false
	defer posix.close(fds[1])
	posix.close(fds[0])
	return posix.dup2(fds[1], 1) == 1
}

report :: proc(e: fault.Error) -> bool {
	err := e
	defer fault.destroy(&err)
	if err.kind == .None do return true
	fmt.eprintln(err.text)
	return false
}

run_owner :: proc(args: []string) -> bool {
	if args[1] == "partial" do return partial_write(args)
	if args[1] == "capture" do return signal_during_capture()
	a := context.allocator
	e := folder.os_deps().exit
	s := Script{exit = e, stage = args[1]}
	switch args[2] {
	case "hup": s.signal = .SIGHUP
	case "int": s.signal = .SIGINT
	case "term": s.signal = .SIGTERM
	case: return false
	}
	if s.stage != "before" && s.stage != "during" && s.stage != "after" do return false
	for flag in args[3:] {
		switch flag {
		case "ignore": posix.signal(s.signal, auto_cast posix.SIG_IGN)
		case "broken-pipe": if !break_stdout() do return false
		case: return false
		}
	}
	w: folders.Workspace
	defer folders.teardown(&w)
	if !report(folders.setup(&w, a, args[0])) || !report(folder.add(&w.host, folders.NAME)) do return false
	w.backend.hook, w.backend.hook_ctx = hook, &s
	w.host.deps.exit = {&s, arm, wait, disarm}
	w.rt.stdout.file = os.stdout
	if !report(folder.unlock(&w.host, folders.NAME)) do return false
	_, stat_err := storage.lstat(nil, w.point, a)
	defer fault.destroy(&stat_err)
	return s.sent && w.backend.mounts == 1 && w.backend.unmounts == 1 && stat_err.kind == .Not_Exist
}

Partial_Write :: struct {
	path: string,
	step: storage.Step,
	limit: posix.rlimit,
	raced: bool,
}

append_during_rollback :: proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
	r := (^Partial_Write)(data)
	if path != r.path || step != r.step do return 0
	r.raced = true
	if posix.setrlimit(.FSIZE, &r.limit) != .OK do return 5
	a := context.allocator
	file: storage.File
	if !report(storage.open_append(nil, path, &file, a)) do return 5
	written := report(storage.file_write(nil, &file, transmute([]byte)string("other\n"), a))
	closed := report(storage.file_close(nil, &file, a))
	return 0 if written && closed else 5
}

partial_write :: proc(args: []string) -> bool {
	if len(args) != 4 do return false
	limit, valid := strconv.parse_int(args[2])
	if !valid || (limit != 0 && limit != 3) do return false
	existing := args[3] == "existing"
	a := context.allocator
	w: folders.Workspace
	defer folders.teardown(&w)
	if !report(folders.setup(&w, a, args[0])) do return false
	base := "" if !existing else "prior\n"
	if existing && !report(storage.write_private(nil, w.ignore, transmute([]byte)base, a)) do return false
	original: posix.rlimit
	if posix.getrlimit(.FSIZE, &original) != .OK do return false
	active := original
	active.rlim_cur = auto_cast (len(base)+limit)
	posix.signal(.SIGXFSZ, auto_cast posix.SIG_IGN)
	if posix.setrlimit(.FSIZE, &active) != .OK do return false
	race := Partial_Write{path = w.ignore, step = .Truncate if existing else .Remove, limit = original}
	w.fake_sys.fault, w.fake_sys.fault_data = append_during_rollback, &race
	g: folder.Gitignore
	defer folder.close_ignore(&w.sys, &g, a)
	err := folder.ignore_folder(&w.sys, w.rt.opts.path, folders.NAME, &g, a)
	defer fault.destroy(&err)
	if posix.setrlimit(.FSIZE, &original) != .OK do return false
	needs_cleanup := !existing || limit > 0
	if race.raced || err.kind == .None || !strings.contains(err.text, "write .gitignore") ||
	   strings.contains(err.text, "manual cleanup needed") != needs_cleanup { return false }
	data, read_err := storage.read_file(nil, w.ignore, a)
	defer delete(data, a)
	entry := "private/\n"
	return report(read_err) && len(data) == len(base) + limit &&
		strings.has_prefix(string(data), base) && string(data[len(base):]) == entry[:limit]
}

signal_during_capture :: proc() -> bool {
	a := context.allocator
	e := folder.os_deps().exit
	if !report(e.arm(e.ctx)) do return false
	defer e.disarm(e.ctx)
	out, err := folder.run_command("/bin/sh", {"-c", `kill -HUP "$PPID"; printf captured`}, "", a, a)
	defer delete(out, a)
	if !report(err) || string(out) != "captured" do return false
	e.wait(e.ctx)
	return true
}
