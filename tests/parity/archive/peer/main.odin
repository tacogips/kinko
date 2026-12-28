package main

import "core:encoding/endian"
import "core:fmt"
import "core:io"
import "core:os"
import "core:strconv"
import "core:strings"

import archive "../../../../src/archive"
import "../../../../src/app"
import "../../../../src/fault"
import "../../../../src/storage"

main :: proc() {
	args := os.args
	if len(args) < 6 || args[1] != "--kinko-dir" || args[3] != "--config" do os.exit(2)
	a := context.allocator
	data_env := os.get_env("KINKO_DATA_DIR", a)
	config_env := os.get_env("KINKO_CONFIG", a)
	if data_env == "" || config_env == "" || data_env != args[2] || config_env != args[4] do os.exit(2)
	delete(data_env, a)
	delete(config_env, a)
	cwd, ec := os.get_working_directory(a)
	if ec != nil do os.exit(2)
	sys := storage.system()
	timeout := os.get_env("KINKO_PASSWORD_FD_TIMEOUT", a)
	rt := app.Runtime{
		stdin = {file = os.stdin}, stdout = {file = os.stdout}, stderr = {file = os.stderr},
		env = {cwd = cwd},
		opts = {data_dir = args[2], config_path = args[4], keychain_preflight = "off"},
	}
	if timeout != "" {
		setting, ae := strings.concatenate({"KINKO_PASSWORD_FD_TIMEOUT=", timeout}, a)
		if ae != nil do os.exit(2)
		rt.env.vars = {setting}
	}
	host := archive.Host{rt = &rt, sys = &sys, backing = a}
	err := run(&host, args[5:])
	code := fault.exit_status(err)
	if code != 0 do fmt.eprintln(err.text)
	fault.destroy(&err)
	os.exit(code)
}

run :: proc(h: ^archive.Host, args: []string) -> fault.Error {
	pass := archive.Password_Options{fd = -1}
	include: bool
	path := ""
	for arg in args[1:] {
		switch arg {
		case "--current-stdin": pass.stdin = true
		case "--force-tty": pass.force_tty = true
		case "--include-bootstrap": include = true
		case:
			if strings.has_prefix(arg, "--current-fd=") {
				fd, ok := strconv.parse_int(arg[len("--current-fd="):])
				if !ok do return fault.fixed(2, "invalid fixture descriptor")
				pass.fd = fd
			} else {
				path = arg
			}
		}
	}
	switch args[0] {
	case "backup": return archive.backup(h, {path, pass})
	case "restore": return archive.restore(h, {path, include, pass})
	case "make-corpus-base":
		entries := [3]archive.Entry{
			{"kinko-backup/example", transmute([]byte)string("fixture data"), 1798352047},
			{"kinko-backup/another", transmute([]byte)string("another entry"), 1798352047},
			{"kinko-backup/empty", nil, 1798352047},
		}
		return archive.write_archive(h.sys, path, "archive-fixture-pw", entries[:], h.backing)
	case "check-corpus": return check_corpus(path)
	case: return fault.fixed(2, "unknown archive fixture operation")
	}
}

// A corpus frame is a u32 little-endian length followed by an archive.
check_corpus :: proc(path: string) -> fault.Error {
	a := context.allocator
	data, err := storage.read_file(nil, path, a)
	if err.kind != .None do return err
	defer delete(data, a)
	for at := 0; at < len(data); {
		length, ok := endian.get_u32(data[at:], .Little)
		if !ok || int(length) > len(data) - at - 4 do return fault.fixed(2, "incomplete corpus frame")
		at += 4
		z, check := archive.read_zip(data[at:at + int(length)], "archive-fixture-pw", a)
		at += int(length)
		if check.kind == .None {
			_, check = archive.check_manifest(&z, a)
		}
		code := fault.exit_status(check)
		head: [8]byte
		endian.unchecked_put_u32le(head[:], u32(code))
		endian.unchecked_put_u32le(head[4:], u32(len(check.text)))
		_, h_err := io.write_full(os.to_stream(os.stdout), head[:])
		_, body_err := io.write_full(os.to_stream(os.stdout), transmute([]byte)check.text)
		fault.destroy(&check)
		archive.destroy_zip(&z)
		if h_err != nil || body_err != nil do return fault.fixed(2, "could not report corpus result")
	}
	return {}
}
