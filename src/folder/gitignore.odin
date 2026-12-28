package folder

import "core:mem"
import "core:strings"

import "../fault"
import "../gostd"
import "../storage"

Gitignore :: struct {
	file: storage.File,
	path, added: string,
	old_size: i64,
	created, changed: bool,
}

@(private)
ignore_entry :: proc(name: string, a: mem.Allocator) -> (string, fault.Error) {
	count := 1
	for b, i in transmute([]byte)name {
		if escape_pattern(b, i) do count += 1
	}
	bytes, ae := make([]byte, len(name) + count, a)
	if ae != nil do return "", fault.out_of_memory()
	index := 0
	for b, i in transmute([]byte)name {
		if escape_pattern(b, i) {
			bytes[index] = '\\'
			index += 1
		}
		bytes[index] = b
		index += 1
	}
	bytes[index] = '/'
	return string(bytes), {}
}

@(private)
escape_pattern :: proc(b: byte, index: int) -> bool {
	return b == '*' || b == '?' || b == '[' || b == ']' || (index == 0 && (b == '#' || b == '!'))
}

@(private)
has_entry :: proc(content, name, entry: string) -> bool {
	rest := content
	for raw_line in strings.split_iterator(&rest, "\n") {
		line := gostd.trim_space(raw_line)
		if line == "" || line[0] == '#' || line[0] == '!' do continue
		if line == entry do return true
		line = strings.trim_prefix(line, "/")
		line = strings.trim_suffix(line, "/")
		if line == name do return true
	}
	return false
}

@(private)
inspect_ignore :: proc(sys: ^storage.System, path: string, a: mem.Allocator) -> (bytes: []byte, exists: bool, err: fault.Error) {
	st, e := storage.lstat(sys, path, a)
	if e.kind == .Not_Exist {
		fault.destroy(&e)
		return nil, false, {}
	}
	if e.kind != .None do return nil, false, fault.wrap(e, "stat .gitignore", a)
	if st.kind == .Symlink do return nil, false, message(a, ".gitignore must not be a symlink: ", path)
	data, read_err := storage.read_file(sys, path, a)
	return data, true, fault.wrap(read_err, "read .gitignore", a)
}

@(private)
check_ignore :: proc(sys: ^storage.System, project: string, a: mem.Allocator) -> fault.Error {
	path, ae := storage.join_path(project, ".gitignore", a)
	if ae != nil do return fault.out_of_memory()
	defer delete(path, a)
	bytes, _, err := inspect_ignore(sys, path, a)
	delete(bytes, a)
	return err
}

@(private)
finish_ignore :: proc(sys: ^storage.System, g: ^Gitignore, a: mem.Allocator) -> fault.Error {
	err: fault.Error
	if g.file.path != "" do err = storage.file_close(sys, &g.file, a)
	delete(g.path, a)
	delete(g.added, a)
	g^ = {}
	return err
}

close_ignore :: proc(sys: ^storage.System, g: ^Gitignore, allocator: mem.Allocator) {
	err := finish_ignore(sys, g, allocator)
	fault.destroy(&err)
}

@(private)
changed_file :: proc() -> fault.Error {
	return fault.fixed(1, "file changed concurrently")
}

@(private)
combine_undo :: proc(err, undo: fault.Error, a: mem.Allocator) -> fault.Error {
	if undo.kind == .None do return err
	original, cleanup := err, undo
	defer fault.destroy(&original)
	defer fault.destroy(&cleanup)
	return message(a, original.text, "; additionally failed to restore .gitignore: ", cleanup.text)
}

undo_ignore :: proc(sys: ^storage.System, g: ^Gitignore, allocator: mem.Allocator) -> fault.Error {
	if g.file.path == "" do return {}
	a := allocator
	err := inspect_undo(sys, g, a)
	close_err := finish_ignore(sys, g, a)
	if err.kind != .None {
		fault.destroy(&close_err)
		return err
	}
	return close_err
}

@(private)
inspect_undo :: proc(sys: ^storage.System, g: ^Gitignore, a: mem.Allocator) -> fault.Error {
	opened, err := storage.file_stat(sys, &g.file, a)
	if err.kind != .None do return err
	at_path, e := storage.lstat(sys, g.path, a)
	if e.kind == .Not_Exist {
		fault.destroy(&e)
		return changed_file()
	}
	if e.kind != .None do return e
	if at_path.kind != .Regular || opened.device != at_path.device || opened.inode != at_path.inode {
		return changed_file()
	}
	data, read_err := storage.file_read(sys, &g.file, a)
	if read_err.kind != .None do return read_err
	defer delete(data, a)
	if g.old_size > i64(len(data)) || !strings.has_prefix(g.added, string(data[g.old_size:])) do return changed_file()
	if !g.created && i64(len(data)) == g.old_size do return {}
	// The open descriptor does not exclude other writers. A truncate or unlink
	// could discard their data even after the identity and suffix checks pass.
	return message(a, "manual cleanup needed for ", g.path, ": the file may still contain the folder entry or a partial write")
}

ignore_folder :: proc(sys: ^storage.System, project, name: string, g: ^Gitignore, allocator: mem.Allocator) -> fault.Error {
	a := allocator
	path, ae := storage.join_path(project, ".gitignore", a)
	if ae != nil do return fault.out_of_memory()
	defer delete(path, a)
	entry, err := ignore_entry(name, a)
	if err.kind != .None do return err
	defer delete(entry, a)
	last: fault.Error
	defer fault.destroy(&last)
	for _ in 0..<100 {
		retry, e := append_ignore_once(sys, path, name, entry, g, a)
		if !retry do return e
		fault.destroy(&last)
		last = e
	}
	e := last
	last = {}
	return fault.wrap(e, "write .gitignore", a)
}

@(private)
append_ignore_once :: proc(sys: ^storage.System, path, name, entry: string, g: ^Gitignore, a: mem.Allocator) -> (retry: bool, err: fault.Error) {
	snapshot, exists, e := inspect_ignore(sys, path, a)
	if e.kind != .None do return false, e
	present := has_entry(string(snapshot), name, entry)
	delete(snapshot, a)
	if present do return false, {}
	owned, ae := strings.clone(path, a)
	if ae != nil do return false, fault.out_of_memory()
	g.path = owned
	if exists {
		e = storage.open_append(sys, owned, &g.file, a)
	} else {
		e = storage.create_new(sys, owned, &g.file, a)
	}
	if e.kind != .None {
		close_ignore(sys, g, a)
		if (exists && e.kind == .Not_Exist) || (!exists && e.kind == .Exist) do return true, e
		return false, fault.wrap(e, "write .gitignore", a)
	}
	g.created = !exists
	content, read_err := storage.file_read(sys, &g.file, a)
	if read_err.kind != .None {
		undo := undo_ignore(sys, g, a) if g.created else finish_ignore(sys, g, a)
		return false, combine_undo(fault.wrap(read_err, "read .gitignore", a), undo, a)
	}
	defer delete(content, a)
	if has_entry(string(content), name, entry) {
		return false, fault.wrap(finish_ignore(sys, g, a), "write .gitignore", a)
	}
	g.old_size = i64(len(content))
	newline := "\n" if len(content) > 0 && content[len(content)-1] != '\n' else ""
	added, alloc_err := strings.concatenate({newline, entry, "\n"}, a)
	if alloc_err != nil do return false, combine_undo(fault.out_of_memory(), undo_ignore(sys, g, a), a)
	g.added = added
	e = storage.file_write(sys, &g.file, transmute([]byte)added, a)
	if e.kind == .None {
		info, stat_err := storage.file_stat(sys, &g.file, a)
		e = stat_err
		if e.kind == .None {
			if info.size != g.old_size + i64(len(added)) {
				close_err := finish_ignore(sys, g, a)
				if close_err.kind != .None do return false, fault.wrap(close_err, "write .gitignore", a)
				return true, changed_file()
			}
			g.changed = true
			return false, {}
		}
	}
	return false, combine_undo(fault.wrap(e, "write .gitignore", a), undo_ignore(sys, g, a), a)
}
