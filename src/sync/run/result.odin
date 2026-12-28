package run

import "core:mem"
import sync ".."
import "../kernel"
import "../model"
import "../../app"
import "../../fault"
import "../../gostd"

Result :: struct {
	created, updated, deleted, unchanged, adopted: int,
	conflicts: []string,
	actions: [dynamic]sync.Item,
	partial: bool,
}

@(private)
result_item :: proc(action: ^model.Action) -> sync.Item {
	id := action.identity
	path := id.path
	if len(path) >= len("logical:") && path[:len("logical:")] == "logical:" do path = path[len("logical:"):]
	if len(path) >= len("local:") && path[:len("local:")] == "local:" do path = path[len("local:"):]
	return {sync.kind_name(action.kind), id.profile, id.scope, path, id.key, action.reason}
}

@(private)
put_item :: proc(out: ^gostd.Json_Out, item: sync.Item) {
	gostd.json_append_raw(out, "{\"action\":")
	model.put_json_string(out, item.action, false)
	model.put_string(out, "profile", item.profile, true, false)
	model.put_string(out, "scope", item.scope, html = false)
	model.put_string(out, "path", item.path, true, false)
	model.put_string(out, "key", item.key, html = false)
	model.put_string(out, "reason", item.reason, true, false)
	gostd.json_append_raw(out, "}")
}

@(private)
put_text_quote :: proc(out: ^gostd.Json_Out, value: string) {
	b := cast(^Output_Buffer)out.sink_data
	quoted, ae := gostd.quote(value, b.bytes.allocator)
	if ae != nil {
		b.err = ae
		return
	}
	defer delete(quoted, b.bytes.allocator)
	gostd.json_append_raw(out, quoted)
}

@(private)
put_text_item :: proc(out: ^gostd.Json_Out, item: sync.Item, always_reason: bool) {
	gostd.json_append_raw(out, item.action)
	if item.scope == model.SCOPE_SHARED {
		gostd.json_append_raw(out, " shared")
	} else {
		gostd.json_append_raw(out, " profile=")
		put_text_quote(out, item.profile)
		gostd.json_append_raw(out, " path=")
		put_text_quote(out, item.path)
	}
	gostd.json_append_raw(out, " / ")
	gostd.json_append_raw(out, item.key)
	if always_reason || item.reason != "" {
		gostd.json_append_raw(out, ": ")
		gostd.json_append_raw(out, item.reason)
	}
	gostd.json_append_raw(out, "\n")
}

@(private)
make_result :: proc(p: ^model.Plan, confirmed: int, vault_replaced: bool, a: mem.Allocator) -> (Result, fault.Error) {
	r: Result
	actions, ae := make([dynamic]sync.Item, 0, len(p.actions), a)
	if ae != nil do return {}, fault.out_of_memory()
	r.actions = actions
	conflicts, ce := make([]string, len(p.conflicts), a)
	if ce != nil {
		delete(actions)
		return {}, fault.out_of_memory()
	}
	r.conflicts = conflicts
	for &c, i in p.conflicts do r.conflicts[i] = model.digest_text(&c.entry_id)
	for &action, i in p.actions {
		effect := action_effect(p, &action)
		local := effect == .Write_Local || effect == .Delete_Local
		if (local && !vault_replaced) || (!local && i >= confirmed) do continue
		_, append_err := append(&r.actions, result_item(&action))
		if append_err != nil {
			delete(r.actions)
			delete(r.conflicts, a)
			return {}, fault.out_of_memory()
		}
		#partial switch action.kind {
		case .Create: r.created += 1
		case .Update: r.updated += 1
		case .Delete: r.deleted += 1
		case .Adopt: r.adopted += 1
		case .Unchanged: r.unchanged += 1
		}
	}
	return r, {}
}

put_summary :: proc(out: ^gostd.Json_Out, r: ^Result) {
	gostd.json_append_raw(out, "{\"created\":")
	model.put_integer(out, r.created)
	fields := [?]struct { key: string, n: int }{
		{"updated", r.updated}, {"deleted", r.deleted}, {"unchanged", r.unchanged}, {"adopted", r.adopted},
	}
	for field in fields {
		gostd.json_append_raw(out, ",")
		model.put_field(out, field.key)
		model.put_integer(out, field.n)
	}
	gostd.json_append_raw(out, ",\"conflicts\":[")
	for id, i in r.conflicts {
		if i > 0 do gostd.json_append_raw(out, ",")
		model.put_json_string(out, id, false)
	}
	gostd.json_append_raw(out, "],\"actions\":[")
	for item, i in r.actions {
		if i > 0 do gostd.json_append_raw(out, ",")
		put_item(out, item)
	}
	gostd.json_append_raw(out, "]")
	model.put_bool(out, "partial", r.partial)
	gostd.json_append_raw(out, "}")
}

print_summary :: proc(dst: ^app.Output, r: ^Result, json: bool, a: mem.Allocator) -> fault.Error {
	b: Output_Buffer
	out := buffer_output(&b, a)
	defer delete(b.bytes)
	if json {
		put_summary(&out, r)
	} else {
		for item in r.actions do put_text_item(&out, item, false)
		fields := [?]struct { key: string, n: int }{
			{"created=", r.created}, {" updated=", r.updated}, {" deleted=", r.deleted},
			{" adopted=", r.adopted}, {" unchanged=", r.unchanged}, {" conflicts=", len(r.conflicts)},
		}
		for field in fields {
			gostd.json_append_raw(&out, field.key)
			model.put_integer(&out, field.n)
		}
		gostd.json_append_raw(&out, " partial=true" if r.partial else " partial=false")
	}
	gostd.json_append_raw(&out, "\n")
	return write_buffer(dst, &b)
}

@(private)
action_effect :: proc(p: ^model.Plan, action: ^model.Action) -> kernel.Effect {
	return kernel.effect(model.target_side(p.operation), action.kind, action.resolution)
}
