#+test
package parity_sync_run

import "core:strings"
import "core:testing"
import "../../../src/fault"
import "../../../src/sync/run"
import engine "../../fixture/sync_engine"
import "core:encoding/json"
import "../../../src/sync"
import fake "../../fixture/fake_bws"

@(test)
TestLegacySyncEngineRejectsDuplicateReservedRemoteNames :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	rows := [2]struct { id, projectId, key, value, note, revisionDate: string }{}
	id := engine.identity(&s.remote, 0)
	id.key = sync.RESERVED_KEY
	name, note, intended_err := s.desc.format.intended(id, s.a)
	if !no_error(t, intended_err) do return
	for &row, i in rows {
		row = {engine.IDS[i], "fixture-project", name, engine.VALUES[1], note, engine.REVISIONS[1]}
	}
	raw, ae := json.marshal(rows, allocator = s.a)
	if !testing.expect(t, ae == nil) do return
	paths, err := fake.fake_bws_paths(s.bench.root, s.a, string(raw))
	defer fake.destroy_paths(&paths, s.a)
	if !no_error(t, err) || !bind_fake(t, &s, paths.remote) do return
	context.allocator = s.a
	authenticate(&s)
	got := run.sync_direction(&s.host, {
		common = {provider = "bws", args = READ_ARGS[:], selector = s.selector},
		operation = .Pull, dry_run = true, progress = .None,
	})
	defer fault.destroy(&got)
	testing.expect_value(t, got.code, 11)
	testing.expect(t, strings.contains(got.cause, "duplicate machine-owned"))
	testing.expect(t, !strings.contains(got.text, engine.VALUES[1]))
}
