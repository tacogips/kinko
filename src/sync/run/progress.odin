package run

import "core:mem"
import "../model"
import "../../app"
import "../../fault"
import "../../gostd"

Progress_Mode :: enum u8 { Auto, Plain, None, Jsonl }
Progress :: struct { mode: Progress_Mode, out: ^app.Output }

parse_progress :: proc(s: string, a: mem.Allocator) -> (Progress_Mode, fault.Error) {
	switch s {
	case "auto": return .Auto, {}
	case "plain": return .Plain, {}
	case "none": return .None, {}
	case "jsonl": return .Jsonl, {}
	}
	return .Auto, model.quoted_error("unsupported sync progress mode %s", s, a)
}

emit :: proc(p: ^Progress, operation, phase: string, action, entry: model.Digest, status: string) -> fault.Error {
	if p.mode == .None do return {}
	if p.out == nil do return fault.fixed(1, "sync progress writer is nil")
	if operation == "" || phase == "" || status == "" do return fault.fixed(1, "sync progress event is incomplete")
	b: Output_Buffer
	out := buffer_output(&b, context.allocator)
	defer delete(b.bytes)
	action_copy, entry_copy := action, entry
	action_id, entry_id := model.digest_text(&action_copy), model.digest_text(&entry_copy)
	if p.mode == .Jsonl {
		gostd.json_append_raw(&out, "{\"operation\":")
		model.put_json_string(&out, operation)
		model.put_string(&out, "phase", phase)
		model.put_string(&out, "action_id", action_id, true)
		model.put_string(&out, "entry_id", entry_id, true)
		model.put_string(&out, "status", status)
		gostd.json_append_raw(&out, "}")
	} else {
		for part in ([]string{operation, " ", phase, " action=", action_id, " entry=", entry_id, " status=", status}) {
			gostd.json_append_raw(&out, part)
		}
	}
	gostd.json_append_raw(&out, "\n")
	return write_buffer(p.out, &b)
}
