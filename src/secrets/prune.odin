#+vet explicit-allocators
package secrets

import "core:mem"
import "core:slice"
import "core:strconv"
import "core:strings"

import "../app"
import "../fault"
import "../gostd"
import "../input"
import "../secret"
import "../storage"
import "../vault"

Prune_Options :: struct { all_profiles, yes, json: bool }
Path_State :: enum { Kept, Candidate, Skipped }
Stat_Result :: enum { Directory, Other, Symlink, Absent, Denied, Failed }

@(private)
Prune_Scope :: struct {
	profile, raw, path, reason: string,
	key_count: int,
}

@(private)
Prune_Result :: struct {
	candidates, skipped: [dynamic]Prune_Scope,
	total_keys: int,
}

prune_missing :: proc(h: ^Host, o: Prune_Options) -> fault.Error {
	if o.all_profiles && h.profile_explicit {
		return fault.fixed(1, "path prune-missing cannot combine --all-profiles with explicit --profile", .Invalid)
	}
	reader: input.Line_Reader
	defer input.line_reader_destroy(&reader)
	answers := input.answers(&h.rt.stdin, &reader)
	lock: storage.Lock
	defer storage.release_lock(&lock)
	opened: Opened_Vault
	defer close_vault(&opened)
	if err := verify_password(h, &answers, &opened.dek); err.kind != .None {
		if err.kind == .Metadata_Invalid && err.code == 14 {
			fault.destroy(&err)
			return fault.fixed(1, "password verification failed", .Credential)
		}
		return fault.recode(err, 1)
	}
	if o.yes {
		if err := acquire_lock(h, &lock); err.kind != .None {
			return fault.wrap(err, "vault mutation in progress", context.allocator)
		}
	}
	if err := load_vault(h, &opened); err.kind != .None do return err
	a := secret.arena_allocator(&opened.arena)
	result, scan_err := scan_prune(h, &opened.data, o, a)
	if scan_err.kind != .None do return scan_err
	text, render_err := render_prune(result, o, a)
	if render_err != nil do return fault.out_of_memory()
	if o.yes {
		for item in result.candidates do vault.remove_scope(&opened.data, {item.profile, item.raw, false})
		if err := save_vault(h, &opened); err.kind != .None do return err
	}
	return app.write(&h.rt.stdout, transmute([]byte)text)
}

@(private)
scan_prune :: proc(h: ^Host, data: ^vault.Vault_Data, o: Prune_Options, a: mem.Allocator) -> (Prune_Result, fault.Error) {
	result := Prune_Result{
		candidates = make([dynamic]Prune_Scope, a), // safety: this overload only sets the allocator
		skipped = make([dynamic]Prune_Scope, a), // safety: this overload only sets the allocator
	}
	one := [1]string{h.rt.opts.profile}
	profiles := one[:]
	if o.all_profiles {
		all, ae := stored_profiles(data, a)
		if ae != nil do return {}, fault.out_of_memory()
		profiles = all
	}
	for profile in profiles {
		if err := scan_prune_profile(h.env.sys, profile, data.profiles[profile], &result, a); err.kind != .None do return {}, err
	}
	slice.sort_by(result.candidates[:], proc(l, r: Prune_Scope) -> bool {
		if l.profile != r.profile do return l.profile < r.profile
		if l.path != r.path do return l.path < r.path
		return l.raw < r.raw
	})
	return result, {}
}

@(private)
scan_prune_profile :: proc(sys: ^storage.System, profile: string, paths: map[string]vault.Scope, result: ^Prune_Result, a: mem.Allocator) -> fault.Error {
	raw_paths, re := sorted_keys(paths, a)
	if re != nil do return fault.out_of_memory()
	normalized, ne := make([]string, len(raw_paths), a)
	if ne != nil do return fault.out_of_memory()
	states, se := make([]Stored_Path, len(raw_paths), a)
	if se != nil do return fault.out_of_memory()
	counts := make(map[string]int, a) // safety: this overload only sets the allocator
	for raw, i in raw_paths {
		normalized[i], states[i] = normalize_stored_path(raw, NATIVE_PATH, a)
		if states[i] == .No_Memory do return fault.out_of_memory()
		if states[i] != .Absolute do continue
		path := normalized[i]
		if count := &counts[path]; count != nil {
			count^ += 1
		} else if _, ae := map_insert(&counts, path, 1); ae != nil {
			return fault.out_of_memory()
		}
	}
	for raw, i in raw_paths {
		item := Prune_Scope{profile = profile, raw = raw, path = normalized[i], key_count = len(paths[raw])}
		state := Path_State.Skipped
		ae: mem.Allocator_Error
		switch states[i] {
		case .Empty, .Invalid:
			item.reason, ae = invalid_prune_path(raw, states[i], a)
		case .Relative:
			item.reason = "stored path is relative"
		case .Absolute:
			if counts[item.path] > 1 {
				item.reason = "normalized path collision"
			} else if strings.index_byte(raw, 0) >= 0 {
				item.reason, ae = strings.concatenate({"ambiguous filesystem error: stat ", item.path, ": invalid argument"}, a)
			} else {
				state, item.reason, ae = classify_path(sys, item.path, a)
			}
		case .No_Memory:
			return fault.out_of_memory()
		}
		if ae != nil do return fault.out_of_memory()
		switch state {
		case .Kept:
		case .Skipped:
			if _, err := append(&result.skipped, item); err != nil do return fault.out_of_memory()
		case .Candidate:
			if _, err := append(&result.candidates, item); err != nil do return fault.out_of_memory()
			result.total_keys += item.key_count
		}
	}
	return {}
}

@(private)
invalid_prune_path :: proc(raw: string, state: Stored_Path, a: mem.Allocator) -> (result: string, err: mem.Allocator_Error) {
	q := gostd.quote(raw, a) or_return
	defer delete(q, a)
	if state == .Empty do return strings.concatenate({"stored path ", q, " is invalid"}, a)
	return strings.concatenate({"normalize stored path ", q, ": invalid argument"}, a)
}

// Failed uses the corresponding operation's error text supplied by classify_path.
classify_stat :: proc(stat, lstat: Stat_Result) -> (Path_State, string) {
	switch stat {
	case .Directory: return .Kept, ""
	case .Other, .Symlink: return .Skipped, "path exists but is not a directory"
	case .Denied: return .Skipped, "permission denied"
	case .Failed: return .Skipped, ""
	case .Absent:
		switch lstat {
		case .Directory, .Other: return .Kept, ""
		case .Symlink: return .Skipped, "broken symlink"
		case .Absent: return .Candidate, ""
		case .Denied: return .Skipped, "permission denied"
		case .Failed: return .Skipped, ""
		}
	}
	return .Skipped, ""
}

@(private)
classify_path :: proc(sys: ^storage.System, path: string, a: mem.Allocator) -> (Path_State, string, mem.Allocator_Error) {
	info, stat_err := storage.stat(sys, path, a)
	defer fault.destroy(&stat_err)
	stat := stat_result(info, stat_err)
	lstat := Stat_Result.Failed
	link_err: fault.Error
	defer fault.destroy(&link_err)
	if stat == .Absent {
		info, link_err = storage.lstat(sys, path, a)
		lstat = stat_result(info, link_err)
	}
	if stat_err.kind == .Out_Of_Memory || link_err.kind == .Out_Of_Memory do return .Skipped, "", .Out_Of_Memory
	state, reason := classify_stat(stat, lstat)
	if state == .Skipped && reason == "" {
		text := link_err.text if stat == .Absent else stat_err.text
		message, ae := strings.concatenate({"ambiguous filesystem error: ", text}, a)
		return state, message, ae
	}
	return state, reason, nil
}

@(private)
stat_result :: proc(info: storage.Stat, err: fault.Error) -> Stat_Result {
	if err.kind == .None {
		switch info.kind {
		case .Directory: return .Directory
		case .Symlink: return .Symlink
		case .Other, .Regular: return .Other
		}
	}
	if err.kind == .Not_Exist do return .Absent
	// storage currently exposes the error kind and Go-formatted text, without errno.
	if strings.has_suffix(err.text, ": permission denied") ||
	   strings.has_suffix(err.text, ": operation not permitted") {
		return .Denied
	}
	when ODIN_OS == .Windows {
		buffer: [gostd.ERRNO_TEXT_MIN]byte
		if strings.has_suffix(err.text, gostd.errno_text(5, buffer[:])) do return .Denied
	}
	return .Failed
}

@(private)
render_prune :: proc(r: Prune_Result, o: Prune_Options, a: mem.Allocator) -> (result: string, err: mem.Allocator_Error) {
	if o.json {
		count: gostd.Json_Out
		prune_json(&count, r, o.yes)
		buffer := make([]byte, count.used, a) or_return
		writer := gostd.Json_Out{buffer = buffer}
		prune_json(&writer, r, o.yes)
		return string(buffer), nil
	}
	out := strings.builder_make(a) or_return
	append_text(&out, "path prune-missing ", "pruned\n" if o.yes else "preview\n") or_return
	buffer: [32]byte
	for item in r.candidates {
		append_text(&out, "pruned" if o.yes else "candidate", " profile=", item.profile, " path=", item.path,
			" keys=", strconv.write_int(buffer[:], i64(item.key_count), 10), "\n") or_return
	}
	for item in r.skipped {
		append_text(&out, "skipped profile=", item.profile, " path=", item.raw, " reason=", item.reason, "\n") or_return
	}
	append_text(&out, "total scopes=", strconv.write_int(buffer[:], i64(len(r.candidates)), 10), " keys=") or_return
	append_text(&out, strconv.write_int(buffer[:], i64(r.total_keys), 10), "\n") or_return
	return strings.to_string(out), nil
}

@(private)
prune_json :: proc(out: ^gostd.Json_Out, r: Prune_Result, perform: bool) {
	gostd.json_append_raw(out, "{\"mode\":")
	gostd.json_append_string(out, "prune" if perform else "preview")
	if len(r.candidates) > 0 {
		gostd.json_append_raw(out, ",\"pruned\":[" if perform else ",\"candidates\":[")
		for item, i in r.candidates {
			prune_json_item(out, item.profile, item.path, i)
			gostd.json_append_raw(out, ",\"keyCount\":")
			prune_number(out, item.key_count)
			gostd.json_append_raw(out, "}")
		}
		gostd.json_append_raw(out, "]")
	}
	if len(r.skipped) > 0 {
		gostd.json_append_raw(out, ",\"skipped\":[")
		for item, i in r.skipped {
			prune_json_item(out, item.profile, item.raw, i)
			gostd.json_append_raw(out, ",\"reason\":")
			gostd.json_append_string(out, item.reason)
			gostd.json_append_raw(out, "}")
		}
		gostd.json_append_raw(out, "]")
	}
	gostd.json_append_raw(out, ",\"totalScopes\":")
	prune_number(out, len(r.candidates))
	gostd.json_append_raw(out, ",\"totalKeys\":")
	prune_number(out, r.total_keys)
	gostd.json_append_raw(out, "}\n")
}

@(private)
prune_json_item :: proc(out: ^gostd.Json_Out, profile, path: string, index: int) {
	if index > 0 do gostd.json_append_raw(out, ",")
	gostd.json_append_raw(out, "{\"profile\":")
	gostd.json_append_string(out, profile)
	gostd.json_append_raw(out, ",\"path\":")
	gostd.json_append_string(out, path)
}

@(private)
prune_number :: proc(out: ^gostd.Json_Out, value: int) {
	buffer: [32]byte
	gostd.json_append_raw(out, strconv.write_int(buffer[:], i64(value), 10))
}
