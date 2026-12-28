package durable

// Pure decisions of the sync executor. No imports, no strings, no pointers.

// ---- Start of a run ----

Stored  :: enum u8 { None, Prepared, Executing, Complete } // checkpoint found in the state
Resume  :: enum u8 { Auto, Require, Never }
Start   :: enum u8 { Fresh, Same_Plan, Continue, No_Checkpoint, Superseded, Must_Reset, Other_Plan }

// same: the stored plan is the plan just built. continues: every change that the new plan
// makes is an unconfirmed action of the stored plan.
choose_start :: proc(stored: Stored, mode: Resume, same, continues: bool) -> Start {
	if stored == .None {
		if mode == .Require { return .No_Checkpoint }
		return .Fresh
	}
	if stored == .Complete && !same {
		if mode == .Require { return .Superseded }
		return .Fresh
	}
	if mode == .Never { return .Must_Reset }
	if same { return .Same_Plan }
	if continues { return .Continue }
	return .Other_Plan
}

// ---- One change on the other side ----

Change :: enum u8 { Create, Update, Delete }
Look   :: enum u8 { Absent, Pinned, Intended, Other, Unknown } // what a fresh read shows
Move   :: enum u8 { Send, Confirm, Stop }

// sent: how often the change was sent, or may have been sent, without a clear answer.
next_move :: proc(change: Change, look: Look, sent: u8) -> Move {
	untouched := look == .Pinned
	applied := look == .Intended
	if change == .Create { untouched = look == .Absent }
	if change == .Delete { applied = look == .Absent }
	if sent > 0 && applied { return .Confirm }
	if sent < 2 && untouched { return .Send }
	return .Stop
}

// ---- Order of durable steps ----

Do :: enum u8 { Save_Vault, Save_State, Send, Take, Finish }

Run :: struct {
	left:         bool, // actions remain
	remote_next:  bool, // the next action changes the other side
	local_staged: bool, // the working vault has changes
	vault_saved:  bool,
	opened:       bool, // the state on disk names this plan as executing
	unsaved:      bool, // a confirmed change on the other side is not on disk yet
}

next_do :: proc(r: Run) -> Do {
	if r.unsaved { return .Save_State }
	if r.left && !r.remote_next { return .Take }
	if r.local_staged && !r.vault_saved { return .Save_Vault }
	if !r.left { return .Finish }
	if !r.opened { return .Save_State }
	return .Send
}

// ---- Retry of reads. Times are nanoseconds. ----

MAX_RETRIES   :: u32(10)
MAX_DELAY     :: u64(60_000_000_000)
GLOBAL_BUDGET :: u64(300_000_000_000)

Policy  :: struct { retries: u32, initial, max_delay, total: u64 }
Clock   :: struct { attempt: u32, cap, waited, waited_all: u64 }
Verdict :: enum u8 { Wait, Give_Up, Exhausted }
Retry   :: struct { verdict: Verdict, delay: u64, clock: Clock }

valid_policy :: proc(p: Policy) -> bool {
	return p.retries <= MAX_RETRIES && p.initial > 0 && p.initial <= p.max_delay &&
		p.max_delay <= MAX_DELAY && p.total > 0 && p.total <= GLOBAL_BUDGET
}

// jitter is drawn from 0..=c.cap. waited_all is shared by all reads of a command.
next_retry :: proc(p: Policy, c: Clock, transient: bool, jitter, retry_after: u64) -> Retry {
	r := Retry{.Give_Up, 0, c}
	if !transient || c.attempt >= p.retries { return r }
	delay := jitter
	if retry_after > delay { delay = retry_after }
	if delay > p.max_delay { delay = p.max_delay }
	if c.waited > p.total || delay > p.total - c.waited ||
	   c.waited_all > GLOBAL_BUDGET || delay > GLOBAL_BUDGET - c.waited_all {
		r.verdict = .Exhausted
		return r
	}
	r.verdict = .Wait
	r.delay = delay
	r.clock.attempt = c.attempt + 1
	r.clock.waited = c.waited + delay
	r.clock.waited_all = c.waited_all + delay
	r.clock.cap = p.max_delay
	if c.cap <= p.max_delay / 2 { r.clock.cap = c.cap * 2 }
	return r
}
