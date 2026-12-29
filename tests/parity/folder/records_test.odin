#+test
package parity_folder

import "core:crypto"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"

import "../../../src/fault"
import "../../../src/folder"
import "../../../src/gostd"
import "../../../src/vault"
import "../../fixture"

FOLDER_BYTES :: #load("../../vectors/folder/records.json", string)
IDENTITY_VECTOR :: #load("../../vectors/folder/identity.tsv", string)
DECODE_ERRORS :: #load("../../vectors/folder/decode-errors.tsv", string)

@(test)
oracle_record_and_image_secret :: proc(t: ^testing.T) {
	cfg := vault.Config{allocator = A()}
	defer vault.destroy_config(&cfg)
	if !testing.expect(t, vault.put_config(&cfg, folder.CONFIG_KEY, FOLDER_BYTES) == nil) do return
	records, err := folder.load_records(&cfg, A())
	defer folder.destroy_records(&records)
	if !ok(t, err) || !testing.expect_value(t, len(records.items), 1) do return
	r := &records.items[0]
	parts, ae := strings.split(strings.trim_space(IDENTITY_VECTOR), "\n", A())
	if !testing.expect(t, ae == nil && len(parts) == 2) do return
	defer delete(parts, A())
	fields, fe := strings.split(parts[1], "\t", A())
	if !testing.expect(t, fe == nil && len(fields) == 5) do return
	defer delete(fields, A())
	testing.expect_value(t, r.profile, fields[0])
	testing.expect_value(t, r.path, fields[1])
	testing.expect_value(t, r.name, fields[2])
	testing.expect_value(t, r.folder_id, fields[3])
	dek: vault.Dek
	defer crypto.zero_explicit(&dek, size_of(dek))
	password: [44]byte
	defer crypto.zero_explicit(&password, size_of(password))
	id: [64]byte
	ok(t, folder.derive_id(r.profile, "/tmp/../tmp/proj//", r.name, &id, A()))
	testing.expect_value(t, string(id[:]), fields[3])
	for &b, i in dek do b = byte(i)
	ok(t, folder.derive_secret(&dek, r, &password, A()))
	testing.expect(t, string(password[:43]) == fields[4] && password[43] == '\n', "image secret differs from oracle")
	if ok(t, folder.store_records(&cfg, &records, A())) {
		testing.expect_value(t, cfg.values[folder.CONFIG_KEY], gostd.trim_space(FOLDER_BYTES))
	}
}

@(test)
records_preserve_sorted_keys_nulls_and_go_encoding :: proc(t: ^testing.T) {
	cfg := vault.Config{allocator = A()}
	defer vault.destroy_config(&cfg)
	raw :: `{"unrelated":true,"FOLDERS":[{"name":"z","profile":"default","path":"c/../project"},{"name":"old","profile":"default","path":"project"},null],"folders":[{"name":"z\u2028é","unknown":[1],"path":null},{"NAME":"a<b","backend":"k"},{"backend":null}]}`
	if !testing.expect(t, vault.put_config(&cfg, folder.CONFIG_KEY, raw) == nil) do return
	records, err := folder.load_records(&cfg, A())
	defer folder.destroy_records(&records)
	if !ok(t, err) || !testing.expect_value(t, len(records.items), 3) do return
	testing.expect_value(t, records.items[0].created_at, folder.ZERO_TIME)
	testing.expect_value(t, records.items[0].name, "")
	testing.expect_value(t, records.items[1].name, "z\u2028é")
	testing.expect_value(t, records.items[2].name, "a<b")
	pos, e := folder.find(&records, "default", "project", "z\u2028é", A())
	ok(t, e)
	testing.expect_value(t, pos, 1)
	ok(t, folder.store_records(&cfg, &records, A()))
	text := cfg.values[folder.CONFIG_KEY]
	testing.expect(t, strings.contains(text, `"name":"a\u003cb"`))
	testing.expect(t, strings.contains(text, `"name":"z\u2028é"`))
	testing.expect(t, !strings.contains(text, "unknown") && !strings.contains(text, "unrelated"))
	folder.destroy_records(&records)
	ok(t, folder.store_records(&cfg, &records, A()))
	testing.expect(t, folder.CONFIG_KEY not_in cfg.values)
}

@(test)
record_times_normalize_and_validate_go_bounds :: proc(t: ^testing.T) {
	for pair in ([?][2]string{
		{"2024-02-29T1:24:23,234567890100-00:00", "2024-02-29T01:24:23.23456789Z"},
		{"2024-02-29T01:24:23.12+09:60", "2024-02-29T01:24:23.12+10:00"},
		{"2024-02-29T01:24:23+24:00", "2024-02-29T01:24:23+24:00"},
		{"2024-02-29T01:24:23+09:00", "2024-02-29T01:24:23+09:00"},
		{"2024-02-29T01:24:23+09:60", "2024-02-29T01:24:23+10:00"},
		{"2024-02-29T01:24:23+00:00", "2024-02-29T01:24:23Z"},
	}) {
		cfg := vault.Config{allocator = A()}
		defer vault.destroy_config(&cfg)
		buf: [180]byte
		raw := fmt.bprintf(buf[:], `{{"folders":[{{"created_at":"%s","updated_at":null}}]}}`, pair[0])
		if !testing.expect(t, vault.put_config(&cfg, folder.CONFIG_KEY, raw) == nil) do return
		records, err := folder.load_records(&cfg, A())
		defer folder.destroy_records(&records)
		if !ok(t, err) || !testing.expect_value(t, len(records.items), 1) do return
		testing.expect_value(t, records.items[0].created_at, pair[1])
		testing.expect_value(t, records.items[0].updated_at, folder.ZERO_TIME)
		if strings.has_suffix(pair[1], "+24:00") {
			save_err := folder.store_records(&cfg, &records, A())
			defer fault.destroy(&save_err)
			testing.expect_value(t, save_err.text, "encode folder config: timezone hour outside of range [0,23]")
			testing.expect_value(t, cfg.values[folder.CONFIG_KEY], raw)
		} else {
			ok(t, folder.store_records(&cfg, &records, A()))
		}
	}
}

@(test)
record_decoder_matches_go_vectors :: proc(t: ^testing.T) {
	lines, ae := strings.split(strings.trim_suffix(DECODE_ERRORS, "\n"), "\n", A())
	if !testing.expect(t, ae == nil && len(lines) > 1) do return
	defer delete(lines, A())
	for line, i in lines[1:] {
		tab := strings.index_byte(line, '\t')
		if !testing.expectf(t, tab > 0 && tab + 1 < len(line), "invalid vector on line %d", i + 2) do return
		raw, want := line[:tab], line[tab + 1:]
		cfg := vault.Config{allocator = A()}
		defer vault.destroy_config(&cfg)
		if !testing.expect(t, vault.put_config(&cfg, folder.CONFIG_KEY, raw) == nil) do return
		records, err := folder.load_records(&cfg, A())
		defer folder.destroy_records(&records)
		defer fault.destroy(&err)
		if strings.has_prefix(want, "{") {
			if testing.expectf(t, err.kind == .None, "%q: %s", raw, err.text) &&
			   ok(t, folder.store_records(&cfg, &records, A())) {
				testing.expect_value(t, cfg.values[folder.CONFIG_KEY], want)
			}
		} else {
			expected, e := strings.concatenate({"decode folder config: ", want}, A())
			if !testing.expect(t, e == nil) do return
			defer delete(expected, A())
			testing.expectf(t, err.kind != .None && err.text == expected,
				"vector %d (%q): expected %q, got %q", i + 2, raw, expected, err.text)
			testing.expect_value(t, len(records.items), 0)
		}
	}
}

Fail :: struct { a: mem.Allocator, fail_at, count: int }
fail_alloc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	f := (^Fail)(data)
	if mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed {
		f.count += 1
		if f.count == f.fail_at do return nil, .Out_Of_Memory
	}
	return f.a.procedure(f.a.data, mode, size, alignment, old, old_size, loc)
}

@(test)
record_decode_releases_every_partial_allocation :: proc(t: ^testing.T) {
	for test in ([?]struct { raw: string, kind: fault.Kind }{
		{FOLDER_BYTES, .None},
		{`{"FOLDERS":[{"name":"first"},{"path":{}}]}`, .Other},
		{`{"folders":[{"name":"first","created_at":"2024-02-29T01:02:03+0900"}]}`, .Other},
		{`{"folders":[{"name":"first","updated_at":"2024-02-29T01:02:03Zextra"}]}`, .Other},
	}) {
		sweep_record_allocations(t, test.raw, test.kind)
	}
}

sweep_record_allocations :: proc(t: ^testing.T, raw: string, terminal: fault.Kind) {
	cfg := vault.Config{allocator = A()}
	defer vault.destroy_config(&cfg)
	if !testing.expect(t, vault.put_config(&cfg, folder.CONFIG_KEY, raw) == nil) do return
	for fail_at in 1..<200 {
		f := Fail{A(), fail_at, 0}
		records, err := folder.load_records(&cfg, {fail_alloc, &f})
		defer folder.destroy_records(&records)
		defer fault.destroy(&err)
		if err.kind != .None do testing.expect_value(t, len(records.items), 0)
		if err.kind == terminal do return
		if !testing.expect_value(t, err.kind, fault.Kind.Out_Of_Memory) do return
	}
	testing.expectf(t, false, "allocation sweep did not reach %v for %q", terminal, raw)
}

@(test)
decoded_record_and_child_secret_are_wiped :: proc(t: ^testing.T) {
	w: fixture.Wiping
	a := fixture.wiping_allocator(&w, {bytes("a<b*é"), bytes("synthetic uncopied secret")})
	cfg := vault.Config{allocator = a}
	if !testing.expect(t, vault.put_config(&cfg, folder.CONFIG_KEY, FOLDER_BYTES) == nil) do return
	records, err := folder.load_records(&cfg, a)
	ok(t, err)
	folder.destroy_records(&records)
	vault.destroy_config(&cfg)
	when ODIN_OS == .Darwin || ODIN_OS == .Linux {
		out, e := folder.run_command("/bin/sh", {"-c", "cat >&2; exit 1"}, "synthetic uncopied secret\n", a, A())
		defer delete(out, A())
		defer fault.destroy(&e)
		testing.expect_value(t, e.text, "/bin/sh failed: exit status 1: [redacted]")
	}
	testing.expect(t, !w.failed && w.freed > 0 && w.blocks == nil)
}
