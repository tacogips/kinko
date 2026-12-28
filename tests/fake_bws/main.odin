package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:strconv"
import "core:time"
import "../../src/app"
import "../../src/gostd"
import "../../src/storage"

TOKEN :: "fixture-kinko-token"

Row :: struct { id, organization_id, project_id, key, value, note, revision: string }

emit :: proc(file: ^os.File, s: string) {
	out := app.Output{file = file}
	e := app.write(&out, transmute([]byte)s)
	if e.kind != .None do os.exit(10)
}

die :: proc(code: int, text := "") -> ! {
	if text != "" do emit(os.stderr, fmt.tprintf("%s\n", text))
	os.exit(code)
}

path :: proc(dir, name: string) -> string {
	out, ae := storage.join_path(dir, name, context.temp_allocator)
	if ae != nil do die(10)
	return out
}

append_log :: proc(dir, file, line: string) {
	a := context.temp_allocator
	f: storage.File
	e := storage.open_append(nil, path(dir, file), &f, a)
	if e.kind == .Not_Exist do e = storage.create_new(nil, path(dir, file), &f, a)
	if e.kind != .None do die(10)
	e = storage.file_write(nil, &f, transmute([]byte)fmt.tprintf("%s\n", line), a)
	close := storage.file_close(nil, &f, a)
	if e.kind != .None || close.kind != .None do die(10)
}

get_file :: proc(dir, file: string, absent: string) -> string {
	data, err := storage.read_file(nil, path(dir, file), context.temp_allocator)
	if err.kind == .Not_Exist do return absent
	if err.kind != .None do die(10)
	return string(data)
}

mode_value :: proc(input, name: string) -> string {
	lines := input
	for line in strings.split_iterator(&lines, "\n") {
		i := strings.index_byte(line, '=')
		if i >= 0 && line[:i] == name do return line[i + 1:]
	}
	return ""
}

parse_doc :: proc(input: string) -> (gostd.Json_Document, bool) {
	doc: gostd.Json_Document
	e := gostd.json_parse(&doc, transmute([]byte)input, context.temp_allocator)
	return doc, e.kind == .None
}

load_rows :: proc(input: string) -> [dynamic]Row {
	doc, ok := parse_doc(input)
	if !ok || (doc.root.kind != .Array && doc.root.kind != .Null) do die(10)
	rows, ae := make([dynamic]Row, 0, len(doc.root.items), context.temp_allocator)
	if ae != nil do die(10)
	for item in doc.root.items {
		if _, append_err := append(&rows, read_row(item)); append_err != nil do die(10)
	}
	return rows
}

read_row :: proc(item: gostd.Json_Value) -> Row {
	row: Row
	for field in item.members {
		switch field.name {
		case "id": row.id = field.value.text
		case "organizationId": row.organization_id = field.value.text
		case "projectId": row.project_id = field.value.text
		case "key": row.key = field.value.text
		case "value": row.value = field.value.text
		case "note": row.note = field.value.text
		case "revisionDate": row.revision = field.value.text
		}
	}
	return row
}

// The benchmark fixture has one object per line with its unique ASCII ID first.
// Parse only the selected line. Other layouts use the normal array parser.
get_line_row :: proc(input, id: string) -> (Row, bool) {
	if id == "" do return {}, false
	for ch in transmute([]byte)id {
		if !(ch >= 'a' && ch <= 'z' || ch >= 'A' && ch <= 'Z' ||
		     ch >= '0' && ch <= '9' || ch == '-' || ch == '_') {
			return {}, false
		}
	}
	prefix, ae := strings.concatenate({"\n{\"id\":\"", id, "\","}, context.temp_allocator)
	if ae != nil do die(10)
	start := strings.index(input, prefix)
	if start < 0 do return {}, false
	line := input[start + 1:]
	end := strings.index_byte(line, '\n')
	if end < 0 do return {}, false
	doc, ok := parse_doc(strings.trim_suffix(line[:end], ","))
	if !ok || doc.root.kind != .Object do return {}, false
	row := read_row(doc.root)
	return row, row.id == id
}

write_row :: proc(out: ^gostd.Json_Out, row: Row) {
	names := [?]string{"id", "organizationId", "projectId", "key", "value", "note", "revisionDate"}
	values := [?]string{row.id, row.organization_id, row.project_id, row.key, row.value, row.note, row.revision}
	gostd.json_append_raw(out, "{")
	for name, i in names {
		if i > 0 do gostd.json_append_raw(out, ",")
		gostd.json_append_string(out, name)
		gostd.json_append_raw(out, ":")
		gostd.json_append_string(out, values[i])
	}
	gostd.json_append_raw(out, "}")
}

write_rows :: proc(out: ^gostd.Json_Out, rows: []Row, single: bool) {
	if !single do gostd.json_append_raw(out, "[")
	for row, i in rows {
		if i > 0 do gostd.json_append_raw(out, ",")
		write_row(out, row)
	}
	gostd.json_append_raw(out, "\n" if single else "]")
}

serialize_rows :: proc(rows: []Row, single: bool) -> []byte {
	count: gostd.Json_Out
	write_rows(&count, rows, single)
	out, ae := make([]byte, count.used, context.temp_allocator)
	if ae != nil do die(10)
	target := gostd.Json_Out{buffer = out}
	write_rows(&target, rows, single)
	return out
}

save_rows :: proc(dir: string, rows: []Row) {
	e := storage.write_private(nil, path(dir, "state.json"), serialize_rows(rows, false), context.temp_allocator)
	if e.kind != .None do die(10)
}

rate_limit :: proc() -> ! {
	die(4, "provider rate limit: retry after 30 seconds; token=" + TOKEN)
}

main :: proc() {
	a := context.temp_allocator
	dir, de := gostd.dir_path(os.args[0], a)
	if de != nil do die(10)
	split := strings.last_index_any(os.args[0], `/\`)
	scenario := os.args[0][split + 1:]
	if strings.has_suffix(scenario, ".exe") do scenario = scenario[:len(scenario) - 4]
	mode := get_file(dir, "mode", "")
	args := os.args[1:]
	version := len(args) == 1 && args[0] == "--version"
	token := os.get_env("BWS_ACCESS_TOKEN", a)
	empty_version := version && token == "" && mode_value(mode, "empty_token") == "version"
	if (!empty_version && token != TOKEN) || os.get_env("KINKO_BWS_ACCESS_TOKEN", a) != "" || os.get_env("PARENT_ONLY_MARKER", a) != "" {
		die(9, "isolated child environment check failed")
	}
	append_log(dir, "calls.log", "call")
	if version {
		if text := mode_value(mode, "version_stderr"); text != "" do die(4, text)
		code := mode_value(mode, "version_exit")
		if code != "" && code != "0" {
			n, ok := strconv.parse_int(code, 10)
			die(n if ok else 4)
		}
		text := mode_value(mode, "version")
		emit(os.stdout, "bws 2.0.0" if text == "" else text)
		return
	}
	if len(args) < 6 || args[len(args) - 4] != "--output" || args[len(args) - 3] != "json" || args[len(args) - 2] != "--color" || args[len(args) - 1] != "no" {
		die(5, "required output/color argv missing")
	}
	if scenario == "stub-slow" do time.sleep(2 * time.Second)
	if scenario == "stub-nonzero" do rate_limit()
	if scenario == "stub-garbage" {
		emit(os.stdout, "{")
		return
	}
	args = args[:len(args) - 4]
	stateful := scenario == "stub-stateful" || strings.has_prefix(scenario, "stub-partial")
	remote := scenario == "stub-remote"
	switch args[0] {
	case "project":
		if args[1] != "list" do die(6)
		if text := mode_value(mode, "projects_stderr"); text != "" do die(4, text)
		projects := mode_value(mode, "projects")
		emit(os.stdout, `[{"id":"fixture-project","name":"fixture"}]` if projects == "" else projects)
	case "secret":
		switch args[1] {
		case "list":
			if text := mode_value(mode, "list_stderr"); text != "" do die(4, text)
			input := get_file(dir, "remote.json", "[]") if remote else get_file(dir, "state.json", "[]") if stateful else "[]"
			emit(os.stdout, input)
		case "get":
			if len(args) < 3 do die(8)
			input := get_file(dir, "remote.json", "[]") if remote else get_file(dir, "state.json", "[]") if stateful else "[]"
			if remote && mode_value(mode, "remote_format") == "lines" {
				if row, found := get_line_row(input, args[2]); found {
					emit(os.stdout, string(serialize_rows({row}, true)))
					return
				}
			}
			rows := load_rows(input)
			for row in rows {
				if row.id == args[2] {
					emit(os.stdout, string(serialize_rows({row}, true)))
					return
				}
			}
			die(4, "fixture secret not found")
		case "create":
			if len(args) < 7 || args[5] != "--note" do die(7)
			if _, ok := parse_doc(args[6]); !ok do die(7)
			rows := load_rows(get_file(dir, "state.json", "[]"))
			if strings.has_prefix(scenario, "stub-partial") && len(rows) > 0 do die(4, "fixture provider failure")
			append_log(dir, "mutations.log", fmt.tprintf("create %s", args[2]))
			row := Row{id = fmt.tprintf("id-%s", args[2]), key = args[2], value = args[3], project_id = args[4], note = args[6], revision = "revision-create"}
			if stateful {
				if _, append_err := append(&rows, row); append_err != nil do die(10)
				save_rows(dir, rows[:])
			}
			emit(os.stdout, string(serialize_rows({row}, true)))
		case "edit":
			if len(args) < 7 || args[3] != "--value" || args[5] != "--note" do die(7)
			if _, ok := parse_doc(args[6]); !ok do die(7)
			append_log(dir, "mutations.log", fmt.tprintf("edit %s", args[2]))
			rows := load_rows(get_file(dir, "state.json", "[]"))
			for &row in rows {
				if row.id == args[2] {
					row.value, row.note, row.revision = args[4], args[6], "revision-edit"
					save_rows(dir, rows[:])
					emit(os.stdout, string(serialize_rows({row}, true)))
					return
				}
			}
			die(7)
		case "delete":
			append_log(dir, "mutations.log", "delete")
			rows := load_rows(get_file(dir, "state.json", "[]"))
			if scenario == "stub-partial-delete" && len(rows) <= 2 do rate_limit()
			if scenario == "stub-stateful" || scenario == "stub-partial-delete" {
				n := 0
				for row in rows {
					removed := false
					for id in args[2:] {
						if id == row.id do removed = true
					}
					if !removed {
						rows[n] = row
						n += 1
					}
				}
				save_rows(dir, rows[:n])
			}
			if len(args) == 3 {
				emit(os.stdout, "1 secret deleted successfully.")
			} else {
				emit(os.stdout, fmt.tprintf("%d secrets deleted successfully.", len(args) - 2))
			}
		case: die(6)
		}
	case: die(6)
	}
}
