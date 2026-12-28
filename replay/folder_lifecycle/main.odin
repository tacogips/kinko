package main

import coverage_check "../coverage"

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"

import "../../src/fault"
import "../../src/folder"
import "../../src/storage"
import "../../tests/fixture/folders"
import "../../tests/fixture/vaults"

Action :: struct { op, flag: string, owner: int }
Replay :: struct {
	w: folders.Workspace,
	owners: [4]vaults.Fake_System,
	systems: [4]storage.System,
	active: [3]bool,
	hold: [3]folder.Hold,
	made: [3]bool,
	ended: [3]string,
	gone: map[i64]bool,
	other, purge: storage.Lock,
	replacement: storage.Stat,
	action: Action,
	config_renamed, faulted, invalid: bool,
	mounted: int,
	generation: i64,
	last_error: fault.Error,
	mutation_path: string,
	stale: [2][]byte,
}
Coverage :: struct {
	add, unsynced, save_fails, crash_before_save, crash_after_save, remove, keep, remove_unsynced,
	crash_between, unlock, mount_fails, crash_mount, leave, crash_leave, lock_freed, busy_timeout, unmount_fails,
	lock, other, detach, attach_blocked_by_purge, replacement: bool,
}

ok :: proc(e: fault.Error) -> bool {
	err := e
	defer fault.destroy(&err)
	if err.kind == .None do return true
	fmt.eprintln(err.text)
	return false
}

take_action :: proc(row: json.Object) -> (Action, bool) {
	input, found := row["last"].(json.Object)
	if !found do return {}, false
	op, o := input["op"].(string)
	flag, f := input["flag"].(string)
	owner, p := integer(input["owner"])
	return {op, flag, owner}, o && f && p && owner >= 0 && owner <= 2
}

integer :: proc(v: json.Value) -> (int, bool) {
	obj, found := v.(json.Object)
	if !found do return 0, false
	s, ok := obj["#bigint"].(string)
	if !ok do return 0, false
	return strconv.parse_int(s, 10)
}

members :: proc(v: json.Value) -> ([3]bool, bool) {
	result: [3]bool
	obj, found := v.(json.Object)
	if !found do return {}, false
	values, ok := obj["#set"].(json.Array)
	if !ok do return {}, false
	for value in values {
		index, parsed := integer(value)
		if !parsed || index < 1 || index > 2 || result[index] do return {}, false
		result[index] = true
	}
	return result, true
}

map_entries :: proc(v: json.Value) -> (json.Array, bool) {
	obj, found := v.(json.Object)
	if !found do return nil, false
	m, ok := obj["#map"].(json.Array)
	return m, ok && len(m) == 2
}

read_histories :: proc(row: json.Object, made: ^[3]bool, ended: ^[3]string) -> bool {
	m, mok := map_entries(row["made"])
	e, eok := map_entries(row["ended"])
	if !mok || !eok do return false
	for entry in m {
		pair, ok := entry.(json.Array)
		if !ok || len(pair) != 2 do return false
		p, iok := integer(pair[0])
		b, bok := pair[1].(bool)
		if !iok || !bok || p < 1 || p > 2 do return false
		made[p] = b
	}
	for entry in e {
		pair, ok := entry.(json.Array)
		if !ok || len(pair) != 2 do return false
		p, iok := integer(pair[0])
		obj, ook := pair[1].(json.Object)
		if !iok || !ook || p < 1 || p > 2 do return false
		tag, tok := obj["tag"].(string)
		if !tok do return false
		ended[p] = tag
	}
	return true
}

snapshot_lock :: proc(r: ^Replay, slot: int, path: string) {
	if r.stale[slot] != nil do return
	bytes, e := storage.read_file(nil, path, context.allocator)
	if e.kind == .Not_Exist {
		fault.destroy(&e)
		return
	}
	if !ok(e) {
		r.invalid = true
		return
	}
	r.stale[slot] = bytes
}

snapshot_crash :: proc(r: ^Replay) {
	if r.action.op == "add" || r.action.op == "remove" || r.action.op == "unlock" do snapshot_lock(r, 0, r.mutation_path)
	if r.action.op == "unlock" || r.action.op == "remove" do snapshot_lock(r, 1, r.w.lifecycle)
}

inject :: proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
	r := (^Replay)(data)
	if r.faulted && (r.action.flag == "crash_before_save" || r.action.flag == "crash_after_save") do return 5
	if step == .Rename && path == r.w.config {
		switch r.action.flag {
		case "save_fails", "crash_before_save":
			r.faulted = true
			if r.action.flag == "crash_before_save" do snapshot_crash(r)
			return 5
		case:
			r.config_renamed = true
		}
	}
	if step == .Sync_Dir && r.config_renamed && (r.action.flag == "unsynced" || r.action.flag == "crash_after_save") {
		r.faulted = true
		if r.action.flag == "crash_after_save" do snapshot_crash(r)
		return 5
	}
	if step == .Remove && path == r.w.storage_dir && r.action.flag == "crash_between" {
		r.faulted = true
		snapshot_crash(r)
		return 5
	}
	return 0
}

pause :: proc(data: rawptr) {
	r := (^Replay)(data)
	if r.action.flag == "lock_freed" do storage.release_lock(&r.other)
}

backend_call :: proc(data: rawptr, op: string) {
	r := (^Replay)(data)
	if op == "mount" && r.action.flag == "crash_after_mount" do snapshot_crash(r)
}

setup :: proc(r: ^Replay, a: mem.Allocator) -> bool {
	if !ok(folders.setup(&r.w, a)) do return false
	path, pe := storage.vault_path(r.w.rt.opts.data_dir, storage.MUTATION_LOCK, a)
	if pe != nil do return false
	r.mutation_path = path
	gone, ge := make(map[i64]bool, 16, a)
	if ge != nil do return false
	r.gone = gone
	r.w.backend.hook, r.w.backend.hook_ctx = backend_call, r
	for &sys, p in r.systems {
		r.owners[p] = {pid = 1000+i64(p), now = r.w.fake_sys.now, gone = r.gone, fault = inject, fault_data = r, on_pause = pause}
		sys = vaults.fake_system(&r.owners[p])
		if p == 1 || p == 2 do r.ended[p] = "Never"
	}
	r.w.host.deps.exit = {
		nil, proc(_: rawptr) -> fault.Error { return {} }, proc(_: rawptr) {}, proc(_: rawptr) {},
	}
	return true
}

cleanup :: proc(r: ^Replay, a: mem.Allocator) {
	fault.destroy(&r.last_error)
	for &hold in r.hold do folder.destroy_hold(&r.w.host, &hold)
	storage.release_lock(&r.other)
	storage.release_lock(&r.purge)
	delete(r.gone)
	delete(r.mutation_path, a)
	for bytes in r.stale do delete(bytes, a)
	folders.teardown(&r.w)
}

restore_crash_locks :: proc(r: ^Replay, p: int, a: mem.Allocator) -> bool {
	if _, err := map_insert(&r.gone, r.owners[p].pid, true); err != nil do return false
	for &owner in r.owners do owner.gone = r.gone
	for path, i in ([?]string{r.mutation_path, r.w.lifecycle}) {
		if r.stale[i] == nil do continue
		// The shared release API always unlinks the lock on scope exit. Put back the bytes
		// read from the live lock at the simulated crash boundary to exercise stale takeover.
		if !ok(storage.write_private(nil, path, r.stale[i], a)) do return false
		delete(r.stale[i], a)
		r.stale[i] = nil
	}
	r.generation += 1
	r.owners[p].pid = 2000 + r.generation
	return true
}

purge_guard :: proc(r: ^Replay, a: mem.Allocator) -> fault.Error {
	sys := &r.systems[3]
	dir := r.w.rt.opts.data_dir
	err := storage.acquire_mutation_lock(sys, dir, &r.purge, a)
	if err.kind != .None do return err
	records, e := folders.read_records(&r.w, a)
	if e.kind != .None do return e
	defer folder.destroy_records(&records)
	return folder.ensure_none_mounted(&r.w.host.deps, sys, dir, &records, a, a)
}

replace_directory :: proc(r: ^Replay, a: mem.Allocator) -> bool {
	retired, ae := storage.join_path(r.w.root, "retired", a)
	if ae != nil do return false
	defer delete(retired, a)
	if os.rename(r.w.point, retired) != nil do return false
	if !ok(storage.make_dir(nil, r.w.point, a)) do return false
	info, err := storage.lstat(nil, r.w.point, a)
	if !ok(err) do return false
	r.replacement = info
	return true
}

apply :: proc(r: ^Replay, action: Action, a: mem.Allocator) -> (int, bool) {
	r.action = action
	p, f := action.owner, action.flag
	r.config_renamed, r.faulted = false, false
	r.w.env.sys = &r.systems[p]
	r.w.backend.fail = {}
	if f == "mount_fails" do r.w.backend.fail = {.Mount}
	if f == "unmount_fails" do r.w.backend.fail = {.Unmount}
	h := &r.w.host
	err: fault.Error
	fault.destroy(&r.last_error)
	defer { r.last_error = err }
	switch action.op {
	case "add":
		err = folder.add(h, folders.NAME)
	case "unlock":
		if p == 0 || r.active[p] do return 0, false
		mounts_before := r.w.backend.mounts
		err = folder.open_folder(h, folders.NAME, &r.hold[p])
		if err.kind == .None {
			r.mounted, r.made[p] = p, r.hold[p].created
			if f == "crash_after_mount" {
				r.ended[p] = "Crashed"
				folder.destroy_hold(h, &r.hold[p])
				if !restore_crash_locks(r, p, a) do return 0, false
			} else {
				r.active[p], r.ended[p] = true, "Never"
			}
		} else if r.w.backend.mounts != mounts_before {
			r.made[p], r.ended[p] = false, "Not_Mounted"
		}
	case "leave":
		if p == 0 || !r.active[p] do return 0, false
		r.active[p] = false
		if f == "crash" {
			r.ended[p] = "Crashed"
		} else {
			_, err = folder.close_folder(h, &r.hold[p])
			r.made[p] = r.hold[p].created
			switch fault.exit_status(err) {
			case 0: r.ended[p] = "Released"
			case 12: r.ended[p] = "Busy_Timeout"
			case 13: r.ended[p] = "Unmount_Failed"
			case: return 0, false
			}
		}
		folder.destroy_hold(h, &r.hold[p])
	case "lock":
		err = folder.lock(h, folders.NAME)
	case "remove":
		err = folder.remove(h, {folders.NAME, f == "keep", true})
	case "other":
		if f == "take" {
			err = storage.acquire_lock(&r.systems[3], r.w.lifecycle, &r.other, a)
		} else {
			storage.release_lock(&r.other)
		}
	case "detach":
		err = folders.set_mounted(&r.w.backend, r.w.point, false)
	case "purge_lock":
		if f == "take" {
			err = purge_guard(r, a)
		} else {
			storage.release_lock(&r.purge)
		}
	case "replace_dir":
		if !replace_directory(r, a) do return 0, false
	case: return 0, false
	}
	if !folders.is_mounted(&r.w.backend, r.w.point) do r.mounted = 0
	if r.faulted && (f == "crash_before_save" || f == "crash_after_save" || f == "crash_between") {
		return 0, !r.invalid && restore_crash_locks(r, p, a)
	}
	return fault.exit_status(err), !r.invalid
}

compare :: proc(r: ^Replay, row: json.Object, code: int, a: mem.Allocator) -> bool {
	records, err := folders.read_records(&r.w, a)
	if !ok(err) do return false
	defer folder.destroy_records(&records)
	registered, reg_ok := row["registered"].(bool)
	stored, storage_ok := row["storage"].(bool)
	directory, dir_ok := row["directory"].(bool)
	busy, busy_ok := row["busy"].(bool)
	purging, purge_ok := row["purging"].(bool)
	foreign_dir, foreign_ok := row["foreign_dir"].(bool)
	want_mount, mount_ok := integer(row["mounted"])
	want_code, code_ok := integer(row["code"])
	holding, holding_ok := members(row["holding"])
	want_made: [3]bool
	want_ended: [3]string
	if !reg_ok || !storage_ok || !dir_ok || !busy_ok || !purge_ok || !foreign_ok || !mount_ok || !code_ok || !holding_ok ||
	   !read_histories(row, &want_made, &want_ended) { return false }
	exists, e := folder.storage_exists(&r.w.sys, r.w.rt.opts.data_dir, &r.w.record, a)
	if !ok(e) do return false
	info, dir_err := storage.lstat(&r.w.sys, r.w.point, a)
	defer fault.destroy(&dir_err)
	if dir_err.kind != .None && dir_err.kind != .Not_Exist do return false
	has_dir := dir_err.kind == .None && info.kind == .Directory
	has_replacement := has_dir && r.replacement.kind == .Directory &&
		info.device == r.replacement.device && info.inode == r.replacement.inode
	has_record := len(records.items) == 1 && records.items[0].folder_id == r.w.record.folder_id
	match := has_record == registered && exists == stored && has_dir == directory && r.other.held == busy &&
		r.purge.held == purging && has_replacement == foreign_dir &&
		r.mounted == want_mount && r.active == holding && r.made == want_made && r.ended == want_ended && code == want_code
	if !match {
		fmt.eprintf("actual / expected: record %v/%v storage %v/%v directory %v/%v busy %v/%v mount %d/%d hold %v/%v made %v/%v end %v/%v code %d/%d\n",
			has_record, registered, exists, stored, has_dir, directory, r.other.held, busy, r.mounted, want_mount,
			r.active, holding, r.made, want_made, r.ended, want_ended, code, want_code)
		fmt.eprintf("purge lock %v/%v replacement %v/%v\n", r.purge.held, purging, has_replacement, foreign_dir)
	}
	return match
}

mark :: proc(c: ^Coverage, r: ^Replay, action: Action, code: int) {
	switch action.op {
	case "add":
		c.add |= code == 0
		c.unsynced |= r.faulted && action.flag == "unsynced"
		c.save_fails |= r.faulted && action.flag == "save_fails"
		c.crash_before_save |= r.faulted && action.flag == "crash_before_save"
		c.crash_after_save |= r.faulted && action.flag == "crash_after_save"
	case "remove":
		c.remove |= code == 0 && action.flag == "ok"
		c.keep |= code == 0 && action.flag == "keep"
		c.crash_between |= r.faulted && action.flag == "crash_between"
		c.remove_unsynced |= r.faulted && action.flag == "unsynced"
	case "unlock":
		c.unlock |= code == 0 && action.flag == "ok"
		c.crash_mount |= code == 0 && action.flag == "crash_after_mount"
		c.mount_fails |= code == 13 && action.flag == "mount_fails"
		c.attach_blocked_by_purge |= code == 12 && r.purge.held
	case "leave":
		c.leave |= code == 0 && action.flag == "ok"
		c.crash_leave |= action.flag == "crash"
		c.lock_freed |= code == 0 && action.flag == "lock_freed"
		c.busy_timeout |= code == 12
		c.unmount_fails |= code == 13 && action.flag == "unmount_fails"
	case "lock": c.lock |= code == 0
	case "other": c.other = true
	case "detach": c.detach = true
	case "replace_dir": c.replacement = true
	}
}

replay :: proc(path: string, cov: ^Coverage, a: mem.Allocator) -> bool {
	bytes, io := os.read_entire_file(path, a)
	if io != nil do return false
	defer delete(bytes, a)
	root, err := json.parse(bytes, allocator = a)
	if err != nil do return false
	defer json.destroy_value(root, a)
	obj, ok := root.(json.Object)
	if !ok do return false
	rows, found := obj["states"].(json.Array)
	if !found || len(rows) == 0 do return false
	r: Replay
	defer cleanup(&r, a)
	if !setup(&r, a) do return false
	for node, i in rows {
		row, is_obj := node.(json.Object)
		if !is_obj do return false
		action, valid := take_action(row)
		if !valid do return false
		code := 0
		if i == 0 {
			if action.op != "init" do return false
		} else {
			code, valid = apply(&r, action, a)
		}
		r.w.env.sys = &r.w.sys
		if !valid || !compare(&r, row, code, a) {
			fmt.eprintf("state %d, %v: %s\n", i, action, r.last_error.text)
			return false
		}
		if i != 0 do mark(cov, &r, action, code)
	}
	return true
}

main :: proc() {
	if len(os.args) < 2 do os.exit(2)
	a := context.allocator
	cov: Coverage
	for trace in os.args[1:] {
		if !replay(trace, &cov, a) {
			fmt.eprintln("replay: divergence in", trace)
			os.exit(1)
		}
		free_all(context.temp_allocator)
	}
	if !coverage_check.check({
		{"add", cov.add}, {"unsynced", cov.unsynced}, {"save_fails", cov.save_fails},
		{"crash_before_save", cov.crash_before_save}, {"crash_after_save", cov.crash_after_save},
		{"remove", cov.remove}, {"keep", cov.keep}, {"remove_unsynced", cov.remove_unsynced},
		{"crash_between", cov.crash_between}, {"unlock", cov.unlock}, {"mount_fails", cov.mount_fails},
		{"crash_mount", cov.crash_mount}, {"leave", cov.leave}, {"crash_leave", cov.crash_leave},
		{"lock_freed", cov.lock_freed}, {"busy_timeout", cov.busy_timeout}, {"unmount_fails", cov.unmount_fails},
		{"lock", cov.lock}, {"other", cov.other}, {"detach", cov.detach},
		{"attach_blocked_by_purge", cov.attach_blocked_by_purge}, {"replacement", cov.replacement},
	}) {
		os.exit(2)
	}
	fmt.printf("Replayed %d folder lifecycle traces\n", len(os.args)-1)
}
