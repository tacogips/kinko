package parity_foundation

import "core:encoding/hex"
import "core:mem"
import "core:strings"
import "core:testing"
import "../../../src/gostd"

@(test)
json_outline_keeps_requested_levels :: proc(t: ^testing.T) {
	a := context.allocator
	input := " \t" + `{"same":[{"escaped\u0020name":"\ud83d\udc9a","nested":{"x":[false,null,-1.50e+2]}}],"same":{"deep":{"array":["\/"]}},"plain":"café","bad":"` + "\xff\"}\n[]"
	full: gostd.Json_Document
	err := gostd.json_parse(&full, transmute([]byte)input, a, prefix = true)
	defer gostd.json_error_destroy(&err)
	defer gostd.json_destroy(&full)
	if !testing.expect(t, err.kind == .None, err.text) do return
	for levels in ([?]int{1, 2, 3, max(int)}) {
		doc: gostd.Json_Document
		parsed := gostd.json_outline(&doc, transmute([]byte)input, a, levels, prefix = true)
		defer gostd.json_error_destroy(&parsed)
		defer gostd.json_destroy(&doc)
		testing.expect(t, parsed.kind == .None, parsed.text)
		testing.expect_value(t, doc.used, full.used)
		testing.expect(t, inside_json_input(doc.root.members[2].value.text, transmute([]byte)input))
		testing.expect(t, !inside_json_input(doc.root.members[3].value.text, transmute([]byte)input))
		expect_outline(t, doc.root, full.root, 1, levels)
	}
	testing.expect_value(t, full.root.members[0].value.items[0].members[0].name, "escaped name")
	testing.expect_value(t, full.root.members[0].value.items[0].members[0].value.text, "\U0001f49a")
	testing.expect_value(t, full.root.members[3].value.text, "\ufffd")
}

@(private)
expect_outline :: proc(t: ^testing.T, got, want: gostd.Json_Value, depth, levels: int) {
	testing.expect_value(t, got.kind, want.kind)
	testing.expect_value(t, got.raw, want.raw)
	testing.expect_value(t, got.text, want.text)
	if depth > levels {
		testing.expect(t, got.items == nil && got.members == nil, "outline retained deeper children")
		return
	}
	if !testing.expect_value(t, len(got.items), len(want.items)) ||
	   !testing.expect_value(t, len(got.members), len(want.members)) {
		return
	}
	for item, i in got.items do expect_outline(t, item, want.items[i], depth + 1, levels)
	for member, i in got.members {
		testing.expect_value(t, member.name, want.members[i].name)
		expect_outline(t, member.value, want.members[i].value, depth + 1, levels)
	}
}

@(test)
json_outline_matches_syntax_errors :: proc(t: ^testing.T) {
	a := context.allocator
	vectors: gostd.Json_Document
	err := gostd.json_parse(&vectors, transmute([]byte)string(VECTORS), a)
	defer gostd.json_error_destroy(&err)
	defer gostd.json_destroy(&vectors)
	if !testing.expect(t, err.kind == .None, err.text) do return
	for group in vectors.root.members {
		if group.name != "json" && group.name != "json_bytes" do continue
		for entry in group.value.members {
			want := entry.value.text
			if !strings.has_prefix(want, "invalid ") && want != "unexpected end of JSON input" do continue
			input := entry.name
			decoded: [32]byte
			if group.name == "json_bytes" {
				data, ok := hex.decode_into_buffer(transmute([]byte)input, decoded[:])
				if !testing.expect(t, ok) do continue
				input = string(data)
			}
			expect_outline_error(t, input, want)
			nested, alloc_err := strings.concatenate({"[[[[", input}, a)
			if !testing.expect_value(t, alloc_err, nil) do return
			defer delete(nested, a)
			expect_outline_error(t, nested)
		}
	}
	raw: [20_002]byte
	for i in 0..<10_001 {
		raw[i] = '['
		raw[len(raw) - i - 1] = ']'
	}
	expect_outline_error(t, string(raw[:]), "exceeded max depth")
	outline: gostd.Json_Document
	parsed := gostd.json_outline(&outline, raw[1:len(raw)-1], a, 1)
	defer gostd.json_error_destroy(&parsed)
	defer gostd.json_destroy(&outline)
	testing.expect_value(t, parsed.kind, .None)
	testing.expect_value(t, outline.used, 20_000)
}

@(private)
expect_outline_error :: proc(t: ^testing.T, input: string, want := "") {
	a := context.allocator
	full, outline: gostd.Json_Document
	base := gostd.json_parse(&full, transmute([]byte)input, a)
	err := gostd.json_outline(&outline, transmute([]byte)input, a, 1)
	defer gostd.json_destroy(&full)
	defer gostd.json_destroy(&outline)
	defer gostd.json_error_destroy(&base)
	defer gostd.json_error_destroy(&err)
	testing.expect_value(t, base.kind, .Syntax)
	if want != "" do testing.expect_value(t, base.text, want)
	testing.expect_value(t, err.kind, base.kind)
	testing.expect_value(t, err.text, base.text)
	testing.expect_value(t, outline.used, full.used)
}

@(test)
json_outline_releases_failed_allocations :: proc(t: ^testing.T) {
	a := context.allocator
	for input in ([?]string{`{"a":[{"b":"\u0041"}],"escaped\u0020key":"\ufffd"}`, `{"a":[{"b":"\x"}]}`}) {
		for at := 1; ; at += 1 {
			tracking: mem.Tracking_Allocator
			mem.tracking_allocator_init(&tracking, a)
			defer mem.tracking_allocator_destroy(&tracking)
			failing := Failing{mem.tracking_allocator(&tracking), at, 0}
			allocator := mem.Allocator{fail_allocation, &failing}
			doc: gostd.Json_Document
			err := gostd.json_outline(&doc, transmute([]byte)input, allocator, 3)
			if failing.calls == at {
				testing.expect_value(t, err.kind, .Out_Of_Memory)
				testing.expect(t, doc.allocator.procedure == nil)
			}
			gostd.json_destroy(&doc)
			gostd.json_error_destroy(&err)
			testing.expect_value(t, len(tracking.allocation_map), 0)
			if failing.calls < at do break
		}
	}
}

@(test)
json_outline_skips_child_allocations :: proc(t: ^testing.T) {
	a := context.allocator
	for object in ([?]bool{false, true}) {
		row := `"escaped\u0020name":"escaped\u0020value"` if object else `"escaped\u0020value"`
		count :: 10_000
		buffer, err := make([]byte, (len(row) + 1) * count + 32, a)
		if !testing.expect_value(t, err, nil) do return
		defer delete(buffer, a)
		out := gostd.Json_Out{buffer = buffer}
		gostd.json_append_raw(&out, `{"nested":[{` if object else `{"nested":[[`)
		for i in 0..<count {
			if i != 0 do gostd.json_append_raw(&out, ",")
			gostd.json_append_raw(&out, row)
		}
		gostd.json_append_raw(&out, "}]} " if object else "]]} ")
		tracking: mem.Tracking_Allocator
		mem.tracking_allocator_init(&tracking, a)
		defer mem.tracking_allocator_destroy(&tracking)
		doc: gostd.Json_Document
		parsed := gostd.json_outline(&doc, buffer[:out.used], mem.tracking_allocator(&tracking), 2)
		defer gostd.json_error_destroy(&parsed)
		defer gostd.json_destroy(&doc)
		if !testing.expect(t, parsed.kind == .None, parsed.text) do continue
		testing.expect(t, tracking.total_memory_allocated < 4096, "outline allocated skipped children")
		node := doc.root.members[0].value.items[0]
		testing.expect_value(t, node.kind, .Object if object else .Array)
		testing.expect(t, node.items == nil && node.members == nil)
	}
}

