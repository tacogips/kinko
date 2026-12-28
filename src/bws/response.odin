package bws

import "core:fmt"
import "core:mem"
import "core:strings"
import "../fault"
import "../gostd"
import "../provider"

Project :: struct { id, name: string }

Response :: enum { Projects, List, Get, Create, Edit }

invalid_response :: proc(parts: []string, a: mem.Allocator) -> provider.Fault {
	message, ae := strings.concatenate(parts, a)
	if ae != nil do return {err = fault.out_of_memory(), class = .Bad_Response}
	err := fault.wrap(fault.Error{kind = .Syntax, code = 1, text = message, allocator = a}, "bws returned invalid JSON", a)
	return {err = err, class = .Bad_Response}
}

json_kind :: proc(kind: gostd.Json_Kind) -> string {
	names := [gostd.Json_Kind]string{.Null = "null", .Bool = "bool", .Number = "number", .String = "string", .Array = "array", .Object = "object"}
	return names[kind]
}

parse_response :: proc(doc: ^gostd.Json_Document, bytes: []byte, response: Response, token, value: string, scratch, a: mem.Allocator) -> provider.Fault {
	if gostd.trim_space(string(bytes)) == "" do return invalid_response({"empty response"}, a)
	err := gostd.json_parse_borrowed(doc, bytes, scratch)
	if err.kind == .Out_Of_Memory do return {err = fault.out_of_memory(), class = .Bad_Response}
	if err.kind != .None {
		detail, ae := redact(err.text, token, value, scratch)
		if ae != nil do return {err = fault.out_of_memory(), class = .Bad_Response}
		return invalid_response({detail}, a)
	}
	list := response == .Projects || response == .List
	root := doc.root.kind
	if root == .Null {
		if list do return invalid_response({"project list must be an array" if response == .Projects else "secret list must be an array"}, a)
		return {}
	}
	if list && root != .Array {
		typ := "[]kinko.bwsProject" if response == .Projects else "[]kinko.bwsSecret"
		return invalid_response({"json: cannot unmarshal ", json_kind(root), " into Go value of type ", typ}, a)
	}
	if !list && root != .Object {
		return invalid_response({"json: cannot unmarshal ", json_kind(root), " into Go value of type kinko.bwsSecret"}, a)
	}
	return {}
}

decode_fields :: proc(node: gostd.Json_Value, names: []string, values: []string, index: int, typ: string, a: mem.Allocator) -> provider.Fault {
	if node.kind == .Null do return {}
	if node.kind != .Object {
		buf: [32]byte
		index_text := fmt.bprintf(buf[:], ".%d", index) if index >= 0 else ""
		return invalid_response({"json: cannot unmarshal ", json_kind(node.kind), " into ", index_text, " of type kinko.", typ}, a)
	}
	for member in node.members {
		// The names differ pairwise under case folding, so an exact match is the only fold match.
		field := -1
		for name, i in names {
			if member.name == name {
				field = i
				break
			}
		}
		if field < 0 {
			for name, i in names {
				if strings.equal_fold(member.name, name) {
					field = i
					break
				}
			}
		}
		if field < 0 || member.value.kind == .Null do continue
		if member.value.kind != .String {
			buf: [32]byte
			field_prefix := fmt.bprintf(buf[:], ".%d", index) if index >= 0 else typ
			return invalid_response({"json: cannot unmarshal ", json_kind(member.value.kind), " into Go struct field ", field_prefix, ".", member.name, " of type string"}, a)
		}
		values[field] = member.value.text
	}
	return {}
}

// Decoded strings borrow bytes or the document blocks in the call arena.
// Keep bytes alive and unchanged while using the returned projects.
decode_projects :: proc(bytes: []byte, token: string, scratch, a: mem.Allocator) -> ([]Project, provider.Fault) {
	doc: gostd.Json_Document
	e := parse_response(&doc, bytes, .Projects, token, "", scratch, a)
	if e.err.kind != .None do return nil, e
	projects, ae := make([]Project, len(doc.root.items), scratch)
	if ae != nil do return nil, {err = fault.out_of_memory(), class = .Bad_Response}
	for row, i in doc.root.items {
		fields: [2]string
		e = decode_fields(row, {"id", "name"}, fields[:], i, "bwsProject", a)
		if e.err.kind != .None do return nil, e
		projects[i] = {fields[0], fields[1]}
	}
	for project, i in projects {
		if gostd.trim_space(project.id) == "" {
			buf: [32]byte
			return nil, invalid_response({"project at index ", fmt.bprintf(buf[:], "%d", i), " has no id"}, a)
		}
	}
	return projects, {}
}

// Decoded strings borrow bytes or the document blocks in the call arena.
// Keep bytes alive and unchanged while using the returned records.
decode_records :: proc(bytes: []byte, response: Response, project, token: string, m: provider.Mutation, scratch, a: mem.Allocator) -> ([]provider.Record, provider.Fault) {
	doc: gostd.Json_Document
	e := parse_response(&doc, bytes, response, token, m.value, scratch, a)
	if e.err.kind != .None do return nil, e
	single := [1]gostd.Json_Value{doc.root}
	nodes := doc.root.items if response == .List else single[:]
	records, ae := make([]provider.Record, len(nodes), scratch)
	if ae != nil do return nil, {err = fault.out_of_memory(), class = .Bad_Response}
	attributes, attr_err := make([][2]provider.Attribute, len(nodes), scratch)
	if attr_err != nil do return nil, {err = fault.out_of_memory(), class = .Bad_Response}
	for row, i in nodes {
		names := [?]string{"id", "organizationId", "projectId", "key", "value", "note", "creationDate", "revisionDate"}
		fields: [len(names)]string
		e = decode_fields(row, names[:], fields[:], i if response == .List else -1, "bwsSecret", a)
		if e.err.kind != .None do return nil, e
		attrs := attributes[i][:]
		attrs[0], attrs[1] = {"organization_id", fields[1]}, {"project_id", fields[2]}
		records[i] = {id = fields[0], name = fields[3], value = fields[4], metadata = fields[5], revision = fields[7], attributes = attrs}
	}
	for r, i in records {
		project_id := r.attributes[1].value
		detail := ""
		if gostd.trim_space(r.id) == "" {
			detail = "missing id"
		} else if gostd.trim_space(r.revision) == "" {
			detail = "missing revisionDate"
		}
		if response == .List {
			if detail == "" && project_id == project do continue
			buf: [32]byte
			index := fmt.bprintf(buf[:], "%d", i)
			if detail != "" do return nil, invalid_response({"secret at index ", index, ": ", detail}, a)
			return nil, invalid_response({"secret at index ", index, " has a mismatched projectId"}, a)
		} else {
			labels := [Response]string{.Get = "fetched secret: ", .Create = "created secret: ", .Edit = "edited secret: ", .Projects = "", .List = ""}
			if detail != "" do return nil, invalid_response({labels[response], detail}, a)
			if response == .Create || response == .Edit {
				e = match_mutation(r, project, m, response == .Edit, a)
				if e.err.kind != .None do return nil, e
			}
		}
	}
	return records, {}
}

match_mutation :: proc(r: provider.Record, project: string, m: provider.Mutation, update: bool, a: mem.Allocator) -> provider.Fault {
	match := [?]bool{!update || r.id == m.id, r.attributes[1].value == project, r.name == m.name, r.value == m.value, r.metadata == m.metadata}
	names := [?]string{"id", "projectId", "key", "value", "note"}
	parts: [11]string
	parts[0] = "mutation response does not match request fields: "
	n := 1
	for valid, i in match {
		if valid do continue
		parts[n], parts[n + 1] = ", " if n > 1 else "", names[i]
		n += 2
	}
	if n > 1 do return invalid_response(parts[:n], a)
	return {}
}
