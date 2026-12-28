package run

import "core:mem"
import "../model"
import "../../app"
import "../../fault"
import "../../gostd"

@(private)
BOOTSTRAP_GUIDANCE :: "The source namespace is only an orphan candidate; pruning requires an explicit retired-machine acknowledgement."

@(private)
print_bootstrap :: proc(dst: ^app.Output, p: ^Bootstrap_Plan, applied, json: bool, a: mem.Allocator) -> fault.Error {
	if dst == nil do return fault.fixed(1, "bootstrap output writer is nil")
	created, unchanged := 0, 0
	for action in p.actions {
		if action.kind == .Create || action.kind == .Update do created += 1
		if action.kind == .Unchanged || action.kind == .Ignore do unchanged += 1
	}
	b: Output_Buffer
	out := buffer_output(&b, a)
	defer delete(b.bytes)
	if json {
		gostd.json_append_raw(&out, "{\"created\":")
		model.put_integer(&out, created)
		gostd.json_append_raw(&out, ",\"unchanged\":")
		model.put_integer(&out, unchanged)
		gostd.json_append_raw(&out, ",\"conflicts\":")
		model.put_integer(&out, len(p.conflicts))
		model.put_bool(&out, "applied", applied)
		model.put_string(&out, "plan_digest", model.digest_text(&p.digest), html = false)
		model.put_string(&out, "guidance", BOOTSTRAP_GUIDANCE, html = false)
		gostd.json_append_raw(&out, ",\"actions\":[")
		for &action, i in p.actions {
			if i > 0 do gostd.json_append_raw(&out, ",")
			put_item(&out, result_item(&action))
		}
		gostd.json_append_raw(&out, "]}")
	} else {
		for &action in p.actions do put_text_item(&out, result_item(&action), true)
		gostd.json_append_raw(&out, "bootstrap=applied created=" if applied else "bootstrap=preview created=")
		model.put_integer(&out, created)
		gostd.json_append_raw(&out, " unchanged=")
		model.put_integer(&out, unchanged)
		gostd.json_append_raw(&out, " conflicts=")
		model.put_integer(&out, len(p.conflicts))
		gostd.json_append_raw(&out, " plan=")
		gostd.json_append_raw(&out, model.digest_text(&p.digest))
		gostd.json_append_raw(&out, "\n")
		gostd.json_append_raw(&out, BOOTSTRAP_GUIDANCE)
	}
	gostd.json_append_raw(&out, "\n")
	return write_buffer(dst, &b)
}

@(private)
bootstrap_provenance :: proc(h: ^Host, s: ^Snapshot, p: ^Bootstrap_Plan, a: mem.Allocator) -> fault.Error {
	b: Output_Buffer
	out := buffer_output(&b, a)
	defer delete(b.bytes)
	gostd.json_append_raw(&out, "{\"format\":1")
	model.put_string(&out, "plan_digest", model.digest_text(&p.digest))
	model.put_string(&out, "provider_identity", p.provider_identity)
	model.put_string(&out, "source_machine_id", p.source)
	model.put_string(&out, "target_machine_id", p.target)
	model.put_string(&out, "selector_digest", model.digest_text(&p.selector_digest))
	model.put_string(&out, "path_map_digest", model.digest_text(&p.path_map_digest))
	gostd.json_append_raw(&out, ",\"selected\":")
	model.put_integer(&out, len(p.actions))
	gostd.json_append_raw(&out, "}")
	if b.err != nil do return fault.out_of_memory()
	return save_entry(h, s, "sync.bootstrap.provenance.v1", string(b.bytes[:]), a)
}
