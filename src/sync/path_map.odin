package kinko_sync

import "core:mem"
import "core:slice"
import "core:strings"
import "../fault"
import "../gostd"
import "model"

PATH_MAP_KEY :: "sync.paths.v1"
when ODIN_OS == .Windows {
	PATH_SEPARATOR :: '\\'
} else {
	PATH_SEPARATOR :: '/'
}

// The map borrows value.
parse_path_map :: proc(value: string, a: mem.Allocator) -> (model.Path_Map, fault.Error) {
	anchor, root := model.cut_byte(value, '=')
	if anchor == "" || root == "" do return {}, fault.fixed(1, "path map must use <anchor>=<absolute-root>")
	if err := model.check_anchor(anchor); err.kind != .None do return {}, fault.wrap(err, "path map anchor is invalid", a)
	if err := model.check_local(root, a); err.kind != .None do return {}, fault.wrap(err, "path map root is invalid", a)
	return {anchor, root}, {}
}

check_path_maps :: proc(maps: []model.Path_Map, a: mem.Allocator) -> fault.Error {
	for m, i in maps {
		if err := model.check_anchor(m.anchor); err.kind != .None do return model.quoted_wrap(err, "path map anchor %s is invalid", m.anchor, a)
		if err := model.check_local(m.root, a); err.kind != .None do return model.quoted_wrap(err, "path map root for %s is invalid", m.anchor, a)
		for previous in maps[:i] {
			if previous.anchor == m.anchor do return model.message(a, "path map anchors %q and %q are aliases", previous.anchor, m.anchor)
		}
		for previous in maps[:i] {
			if previous.root == m.root do return model.message(a, "path map roots for %q and %q are equal or aliases", previous.anchor, m.anchor)
		}
	}
	return {}
}

resolve_path_maps :: proc(config: map[string]string, given: []model.Path_Map, a: mem.Allocator) -> ([]model.Path_Map, fault.Error) {
	if len(given) != 0 {
		if err := check_path_maps(given, a); err.kind != .None do return nil, err
		return given, {}
	}
	text, exists := config[PATH_MAP_KEY]
	if !exists do return nil, {}
	doc: gostd.Json_Document
	json_err := gostd.json_parse(&doc, transmute([]byte)text, a)
	if json_err.kind != .None {
		defer gostd.json_error_destroy(&json_err)
		if json_err.kind == .Out_Of_Memory do return nil, fault.out_of_memory()
		return nil, model.message(a, "decode encrypted sync path maps: %s", json_err.text)
	}
	if doc.root.kind == .Null do return nil, {}
	if doc.root.kind != .Array {
		return nil, model.message(a, "decode encrypted sync path maps: json: cannot unmarshal %s into Go value of type []kinko.syncPathMap", model.json_kind_name(doc.root))
	}
	maps, alloc_err := make([]model.Path_Map, len(doc.root.items), a)
	if alloc_err != nil do return nil, fault.out_of_memory()
	for item, i in doc.root.items {
		if item.kind != .Object && item.kind != .Null {
			return nil, model.message(a, "decode encrypted sync path maps: json: cannot unmarshal %s into .%d of type kinko.syncPathMap", model.json_kind_name(item), i)
		}
		for member in item.members {
			field: ^string
			if strings.equal_fold(member.name, "anchor") do field = &maps[i].anchor
			if strings.equal_fold(member.name, "root") do field = &maps[i].root
			if field == nil || member.value.kind == .Null do continue
			if member.value.kind != .String {
				return nil, model.message(a, "decode encrypted sync path maps: json: cannot unmarshal %s into Go struct field .%d.%s of type string", model.json_kind_name(member.value), i, member.name)
			}
			field^ = member.value.text
		}
	}
	if err := check_path_maps(maps, a); err.kind != .None do return nil, fault.wrap(err, "validate encrypted sync path maps", a)
	return maps, {}
}

path_map_digest :: proc(maps: []model.Path_Map, a: mem.Allocator) -> (model.Digest, fault.Error) {
	if len(maps) == 0 do return model.sha256_hex("null"), {}
	sorted, alloc_err := slice.clone(maps, a)
	if alloc_err != nil do return {}, fault.out_of_memory()
	defer delete(sorted, a)
	slice.sort_by(sorted, proc(l, r: model.Path_Map) -> bool { return l.anchor < r.anchor })
	hash: model.Hash_Out
	out := model.hash_output(&hash)
	gostd.json_append_raw(&out, "[")
	for m, i in sorted {
		if i > 0 do gostd.json_append_raw(&out, ",")
		gostd.json_append_raw(&out, "{\"anchor\":")
		model.put_json_string(&out, m.anchor)
		model.put_string(&out, "root", m.root)
		gostd.json_append_raw(&out, "}")
	}
	gostd.json_append_raw(&out, "]")
	return model.hash_result(&hash), {}
}

@(private)
root_contains :: proc(root, path: string) -> bool {
	if root == path do return true
	return len(root) > 0 && len(path) > len(root) && strings.has_prefix(path, root) &&
		(root[len(root)-1] == PATH_SEPARATOR || path[len(root)] == PATH_SEPARATOR)
}

to_logical :: proc(local: string, maps: []model.Path_Map, a: mem.Allocator) -> (string, fault.Error) {
	if err := model.check_local(local, a); err.kind != .None do return "", fault.wrap(err, "local path is invalid", a)
	if err := check_path_maps(maps, a); err.kind != .None do return "", err
	return mapped_logical(local, maps, a)
}

@(private)
mapped_logical :: proc(local: string, maps: []model.Path_Map, a: mem.Allocator) -> (string, fault.Error) {
	best: model.Path_Map
	for m in maps {
		if len(m.root) > len(best.root) && root_contains(m.root, local) do best = m
	}
	if best.root == "" do return "", model.quoted_error("local path %s is not covered by a sync path map", local, a)
	if best.root == local do return join_text(a, {best.anchor})
	tail := local[len(best.root):]
	if tail[0] == PATH_SEPARATOR do tail = tail[1:]
	logical, err := join_text(a, {best.anchor, "/", tail})
	if err.kind != .None do return "", err
	when ODIN_OS == .Windows {
		for &b in transmute([]byte)logical {
			if b == PATH_SEPARATOR do b = '/'
		}
	}
	if invalid := model.check_logical(logical); invalid.kind != .None {
		delete(logical, a)
		return "", fault.wrap(invalid, "derived logical path is invalid", a)
	}
	return logical, {}
}

to_local :: proc(logical: string, maps: []model.Path_Map, a: mem.Allocator) -> (string, fault.Error) {
	if err := model.check_logical(logical); err.kind != .None do return "", fault.wrap(err, "logical path is invalid", a)
	if err := check_path_maps(maps, a); err.kind != .None do return "", err
	path, err := mapped_local(logical, maps, a)
	if path != "" || err.kind != .None do return path, err
	anchor, _ := model.cut_byte(logical, '/')
	return "", model.quoted_error("logical path anchor %s is not mapped", anchor, a)
}

// Takes a validated logical path and maps. No match returns an empty path.
@(private)
mapped_local :: proc(logical: string, maps: []model.Path_Map, a: mem.Allocator) -> (string, fault.Error) {
	anchor, tail := model.cut_byte(logical, '/')
	for m in maps {
		if m.anchor != anchor do continue
		if tail == "" do return join_text(a, {m.root})
		separator := "/"
		when ODIN_OS == .Windows do separator = "\\"
		if m.root[len(m.root)-1] == PATH_SEPARATOR do separator = ""
		path, err := join_text(a, {m.root, separator, tail})
		if err.kind != .None do return "", err
		when ODIN_OS == .Windows {
			for &b in (transmute([]byte)path)[len(m.root):] {
				if b == '/' do b = PATH_SEPARATOR
			}
		}
		assert(root_contains(m.root, path))
		return path, {}
	}
	return "", {}
}

@(private)
join_text :: proc(a: mem.Allocator, parts: []string) -> (string, fault.Error) {
	text, err := strings.concatenate(parts, a)
	if err != nil do return "", fault.out_of_memory()
	return text, {}
}
