#+test
package parity_sync_run

import "core:strings"
import "core:testing"
import "../../../src/provider"
import "../../../src/sync/model"
import "../../../src/sync/run"
import engine "../../fixture/sync_engine"
import "../../../src/storage"
import fake "../../fixture/fake_bws"

SOURCE_MACHINE :: "fedcba9876543210"

bootstrap_fixture :: proc(t: ^testing.T, s: ^Test_Run, disk: ^run.Snapshot, batch: ^provider.Batch, c: ^model.Context, values: [3]int) -> bool {
	if !setup(t, s) || !put_local(t, s, values) || !no_error(t, load_disk(s, disk)) do return false
	c^ = s.remote.ctx
	s.remote.ctx.machine = SOURCE_MACHINE
	engine.set_remote(&s.remote, 0, 2)
	engine.set_remote(&s.remote, 1, 3)
	problem: provider.Fault
	batch^, problem = s.adapter.list(s.adapter.data, s.host.backing)
	return no_error(t, problem.err)
}

LEGACY_ARGS := [3]provider.Option{
	{"project-id", "fixture-project", true},
	{"bws-transport", "cli-legacy", true},
	{"allow-secret-argv", "true", true},
}
READ_ARGS := [1]provider.Option{{"project-id", "fixture-project", true}}
REMOTE_ROW :: `[{"id":"original","organizationId":"","projectId":"fixture-project","key":"0123456789abcdef_402883a7_SEVEN","value":"fixture-value-two","note":"{\"kinko_sync_format\":1,\"machine_id\":\"0123456789abcdef\",\"scope\":\"shared\",\"key\":\"SEVEN\"}","revisionDate":"original-revision"}]`

bind_fake :: proc(t: ^testing.T, s: ^Test_Run, bin: string) -> bool {
	env, ae := make([]string, len(s.bench.rt.env.vars) + 3, s.a)
	if !testing.expect(t, ae == nil) do return false
	copy(env, s.bench.rt.env.vars)
	i := len(s.bench.rt.env.vars)
	env[i], ae = strings.concatenate({"KINKO_BWS_BIN=", bin}, s.a)
	if !testing.expect(t, ae == nil) do return false
	env[i+1] = "KINKO_BWS_ACCESS_TOKEN=" + fake.TOKEN
	env[i+2] = "KINKO_BWS_SERVER_URL=https://example.invalid"
	s.bench.rt.env.vars = env
	return true
}

Retry_Trace :: struct { calls, waits: int, delays: [4]i64, random: u64, retry_after_s: i64 }

Rename_Failure :: struct { target: string, at, seen: int }

fail_rename :: proc(data: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
	h := cast(^Rename_Failure)data
	if step == .Rename && strings.has_suffix(path, h.target) {
		h.seen += 1
		if h.seen == h.at do return 5
	}
	return 0
}
