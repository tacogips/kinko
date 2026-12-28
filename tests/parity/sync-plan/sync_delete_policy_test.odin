package parity_sync_plan

import "core:mem/virtual"
import "core:strings"
import "core:testing"
import "../../../src/bws/format"
import "../../../src/fault"
import "../../../src/sync"
import "../../../src/sync/kernel"
import "../../../src/sync/model"

@(test)
parse_delete_mode_accepts_default_and_supported_values :: proc(t: ^testing.T) {
	cases := [?]struct {input: string, want: kernel.Delete_Mode}{
		{"", .Auto}, {"auto", .Auto}, {"keep", .Keep}, {"confirm", .Confirm},
	}
	for tc in cases {
		mode, err := sync.parse_delete_mode(tc.input, context.allocator)
		defer fault.destroy(&err)
		testing.expect_value(t, err.kind, fault.Kind.None)
		testing.expect_value(t, mode, tc.want)
	}
	_, err := sync.parse_delete_mode("force", context.allocator)
	defer fault.destroy(&err)
	testing.expect_value(t, err.code, fault.EXIT_FAILURE)
	testing.expect_value(t, err.text, `unsupported sync deletion mode "force"`)
}

@(test)
TestApplySyncDeletionPolicy :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	rows := [?]struct {mode: kernel.Delete_Mode, yes, allowed: bool, kind: kernel.Kind, error: string}{
		{.Auto, false, true, .Delete, ""}, {.Auto, false, false, .Delete, "lacks baseline"},
		{.Keep, false, false, .Ignore, ""}, {.Confirm, false, true, .Delete, "requires yes"}, {.Confirm, true, true, .Delete, ""},
	}
	f := &format.FORMAT
	c := context_for(f, a)
	for tc in rows {
		p := hand_plan(.Push, c, f, .Delete, false, true, tc.allowed, a)
		before := p.digest
		err := sync.limit_deletions(&p, f, tc.mode, tc.yes, a)
		if tc.error != "" {
			testing.expect(t, strings.contains(err.text, tc.error) && p.digest == before)
		} else {
			testing.expect_value(t, err.text, "")
			testing.expect_value(t, p.actions[0].kind, tc.kind)
			if tc.kind == .Delete do testing.expect(t, p.actions[0].needs == {.Delete})
			testing.expect_value(t, model.check_plan(&p, f, a).text, "")
		}
	}
}
