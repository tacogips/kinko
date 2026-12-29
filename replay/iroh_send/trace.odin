package main

import "core:encoding/json"
import "core:mem"
import "core:os"
import "core:strconv"

Result :: enum int { Match, Divergence, Infrastructure }
Operation :: enum { Init, Arrive, Leave, Edit, Revoke, Allow, Block, Free, Answer, Confirm, Lost, Timeout }
Reply :: enum { None, Refuse, Release, Stop }
Outcome :: enum { Pending, Nothing, Delivered, Unclear }
Device :: enum { None, A, B, C }

Connection :: struct { device: Device, send: int }
Step :: struct {
	op: Operation,
	input, queued: Connection,
	named: Device,
	drift, busy: bool,
	releases: int,
	reply: Reply,
	result: Outcome,
}

read_trace :: proc(path: string, a: mem.Allocator) -> (parsed: []Step, valid: bool) {
	data, read_err := os.read_entire_file(path, a)
	if read_err != nil do return nil, false
	doc, parse_err := json.parse(data, allocator = a)
	if parse_err != nil do return nil, false
	root := doc.(json.Object) or_else nil
	rows := root["states"].(json.Array) or_else nil
	if len(rows) == 0 do return nil, false
	steps, ae := make([]Step, len(rows), a)
	if ae != nil do return nil, false
	for row, i in rows {
		state := row.(json.Object) or_else nil
		last := state["last"].(json.Object) or_else nil
		peer := state["peer"].(json.Object) or_else nil
		op := last["op"].(string) or_else "invalid"
		reply := last["reply"].(string) or_else "invalid"
		result := state["result"].(string) or_else "invalid"
		s := &steps[i]
		switch op {
		case "init": s.op = .Init
		case "arrive": s.op = .Arrive
		case "leave": s.op = .Leave
		case "edit": s.op = .Edit
		case "revoke": s.op = .Revoke
		case "allow": s.op = .Allow
		case "block": s.op = .Block
		case "free": s.op = .Free
		case "answer": s.op = .Answer
		case "confirm": s.op = .Confirm
		case "lost": s.op = .Lost
		case "timeout": s.op = .Timeout
		case: return nil, false
		}
		switch reply {
		case "": s.reply = .None
		case "refuse": s.reply = .Refuse
		case "release": s.reply = .Release
		case "stop": s.reply = .Stop
		case: return nil, false
		}
		switch result {
		case "": s.result = .Pending
		case "nothing": s.result = .Nothing
		case "delivered": s.result = .Delivered
		case "unclear": s.result = .Unclear
		case: return nil, false
		}
		s.input.device = device(last["dev"]) or_return
		s.queued.device = device(peer["dev"]) or_return
		s.named = device(state["named"]) or_return
		s.input.send = number(last["send"]) or_return
		s.queued.send = number(peer["send"]) or_return
		s.releases = number(state["releases"]) or_return
		s.drift = state["drift"].(bool) or_return
		s.busy = state["busy"].(bool) or_return
		if (i == 0) != (s.op == .Init) || (s.op == .Answer) != (s.reply != .None) ||
		   (i < len(rows) - 1 && s.result != .Pending) || s.named == .B {
			return nil, false
		}
	}
	return steps, true
}

device :: proc(value: json.Value) -> (Device, bool) {
	switch text := value.(string) or_else "?"; text {
	case "": return .None, true
	case "A": return .A, true
	case "B": return .B, true
	case "C": return .C, true
	}
	return .None, false
}

number :: proc(value: json.Value) -> (int, bool) {
	obj := value.(json.Object) or_else nil
	text := obj["#bigint"].(string) or_else ""
	n, ok := strconv.parse_int(text, 10)
	return n, ok && n >= 0 && n <= 1
}
