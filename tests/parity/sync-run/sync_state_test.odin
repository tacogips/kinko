#+test
package parity_sync_run

import "core:testing"
import "../../../src/sync/model"
import "../../../src/sync/run"
import engine "../../fixture/sync_engine"
import "../../../src/vault"

@(test)
TestBWSSyncStateRealEncryptedConfigRoundTripAndCoexistence :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	if !testing.expect(t, vault.put_config(&disk.config, "folders.v1", "{\"fixture\":[]}") == nil) do return
	if !testing.expect(t, vault.put_config(&disk.config, "user.setting", "keep-me") == nil) do return
	id := engine.identity(&s.remote, 0)
	text, encode_err := engine.legacy_state(s.desc.format, id, engine.IDS[0], engine.REVISIONS[1], engine.VALUES[1], s.a)
	if !no_error(t, encode_err) do return
	if !no_error(t, run.save_entry(&s.host, &disk, s.desc.state_key, text, s.a)) do return
	testing.expect(t, s.desc.state_key not_in disk.config.values)
	next: run.Snapshot
	defer run.close_snapshot(&next)
	if !no_error(t, load_disk(&s, &next)) do return
	testing.expect_value(t, next.stored.format, 1)
	testing.expect_value(t, next.stored.text, text)
	testing.expect_value(t, next.config.values["folders.v1"], "{\"fixture\":[]}")
	testing.expect_value(t, next.config.values["user.setting"], "keep-me")
	state, err := read_state(&s, &next)
	if !no_error(t, err) do return
	testing.expect_value(t, state.notice, "")
	if !testing.expect_value(t, len(state.baselines), 1) do return
	testing.expect_value(t, state.baselines[0].record_id, engine.IDS[0])
	testing.expect_value(t, state.baselines[0].identity, id)
	testing.expect_value(t, state.baselines[0].value_sha256, model.sha256_hex(engine.VALUES[1]))
}

@(test)
TestSaveBWSSyncStateInitializesFormatAndEntries :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	testing.expect_value(t, disk.stored.format, 0)
	if !no_error(t, run.save_entry(&s.host, &disk, s.desc.state_key, `{"format":1,"entries":{}}`, s.a)) do return
	after: run.Snapshot
	defer run.close_snapshot(&after)
	if !no_error(t, load_disk(&s, &after)) do return
	testing.expect_value(t, after.stored.format, 1)
	testing.expect_value(t, after.stored.text, `{"format":1,"entries":{}}`)
	state, err := read_state(&s, &after)
	if !no_error(t, err) do return
	testing.expect_value(t, len(state.baselines), 0)
}
