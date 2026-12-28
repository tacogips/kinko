package run

import "core:mem"
import "core:strings"
import "../model"
import "../kernel"
import sync ".."
import "../../fault"

@(private)
confirmation :: proc(effect: kernel.Effect, action: ^model.Action, record: ^model.Record, a: mem.Allocator) -> (model.Confirmed, fault.Error) {
	c := model.Confirmed{action_id = action.id}
	if effect == .Write_Remote {
		ae: mem.Allocator_Error
		c.record_id, ae = strings.clone(record.id, a)
		if ae != nil do return {}, fault.out_of_memory()
		c.revision, ae = strings.clone(record.revision, a)
		if ae != nil do return {}, fault.out_of_memory()
	} else if action.pinned {
		c.record_id = action.pin.id
		if effect != .Delete_Remote do c.revision = action.pin.revision
	}
	return c, {}
}

@(private)
baseline_boundary :: proc(preferred, observed: []model.Attribute, c: model.Boundary, a: mem.Allocator) -> (model.Boundary, fault.Error) {
	attrs, ae := make([dynamic]model.Attribute, 0, len(preferred) + len(observed) + len(c.attributes), a)
	if ae != nil do return {}, fault.out_of_memory()
	defer delete(attrs)
	for list in ([]([]model.Attribute){preferred, observed, c.attributes}) {
		for attr in list {
			if attr.value == "" || model.attribute(attrs[:], attr.name) != "" do continue
			if _, err := append(&attrs, attr); err != nil do return {}, fault.out_of_memory()
		}
	}
	copied := c
	copied.attributes = attrs[:]
	return model.clone_boundary(copied, a)
}

@(private)
baseline_after :: proc(operation: model.Operation, action: ^model.Action) -> kernel.Baseline {
	effect := kernel.effect(model.target_side(operation), action.kind, action.resolution)
	return kernel.baseline_after(action.kind, effect, action.remote)
}

@(private)
record_change :: proc(w: ^Work, action: ^model.Action, c: model.Confirmed, record: ^model.Record, a: mem.Allocator) -> (model.Change, fault.Error) {
	effect := action_effect(w.plan, action)
	change := model.Change{action.entry_id, baseline_after(w.plan.operation, action), {}, nil}
	if change.what != .Record do return change, {}
	base := model.Baseline{
		id = action.entry_id, identity = action.identity, record_id = c.record_id, revision = c.revision,
		name = action.pin.name, value_sha256 = action.pin.value_sha256,
	}
	attrs: []model.Attribute
	if effect == .Write_Remote {
		base.name = action.intended_name
		base.value_sha256 = action.intended_value_sha256
		attrs = record.attributes
	}
	boundary, err := baseline_boundary(action.pin.boundary.attributes, attrs, w.ctx.boundary, a)
	if err.kind != .None do return {}, err
	base.boundary = boundary
	if action.identity.scope == model.SCOPE_PATH {
		scope, scope_err := sync.local_scope_of(action.identity, w.ctx.path_maps, a)
		if scope_err.kind == .None {
			base.local_path = scope.path
		} else if scope_err.kind == .Out_Of_Memory {
			return {}, scope_err
		} else {
			fault.destroy(&scope_err)
		}
	}
	change.baseline = base
	if c.record_id != "" && c.revision != "" {
		change.owner = model.Owner{
			id = action.entry_id, identity = action.identity, provider_identity = w.plan.provider_identity,
			record_id = c.record_id, revision = c.revision,
		}
	}
	return change, {}
}
