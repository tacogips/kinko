#+test
package parity_sync_run

import "core:strings"
import "core:testing"
import "../../../src/fault"
import "../../../src/sync/model"
import "../../../src/sync/run"
import "../../fixture"

@(test)
TestSyncProgressFormatsAndOmitsEmptyJSONIDs :: proc(t: ^testing.T) {
	b: fixture.Bench
	fixture.make_runtime(t, &b)
	p := run.Progress{.Auto, &b.rt.stderr}
	if !no_error(t, run.emit(&p, "push", "preflight", {}, {}, "started")) do return
	testing.expect_value(t, strings.to_string(b.stderr), "push preflight action= entry= status=started\n")
	strings.builder_reset(&b.stderr)
	p.mode = .Jsonl
	if !no_error(t, run.emit(&p, "pull", "complete", {}, {}, "confirmed")) do return
	testing.expect_value(t, strings.to_string(b.stderr), `{"operation":"pull","phase":"complete","status":"confirmed"}` + "\n")
	strings.builder_reset(&b.stderr)
	action, entry := model.sha256_hex("action"), model.sha256_hex("entry")
	if !no_error(t, run.emit(&p, "pull", "execute", action, entry, "<started>")) do return
	want, ae := strings.concatenate({
		`{"operation":"pull","phase":"execute","action_id":"`, model.digest_text(&action),
		`","entry_id":"`, model.digest_text(&entry), `","status":"\u003cstarted\u003e"}`, "\n",
	})
	if !testing.expect(t, ae == nil) do return
	defer delete(want)
	testing.expect_value(t, strings.to_string(b.stderr), want)
	p = {mode = .None}
	no_error(t, run.emit(&p, "push", "preflight", {}, {}, "started"))
	_, err := run.parse_progress("other", context.allocator)
	defer fault.destroy(&err)
	testing.expect_value(t, err.text, `unsupported sync progress mode "other"`)
}
