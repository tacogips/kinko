package run

import "core:mem"
import "../model"
import "../../app"
import "../../fault"
import "../../gostd"

Maintenance :: struct {
	reset_baseline, reset_checkpoint, reset_checkpoint_unscoped, upgrade_metadata: bool,
	empty_scopes: []model.Identity,
	prune_candidates: []Prune_Candidate,
	warnings: []string,
}
Prune_Candidate :: struct { secret_id, reason: string, pin: model.Pin, malformed: bool }

@(private)
finish_maintenance :: proc(p: ^model.Plan, f: ^model.Format, m: ^Maintenance, a: mem.Allocator) -> fault.Error {
	b: Output_Buffer
	out := buffer_output(&b, a)
	defer delete(b.bytes)
	flags := [?]struct { name: string, set: bool }{
		{"reset_baseline", m.reset_baseline}, {"reset_checkpoint", m.reset_checkpoint},
		{"reset_checkpoint_unscoped", m.reset_checkpoint_unscoped}, {"upgrade_metadata", m.upgrade_metadata},
	}
	gostd.json_append_raw(&out, "{")
	first := true
	for entry in flags {
		if !entry.set do continue
		maintenance_key(&out, &first, entry.name)
		gostd.json_append_raw(&out, "true")
	}
	if len(m.empty_scopes) > 0 {
		maintenance_key(&out, &first, "empty_scopes")
		gostd.json_append_raw(&out, "[")
		for &id, i in m.empty_scopes {
			if i > 0 do gostd.json_append_raw(&out, ",")
			f.put_identity(&out, &id)
		}
		gostd.json_append_raw(&out, "]")
	}
	if len(m.prune_candidates) > 0 {
		maintenance_key(&out, &first, "prune_candidates")
		gostd.json_append_raw(&out, "[")
		for &candidate, i in m.prune_candidates {
			if i > 0 do gostd.json_append_raw(&out, ",")
			gostd.json_append_raw(&out, "{\"secret_id\":")
			model.put_json_string(&out, candidate.secret_id)
			model.put_string(&out, "reason", candidate.reason)
			gostd.json_append_raw(&out, ",\"precondition\":")
			f.put_pin(&out, &candidate.pin)
			model.put_bool(&out, "malformed", candidate.malformed, true)
			gostd.json_append_raw(&out, "}")
		}
		gostd.json_append_raw(&out, "]")
	}
	if len(m.warnings) > 0 {
		maintenance_key(&out, &first, "warnings")
		gostd.json_append_raw(&out, "[")
		for warning, i in m.warnings {
			if i > 0 do gostd.json_append_raw(&out, ",")
			model.put_json_string(&out, warning)
		}
		gostd.json_append_raw(&out, "]")
	}
	gostd.json_append_raw(&out, "}")
	if b.err != nil do return fault.out_of_memory()
	ae: mem.Allocator_Error
	p.maintenance, ae = copy_text(b.bytes[:], a)
	if ae != nil do return fault.out_of_memory()
	return model.finish_plan(p, f, a)
}

@(private)
copy_text :: proc(bytes: []byte, a: mem.Allocator) -> (string, mem.Allocator_Error) {
	copy_bytes, ae := make([]byte, len(bytes), a)
	if ae != nil do return "", ae
	copy(copy_bytes, bytes)
	return string(copy_bytes), nil
}

@(private)
maintenance_key :: proc(out: ^gostd.Json_Out, first: ^bool, key: string) {
	if !first^ do gostd.json_append_raw(out, ",")
	first^ = false
	model.put_json_string(out, key)
	gostd.json_append_raw(out, ":")
}

print_plan :: proc(dst: ^app.Output, p: ^model.Plan, f: ^model.Format, applied, json: bool, a: mem.Allocator) -> fault.Error {
	b: Output_Buffer
	out := buffer_output(&b, a)
	defer delete(b.bytes)
	if json {
		model.put_plan(&out, f, p)
		if b.err != nil do return fault.out_of_memory()
		pop(&b.bytes)
		model.put_bool(&out, "applied", applied)
		gostd.json_append_raw(&out, "}")
	} else {
		gostd.json_append_raw(&out, model.operation_name(p.operation))
		gostd.json_append_raw(&out, "=applied actions=" if applied else "=preview actions=")
		model.put_integer(&out, len(p.actions))
		gostd.json_append_raw(&out, " conflicts=")
		model.put_integer(&out, len(p.conflicts))
		gostd.json_append_raw(&out, " plan=")
		gostd.json_append_raw(&out, model.digest_text(&p.digest))
	}
	gostd.json_append_raw(&out, "\n")
	return write_buffer(dst, &b)
}

@(private)
check_maintenance :: proc(p: ^model.Plan, f: ^model.Format, op: model.Operation, a: mem.Allocator) -> fault.Error {
	if p == nil do return fault.fixed(1, "sync maintenance plan is nil")
	if p.operation != op {
		return model.message(a, "expected %s maintenance plan, got %s", model.operation_name(op), model.operation_name(p.operation))
	}
	return fault.wrap(model.check_plan(p, f, a), "validate maintenance plan", a)
}
