package parity_sync_plan

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:mem/virtual"
import "core:strings"
import "core:testing"
import "../../../src/bws/format"
import "../../../src/fault"
import "../../../src/gostd"
import "../../../src/sync/model"

Memory_Probe :: struct {
	backing: mem.Allocator,
	at, calls, frees, wiped: int,
	poison, bad_wipe, record_sizes: bool,
	retired: [dynamic][]byte,
	sizes: [dynamic]int,
}

@(private)
memory_probe :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	p := (^Memory_Probe)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		p.calls += 1
		if p.calls == p.at do return nil, .Out_Of_Memory
		if p.record_sizes {
			if _, err := append(&p.sizes, size); err != nil do return nil, err
		}
	case .Free:
		p.frees += 1
		if old != nil && old_size > 0 {
			block := ([^]byte)(old)[:old_size]
			if strings.has_suffix(loc.procedure, "json_destroy") {
				p.wiped += 1
				for b in block {
					if b != 0 do p.bad_wipe = true
				}
			}
			if p.poison {
				if _, err := append(&p.retired, block); err != nil do return nil, err
				mem.set(old, '#', old_size)
				return nil, nil
			}
		}
	}
	return p.backing.procedure(p.backing.data, mode, size, alignment, old, old_size, loc)
}

@(private)
destroy_probe :: proc(p: ^Memory_Probe) {
	for block in p.retired do delete(block, p.backing)
	delete(p.retired)
	delete(p.sizes)
}

@(private)
memory_tracking :: proc(tracking: ^mem.Tracking_Allocator, probe: ^Memory_Probe) -> mem.Allocator {
	// Allocators may temporarily set context.allocator to the allocator being called.
	probe.retired.allocator = runtime.heap_allocator()
	probe.sizes.allocator = runtime.heap_allocator()
	mem.tracking_allocator_init(tracking, {memory_probe, probe})
	return mem.tracking_allocator(tracking)
}

@(private)
memory_replace :: proc(t: ^testing.T, input, old, replacement: string, a: mem.Allocator) -> string {
	out, changed := strings.replace_all(input, old, replacement, a)
	testing.expectf(t, changed, "missing fixture text %q", old)
	return out
}

@(private)
memory_checkpoint :: proc(ctx: model.Context, count, confirmed: int, a: mem.Allocator) -> model.Checkpoint {
	checkpoint := model.Checkpoint{
		operation = .Push, provider_identity = ctx.boundary.identity,
		selector_digest = model.sha256_hex("selector"), plan_digest = model.sha256_hex("plan"),
		phase = .Executing,
	}
	if count == confirmed do checkpoint.phase = .Complete
	checkpoint.actions = make([]model.Action, count, a)
	checkpoint.confirmed = make([]model.Confirmed, confirmed, a)
	for &action, i in checkpoint.actions {
		id := id_for(ctx, "MEMORY_KEY", "memory-profile", "logical:work/path")
		action = {
			id = model.sha256_hex(fmt.tprintf("memory-action-%d", i)), entry_id = model.entry_id(id),
			identity = id, kind = .Create, reason = "memory-reason", intended_name = "memory-intended", needs = {.Read},
			pinned = true, pin = memory_pin(ctx, "pin-record", "pin-name", "pin-revision"),
		}
		if i < confirmed do checkpoint.confirmed[i] = {action.id, "confirmed-record", "confirmed-revision"}
	}
	return checkpoint
}

@(private)
memory_pin :: proc(ctx: model.Context, id, name, revision: string) -> model.Pin {
	return {boundary = ctx.boundary, machine = ctx.machine, id = id, name = name, revision = revision,
	        metadata_sha256 = model.sha256_hex("note"), value_sha256 = model.sha256_hex("value")}
}

@(private)
memory_entry :: proc(ctx: model.Context) -> model.Baseline {
	base := baseline_for(ctx, "MEMORY_KEY", "logical:work/path", "/fixture/path")
	base.identity.profile = "memory-profile"
	base.id = model.entry_id(base.identity)
	base.record_id, base.name, base.revision = "entry-record", "entry-name", "entry-revision"
	return base
}

@(private)
memory_expected_text :: proc(t: ^testing.T, ctx: ^model.Context, a: mem.Allocator, with_context, with_upgrade: bool) -> string {
	base := memory_entry(ctx^)
	checkpoint := memory_checkpoint(ctx^, 3, 2, a)
	upgrade := model.Upgrade{
		old = memory_pin(ctx^, "old-record", "old-name", "old-revision"),
		new = memory_pin(ctx^, "new-record", "new-name", "new-revision"),
	}
	edit := model.Edit{changes = {record_change(base, true)}, checkpoint = &checkpoint}
	if with_context do edit.ctx = ctx
	if with_upgrade do edit.upgrade = &upgrade
	return saved(t, nil, &edit, a)
}

@(test)
state_memory_lifetime :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	ctx := context_for(&format.FORMAT, a)
	base := memory_entry(ctx)
	full := memory_expected_text(t, &ctx, a, true, true)
	full = memory_replace(t, full, `"context":{`, `"context":{"future": [ 1.500, { "ok": true } ],`, a)
	full = memory_replace(t, full, `"metadata_upgrade":{`, `"metadata_upgrade":{"future": { "n": 1.0 },`, a)
	full = memory_replace(t, full, `"old":{"provider_identity"`, `"old":{"future": [ "raw" ],"provider_identity"`, a)
	no_context := memory_expected_text(t, &ctx, a, false, false)
	digest := model.digest_text(&base.id)
	for variant in 0..=2 {
		probe := Memory_Probe{backing = runtime.heap_allocator(), poison = true}
		defer destroy_probe(&probe)
		tracking: mem.Tracking_Allocator
		scratch := memory_tracking(&tracking, &probe)
		defer mem.tracking_allocator_destroy(&tracking)
		text := full
		if variant == 1 {
			replacements := [?][2]string{
				{`"entry-record"`, `"\u0065ntry-record"`}, {`"memory-profile"`, `"memory-profil\u0065"`},
				{`"logical:work/path"`, `"logical:work\/path"`}, {`"work/path"`, `"work\/path"`},
				{`"/fixture/path"`, `"\/fixture\/path"`}, {`"entry-revision"`, `"entry-revisi\u006fn"`},
				{`"pin-name"`, `"pin-n\u0061me"`}, {`"confirmed-revision"`, `"confirmed-revisi\u006fn"`},
				{`"new-record"`, `"n\u0065w-record"`}, {`"old-record"`, `"\u006fld-record"`},
				{`"new-name"`, `"new-n\u0061me"`}, {`"old-name"`, `"old-n\u0061me"`},
				{`"pin-record"`, `"pin-r\u0065cord"`}, {`"pin-revision"`, `"pin-revisi\u006fn"`},
				{`"new-revision"`, `"new-revisi\u006fn"`}, {`"old-revision"`, `"old-revisi\u006fn"`},
				{`"confirmed-record"`, `"confirmed-r\u0065cord"`}, {`"memory-intended"`, `"memory-intend\u0065d"`},
				{`"path"`, `"p\u0061th"`}, {`"MEMORY_KEY"`, `"MEMORY_\u004bEY"`},
				{`"0123456789abcdef"`, `"\u0030123456789abcdef"`}, {`"https://api.example.invalid"`, `"https:\/\/api.example.invalid"`},
				{`"org"`, `"\u006frg"`}, {`"project"`, `"pr\u006fject"`},
				{`"entry-name"`, `"entry-name\uD83D\uDE00"`}, {`"memory-reason"`, `"memory-reason\uD83D\uDE00"`},
			}
			for row in replacements do text = memory_replace(t, text, row[0], row[1], a)
			provider := ctx.boundary.identity
			escaped, err := strings.concatenate({`"\u00`, fmt.tprintf("%02x", provider[0]), provider[1:], `"`}, a)
			if !testing.expect_value(t, err, nil) do return
			text = memory_replace(t, text, fmt.aprintf("%q", provider, allocator = a), escaped, a)
		} else if variant == 2 {
			for field in ( [?]string{"entry-name", "entry-record", "entry-revision", "memory-reason", "memory-intended",
			                          "confirmed-record", "confirmed-revision", "pin-name", "pin-record", "pin-revision",
			                          "old-name", "old-record", "old-revision", "new-name", "new-record", "new-revision"} ) {
				quoted := fmt.aprintf("%q", field, allocator = a)
				raw := fmt.aprintf("\"%s\xff\"", field, allocator = a)
				text = memory_replace(t, text, quoted, raw, a)
			}
		}
		stored := opened(t, text, a)
		state, err := format.read_state_with_scope_hash(&stored, nil, a, format.scope_hash, scratch)
		if !testing.expectf(t, err.kind == .None, "state strings did not survive scratch release: %s", err.text) do return
		testing.expect_value(t, len(tracking.allocation_map), 0)
		testing.expect(t, probe.wiped > 0 && !probe.bad_wipe, "state scratch document was freed without wiping")
		testing.expect(t, state.known)
		testing.expect(t, state.ctx.boundary.identity == ctx.boundary.identity, "state strings did not survive scratch release")
		testing.expect_value(t, state.ctx.boundary.realm, ctx.boundary.realm)
		testing.expect_value(t, state.ctx.machine, ctx.machine)
		testing.expect_value(t, state.ctx.path_map_digest, ctx.path_map_digest)
		testing.expect_value(t, model.attribute(state.ctx.boundary.attributes, format.ENDPOINT), ENDPOINT)
		testing.expect_value(t, model.attribute(state.ctx.boundary.attributes, format.ORGANIZATION), ORG)
		b := state.baselines[0]
		repaired := "\ufffd" if variant == 2 else ""
		suffix := "\U0001f600" if variant == 1 else repaired
		testing.expect(t, b.identity == base.identity, "state strings did not survive scratch release")
		testing.expect_value(t, b.stored_key, digest)
		testing.expect_value(t, b.record_id, fmt.tprintf("%s%s", base.record_id, repaired))
		testing.expect_value(t, b.name, fmt.tprintf("%s%s", base.name, suffix))
		testing.expect_value(t, b.revision, fmt.tprintf("%s%s", base.revision, repaired))
		testing.expect_value(t, b.local_path, base.local_path)
		testing.expect_value(t, model.attribute(b.boundary.attributes, format.ORGANIZATION), ORG)
		owner := state.owners[0]
		testing.expect_value(t, owner.identity, base.identity)
		testing.expect_value(t, owner.stored_key, digest)
		testing.expect_value(t, owner.provider_identity, ctx.boundary.identity)
		testing.expect_value(t, owner.record_id, b.record_id)
		testing.expect_value(t, owner.revision, b.revision)
		checkpoint := state.checkpoint.?
		testing.expect_value(t, checkpoint.provider_identity, ctx.boundary.identity)
		testing.expect_value(t, len(checkpoint.actions), 3)
		testing.expect_value(t, len(checkpoint.confirmed), 2)
		for action in checkpoint.actions {
			testing.expect_value(t, action.identity, base.identity)
			testing.expect_value(t, action.reason, fmt.tprintf("memory-reason%s", suffix))
			testing.expect_value(t, action.intended_name, "memory-intended\ufffd" if variant == 2 else "memory-intended")
			expect_memory_pin(t, action.pin, memory_expected_pin(ctx, "pin", repaired))
		}
		for row, i in checkpoint.confirmed {
			testing.expect_value(t, row.action_id, checkpoint.actions[i].id)
			testing.expect_value(t, row.record_id, "confirmed-record\ufffd" if variant == 2 else "confirmed-record")
			testing.expect_value(t, row.revision, "confirmed-revision\ufffd" if variant == 2 else "confirmed-revision")
		}
		upgrade := state.upgrade.?
		expect_memory_pin(t, upgrade.old, memory_expected_pin(ctx, "old", repaired))
		expect_memory_pin(t, upgrade.new, memory_expected_pin(ctx, "new", repaired))
	}
	probe := Memory_Probe{backing = runtime.heap_allocator(), poison = true}
	defer destroy_probe(&probe)
	tracking: mem.Tracking_Allocator
	scratch := memory_tracking(&tracking, &probe)
	defer mem.tracking_allocator_destroy(&tracking)
	// Unknown members preserve raw spelling when their containing object is unchanged.
	raw := memory_replace(t, no_context, `"revision":"entry-revision"`, `"revision":"entry-revisi\u006fn","future": { "keep": ["\/", 1.500] }`, a)
	raw = memory_replace(t, raw, `"format":2,"ownership"`, `"format":2,"future":[ "raw", {"n": 2.00} ],"ownership"`, a)
	stored := opened(t, raw, a)
	state, failure := format.read_state_with_scope_hash(&stored, nil, a, format.scope_hash, scratch)
	testing.expect_value(t, failure.kind, .None)
	testing.expect(t, !state.known)
	round_trip, write_err := format.write_state_with(&stored, &model.Edit{}, a, scratch)
	testing.expect_value(t, write_err.kind, .None)
	testing.expect(t, round_trip == raw, "empty edit changed raw state bytes")
	record := record_for(t, ctx, &format.FORMAT, base.identity.key, "fixture-value", a,
	                     id = base.record_id, rev = base.revision, profile = base.identity.profile, path = base.identity.path)
	record.metadata = memory_replace(t, record.metadata, `"memory-profile"`, `"memory-profil\u0065"`, a)
	record.metadata = memory_replace(t, record.metadata, `"work/path"`, `"work\/path"`, a)
	observed, observe_err := format.observe_with(&ctx, {record}, a, scratch)
	testing.expect_value(t, observe_err.kind, .None)
	if testing.expect_value(t, len(observed), 1) {
		testing.expect_value(t, observed[0].identity, base.identity)
		want := memory_pin(ctx, record.id, record.name, record.revision)
		want.metadata_sha256, want.value_sha256 = model.sha256_hex(record.metadata), model.sha256_hex(record.value)
		expect_memory_pin(t, observed[0].pin, want)
	}
	note, note_err := format.parse_note(record.metadata, a)
	testing.expect_value(t, note_err.kind, .None)
	testing.expect_value(t, note, format.Note{format = 2, machine = ctx.machine, profile = base.identity.profile,
	                                         scope = base.identity.scope, path = "work/path", key = base.identity.key})
	testing.expect_value(t, len(tracking.allocation_map), 0)
}

@(private)
memory_expected_pin :: proc(ctx: model.Context, label, suffix: string) -> model.Pin {
	return memory_pin(ctx, fmt.tprintf("%s-record%s", label, suffix), fmt.tprintf("%s-name%s", label, suffix),
	                  fmt.tprintf("%s-revision%s", label, suffix))
}

@(private)
expect_memory_pin :: proc(t: ^testing.T, got, want: model.Pin) {
	testing.expect_value(t, got.boundary.identity, want.boundary.identity)
	testing.expect_value(t, got.boundary.realm, want.boundary.realm)
	for attr in want.boundary.attributes {
		testing.expect_value(t, model.attribute(got.boundary.attributes, attr.name), attr.value)
	}
	testing.expect_value(t, got.machine, want.machine)
	testing.expect_value(t, got.id, want.id)
	testing.expect_value(t, got.name, want.name)
	testing.expect_value(t, got.revision, want.revision)
	testing.expect_value(t, got.metadata_sha256, want.metadata_sha256)
	testing.expect_value(t, got.value_sha256, want.value_sha256)
}


@(private)
memory_replace_at :: proc(t: ^testing.T, input, old, replacement: string, a: mem.Allocator, last := false) -> string {
	at := strings.last_index(input, old) if last else strings.index(input, old)
	if !testing.expectf(t, at >= 0, "missing fixture text %q", old) do return input
	out, err := strings.concatenate({input[:at], replacement, input[at+len(old):]}, a)
	testing.expect_value(t, err, nil)
	return out
}

@(private)
expect_state_error :: proc(t: ^testing.T, text, want: string, a, scratch: mem.Allocator) {
	stored := opened(t, text, a)
	_, err := format.read_state_with_scope_hash(&stored, nil, a, format.scope_hash, scratch)
	testing.expect_value(t, err.kind, .Sync_State_Invalid)
	testing.expect_value(t, err.code, 1)
	testing.expectf(t, err.text == want, "state error text or order changed: got %q, want %q", err.text, want)
}

@(test)
state_memory_errors :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	probe := Memory_Probe{backing = runtime.heap_allocator(), poison = true}
	defer destroy_probe(&probe)
	tracking: mem.Tracking_Allocator
	scratch := memory_tracking(&tracking, &probe)
	defer mem.tracking_allocator_destroy(&tracking)
	expect_state_error(t, `{"format":2,"entries":{"a":{"schema":"\u0061"}}}`,
	                   `decode BWS sync state entry "a": unsupported schema "a"`, a, scratch)
	expect_state_error(t, `{"format":2,"ownership":{"a":{"identity":{"key":[]}}}}`,
	                   "decode BWS sync ownership: json: cannot unmarshal array into Go struct field .a.identity.key of type string", a, scratch)
	expect_state_error(t, `{"format":2,"context":{"machine_id":{}}}`,
	                   "decode BWS sync provider context: json: cannot unmarshal object into Go struct field .machine_id of type string", a, scratch)
	_, err := format.open_state(`{"format":2,"entries":{"a":{"schema":false},"z":{"name":?}}}`, a)
	testing.expect_value(t, err.kind, .Sync_State_Invalid)
	testing.expect_value(t, err.code, 1)
	testing.expect_value(t, err.text, "decode BWS sync state envelope: invalid character '?' looking for beginning of value")
	_, note_err := format.parse_note(`{"kinko_sync_format":2,"machine_id":"0123456789abcdef","scope":"shared","key":"KEY","\u0061":true}`, a)
	testing.expect_value(t, note_err.kind, .Other)
	testing.expect_value(t, note_err.code, 1)
	testing.expect_value(t, note_err.text, `parse BWS format-2 note: json: unknown field "a"`)
	ctx := context_for(&format.FORMAT, a)
	checkpoint := memory_checkpoint(ctx, 3, 2, a)
	text := saved(t, nil, &model.Edit{checkpoint = &checkpoint}, a)
	// An early invalid action ID cannot hide a type error in a later action.
	bad := memory_replace_at(t, text, model.digest_text(&checkpoint.actions[0].id), "bad", a)
	bad = memory_replace_at(t, bad, `"kind":0`, `"kind":{}`, a, last = true)
	expect_state_error(t, bad, "decode BWS sync checkpoint: json: cannot unmarshal object into Go struct field syncCheckpoint.actions.kind of type int", a, scratch)
	testing.expect_value(t, len(tracking.allocation_map), 0)
}

@(test)
state_memory_checkpoint_order :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	probe := Memory_Probe{backing = runtime.heap_allocator(), poison = true}
	defer destroy_probe(&probe)
	tracking: mem.Tracking_Allocator
	scratch := memory_tracking(&tracking, &probe)
	defer mem.tracking_allocator_destroy(&tracking)
	ctx := context_for(&format.FORMAT, a)
	checkpoint := memory_checkpoint(ctx, 3, 3, a)
	text := saved(t, nil, &model.Edit{checkpoint = &checkpoint}, a)
	id := model.digest_text(&checkpoint.actions[0].id)
	violations := [?][2]string{
		{`"format":1`, `"format":0`}, {`"operation":"push"`, `"operation":"bad"`},
		{model.digest_text(&checkpoint.selector_digest), "bad"}, {`"phase":"complete"`, `"phase":"bad"`},
		{id, model.digest_text(&checkpoint.actions[1].id)}, {id, "bad"}, {`"required_capabilities":["read"]`, `"required_capabilities":["unknown"]`},
	}
	confirmed := [?][2]string{
		{`"revision":[]`, "decode BWS sync checkpoint: json: cannot unmarshal array into Go struct field syncCheckpoint.confirmed.revision of type string"},
		{`"revision":"confirmed-revision","futur\u0065":[]`, `decode BWS sync checkpoint: json: unknown field "future"`},
	}
	for invalid in violations {
		bad_header := memory_replace_at(t, text, invalid[0], invalid[1], a)
		for row in confirmed {
			bad := memory_replace_at(t, bad_header, `"revision":"confirmed-revision"`, row[0], a, last = true)
			expect_state_error(t, bad, row[1], a, scratch)
			both_bad := memory_replace_at(t, bad, `"kind":0`, `"kind":[]`, a, last = true)
			expect_state_error(t, both_bad, "decode BWS sync checkpoint: json: cannot unmarshal array into Go struct field syncCheckpoint.actions.kind of type int", a, scratch)
		}
	}
	for count in 2..=3 {
		checkpoint = memory_checkpoint(ctx, 3, count, a)
		stored := opened(t, saved(t, nil, &model.Edit{checkpoint = &checkpoint}, a), a)
		state, err := format.read_state_with_scope_hash(&stored, nil, a, format.scope_hash, scratch)
		if !testing.expect(t, err.kind == .None, err.text) do return
		got := state.checkpoint.?
		testing.expect_value(t, got.phase, checkpoint.phase)
		testing.expect_value(t, len(got.confirmed), count)
		for row, i in got.confirmed do testing.expect_value(t, row, checkpoint.confirmed[i])
	}
	testing.expect_value(t, len(tracking.allocation_map), 0)
}

@(private)
memory_legacy :: proc(t: ^testing.T, ctx: model.Context, count: int, a: mem.Allocator, profile := "memory-profile", path := "/fixture/path") -> string {
	out := strings.builder_make(a)
	fmt.sbprintf(&out, `{{"format":1,"future":{{ "n": 1.0 }},"machine_id":%q,"project_id":%q,"entries":{{`, ctx.machine, ctx.boundary.realm)
	digest := model.sha256_hex("legacy-value")
	logical, err := strings.concatenate({"local:", path}, a)
	if !testing.expect_value(t, err, nil) do return ""
	for i in 0..<count {
		key := fmt.aprintf("LEGACY_%d", i, allocator = a)
		id := id_for(ctx, key, profile, logical)
		name := format.build_name(1, id, a)
		if i != 0 do strings.write_byte(&out, ',')
		fmt.sbprintf(&out, `%q:{{"secret_id":"legacy-%d","name":%q,"profile":%q,"scope":"path","path":%q,"key":%q,"revision_date":"legacy-r","value_sha256":%q,"future":[ 1, 2 ]}}`,
		             name, i, name, profile, path, key, model.digest_text(&digest))
	}
	strings.write_string(&out, "}}")
	return strings.to_string(out)
}

@(test)
state_memory_two_updates :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	ctx := context_for(&format.FORMAT, a)
	probe := Memory_Probe{backing = runtime.heap_allocator(), poison = true}
	defer destroy_probe(&probe)
	tracking: mem.Tracking_Allocator
	scratch := memory_tracking(&tracking, &probe)
	defer mem.tracking_allocator_destroy(&tracking)
	base := memory_entry(ctx)
	raw := saved(t, nil, &model.Edit{changes = {record_change(base)}}, a)
	raw = memory_replace(t, raw, `"key":"MEMORY_KEY"`, `"key":"MEMORY_KEY","future": { "spelling": [ "\/", 1.2500 ] }`, a)
	stored := opened(t, raw, a)
	base.local_path, base.revision = "", "first"
	changes := [2]model.Change{record_change(base), record_change(base)}
	changes[1].baseline.revision = "second"
	written, err := format.write_state_with(&stored, &model.Edit{changes = changes[:]}, a, scratch)
	testing.expect_value(t, err.kind, .None)
	testing.expect(t, strings.contains(written, `"future":{ "spelling": [ "\/", 1.2500 ] }`), "second update lost unknown entry members")
	out := opened(t, written, a)
	state, read_err := format.read_state_with_scope_hash(&out, nil, a, format.scope_hash, scratch)
	if !testing.expect(t, read_err.kind == .None && len(state.baselines) == 1, read_err.text) do return
	testing.expect_value(t, state.baselines[0].revision, "second")
	testing.expect_value(t, state.baselines[0].local_path, "/fixture/path")
	legacy := opened(t, memory_legacy(t, ctx, 1, a), a)
	legacy_state, legacy_err := format.read_state_with_scope_hash(&legacy, &ctx, a, format.scope_hash, scratch)
	if !testing.expect(t, legacy_err.kind == .None && len(legacy_state.baselines) == 1, legacy_err.text) do return
	base = legacy_state.baselines[0]
	base.revision = "second"
	written, err = format.write_state_with(&legacy, &model.Edit{ctx = &ctx, changes = {record_change(base)}}, a, scratch)
	testing.expect_value(t, err.kind, .None)
	testing.expect(t, strings.contains(written, `"future":{ "n": 1.0 }`))
	out = opened(t, written, a)
	state, read_err = format.read_state_with_scope_hash(&out, &ctx, a, format.scope_hash, scratch)
	if !testing.expect(t, read_err.kind == .None && len(state.baselines) == 1, read_err.text) do return
	testing.expect_value(t, state.baselines[0].revision, "second")
	testing.expect_value(t, state.baselines[0].local_path, "/fixture/path")
	testing.expect_value(t, len(tracking.allocation_map), 0)
}


@(test)
state_memory_size :: proc(t: ^testing.T) {
	setup_arena, arena: virtual.Arena
	setup := arena_for(t, &setup_arena)
	defer virtual.arena_destroy(&setup_arena)
	backing := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	variant: mem.Tracking_Allocator
	mem.tracking_allocator_init(&variant, backing)
	a := mem.tracking_allocator(&variant)
	defer mem.tracking_allocator_destroy(&variant)
	probe := Memory_Probe{backing = runtime.heap_allocator()}
	defer destroy_probe(&probe)
	tracking: mem.Tracking_Allocator
	scratch := memory_tracking(&tracking, &probe)
	defer mem.tracking_allocator_destroy(&tracking)
	ctx := context_for(&format.FORMAT, setup)
	count :: 1000
	changes := make([]model.Change, count, setup)
	for &change, i in changes {
		key := fmt.aprintf("MEMORY_%04d", i, allocator = setup)
		change = record_change(baseline_for(ctx, key), true)
	}
	text := saved(t, nil, &model.Edit{changes = changes, ctx = &ctx}, setup)
	stored := opened(t, text, a)
	for entry in model.json_get(stored.doc.root, "entries").members {
		if !testing.expect(t, len(entry.value.members) == 0, "retained state expanded an entry") do break
	}
	decoded, err := format.read_state_with_scope_hash(&stored, nil, a, format.scope_hash, scratch)
	testing.expect_value(t, err.kind, .None)
	testing.expect_value(t, len(decoded.baselines), count)
	testing.expect_value(t, len(decoded.owners), count)
	testing.expectf(t, variant.total_memory_allocated <= 2500 * count,
	                "retained state exceeded the arena limit: %d bytes", variant.total_memory_allocated)
	testing.expectf(t, tracking.peak_memory_allocated <= 1 << 20,
	                "entry scratch exceeded 1 MiB: %d bytes", tracking.peak_memory_allocated)
	testing.expect_value(t, len(tracking.allocation_map), 0)
	mem.tracking_allocator_reset(&tracking)
	checkpoint := memory_checkpoint(ctx, count, count, setup)
	stored = opened(t, saved(t, nil, &model.Edit{checkpoint = &checkpoint}, setup), a)
	decoded, err = format.read_state_with_scope_hash(&stored, nil, a, format.scope_hash, scratch)
	if !testing.expect(t, err.kind == .None, err.text) do return
	testing.expect_value(t, len(decoded.checkpoint.?.actions), count)
	testing.expect_value(t, len(decoded.checkpoint.?.confirmed), count)
	testing.expectf(t, tracking.peak_memory_allocated <= 1 << 20,
	                "checkpoint scratch exceeded 1 MiB: %d bytes", tracking.peak_memory_allocated)
	testing.expect_value(t, len(tracking.allocation_map), 0)
}

@(test)
state_memory_no_temporary_results :: proc(t: ^testing.T) {
	arena, results_arena: virtual.Arena
	setup := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	a := arena_for(t, &results_arena)
	defer virtual.arena_destroy(&results_arena)
	result := Memory_Probe{backing = a}
	results := mem.Allocator{memory_probe, &result}
	probe := Memory_Probe{backing = runtime.heap_allocator()}
	defer destroy_probe(&probe)
	tracking: mem.Tracking_Allocator
	scratch := memory_tracking(&tracking, &probe)
	defer mem.tracking_allocator_destroy(&tracking)
	ctx := context_for(&format.FORMAT, setup)
	count :: 1000
	records := make([]model.Record, count, setup)
	changes := make([]model.Change, count, setup)
	removed := make([]string, count, setup)
	for &record, i in records {
		key := fmt.aprintf("MEMORY_%04d", i, allocator = setup)
		id := fmt.aprintf("record-%04d", i, allocator = setup)
		profile, path := "", ""
		if i % 2 == 0 do profile, path = "fixture", "logical:work/path"
		record = record_for(t, ctx, &format.FORMAT, key, "", setup, id = id, profile = profile, path = path)
		changes[i] = record_change(baseline_for(ctx, key))
		removed[i] = model.digest_text(&changes[i].id)
	}
	observed, observe_err := format.observe_with(&ctx, records, results, scratch)
	testing.expect_value(t, observe_err.kind, .None)
	testing.expect_value(t, len(observed), count)
	testing.expect(t, result.frees == 0, "observe freed a temporary allocation in the result allocator")
	testing.expect_value(t, len(tracking.allocation_map), 0)
	surveyed, survey_err := format.survey_with(&ctx, records, results, scratch)
	testing.expect_value(t, survey_err.kind, .None)
	testing.expect_value(t, len(surveyed), count)
	testing.expect(t, result.frees == 0, "survey freed a temporary allocation in the result allocator")
	testing.expect_value(t, len(tracking.allocation_map), 0)
	legacy := opened(t, memory_legacy(t, ctx, count, setup), setup)
	state, read_err := format.read_state_with_scope_hash(&legacy, &ctx, results, format.scope_hash, scratch)
	testing.expect_value(t, read_err.kind, .None)
	testing.expect_value(t, len(state.baselines), count)
	testing.expect(t, result.frees == 0, "legacy read freed a temporary allocation in the result allocator")
	testing.expect_value(t, len(tracking.allocation_map), 0)
	stored := opened(t, saved(t, nil, &model.Edit{changes = changes}, setup), setup)
	written, write_err := format.write_state_with(&stored, &model.Edit{changes = changes, ctx = &ctx}, results, scratch)
	testing.expect_value(t, write_err.kind, .None)
	testing.expect(t, len(written) > 0)
	testing.expect(t, result.frees == 0, "state write freed a temporary allocation in the result allocator")
	testing.expect_value(t, len(tracking.allocation_map), 0)
	forgotten, forget_err := format.forget_with(&stored, removed, true, results, scratch)
	testing.expect_value(t, forget_err.kind, .None)
	testing.expect_value(t, forgotten, `{"entries":{},"format":2,"ownership":{}}`)
	testing.expect(t, result.frees == 0, "forget freed a temporary allocation in the result allocator")
	testing.expect_value(t, len(tracking.allocation_map), 0)
}

@(test)
state_memory_conversion_uses_scratch :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	ctx := context_for(&format.FORMAT, a)
	raw := memory_legacy(t, ctx, 5, a)
	for variant in 0..=2 {
		fixture := raw
		profile, path, revision := "memory-profile", "/fixture/path", "legacy-r"
		if variant == 1 {
			fixture = memory_replace(t, fixture, `"memory-profile"`, `"memor\u0079-profile"`, a)
			fixture = memory_replace(t, fixture, `"/fixture/path"`, `"\/fixture\/path"`, a)
			fixture = memory_replace(t, fixture, `"legacy-r"`, `"leg\u0061cy-r"`, a)
		} else if variant == 2 {
			revision = "legacy-r\ufffd"
			fixture = memory_replace(t, fixture, `"legacy-r"`, "\"legacy-r\xff\"", a)
		}
		stored := opened(t, fixture, a)
		read := Memory_Probe{backing = runtime.heap_allocator(), record_sizes = true, poison = true}
		defer destroy_probe(&read)
		tracking: mem.Tracking_Allocator
		scratch := memory_tracking(&tracking, &read)
		defer mem.tracking_allocator_destroy(&tracking)
		state, err := format.read_state_with_scope_hash(&stored, &ctx, a, format.scope_hash, scratch)
		if !testing.expect(t, err.kind == .None, err.text) do return
		for baseline in state.baselines {
			testing.expect_value(t, baseline.identity.profile, profile)
			testing.expect_value(t, baseline.local_path, path)
			testing.expect_value(t, baseline.identity.path, "local:/fixture/path")
			testing.expect_value(t, baseline.revision, revision)
			testing.expect_value(t, baseline.identity.machine, ctx.machine)
			testing.expect_value(t, baseline.name, baseline.stored_key)
		}
		converted := Memory_Probe{backing = runtime.heap_allocator(), record_sizes = true}
		defer destroy_probe(&converted)
		converted_tracking: mem.Tracking_Allocator
		conversion_scratch := memory_tracking(&converted_tracking, &converted)
		defer mem.tracking_allocator_destroy(&converted_tracking)
		_, err = format.write_state_with(&stored, &model.Edit{ctx = &ctx}, a, conversion_scratch)
		testing.expect_value(t, err.kind, .None)
		found := false
		for at in 0..<(len(converted.sizes) - len(read.sizes) + 1) {
			same := true
			for size, i in read.sizes {
				if converted.sizes[at+i] != size {
					same = false
					break
				}
			}
			if same {
				found = true
				break
			}
		}
		testing.expect(t, len(read.sizes) > 0 && found, "legacy conversion did not reuse the caller's scratch allocator")
		testing.expect_value(t, len(tracking.allocation_map), 0)
		testing.expect_value(t, len(converted_tracking.allocation_map), 0)
	}
}

@(test)
state_memory_boundary_sharing :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	left, right := context_for(&format.FORMAT, a), context_for(&format.FORMAT, a, "another-org")
	changes: [3]model.Change
	for i in 0..<len(changes) {
		base := baseline_for(left, fmt.aprintf("BOUNDARY_%d", i, allocator = a))
		changes[i] = record_change(base)
	}
	// Use the final key for the different organization so the two equal rows are consecutive.
	order := [3]int{0, 1, 2}
	for i in 0..<len(order) {
		for j in i+1..<len(order) {
			if model.digest_text(&changes[order[i]].id) > model.digest_text(&changes[order[j]].id) {
				order[i], order[j] = order[j], order[i]
			}
		}
	}
	changes[order[2]].baseline.boundary = right.boundary
	stored := opened(t, saved(t, nil, &model.Edit{changes = changes[:]}, a), a)
	state, err := format.read_state(&stored, nil, a)
	if !testing.expect(t, err.kind == .None && len(state.baselines) == 3, err.text) do return
	attrs := [?][]model.Attribute{state.baselines[0].boundary.attributes,
	                             state.baselines[1].boundary.attributes, state.baselines[2].boundary.attributes}
	testing.expect(t, raw_data(attrs[0]) == raw_data(attrs[1]), "equal boundaries did not share attributes")
	testing.expect(t, raw_data(attrs[1]) != raw_data(attrs[2]), "different organizations shared boundary attributes")
	testing.expect_value(t, model.attribute(attrs[2], format.ORGANIZATION), "another-org")
}

@(test)
state_memory_allocation_failures :: proc(t: ^testing.T) {
	arena: virtual.Arena
	setup := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	ctx := context_for(&format.FORMAT, setup)
	text := memory_expected_text(t, &ctx, setup, true, true)
	text = memory_replace(t, text, `"entry-revision"`, `"entry-revisi\u006fn"`, setup)
	stored := opened(t, text, setup)
	legacy := opened(t, memory_legacy(t, ctx, 2, setup), setup)
	record := record_for(t, ctx, &format.FORMAT, "MEMORY_KEY", "", setup, profile = "memory-profile", path = "local:/fixture/path")
	base := memory_entry(ctx)
	edit := model.Edit{ctx = &ctx, changes = {record_change(base, true)}}
	for fail_scratch in ([?]bool{true, false}) {
		for at := 1; ; at += 1 {
			out_arena: virtual.Arena
			out := arena_for(t, &out_arena)
			defer virtual.arena_destroy(&out_arena)
			retained := Memory_Probe{backing = out, at = at if !fail_scratch else 0}
			probe := Memory_Probe{backing = runtime.heap_allocator(), at = at if fail_scratch else 0}
			defer destroy_probe(&probe)
			tracking: mem.Tracking_Allocator
			scratch := memory_tracking(&tracking, &probe)
			defer mem.tracking_allocator_destroy(&tracking)
			a := mem.Allocator{memory_probe, &retained}
			err := exercise_state_memory(text, &stored, &legacy, &ctx, &edit, {record}, a, scratch)
			testing.expect_value(t, len(tracking.allocation_map), 0)
			calls := probe.calls if fail_scratch else retained.calls
			if calls < at {
				testing.expect_value(t, err.kind, .None)
				break
			}
			testing.expectf(t, err.kind == .Out_Of_Memory,
			               "state allocation failure was not reported (scratch=%v allocation=%d, error=%q)", fail_scratch, at, err.text)
		}
	}
}

@(private)
exercise_state_memory :: proc(text: string, stored, legacy: ^model.Stored, ctx: ^model.Context, edit: ^model.Edit,
                             records: []model.Record, a, scratch: mem.Allocator) -> fault.Error {
	envelope, open_err := format.open_state(text, a)
	if open_err.kind != .None do return open_err
	defer gostd.json_destroy(&envelope.doc)
	if _, err := format.read_state_with_scope_hash(stored, nil, a, format.scope_hash, scratch); err.kind != .None do return err
	if _, err := format.read_state_with_scope_hash(legacy, ctx, a, format.scope_hash, scratch); err.kind != .None do return err
	if _, err := format.observe_with(ctx, records, a, scratch); err.kind != .None do return err
	if _, err := format.survey_with(ctx, records, a, scratch); err.kind != .None do return err
	if _, err := format.write_state_with(stored, edit, a, scratch); err.kind != .None do return err
	keys := [?]string{model.digest_text(&edit.changes[0].id)}
	if _, err := format.forget_with(stored, keys[:], true, a, scratch); err.kind != .None do return err
	return {}
}

