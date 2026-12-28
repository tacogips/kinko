#+test
package parity_sync_run

import "core:testing"
import "../../../src/fault"
import "../../../src/provider"
import "../../../src/sync/run"
import "../../../src/storage"
import "core:mem"
import "../../../src/sync/run/durable"

@(test)
TestWithSyncReadRetryUsesFakeClockJitterRetryAfterAndBounds :: proc(t: ^testing.T) {
	probe := Retry_Trace{random = 250_000_000, retry_after_s = 10}
	sys := storage.System{
		data = &probe,
		random = proc(data: rawptr, bytes: []byte) -> bool {
			p := cast(^Retry_Trace)data
			for &b, i in bytes do b = byte(p.random >> uint(8 * i))
			return true
		},
		pause = proc(data: rawptr, ns: i64) {
			p := cast(^Retry_Trace)data
			p.delays[p.waits] = ns
			p.waits += 1
		},
	}
	p := provider.Provider{
		data = &probe, capabilities = {.Read},
		list = proc(data: rawptr, _: mem.Allocator) -> (provider.Batch, provider.Fault) {
			p := cast(^Retry_Trace)data
			p.calls += 1
			if p.calls <= 2 {
				return {}, {err = fault.fixed(1, "fixture retry"), class = .Transient, retry_after_s = p.retry_after_s if p.calls == 2 else 0}
			}
			return {}, {}
		},
	}
	r := run.Reader{&p, &sys, {3, 500_000_000, 2_000_000_000, 3_000_000_000}, {}}
	batch, err := run.read_list(&r, context.allocator)
	defer provider.destroy_batch(&batch)
	if !no_error(t, err.err) do return
	testing.expect_value(t, probe.calls, 3)
	testing.expect_value(t, probe.waits, 2)
	testing.expect_value(t, probe.delays, [4]i64{250_000_000, 2_000_000_000, 0, 0})
	testing.expect_value(t, r.budget.waited_all, u64(2_250_000_000))
	probe.calls = 0
	r.budget.waited_all = durable.GLOBAL_BUDGET
	b, exhausted := run.read_list(&r, context.allocator)
	defer provider.destroy_batch(&b)
	defer fault.destroy(&exhausted.err)
	testing.expect_value(t, exhausted.err.text, "sync retry delay budget exhausted after 5m0s: fixture retry")
	testing.expect_value(t, probe.waits, 2)
	for seconds in ([?]i64{61, -1, min(i64), max(i64)}) {
		probe = {calls = 1, random = 250_000_000, retry_after_s = seconds}
		r.budget = {}
		r.policy.max_delay = durable.MAX_DELAY
		r.policy.total = durable.MAX_DELAY
		response, problem := run.read_list(&r, context.allocator)
		defer provider.destroy_batch(&response)
		if !no_error(t, problem.err) do return
		testing.expect_value(t, probe.waits, 1)
		testing.expect_value(t, probe.delays[0], i64(durable.MAX_DELAY) if seconds > 0 else 250_000_000)
	}
}

@(test)
TestSyncRetryPolicyRejectsExcessiveLimits :: proc(t: ^testing.T) {
	for n in ([?]i64{-1, 11, max(i64)}) {
		_, bad := run.parse_retry(n, 30_000_000_000)
		testing.expect_value(t, bad.text, "sync max retries must be between 0 and 10")
	}
	for d in ([?]i64{-1, 1, 60_000_000_001, max(i64)}) {
		_, bad := run.parse_retry(5, d)
		testing.expect_value(t, bad.text, "sync retry delays are invalid or exceed the 60 second maximum")
	}
	p, err := run.parse_retry(10, 60_000_000_000)
	testing.expect(t, err.kind == .None && durable.valid_policy(p))
}
