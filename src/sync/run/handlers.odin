package run

import "core:mem"
import sync ".."
import "../model"
import "../../fault"
import "../../gostd"
import "../../provider"

@(private)
maintenance_snapshot :: proc(h: ^Host, o: Common, leaf: provider.Leaf, offline: bool, s: ^Snapshot) -> (^provider.Descriptor, fault.Error) {
	d: ^provider.Descriptor
	err: fault.Error
	if o.provider != "" || offline {
		d, err = choose(h, o, leaf, nil, offline)
		if err.kind != .None do return nil, err
	}
	if err = open_snapshot(h, MAINTENANCE_TEXTS, s); err.kind != .None do return nil, err
	if d == nil {
		d, err = choose(h, o, leaf, s)
		if err.kind != .None do return nil, err
	}
	return d, open_state(s, d, d.state_key)
}

@(private)
maintenance_provider :: proc(h: ^Host, o: Common, s: ^Snapshot, d: ^provider.Descriptor, leaf: provider.Leaf) -> (provider.Provider, fault.Error) {
	p, err := open_provider(h, o, s, d, .Maintain, leaf)
	if err.kind != .None do return p, err
	if d.state_key == "" do return p, open_state(s, d, p.state_key)
	return p, {}
}

@(private)
raw_one :: proc(p: ^provider.Provider, id: string, a: mem.Allocator) -> (provider.Batch, provider.Fault) {
	if p.reread == nil {
		return {}, {err = fault.fixed(11, "sync provider capability unavailable: reread"), class = .Refused}
	}
	b, problem := p.reread(p.data, id, a)
	if problem.err.kind == .None && len(b.records) != 1 {
		provider.destroy_batch(&b)
		return {}, {err = fault.fixed(1, "provider reread did not return one record"), class = .Bad_Response}
	}
	return b, problem
}

sync_status :: proc(h: ^Host, o: Status_Options) -> fault.Error {
	a := context.allocator
	s: Snapshot
	defer close_snapshot(&s)
	d, err := maintenance_snapshot(h, o.common, .Status, !o.online, &s)
	if err.kind != .None do return err
	local, collect_err := collect_local(&s.data, d.format, a)
	if collect_err.kind != .None do return collect_err
	c, maps_err := context_for(&s, nil, nil, a)
	if maps_err.kind != .None do return maps_err
	p: provider.Provider
	defer close_provider(&p)
	batch: provider.Batch
	defer provider.destroy_batch(&batch)
	if o.online {
		p, err = maintenance_provider(h, o.common, &s, d, .Status)
		if err.kind != .None do return err
		c.boundary = p.boundary
		problem: provider.Fault
		batch, problem = p.list(p.data, a)
		if problem.err.kind != .None do return provider_error(problem.err, {"Could not list ", d.label, " secrets for status."}, a)
	}
	selector := o.selector
	status, status_err := sync.build_status({
		plan = {.Reconcile, local, batch.records, &s.stored, &selector, &c, d.format},
		online = o.online, has_records = o.online, path_maps = c.path_maps,
	}, a)
	if status_err.kind != .None do return status_err
	b: Output_Buffer
	out := buffer_output(&b, a)
	defer delete(b.bytes)
	if o.json {
		sync.put_status(&out, &status)
	} else {
		gostd.json_append_raw(&out, "status online=true formats=[" if status.online else "status online=false formats=[")
		for format, i in status.formats {
			if i > 0 do gostd.json_append_raw(&out, " ")
			model.put_integer(&out, format)
		}
		for part in ([]string{"] baseline=", status.baseline_health, " checkpoint=", status.checkpoint_health, " drift="}) {
			gostd.json_append_raw(&out, part)
		}
		model.put_integer(&out, len(status.drift))
		gostd.json_append_raw(&out, " selector=")
		gostd.json_append_raw(&out, model.digest_text(&status.selector_digest))
	}
	gostd.json_append_raw(&out, "\n")
	return write_buffer(&h.rt.stdout, &b)
}
