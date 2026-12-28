package run

import "core:mem"
import "durable"
import "../../fault"
import "../../gostd"
import provider_api "../../provider"
import "../../storage"

DEFAULT_RETRY :: durable.Policy{5, 500_000_000, 30_000_000_000, 120_000_000_000}
Retry_Budget :: struct { waited_all: u64 }
Reader :: struct {
	provider: ^provider_api.Provider,
	sys: ^storage.System,
	policy: durable.Policy,
	budget: Retry_Budget,
}

parse_retry :: proc(max_retries, max_delay_ns: i64) -> (durable.Policy, fault.Error) {
	if max_retries < 0 || max_retries > i64(durable.MAX_RETRIES) {
		return {}, fault.fixed(1, "sync max retries must be between 0 and 10")
	}
	if max_delay_ns < i64(DEFAULT_RETRY.initial) || max_delay_ns > i64(durable.MAX_DELAY) {
		return {}, fault.fixed(1, "sync retry delays are invalid or exceed the 60 second maximum")
	}
	return {u32(max_retries), DEFAULT_RETRY.initial, u64(max_delay_ns), DEFAULT_RETRY.total}, {}
}

read_list :: proc(r: ^Reader, a: mem.Allocator) -> (provider_api.Batch, provider_api.Fault) {
	return retry_read(r, false, "", a)
}

read_one :: proc(r: ^Reader, id: string, a: mem.Allocator) -> (provider_api.Batch, provider_api.Fault) {
	return retry_read(r, true, id, a)
}

@(private)
retry_read :: proc(r: ^Reader, one: bool, id: string, a: mem.Allocator) -> (provider_api.Batch, provider_api.Fault) {
	p := r.provider
	policy := r.policy
	if !durable.valid_policy(policy) {
		return {}, {err = fault.fixed(1, "sync retry policy is invalid"), class = .Refused}
	}
	clock := durable.Clock{cap = policy.initial, waited_all = r.budget.waited_all}
	for {
		batch: provider_api.Batch
		problem: provider_api.Fault
		if one {
			batch, problem = p.reread(p.data, id, a)
		} else {
			batch, problem = p.list(p.data, a)
		}
		if problem.err.kind == .None && one && len(batch.records) != 1 {
			provider_api.destroy_batch(&batch)
			return {}, {err = fault.fixed(1, "provider reread did not return one record"), class = .Bad_Response}
		}
		if !provider_api.retryable(problem) || clock.attempt >= policy.retries do return batch, problem
		provider_api.destroy_batch(&batch)
		random: [8]byte
		if !r.sys.random(r.sys.data, random[:]) {
			fault.destroy(&problem.err)
			return {}, {err = fault.fixed(1, "calculate sync retry delay: random source failed"), class = .Refused}
		}
		draw: u64
		for b, i in random do draw |= u64(b) << uint(i * 8)
		delay := u64(clamp(problem.retry_after_s, 0, 60)) * 1_000_000_000
		decision := durable.next_retry(policy, clock, true, draw % (clock.cap + 1), delay)
		switch decision.verdict {
		case .Give_Up: return {}, problem
		case .Exhausted:
			buf: [64]byte
			text := gostd.format_duration(i64(clock.waited_all), buf[:])
			msg := provider_api.message(problem.err.code, {"sync retry delay budget exhausted after ", text, ": ", problem.err.text}, a)
			fault.destroy(&problem.err)
			problem.err = msg
			return {}, problem
		case .Wait:
			fault.destroy(&problem.err)
			r.sys.pause(r.sys.data, i64(decision.delay))
			clock = decision.clock
			r.budget.waited_all = clock.waited_all
		}
	}
}
