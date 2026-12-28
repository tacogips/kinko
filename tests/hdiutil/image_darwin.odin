package main

import "core:fmt"
import "core:os"
import "core:strings"

import "../../src/app"
import "../../src/fault"
import "../../src/folder"
import "../../src/storage"
import "../../src/session"
import "../fixture/folders"
import "../fixture/stores"

report :: proc(err: fault.Error) -> bool {
	e := err
	defer fault.destroy(&e)
	if e.kind == .None do return true
	fmt.eprintln(e.text)
	return false
}

check_image :: proc(parent: string) -> bool {
	a := context.allocator
	w: folders.Workspace
	entropy: [48]byte
	for &b, i in entropy do b = byte(i)
	// The caller owns this temporary tree and removes it only after checking hdiutil
	// for live images. It can still detach our image if this program fails or times out.
	if !report(folders.setup(&w, a, parent, entropy[:])) do return false
	w.host.deps = folder.os_deps()
	h: folder.Hold
	defer folder.destroy_hold(&w.host, &h)
	if !report(folder.add(&w.host, folders.NAME)) || !report(folder.open_folder(&w.host, folders.NAME, &h)) do return false
	attached := true
	defer if attached {
		_, err := folder.close_folder(&w.host, &h)
		_ = report(err)
	}
	file, ae := storage.join_path(w.point, "fixture.txt", a)
	if ae != nil do return false
	defer delete(file, a)
	if !report(storage.write_private(nil, file, transmute([]byte)string("encrypted folder fixture\n"), a)) do return false
	backend := &w.host.deps.backend
	t := folder.Target{&w.sys, w.rt.opts.data_dir, &h.record, w.point, a}
	state, status_err := backend.status(backend.ctx, &t, a)
	if !report(status_err) || !state.mounted do return false
	case_alias, ce := storage.join_path(w.rt.opts.path, "PRIVATE", a)
	if ce != nil do return false
	defer delete(case_alias, a)
	st, st_err := storage.stat(nil, case_alias, a)
	defer fault.destroy(&st_err)
	if st_err.kind == .None && st.kind == .Directory {
		t.mountpoint = case_alias
		state, status_err = backend.status(backend.ctx, &t, a)
		if !report(status_err) || !state.mounted do return false
		fmt.println("Case-alias mount status verified")
	} else {
		link, le := storage.join_path(w.root, "alias", a)
		if le != nil do return false
		defer delete(link, a)
		if os.symlink(w.point, link) != nil do return false
		t.mountpoint = link
		state, status_err = backend.status(backend.ctx, &t, a)
		if !report(status_err) || !state.mounted do return false
		fmt.println("Symlink-alias mount status verified")
	}

	cwd, cwd_err := os.get_working_directory(a)
	if cwd_err != nil do return false
	defer delete(cwd, a)
	if os.set_working_directory(w.point) != nil do return false
	busy := folder.lock(&w.host, folders.NAME)
	left := os.set_working_directory(cwd) == nil
	busy_refused := busy.kind != .None && strings.contains(busy.text, "close files in the folder")
	fault.destroy(&busy)
	if !left || !busy_refused {
		fmt.eprintln("busy detach did not report the folder lock guidance")
		return false
	}
	if !report(folder.lock(&w.host, folders.NAME)) do return false
	_, close_err := folder.close_folder(&w.host, &h)
	if !report(close_err) do return false
	attached = false
	folder.destroy_hold(&w.host, &h)

	if !report(folder.open_folder(&w.host, folders.NAME, &h)) do return false
	attached = true
	contents, read_err := storage.read_file(nil, file, a)
	defer delete(contents, a)
	if !report(read_err) || string(contents) != "encrypted folder fixture\n" do return false
	mounted, final_err := folder.close_folder(&w.host, &h)
	if !report(final_err) || !mounted do return false
	attached = false
	if !report(folder.remove(&w.host, {name = folders.NAME, yes = true})) do return false
	fmt.println("Created, mounted, read, detached and removed the temporary encrypted image")
	return true
}

check_oracle_image :: proc(root, mode: string) -> bool {
	a := context.allocator
	dir, de := storage.join_path(root, "data", a)
	if de != nil do return false
	defer delete(dir, a)
	work, we := storage.join_path(root, "work", a)
	if we != nil do return false
	defer delete(work, a)
	config, ce := storage.join_path(root, "bootstrap.toml", a)
	if ce != nil do return false
	defer delete(config, a)
	sys := storage.system()
	store: stores.Fake_Store
	defer stores.destroy(&store)
	env := session.Env{stores.fake_store(&store), &sys}
	rt := app.Runtime{opts = {profile = "default", path = work, data_dir = dir, config_path = config}}
	if !report(session.unlock(&env, dir, 0, true, folders.PASSWORD)) do return false
	host := folder.Host{&rt, &env, folder.os_deps(), a}
	if mode == "publish" && !report(folder.add(&host, folders.NAME)) do return false
	hold: folder.Hold
	defer folder.destroy_hold(&host, &hold)
	if !report(folder.open_folder(&host, folders.NAME, &hold)) do return false
	file, fe := storage.join_path(hold.mountpoint, "interchange.txt", a)
	written := false
	if fe == nil {
		defer delete(file, a)
		written = report(storage.write_private(nil, file, transmute([]byte)string("folder image interchange\n"), a))
	}
	mounted, close_err := folder.close_folder(&host, &hold)
	return report(close_err) && mounted && written
}
