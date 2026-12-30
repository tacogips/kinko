package run

import "core:mem"
import "one_shot"
import "../model"
import "../../app"
import "../../fault"
import "../../gostd"
import "../../provider"

@(private)
Send :: struct {
	host: ^Host,
	options: ^Direction_Options,
	format: ^model.Format,
	remote: ^provider.Provider,
	access: Access,
	digest: model.Digest,
	snapshot: Snapshot,
	items: []provider.Mutation,
	allocator: mem.Allocator,
	spent: bool,
}

@(private)
push_batch :: proc(h: ^Host, o: ^Direction_Options, d: ^provider.Descriptor, p: ^provider.Provider, s: ^Snapshot, a: mem.Allocator) -> fault.Error {
	x := Send{host = h, options = o, format = d.format, remote = p, allocator = a}
	defer drop_access(&x.access)
	defer close_snapshot(&x.snapshot)
	if err := prepare_send(&x, s, a); err.kind != .None do return err
	if o.dry_run do return {}
	if err := keep_access(s, &x.access, a); err.kind != .None do return err
	close_snapshot(s)

	progress := Progress{o.progress, &h.rt.stderr}
	if err := transfer_event(&progress, "push", "started"); err.kind != .None do return err
	offer := provider.Offer{&x, invite_batch, commit_batch, done_batch}
	problem := p.exchange.send(p.data, &offer, a)
	reported := one_shot.Sent.Not_Started
	if problem.err.kind == .None {
		reported = .Delivered
	} else if provider.outcome_unknown(problem) {
		reported = .Unclear
	}
	said := one_shot.settle(x.spent, reported)
	done_batch(&x)
	drop_access(&x.access)
	switch said {
	case .Delivered:
		event_err := transfer_event(&progress, "push", "confirmed")
		fault.destroy(&event_err)
		line := "{\"delivered\":true}\n" if o.json else "delivered=true\n"
		if err := app.write(&h.rt.stdout, transmute([]byte)line); err.kind != .None {
			return command_error(err, 13, "The secrets were delivered, but the result could not be written.", a)
		}
	case .Unclear:
		if reported == .Unclear do return problem.err
		fault.destroy(&problem.err)
		return fault.fixed(16, "The result of the transfer is unknown. The other device may have the secrets.")
	case .Not_Started:
		if reported == .Not_Started do return problem.err
		fault.destroy(&problem.err)
		return fault.fixed(16, "The transfer failed. Nothing was sent.")
	}
	return {}
}

@(private)
prepare_send :: proc(x: ^Send, s: ^Snapshot, a: mem.Allocator) -> fault.Error {
	c, err := context_for(s, x.remote, x.options.path_maps, a)
	if err.kind != .None do return err
	local, collect_err := collect_local(&s.data, x.format, a)
	if collect_err.kind != .None do return collect_err
	plan, plan_err := build_batch_plan(x.options, &c, x.format, local, nil, a)
	if plan_err.kind != .None do return command_error(plan_err, 11, "Could not build the completion sync plan.", a)
	work := Work{host = x.host, provider = x.remote, format = x.format, ctx = &c, plan = &plan, snapshot = s}
	items, item_err := send_items(&work, a)
	if item_err.kind != .None do return item_err
	defer delete(items, a)
	if err = x.remote.exchange.check(x.remote.data, items); err.kind != .None do return err
	if err = print_send_preview(x.host, x.options.json, &plan, a); err.kind != .None {
		return command_error(err, 13, "Could not write completion sync preview.", a)
	}
	x.digest = plan.digest
	return {}
}

// The array uses a. The identities and values borrow from the plan and snapshot.
@(private)
send_items :: proc(w: ^Work, a: mem.Allocator) -> ([]provider.Mutation, fault.Error) {
	items, ae := make([]provider.Mutation, len(w.plan.actions), a)
	if ae != nil do return nil, fault.out_of_memory()
	for &action, i in w.plan.actions {
		// The plan pins each value in this same, still-open snapshot.
		item, err := make_mutation(w, &action, false, a, just_planned = true)
		if err.kind != .None {
			delete(items, a)
			return nil, err
		}
		items[i] = item
	}
	return items, {}
}

@(private)
print_send_preview :: proc(h: ^Host, json: bool, p: ^model.Plan, a: mem.Allocator) -> fault.Error {
	b: Output_Buffer
	out := buffer_output(&b, a)
	defer delete(b.bytes)
	if json {
		gostd.json_append_raw(&out, "{\"entries\":")
		model.put_integer(&out, len(p.actions))
		gostd.json_append_raw(&out, ",\"actions\":[")
	}
	for &action, i in p.actions {
		item := result_item(&action)
		item.action, item.reason = "send", ""
		if json {
			if i > 0 do gostd.json_append_raw(&out, ",")
			put_item(&out, item)
		} else {
			put_text_item(&out, item, false)
		}
	}
	if json {
		gostd.json_append_raw(&out, "]}\n")
	} else {
		gostd.json_append_raw(&out, "entries=")
		model.put_integer(&out, len(p.actions))
		gostd.json_append_raw(&out, "\n")
	}
	return write_buffer(&h.rt.stdout, &b)
}

@(private)
invite_batch :: proc(data: rawptr, ticket: string) -> fault.Error {
	x := cast(^Send)data
	a := x.allocator
	b: Output_Buffer
	out := buffer_output(&b, a)
	defer delete(b.bytes)
	if x.options.json {
		gostd.json_append_raw(&out, "{\"ticket\":")
		model.put_json_string(&out, ticket, false)
		gostd.json_append_raw(&out, "}\n")
	} else {
		gostd.json_append_raw(&out, "ticket=")
		gostd.json_append_raw(&out, ticket)
		gostd.json_append_raw(&out, "\n")
	}
	if err := write_buffer(&x.host.rt.stdout, &b); err.kind != .None {
		return command_error(err, 13, "Could not write the ticket. Nothing was sent.", a)
	}
	return {}
}

@(private)
commit_batch :: proc(data: rawptr, approve: provider.Approve, items: ^[]provider.Mutation) -> (provider.Vault_Check, fault.Error) {
	x := cast(^Send)data
	if one_shot.answer(x.spent, {}) == .Spent {
		return commit_refusal(.Spent)
	}
	items^ = nil
	a := x.allocator
	s := &x.snapshot
	published := false
	defer if !published do close_snapshot(s)
	reopened, err := reopen_snapshot(x.host, &x.access, SEND_TRIES, s, a)
	fresh := one_shot.Fresh{locked = reopened != .Busy, same_access = reopened == .Open}
	if reopened == .Failed {
		if err.kind == .Out_Of_Memory do return .Failed, err
		defer fault.destroy(&err)
		code := 13 if fault.is_path_error(err) else 14
		return .Failed, fault.fail(code, "The vault could not be read again. Nothing was sent.", err.cause, err.kind, a)
	}
	if !fresh.same_access do return commit_refusal(one_shot.answer(x.spent, fresh))

	fresh.allowed, err = approve.run(approve.data, private_view(s))
	if err.kind != .None do return .Failed, err
	if !fresh.allowed do return commit_refusal(one_shot.answer(x.spent, fresh))

	c, plan, plan_err := batch_plan(s, x.remote, x.format, x.options, nil, a)
	if plan_err.kind != .None {
		if plan_err.kind != .Empty_Selection do return .Failed, plan_err
		fault.destroy(&plan_err)
		return commit_refusal(one_shot.answer(x.spent, fresh))
	}
	fresh.same_plan = plan.digest == x.digest
	answer := one_shot.answer(x.spent, fresh)
	if answer != .Release do return commit_refusal(answer)

	work := Work{host = x.host, provider = x.remote, format = x.format, ctx = &c, plan = &plan, snapshot = s}
	built, item_err := send_items(&work, a)
	if item_err.kind != .None do return .Failed, item_err
	published = true
	x.spent = true
	x.items = built
	items^ = built
	return .Same, {}
}

@(private)
commit_refusal :: proc(answer: one_shot.Answer) -> (provider.Vault_Check, fault.Error) {
	switch answer {
	case .No_Lock: return .Failed, fault.fixed(12, "The vault is busy. Nothing was sent.")
	case .Other_Access: return .Failed, fault.fixed(10, "The vault password or identity changed while waiting. Nothing was sent.")
	case .Revoked: return .Revoked, {}
	case .Changed: return .Changed, fault.fixed(11, "The selected secrets changed while waiting. Nothing was sent.")
	case .Spent: return .Failed, fault.fixed(16, "This send was already used.")
	case .Release: unreachable()
	}
	unreachable()
}

@(private)
done_batch :: proc(data: rawptr) {
	x := cast(^Send)data
	delete(x.items, x.allocator)
	x.items = nil
	close_snapshot(&x.snapshot)
}
