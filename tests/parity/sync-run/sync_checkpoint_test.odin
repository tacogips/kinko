#+test
package parity_sync_run

import "core:strings"
import "core:testing"
import "../../../src/fault"
import "../../../src/sync/model"
import "../../../src/sync/run"
import engine "../../fixture/sync_engine"
import "../../../src/sync/run/durable"

@(test)
TestReconcileAmbiguousMutationsUsesExactRules :: proc(t: ^testing.T) {
	for scenario in 0..=2 {
		s: Test_Run
		defer teardown(&s)
		if !setup(t, &s) || !put_local(t, &s, {1, 0, 0}) do return
		Ambiguous :: struct { remote: ^engine.Remote, calls, scenario: int }
		probe := Ambiguous{&s.remote, 0, scenario}
		s.host.hook = {&probe, proc(data: rawptr, step: durable.Do) -> bool {
			p := cast(^Ambiguous)data
			if step != .Send do return true
			p.calls += 1
			if p.calls == 1 {
				p.remote.reply = .Lost if p.scenario < 2 else .Dropped
			} else if p.calls == 2 {
				switch p.scenario {
				case 0: p.remote.copies[0] = 2
				case 1: p.remote.there[0] = 3
				case 2: p.remote.reply = .Dropped
				}
			}
			return true
		}}
		got := run_once(t, &s)
		defer fault.destroy(&got.err)
		expected := [?]string{
			"ambiguous create reconciliation found multiple exact matches",
			"ambiguous create reconciliation found changed remote content",
			"mutation outcome remained ambiguous after one conditional retry",
		}
		testing.expectf(t, got.failed == .Run && strings.contains(got.err.text, expected[scenario]), "%s", got.err.text)
		testing.expect(t, got.result.partial)
		testing.expect_value(t, s.remote.calls.create, 2 if scenario == 2 else 1)
	}
}

@(test)
TestSyncCheckpointCodecIsValueFreeAndFailsClosed :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) || !put_local(t, &s, {1, 2, 0}) do return
	executed := run_once(t, &s)
	if !no_error(t, executed.err) do return
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	text := disk.stored.text
	testing.expect(t, !strings.contains(text, engine.VALUES[1]) && !strings.contains(text, engine.VALUES[2]))
	anchor :: `"confirmed":[{"action_id":"`
	start := strings.index(text, anchor)
	if !testing.expect(t, start >= 0) do return
	id_start := start + len(anchor)
	if !testing.expect(t, id_start+64 <= len(text)) do return
	state, state_err := read_state(&s, &disk)
	if !no_error(t, state_err) do return
	checkpoint, present := state.checkpoint.?
	if !testing.expect(t, present && len(checkpoint.confirmed) == 2) do return
	corrupt, ae := strings.concatenate({text[:id_start],
		model.digest_text(&checkpoint.confirmed[1].action_id), text[id_start+64:]}, s.a)
	if !testing.expect(t, ae == nil) do return
	stored, parse_err := s.desc.format.open_state(corrupt, s.a)
	if !no_error(t, parse_err) do return
	_, failure := s.desc.format.read_state(&stored, &s.remote.ctx, s.a)
	defer fault.destroy(&failure)
	testing.expect(t, strings.contains(failure.text, "not an exact plan prefix"))
}
