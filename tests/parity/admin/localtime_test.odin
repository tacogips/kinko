#+test
package parity_admin

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

import "../../../src/admin"
import "../../../src/app"
import "../../../src/gostd"

@(test)
zoneinfo_matches_go :: proc(t: ^testing.T) {
	cases := [?]struct{file: string, sec: i64, expected: string}{
		{"GMT", 1767225600, "2026-01-01 00:00:00 GMT"},
		{"Etc-UTC", 1767225600, "2026-01-01 00:00:00 UTC"},
		{"America-Sao_Paulo", 1767225600, "2025-12-31 21:00:00 -03"},
		{"Australia-Sydney", 1767225600, "2026-01-01 11:00:00 AEDT"},
		{"Pacific-Chatham", 1767225600, "2026-01-01 13:45:00 +1345"},
		{"Europe-Dublin", 1782864000, "2026-07-01 01:00:00 IST"},
		{"America-New_York", 1772953199, "2026-03-08 01:59:59 EST"},
		{"America-New_York", 1772953200, "2026-03-08 03:00:00 EDT"},
		{"America-New_York", 1793512799, "2026-11-01 01:59:59 EDT"},
		{"America-New_York", 1793512800, "2026-11-01 01:00:00 EST"},
		{"America-New_York", 2215061999, "2040-03-11 01:59:59 EST"},
		{"America-New_York", 2215062000, "2040-03-11 03:00:00 EDT"},
		{"America-New_York", 10419778799, "2300-03-11 01:59:59 EST"},
		{"America-New_York", 10419778800, "2300-03-11 03:00:00 EDT"},
		{"America-New_York-v1", 1772953200, "2026-03-08 03:00:00 EDT"},
		{"Antarctica-Troll", 1000000000, "2001-09-09 01:46:40 -00"},
	}
	for test in cases {
		p := fmt.tprintf("tests/vectors/zoneinfo/%s.tzif", test.file)
		data, err := os.read_entire_file(p, context.allocator)
		if !testing.expect(t, err == nil) do continue
		defer delete(data, context.allocator)
		zone_file, ok := admin.parse_tzif(data)
		if !testing.expectf(t, ok, "parse %s", p) do continue
		zone := admin.lookup(&zone_file, test.sec)
		testing.expect_value(t, admin.format_local(test.sec, zone), test.expected)
	}
}

@(test)
zoneinfo_rejects_truncated_tables_and_unknown_versions :: proc(t: ^testing.T) {
	data, err := os.read_entire_file("tests/vectors/zoneinfo/America-New_York-v1.tzif", context.allocator)
	if !testing.expect(t, err == nil) do return
	defer delete(data, context.allocator)
	for end in 0 ..< len(data) {
		_, ok := admin.parse_tzif(data[:end])
		testing.expectf(t, !ok, "accepted a truncated version 1 file of length %d", end)
	}
	data[4] = '4'
	_, ok := admin.parse_tzif(data)
	testing.expect(t, !ok)
}

@(test)
zoneinfo_handles_defaults_and_three_footer_rules :: proc(t: ^testing.T) {
	testing.expect_value(t, admin.format_local(EPOCH, {name = "JST", offset = 9 * 3600}), "2026-01-01 09:00:00 JST")
	testing.expect_value(t, admin.format_local(EPOCH, {offset = -1800}), "2025-12-31 23:30:00 -0030")
	cases := [?]struct{rule: string, sec: i64, name: string}{
		{"EST5EDT", 1772953200, "EDT"},
		{"EST5EDT,M3.2.0,M11.1.0", 1772953199, "EST"},
		{"UTC0DST,J60/0,J61/0", 1772323200, "DST"},
		{"UTC0DST,59/0,60/0", 1772323200, "DST"},
		{"<+10>-10<+11>,M10.1.0,M4.1.0", EPOCH, "+11"},
	}
	for test in cases {
		zone, ok := admin.footer_zone(test.rule, test.sec)
		testing.expect(t, ok)
		testing.expect_value(t, zone.name, test.name)
	}
	_, valid := admin.footer_zone("broken", EPOCH)
	testing.expect(t, !valid)
}

@(test)
zone_source_uses_the_environment_snapshot :: proc(t: ^testing.T) {
	env: app.Environment
	zone := admin.local_zone(&env, EPOCH)
	testing.expect(t, admin.format_local(EPOCH, zone) != "")
	blank := [1]string{"TZ="}
	env.vars = blank[:]
	testing.expect_value(t, admin.local_zone(&env, EPOCH).name, "UTC")
	named := [1]string{"TZ=:GMT"}
	env.vars = named[:]
	testing.expect_value(t, admin.local_zone(&env, EPOCH).name, "GMT")
	cwd, err := os.get_working_directory(context.temp_allocator)
	if !testing.expect(t, err == nil) do return
	absolute := [1]string{fmt.tprintf("TZ=:%s/tests/vectors/zoneinfo/Australia-Sydney.tzif", cwd)}
	env.vars = absolute[:]
	testing.expect_value(t, admin.local_zone(&env, EPOCH).name, "AEDT")
}

@(test)
explosion_path_and_token_match_go :: proc(t: ^testing.T) {
	cases := [?]struct{path, base: string, want: bool}{
		{"/tmp/key", "/", true},
		{"/tmpfoo", "/tmp", false},
		{"/tmp/..x", "/tmp", false},
		{"tmp/file", "/tmp", false},
		{"tmp/file", ".", true},
	}
	for test in cases {
		testing.expect_value(t, admin.is_within(test.path, test.base), test.want)
	}
	token := admin.explosion_token("/tmp/kinko-kat")
	testing.expect_value(t, string(token[:]), "D66EBAFCE936")
}

// The earlier implementation, word by word. It was compared with Go.
within_by_words :: proc(path, base: string) -> bool {
	if path == base do return true
	p, b := path, base
	if b == "." do b = ""
	if gostd.is_abs_path(p) != gostd.is_abs_path(b) do return false
	next :: proc(s: ^string) -> string {
		i := strings.index_byte(s^, '/')
		if i < 0 { i = len(s) }
		word := s[:i]
		s^ = s[min(i + 1, len(s)):]
		return word
	}
	for b != "" {
		if next(&p) != next(&b) do return false
	}
	return !strings.has_prefix(p, "..")
}

@(test)
explosion_path_kernel_matches_the_word_comparison :: proc(t: ^testing.T) {
	Path :: struct { text: [5]byte, n: int }
	paths: [dynamic]Path
	defer delete(paths)
	alphabet := "/.ab"
	for n in 1..=5 {
		for code in 0..<(1 << uint(2 * n)) {
			path := Path{n = n}
			for i in 0..<n do path.text[i] = alphabet[(code >> uint(2 * i)) & 3]
			clean, err := gostd.clean_path(string(path.text[:n]), context.temp_allocator)
			assert(err == nil)
			if clean == string(path.text[:n]) do append(&paths, path)
		}
		free_all(context.temp_allocator)
	}
	inside := 0
	for &path in paths {
		for &base in paths {
			p, b := string(path.text[:path.n]), string(base.text[:base.n])
			want := within_by_words(p, b)
			if want do inside += 1
			if !testing.expectf(t, admin.is_within(p, b) == want, "%q below %q", p, b) do return
		}
	}
	testing.expect(t, len(paths) > 400 && inside > len(paths))
}
