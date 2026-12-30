package format

import "core:mem"
import "../../fault"
import "../../gostd"
import "../../sync/kernel"
import "../../sync/model"

@(private)
put_state_checkpoint :: proc(out: ^gostd.Json_Out, c: ^model.Checkpoint) { model.put_checkpoint(out, &FORMAT, c) }

@(private)
put_state_upgrade :: proc(out: ^gostd.Json_Out, u: ^model.Upgrade) { model.put_upgrade(out, &FORMAT, u) }

@(private)
Wire_Pin :: struct {
	provider, endpoint, org, project, machine, record_id, name, revision, note_hash, value_hash: string,
}

@(private)
decode_pin :: proc(v: gostd.Json_Value, path: string, strict: bool, a: mem.Allocator) -> (Wire_Pin, fault.Error) {
	pin: Wire_Pin
	fields := [?]Field{
		{name = "provider_identity", text = &pin.provider}, {name = ENDPOINT, text = &pin.endpoint},
		{name = ORGANIZATION, text = &pin.org}, {name = PROJECT, text = &pin.project},
		{name = "machine_id", text = &pin.machine}, {name = "secret_id", text = &pin.record_id},
		{name = "name", text = &pin.name}, {name = "revision", text = &pin.revision},
		{name = "note_sha256", text = &pin.note_hash}, {name = "value_sha256", text = &pin.value_hash},
	}
	err := decode_fields(v, fields[:], path, "kinko.syncPrecondition", strict, a)
	if err.kind != .None do return {}, err
	return pin, {}
}

@(private)
make_pin :: proc(wire: Wire_Pin, source: string, boundary: ^model.Boundary, a: mem.Allocator) -> (model.Pin, fault.Error) {
	w := wire
	note, note_ok := model.digest_from_text(w.note_hash)
	value, value_ok := model.digest_from_text(w.value_hash)
	if (!note_ok && w.note_hash != "") || (!value_ok && w.value_hash != "") {
		return {}, fault.fixed(1, "sync checkpoint contains an invalid digest")
	}
	if err := keep(source, a, &w.provider, &w.endpoint, &w.org, &w.project, &w.machine,
	               &w.record_id, &w.name, &w.revision); err.kind != .None do return {}, err
	if err := share_boundary(boundary, w.provider, w.endpoint, w.org, w.project, a); err.kind != .None do return {}, err
	return {boundary = boundary^, machine = w.machine, id = w.record_id, name = w.name, revision = w.revision,
	        metadata_sha256 = note, value_sha256 = value}, {}
}

@(private)
Wire_Action :: struct {
	action: model.Action,
	id, entry, resolution, note_hash, value_hash: string,
	kind: int,
	capabilities: []gostd.Json_Value,
	pin: Wire_Pin,
}

@(private)
decode_action :: proc(v: gostd.Json_Value, a: mem.Allocator) -> (Wire_Action, fault.Error) {
	w: Wire_Action
	pin, id, caps: gostd.Json_Value
	fields := [?]Field{
		{name = "action_id", text = &w.id}, {name = "entry_id", text = &w.entry}, {name = "kind", number = &w.kind},
		{name = "identity", node = &id}, {name = "precondition", node = &pin}, {name = "required_capabilities", node = &caps},
		{name = "reason", text = &w.action.reason}, {name = "resolution", text = &w.resolution},
		{name = "local_present", flag = &w.action.local}, {name = "remote_present", flag = &w.action.remote},
		{name = "baseline_present", flag = &w.action.baseline}, {name = "remote_delete_allowed", flag = &w.action.remote_delete_allowed},
		{name = "intended_name", text = &w.action.intended_name}, {name = "intended_note_sha256", text = &w.note_hash},
		{name = "intended_value_sha256", text = &w.value_hash},
	}
	if err := decode_fields(v, fields[:], "syncCheckpoint.actions", "kinko.syncPlannedAction", true, a); err.kind != .None do return {}, err
	if caps.kind != .Null && caps.kind != .Array {
		return {}, type_error(caps, "syncCheckpoint.actions.required_capabilities", "[]kinko.syncCapability", a)
	}
	for cap in caps.items {
		if cap.kind != .String && cap.kind != .Null do return {}, type_error(cap, "syncCheckpoint.actions.required_capabilities", "kinko.syncCapability", a)
	}
	w.capabilities = caps.items
	err: fault.Error
	w.action.identity, err = read_identity(id, "syncCheckpoint.actions.identity", true, a)
	if err.kind != .None do return {}, err
	w.action.pinned = pin.kind != .Null
	if w.action.pinned {
		w.pin, err = decode_pin(pin, "syncCheckpoint.actions.precondition", true, a)
		if err.kind != .None do return {}, err
	}
	return w, {}
}

@(private)
materialize_action :: proc(w: ^Wire_Action, source: string, boundary: ^model.Boundary, a: mem.Allocator) -> (model.Action, fault.Error) {
	out := w.action
	ok: bool
	out.id, ok = model.digest_from_text(w.id)
	if !ok do return {}, fault.fixed(1, "sync checkpoint contains an invalid action id")
	if w.kind < int(kernel.Kind.Create) || w.kind > int(kernel.Kind.Ignore) {
		return {}, model.message(a, "unsupported sync checkpoint action kind %d", w.kind)
	}
	out.kind = kernel.Kind(w.kind)
	if w.resolution != "" {
		for by in kernel.Resolution {
			if model.resolution_name(by) == w.resolution do out.resolution = by
		}
		if out.resolution == .None do return {}, model.quoted_error("unsupported conflict resolution %s", w.resolution, a)
	}
	for cap in w.capabilities {
		found := false
		for known in model.Capability {
			if cap.text == model.capability_name(known) {
				out.needs += {known}
				found = true
				break
			}
		}
		if !found do return {}, model.quoted_error("unsupported sync checkpoint capability %s", cap.text, a)
	}
	digests := [?]struct{raw: string, result: ^model.Digest}{
		{w.entry, &out.entry_id}, {w.note_hash, &out.intended_metadata_sha256}, {w.value_hash, &out.intended_value_sha256},
	}
	for pin in digests {
		if pin.raw == "" do continue
		pin.result^, ok = model.digest_from_text(pin.raw)
		if !ok do return {}, fault.fixed(1, "sync checkpoint contains an invalid digest")
	}
	if err := keep_identity(source, &out.identity, a); err.kind != .None do return {}, err
	if err := keep(source, a, &out.reason, &out.intended_name); err.kind != .None do return {}, err
	if out.pinned {
		pin, err := make_pin(w.pin, source, boundary, a)
		if err.kind != .None do return {}, err
		out.pin = pin
	}
	return out, {}
}

@(private)
Wire_Confirmed :: struct { id, record, revision: string }

@(private)
decode_confirmed :: proc(v: gostd.Json_Value, a: mem.Allocator) -> (Wire_Confirmed, fault.Error) {
	row: Wire_Confirmed
	fields := [?]Field{
		{name = "action_id", text = &row.id}, {name = "secret_id", text = &row.record}, {name = "revision", text = &row.revision},
	}
	if err := decode_fields(v, fields[:], "syncCheckpoint.confirmed", "kinko.syncCheckpointResult", true, a); err.kind != .None do return {}, err
	return row, {}
}

@(private)
read_checkpoint :: proc(v: gostd.Json_Value, source: string, w: Work) -> (model.Checkpoint, fault.Error) {
	a, scratch := w.a, w.scratch
	outline: gostd.Json_Document
	if err := open_node(&outline, v, scratch, levels = 2); err.kind != .None do return {}, err
	defer gostd.json_destroy(&outline)
	c: model.Checkpoint
	format: int
	operation, selector, plan, phase: string
	actions, confirmed: gostd.Json_Value
	fields := [?]Field{
		{name = "format", number = &format}, {name = "operation", text = &operation},
		{name = "provider_identity", text = &c.provider_identity}, {name = "selector_digest", text = &selector},
		{name = "plan_digest", text = &plan}, {name = "phase", text = &phase},
		{name = "actions", node = &actions}, {name = "confirmed", node = &confirmed},
	}
	if err := decode_fields(outline.root, fields[:], "syncCheckpoint", "kinko.syncCheckpoint", true, a); err.kind != .None do return {}, err
	if actions.kind != .Array && actions.kind != .Null do return {}, type_error(actions, "syncCheckpoint.actions", "[]kinko.syncPlannedAction", a)
	if confirmed.kind != .Array && confirmed.kind != .Null do return {}, type_error(confirmed, "syncCheckpoint.confirmed", "[]kinko.syncCheckpointResult", a)
	// Decode every row's types before validating any checkpoint values.
	for node in actions.items {
		doc: gostd.Json_Document
		if err := open_node(&doc, node, scratch, levels = 2); err.kind != .None do return {}, err
		defer gostd.json_destroy(&doc)
		if _, err := decode_action(doc.root, a); err.kind != .None do return {}, err
	}
	for node in confirmed.items {
		doc: gostd.Json_Document
		if err := open_node(&doc, node, scratch, levels = 1); err.kind != .None do return {}, err
		defer gostd.json_destroy(&doc)
		if _, err := decode_confirmed(doc.root, a); err.kind != .None do return {}, err
	}
	if format != 1 do return {}, fault.fixed(1, "sync checkpoint has an unsupported format")
	found := false
	for op in model.Operation {
		if operation == model.operation_name(op) {
			found, c.operation = true, op
			break
		}
	}
	if !found do return {}, model.quoted_error("unsupported sync operation %s", operation, a)
	selector_ok, plan_ok: bool
	c.selector_digest, selector_ok = model.digest_from_text(selector)
	c.plan_digest, plan_ok = model.digest_from_text(plan)
	if !model.is_lower_hex(c.provider_identity, 64) || !selector_ok || !plan_ok {
		return {}, fault.fixed(1, "sync checkpoint digest pins are invalid")
	}
	switch phase {
	case "prepared": c.phase = .Prepared
	case "executing": c.phase = .Executing
	case "complete": c.phase = .Complete
	case: return {}, model.quoted_error("unsupported sync checkpoint phase %s", phase, a)
	}
	if err := keep(source, a, &c.provider_identity); err.kind != .None do return {}, err
	alloc_err: mem.Allocator_Error
	c.actions, alloc_err = make([]model.Action, len(actions.items), a)
	if alloc_err != nil do return {}, fault.out_of_memory()
	c.confirmed, alloc_err = make([]model.Confirmed, len(confirmed.items), a)
	if alloc_err != nil do return {}, fault.out_of_memory()
	ids, ids_err := make(map[model.Digest]bool, len(actions.items), scratch)
	if ids_err != nil do return {}, fault.out_of_memory()
	defer delete(ids)
	boundary: model.Boundary
	for node, i in actions.items {
		doc: gostd.Json_Document
		if err := open_node(&doc, node, scratch, levels = 2); err.kind != .None do return {}, err
		defer gostd.json_destroy(&doc)
		row, decode_err := decode_action(doc.root, a)
		assert(decode_err.kind == .None)
		action, err := materialize_action(&row, source, &boundary, a)
		if err.kind != .None do return {}, err
		if action.id in ids do return {}, fault.fixed(1, "sync checkpoint contains duplicate actions")
		if _, insert_err := map_insert(&ids, action.id, true); insert_err != nil do return {}, fault.out_of_memory()
		c.actions[i] = action
	}
	if len(c.confirmed) > len(c.actions) do return {}, fault.fixed(1, "sync checkpoint confirms more actions than it contains")
	for node, i in confirmed.items {
		doc: gostd.Json_Document
		if err := open_node(&doc, node, scratch, levels = 1); err.kind != .None do return {}, err
		defer gostd.json_destroy(&doc)
		row, decode_err := decode_confirmed(doc.root, a)
		assert(decode_err.kind == .None)
		id, ok := model.digest_from_text(row.id)
		if !ok || id not_in ids do return {}, fault.fixed(1, "sync checkpoint confirms an unknown action")
		if id != c.actions[i].id do return {}, fault.fixed(1, "sync checkpoint confirmed actions are not an exact plan prefix")
		if err := keep(source, a, &row.record, &row.revision); err.kind != .None do return {}, err
		c.confirmed[i] = {id, row.record, row.revision}
	}
	if c.phase == .Prepared && len(c.confirmed) != 0 do return {}, fault.fixed(1, "prepared sync checkpoint cannot contain confirmed actions")
	if c.phase == .Complete && len(c.confirmed) != len(c.actions) do return {}, fault.fixed(1, "complete sync checkpoint must confirm every action")
	return c, {}
}

@(private)
read_upgrade :: proc(v: gostd.Json_Value, source: string, w: Work) -> (model.Upgrade, fault.Error) {
	a := w.a
	doc: gostd.Json_Document
	if err := open_node(&doc, v, w.scratch, levels = 2); err.kind != .None do return {}, err
	defer gostd.json_destroy(&doc)
	old, new: gostd.Json_Value
	phase: string
	const_decode :: "decode BWS metadata-upgrade checkpoint"
	const_validate :: "validate BWS metadata-upgrade checkpoint"
	fields := [?]Field{
		{name = "old", node = &old}, {name = "new", node = &new}, {name = "phase", text = &phase},
	}
	if err := decode_fields(doc.root, fields[:], "syncMetadataUpgradeCheckpoint", "kinko.syncMetadataUpgradeCheckpoint", false, a); err.kind != .None {
		return {}, fault.wrap(err, const_decode, a)
	}
	left, err := decode_pin(old, "syncMetadataUpgradeCheckpoint.old", false, a)
	if err.kind != .None do return {}, fault.wrap(err, const_decode, a)
	right, right_err := decode_pin(new, "syncMetadataUpgradeCheckpoint.new", false, a)
	if right_err.kind != .None do return {}, fault.wrap(right_err, const_decode, a)
	u: model.Upgrade
	switch phase {
	case "created": u.phase = .Created
	case "state-replaced": u.phase = .State_Replaced
	case:
		return {}, fault.wrap(model.quoted_error("unsupported metadata-upgrade phase %s", phase, a), const_validate, a)
	}
	pins := [?]struct{label: string, pin: Wire_Pin}{{"old", left}, {"new", right}}
	for row in pins {
		p := row.pin
		if p.record_id == "" || p.name == "" || p.revision == "" ||
		   !model.is_lower_hex(p.provider, 64) || !model.is_lower_hex(p.note_hash, 64) || !model.is_lower_hex(p.value_hash, 64) {
			return {}, model.message(a, "%s: metadata-upgrade %s precondition is incomplete", const_validate, row.label)
		}
	}
	if left.record_id == right.record_id || left.name == right.name || left.provider != right.provider ||
	   left.endpoint != right.endpoint || left.org != right.org || left.project != right.project ||
	   left.machine != right.machine || left.value_hash != right.value_hash {
		return {}, fault.fixed(1, "validate BWS metadata-upgrade checkpoint: metadata-upgrade checkpoint does not describe one exact old/new pair")
	}
	boundary: model.Boundary
	u.old, err = make_pin(left, source, &boundary, a)
	if err.kind != .None do return {}, err
	u.new, err = make_pin(right, source, &boundary, a)
	if err.kind != .None do return {}, err
	return u, {}
}
