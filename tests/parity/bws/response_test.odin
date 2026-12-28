package parity_bws

import "core:fmt"
import "core:strings"
import "core:testing"
import "../../../src/bws"
import "../../../src/fault"
import "../../../src/secret"
import "../../fixture"

@(test)
response_text_borrows_only_unescaped_bytes :: proc(t: ^testing.T) {
	records_json := "[{\"id\":\"id-1\",\"organizationId\":\"org-1\",\"projectId\":\"project-1\"," +
		"\"key\":\"KEY\",\"value\":\"plain-fixture\",\"note\":\"escaped-\\u0066ixture\"," +
		"\"creationDate\":\"c1\",\"revisionDate\":\"r1\"}]"
	projects_json := "[{\"ID\":\"first\",\"id\":\"project-2\",\"Id\":null," +
		"\"name\":\"first\",\"NAME\":\"project-\\u006eame\",\"NaMe\":null}]"
	needles := [?][]byte{transmute([]byte)string("plain-fixture"), transmute([]byte)string("escaped-fixture"),
		transmute([]byte)string("project-name"), transmute([]byte)string("project-2")}
	wiping: fixture.Wiping
	arena: secret.Arena
	secret.arena_init(&arena, fixture.wiping_allocator(&wiping, needles[:]))
	defer {
		secret.arena_destroy(&arena)
		testing.expect(t, !wiping.failed && wiping.blocks == nil)
	}
	scratch := secret.arena_allocator(&arena)
	records_input, records_err := make([]byte, len(records_json), scratch)
	projects_input, projects_err := make([]byte, len(projects_json), scratch)
	if !testing.expect(t, records_err == nil && projects_err == nil) do return
	copy(records_input, records_json)
	copy(projects_input, projects_json)

	rows, re := bws.decode_records(records_input, .List, "project-1", "", {}, scratch, context.allocator)
	defer fault.destroy(&re.err)
	projects, pe := bws.decode_projects(projects_input, "", scratch, context.allocator)
	defer fault.destroy(&pe.err)
	if !testing.expect(t, re.err.kind == .None && pe.err.kind == .None && len(rows) == 1 && len(projects) == 1) do return
	row := rows[0]
	testing.expect_value(t, row.id, "id-1")
	testing.expect_value(t, row.name, "KEY")
	testing.expect_value(t, row.value, "plain-fixture")
	testing.expect_value(t, row.metadata, "escaped-fixture")
	testing.expect_value(t, row.revision, "r1")
	if testing.expect_value(t, len(row.attributes), 2) {
		testing.expect_value(t, row.attributes[0].name, "organization_id")
		testing.expect_value(t, row.attributes[0].value, "org-1")
		testing.expect_value(t, row.attributes[1].name, "project_id")
		testing.expect_value(t, row.attributes[1].value, "project-1")
	}
	testing.expect_value(t, projects[0].id, "project-2")
	testing.expect_value(t, projects[0].name, "project-name")

	value_at := strings.index(records_json, "plain-fixture")
	project_at := strings.index(projects_json, "project-2")
	testing.expect(t, raw_data(row.value) == raw_data(records_input[value_at:]))
	testing.expect(t, raw_data(projects[0].id) == raw_data(projects_input[project_at:]))
	testing.expect(t, !aliases_response(row.metadata, records_input))
	testing.expect(t, !aliases_response(projects[0].name, projects_input))
}

aliases_response :: proc(text: string, bytes: []byte) -> bool {
	start := uintptr(raw_data(bytes))
	address := uintptr(raw_data(text))
	return start <= address && address - start < uintptr(len(bytes))
}

@(test)
response_fields_match_exact_and_folded_names_in_document_order :: proc(t: ^testing.T) {
	fields := [?][2]string{
		{"id", "ID"},
		{"organizationId", "ORGANIZATIONID"},
		{"projectId", "PROJECTID"},
		{"key", "KEY"},
		{"value", "VALUE"},
		{"note", "NOTE"},
		{"creationDate", "CREATIONDATE"},
		{"revisionDate", "REVIſIONDATE"},
	}
	for names, i in fields {
		arena: secret.Arena
		secret.arena_init(&arena)
		defer secret.arena_destroy(&arena)
		scratch := secret.arena_allocator(&arena)
		cases := [?]struct { members, want: string }{
			{fmt.aprintf("\"%s\":\"exact\"", names[0], allocator = scratch), "exact"},
			{fmt.aprintf("\"%s\":\"folded\"", names[1], allocator = scratch), "folded"},
			{fmt.aprintf("\"%s\":\"first\",\"%s\":\"last\",\"%s\":null", names[0], names[1], names[0], allocator = scratch), "last"},
			{fmt.aprintf("\"%s\":\"first\",\"%s\":\"last\",\"%s\":null", names[1], names[0], names[1], allocator = scratch), "last"},
		}
		for c in cases {
			body := fmt.aprintf("{{\"id\":\"initial-id\",\"revisionDate\":\"initial-revision\",%s}}", c.members, allocator = scratch)
			rows, e := bws.decode_records(transmute([]byte)body, .Get, "", "", {}, scratch, context.allocator)
			defer fault.destroy(&e.err)
			if !testing.expect(t, e.err.kind == .None && len(rows) == 1) do return
			r := rows[0]
			if !testing.expect_value(t, len(r.attributes), 2) do return
			actual := [?]string{r.id, r.attributes[0].value, r.attributes[1].value, r.name, r.value, r.metadata, "", r.revision}
			// creationDate is checked during decoding but omitted from Record.
			if names[0] != "creationDate" do testing.expect_value(t, actual[i], c.want)
		}
		for name in names {
			body := fmt.aprintf("{{\"%s\":false,\"id\":5}}", name, allocator = scratch)
			rows, e := bws.decode_records(transmute([]byte)body, .Get, "", "", {}, scratch, context.allocator)
			testing.expect(t, rows == nil)
			want := fmt.aprintf("bws returned invalid JSON: json: cannot unmarshal bool into Go struct field bwsSecret.%s of type string", name, allocator = scratch)
			expect_fault(t, e, .Bad_Response, want)
		}
	}
}
