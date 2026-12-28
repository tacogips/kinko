package parity_sync_plan

import "core:mem/virtual"
import "core:strings"
import "core:testing"
import "../../../src/bws/format"
import "../../../src/sync"

@(test)
TestDeriveScopeHashV2DistinctDomainAndStable :: proc(t: ^testing.T) {
	a := format.scope_hash(1, "p", "path", "work/a&b")
	b := format.scope_hash(2, "p", "path", "work/a&b")
	testing.expect(t, a != b)
	testing.expect_value(t, string(b[:]), "fd6c2b6a")
}

@(test)
TestBWSFormatTwoNoteContainsLogicalPathOnly :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	c := context_for(&format.FORMAT, a)
	n := format.Note{2, MACHINE, "p", "path", "work/a&b", "K2"}
	text, err := format.encode_note(n, a)
	testing.expect_value(t, err.text, "")
	testing.expect_value(t, text, `{"kinko_sync_format":2,"machine_id":"0123456789abcdef","profile":"p","scope":"path","logical_path":"work/a\u0026b","key":"K2"}`)
	parsed, failure := format.parse_note(text, a)
	testing.expect_value(t, failure.text, "")
	testing.expect(t, parsed == n)
	name := format.build_name(2, id_for(c, "K2", "p", "logical:work/a&b"), a)
	testing.expect_value(t, name, "0123456789abcdef_fd6c2b6a_K2")
	testing.expect_value(t, format.check_name(MACHINE, name, parsed).text, "")
}

@(test)
TestBWSFormatTwoSharedNoteOmitsPortablePathFields :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	text, err := format.encode_note({2, MACHINE, "", "shared", "", "KEY"}, a)
	testing.expect_value(t, err.text, "")
	testing.expect_value(t, text, `{"kinko_sync_format":2,"machine_id":"0123456789abcdef","scope":"shared","key":"KEY"}`)
	_, err = format.encode_note({2, MACHINE, "", "shared", "", sync.RESERVED_KEY}, a)
	testing.expect(t, strings.contains(err.text, "reserved BWS access-token key"))
}
