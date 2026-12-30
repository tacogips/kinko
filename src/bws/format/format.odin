package format

import "core:mem"
import "core:slice"
import "core:strings"
import "../../fault"
import "../../gostd"
import "../../sync/model"

ENDPOINT :: "endpoint"
ORGANIZATION :: "organization_id"
PROJECT :: "project_id"

check_context :: proc(c: ^model.Context, _: mem.Allocator) -> fault.Error {
	if c == nil || !model.is_lower_hex(c.boundary.identity, 64) do return fault.fixed(1, "provider identity must be a full lowercase SHA-256 digest")
	if gostd.trim_space(endpoint(c.boundary)) == "" || gostd.trim_space(c.boundary.realm) == "" do return fault.fixed(1, "provider endpoint and project id are required")
	if !model.is_lower_hex(c.machine, MACHINE_ID_LEN) do return fault.fixed(1, "machine id is invalid")
	if c.path_map_digest != {} && !model.is_lower_hex(model.digest_text(&c.path_map_digest), 64) {
		return fault.fixed(1, "path-map digest must be a full lowercase SHA-256 digest")
	}
	return {}
}

@(private)
endpoint :: proc(b: model.Boundary) -> string { return model.attribute(b.attributes, ENDPOINT) }

@(private)
organization :: proc(b: model.Boundary) -> string { return model.attribute(b.attributes, ORGANIZATION) }

@(private)
make_boundary :: proc(provider, url, org, project: string, a: mem.Allocator) -> (model.Boundary, fault.Error) {
	attrs, err := make([]model.Attribute, 3, a)
	if err != nil do return {}, fault.out_of_memory()
	attrs[0] = {ENDPOINT, url}
	attrs[1] = {ORGANIZATION, org}
	attrs[2] = {PROJECT, project}
	return {provider, project, attrs}, {}
}

@(private)
share_boundary :: proc(b: ^model.Boundary, provider, url, org, project: string, a: mem.Allocator) -> fault.Error {
	if b.attributes != nil && b.identity == provider && b.realm == project &&
	   endpoint(b^) == url && organization(b^) == org {
		return {}
	}
	next, err := make_boundary(provider, url, org, project, a)
	if err.kind != .None do return err
	b^ = next
	return {}
}

in_boundary :: proc(c: ^model.Context, r: ^model.Record) -> bool {
	org := organization(c.boundary)
	return model.attribute(r.attributes, PROJECT) == c.boundary.realm &&
		(org == "" || model.attribute(r.attributes, ORGANIZATION) == org)
}

intended :: proc(id: model.Identity, a: mem.Allocator) -> (string, string, fault.Error) {
	if err := model.check_identity(id, a); err.kind != .None do return "", "", err
	n := Note{format = 1, machine = id.machine, profile = id.profile, scope = id.scope, key = id.key}
	if strings.has_prefix(id.path, "logical:") {
		n.format, n.path = 2, id.path[len("logical:"):]
	} else if id.path != "" {
		n.path = id.path[len("local:"):]
	}
	note, err := encode_note(n, a)
	if err.kind != .None do return "", "", err
	name := build_name(n.format, id, a)
	if name == "" do return "", "", fault.out_of_memory()
	return name, note, {}
}

@(private)
identity_for_record :: proc(c: ^model.Context, r: ^model.Record, w: Work) -> (model.Identity, fault.Error) {
	opened: Open_Note
	if err := open_note(&opened, r.metadata, w); err.kind != .None do return {}, err
	defer close_note(&opened)
	n := opened.note
	a := w.a
	if invalid := match_normalized_name(c.machine, r.name, n); invalid.kind != .None do return {}, invalid
	id := model.Identity{provider = c.boundary.identity, realm = c.boundary.realm, machine = c.machine}
	alloc_err: mem.Allocator_Error
	id.scope = model.SCOPE_SHARED if n.scope == model.SCOPE_SHARED else model.SCOPE_PATH
	id.profile, alloc_err = strings.clone(n.profile, a)
	if alloc_err != nil do return {}, fault.out_of_memory()
	id.key, alloc_err = strings.clone(n.key, a)
	if alloc_err != nil do return {}, fault.out_of_memory()
	if id.scope == model.SCOPE_PATH {
		prefix := "logical:" if n.format == 2 else "local:"
		id.path, alloc_err = strings.concatenate({prefix, n.path}, a)
		if alloc_err != nil do return {}, fault.out_of_memory()
	}
	if invalid := model.check_identity(id, a); invalid.kind != .None do return {}, invalid
	return id, {}
}

@(private)
pin_for_record :: proc(c: ^model.Context, r: ^model.Record, boundary: ^model.Boundary, a: mem.Allocator) -> (model.Pin, fault.Error) {
	org := organization(c.boundary)
	alloc_err: mem.Allocator_Error
	if org == "" {
		org = model.attribute(r.attributes, ORGANIZATION)
		if org == organization(boundary^) {
			org = organization(boundary^)
		} else {
			org, alloc_err = strings.clone(org, a)
			if alloc_err != nil do return {}, fault.out_of_memory()
		}
	}
	if err := share_boundary(boundary, c.boundary.identity, endpoint(c.boundary), org, c.boundary.realm, a); err.kind != .None do return {}, err
	pin := model.Pin{boundary = boundary^, machine = c.machine}
	pin.id, alloc_err = strings.clone(r.id, a)
	if alloc_err != nil do return {}, fault.out_of_memory()
	pin.name, alloc_err = strings.clone(r.name, a)
	if alloc_err != nil do return {}, fault.out_of_memory()
	pin.revision, alloc_err = strings.clone(r.revision, a)
	if alloc_err != nil do return {}, fault.out_of_memory()
	pin.metadata_sha256, pin.value_sha256 = model.sha256_hex(r.metadata), model.sha256_hex(r.value)
	return pin, {}
}

@(private)
duplicate_record_ids :: proc(records: []model.Record, w: Work) -> fault.Error {
	seen, map_err := make(map[string]bool, len(records), w.scratch)
	if map_err != nil do return fault.out_of_memory()
	defer delete(seen)
	duplicates: [dynamic]string
	duplicates.allocator = w.scratch
	defer delete(duplicates)
	for &r in records {
		if duplicated, exists := seen[r.id]; exists && !duplicated {
			if _, err := append(&duplicates, r.id); err != nil do return fault.out_of_memory()
		}
		_, exists := seen[r.id]
		if _, err := map_insert(&seen, r.id, exists); err != nil do return fault.out_of_memory()
	}
	if len(duplicates) == 0 do return {}
	slice.sort(duplicates[:])
	joined, err := strings.join(duplicates[:], ", ", w.scratch)
	if err != nil do return fault.out_of_memory()
	defer delete(joined, w.scratch)
	out := model.message(w.a, "Duplicate BWS secret ids: %s.", joined)
	return fault.recode(out, 11)
}

observe :: proc(c: ^model.Context, records: []model.Record, a: mem.Allocator) -> ([]model.Observed, fault.Error) {
	return observe_with(c, records, a, work_for(a).scratch)
}

observe_with :: proc(c: ^model.Context, records: []model.Record, a, scratch: mem.Allocator) -> ([]model.Observed, fault.Error) {
	w := Work{scratch, a}
	if err := duplicate_record_ids(records, w); err.kind != .None do return nil, err
	out, alloc_err := make([]model.Observed, len(records), a)
	if alloc_err != nil do return nil, fault.out_of_memory()
	names, name_err := make(map[string]string, len(records), scratch)
	if name_err != nil do return nil, fault.out_of_memory()
	defer delete(names)
	ids, id_err := make(map[model.Digest]string, len(records), scratch)
	if id_err != nil do return nil, fault.out_of_memory()
	defer delete(ids)
	malformed: [dynamic]string
	malformed.allocator = scratch
	defer delete(malformed)
	count := 0
	boundary: model.Boundary
	for &r in records {
		if !in_boundary(c, &r) do return nil, model.quoted_error("remote secret %s is outside the pinned organization/project", r.id, a)
		if !machine_name(c.machine, r.name) do continue
		id, err := identity_for_record(c, &r, w)
		if err.kind == .Out_Of_Memory do return nil, err
		if err.kind != .None {
			fault.destroy(&err)
			if _, append_err := append(&malformed, r.id); append_err != nil do return nil, fault.out_of_memory()
			continue
		}
		if prior, exists := names[r.name]; exists {
			return nil, model.message(a, "duplicate machine-owned BWS secret name %q on ids %q and %q", r.name, prior, r.id)
		}
		entry := model.entry_id(id)
		if prior, exists := ids[entry]; exists {
			return nil, model.message(a, "duplicate remote sync identity %s on ids %q and %q", model.digest_text(&entry), prior, r.id)
		}
		if _, insert_err := map_insert(&names, r.name, r.id); insert_err != nil do return nil, fault.out_of_memory()
		if _, insert_err := map_insert(&ids, entry, r.id); insert_err != nil do return nil, fault.out_of_memory()
		pin, pin_err := pin_for_record(c, &r, &boundary, a)
		if pin_err.kind != .None do return nil, pin_err
		out[count] = {entry, id, &r, pin}
		count += 1
	}
	if len(malformed) > 0 {
		slice.sort(malformed[:])
		joined, err := strings.join(malformed[:], ", ", scratch)
		if err != nil do return nil, fault.out_of_memory()
		defer delete(joined, scratch)
		return nil, model.message(a, "malformed metadata on machine-owned BWS secret ids: %s", joined)
	}
	return out[:count], {}
}

survey :: proc(c: ^model.Context, records: []model.Record, a: mem.Allocator) -> ([]model.Surveyed, fault.Error) {
	return survey_with(c, records, a, work_for(a).scratch)
}

survey_with :: proc(c: ^model.Context, records: []model.Record, a, scratch: mem.Allocator) -> ([]model.Surveyed, fault.Error) {
	w := Work{scratch, a}
	out, alloc_err := make([]model.Surveyed, len(records), a)
	if alloc_err != nil do return nil, fault.out_of_memory()
	names, name_err := make(map[string]int, len(records), scratch)
	if name_err != nil do return nil, fault.out_of_memory()
	defer delete(names)
	seen, seen_err := make(map[string]bool, len(records), scratch)
	if seen_err != nil do return nil, fault.out_of_memory()
	defer delete(seen)
	count := 0
	boundary: model.Boundary
	for &r in records {
		if !in_boundary(c, &r) || !machine_name(c.machine, r.name) do continue
		if r.id in seen do return nil, model.quoted_error("duplicate remote secret id %s", r.id, a)
		if _, insert_err := map_insert(&seen, r.id, true); insert_err != nil do return nil, fault.out_of_memory()
		pin, pin_err := pin_for_record(c, &r, &boundary, a)
		if pin_err.kind != .None do return nil, pin_err
		row := model.Surveyed{record = &r, pin = pin}
		id, err := identity_for_record(c, &r, w)
		if err.kind == .Out_Of_Memory do return nil, err
		if err.kind != .None {
			fault.destroy(&err)
			row.what = .Malformed
		} else {
			row.id, row.identity = model.entry_id(id), id
			if prior, exists := names[r.name]; exists {
				row.what, out[prior].what = .Duplicate, .Duplicate
			} else if _, insert_err := map_insert(&names, r.name, count); insert_err != nil {
				return nil, fault.out_of_memory()
			}
		}
		out[count] = row
		count += 1
	}
	return out[:count], {}
}

@(private)
matches_pin :: proc(pin: ^model.Pin, r: ^model.Record) -> bool {
	return r.id == pin.id && r.name == pin.name && r.revision == pin.revision &&
		model.attribute(r.attributes, PROJECT) == pin.boundary.realm &&
		model.attribute(r.attributes, ORGANIZATION) == organization(pin.boundary) &&
		model.sha256_hex(r.metadata) == pin.metadata_sha256 && model.sha256_hex(r.value) == pin.value_sha256
}

check_pin :: proc(pin: ^model.Pin, record: ^model.Record, a: mem.Allocator) -> fault.Error {
	if pin == nil do return fault.fixed(1, "secret precondition is nil")
	if record == nil || !matches_pin(pin, record) do return model.quoted_error("pinned precondition changed for secret %s", pin.id, a)
	c := model.Context{boundary = pin.boundary, machine = pin.machine}
	if _, err := identity_for_record(&c, record, work_for(a)); err.kind != .None {
		return model.quoted_wrap(err, "validate pinned secret metadata %s", pin.id, a)
	}
	return {}
}

check_prune_pin :: proc(pin: ^model.Pin, malformed: bool, record: ^model.Record, a: mem.Allocator) -> fault.Error {
	if pin == nil do return fault.fixed(1, "secret precondition is nil")
	if record == nil || !matches_pin(pin, record) do return model.quoted_error("pinned prune precondition changed for secret %s", pin.id, a)
	if !malformed do return check_pin(pin, record, a)
	if !machine_name(pin.machine, record.name) {
		return model.quoted_error("malformed prune target %s is outside the acknowledged machine namespace", pin.id, a)
	}
	return {}
}

put_identity :: proc(out: ^gostd.Json_Out, id: ^model.Identity) {
	gostd.json_append_raw(out, "{")
	first := true
	fields := [?]struct{name, value: string}{
		{"provider", id.provider}, {PROJECT, id.realm}, {"machine_id", id.machine}, {"profile", id.profile}, {"path", id.path},
	}
	for field in fields {
		if field.value == "" do continue
		if !first do gostd.json_append_raw(out, ",")
		first = false
		model.put_field(out, field.name)
		model.put_json_string(out, field.value)
	}
	if !first do gostd.json_append_raw(out, ",")
	gostd.json_append_raw(out, "\"key\":")
	model.put_json_string(out, id.key)
	model.put_string(out, "scope", id.scope)
	gostd.json_append_raw(out, "}")
}

put_pin :: proc(out: ^gostd.Json_Out, pin: ^model.Pin) {
	gostd.json_append_raw(out, "{\"provider_identity\":")
	model.put_json_string(out, pin.boundary.identity)
	model.put_string(out, ENDPOINT, endpoint(pin.boundary))
	model.put_string(out, ORGANIZATION, organization(pin.boundary), true)
	model.put_string(out, PROJECT, pin.boundary.realm)
	model.put_string(out, "machine_id", pin.machine)
	model.put_string(out, "secret_id", pin.id, true)
	model.put_string(out, "name", pin.name, true)
	model.put_string(out, "revision", pin.revision, true)
	model.put_string(out, "note_sha256", model.digest_text(&pin.metadata_sha256), true)
	model.put_string(out, "value_sha256", model.digest_text(&pin.value_sha256), true)
	gostd.json_append_raw(out, "}")
}

// FORMAT is the state and record codec used by the provider descriptor.
FORMAT := model.Format{
	has_metadata = true, check_context = check_context, infer_context = infer_context, state_context = state_context,
	check_scopes = check_scopes, in_boundary = in_boundary, observe = observe, survey = survey, intended = intended,
	check_pin = check_pin, check_prune_pin = check_prune_pin, open_state = open_state, read_state = read_state,
	write_state = write_state, forget = forget, put_identity = put_identity, put_pin = put_pin,
}

@(private)
merge_context :: proc(left: ^model.Context, right: model.Context, a: mem.Allocator) -> (bool, fault.Error) {
	if left.boundary.identity == "" {
		left.boundary, left.machine = right.boundary, right.machine
		return true, {}
	}
	old_org, new_org := organization(left.boundary), organization(right.boundary)
	if left.boundary.identity != right.boundary.identity || left.boundary.realm != right.boundary.realm ||
	   left.machine != right.machine || endpoint(left.boundary) != endpoint(right.boundary) ||
	   (old_org != "" && new_org != "" && old_org != new_org) {
		return false, {}
	}
	if old_org == "" && new_org != "" {
		boundary, err := make_boundary(left.boundary.identity, endpoint(left.boundary), new_org, left.boundary.realm, a)
		if err.kind != .None do return false, err
		left.boundary = boundary
	}
	return true, {}
}

infer_context :: proc(c: ^model.Context, records: []model.Record, s: ^model.Stored, a: mem.Allocator) -> (model.Context, fault.Error) {
	inferred: model.Context
	if c != nil do inferred = c^
	if s != nil && s.format == 2 {
		state, err := read_state(s, nil, a)
		if err.kind != .None do return {}, err
		if c == nil && state.known do inferred = state.ctx
		for b in state.baselines {
			merged, failure := merge_context(&inferred, {boundary = b.boundary, machine = b.identity.machine}, a)
			if failure.kind != .None do return {}, failure
			if !merged do return {}, fault.fixed(1, "format-2 state contains more than one provider context")
		}
	}
	for &r in records {
		org, realm := model.attribute(r.attributes, ORGANIZATION), model.attribute(r.attributes, PROJECT)
		if inferred.boundary.realm == "" {
			b, err := make_boundary(inferred.boundary.identity, endpoint(inferred.boundary), org, realm, a)
			if err.kind != .None do return {}, err
			inferred.boundary = b
		}
		old_org := organization(inferred.boundary)
		if inferred.boundary.realm != realm || (old_org != "" && org != "" && old_org != org) {
			return {}, fault.fixed(1, "remote snapshot spans provider projects or organizations")
		}
	}
	if inferred.boundary.identity == "" || endpoint(inferred.boundary) == "" || inferred.machine == "" {
		return {}, fault.fixed(1, "resolved provider identity, endpoint, project, and machine context are required to build a pinned sync plan")
	}
	return model.clone_context(inferred, a)
}

state_context :: proc(s: ^model.State, a: mem.Allocator) -> (model.Context, fault.Error) {
	c: model.Context
	if s.known do c = s.ctx
	for b in s.baselines {
		merged, err := merge_context(&c, {boundary = b.boundary, machine = b.identity.machine}, a)
		if err.kind != .None do return {}, err
		if !merged do return {}, fault.fixed(1, "maintenance state spans more than one provider context")
	}
	if u, present := s.upgrade.?; present && c.boundary.identity == "" {
		c.boundary, c.machine = u.old.boundary, u.old.machine
	}
	for &o in s.owners {
		if !model.is_lower_hex(o.stored_key, 64) || o.stored_key != model.digest_text(&o.id) || o.record_id == "" || o.revision == "" {
			return {}, model.quoted_error("maintenance ownership record %s is invalid", o.stored_key, a)
		}
		if err := model.check_identity(o.identity, a); err.kind != .None {
			return {}, model.quoted_wrap(err, "maintenance ownership record %s identity", o.stored_key, a)
		}
		if o.provider_identity != o.identity.provider {
			return {}, model.quoted_error("maintenance ownership record %s has inconsistent provider identity", o.stored_key, a)
		}
		if c.boundary.identity != "" && (o.provider_identity != c.boundary.identity || o.identity.realm != c.boundary.realm || o.identity.machine != c.machine) {
			return {}, model.quoted_error("maintenance ownership record %s crosses the pinned provider boundary", o.stored_key, a)
		}
	}
	if err := check_context(&c, a); err.kind != .None do return {}, err
	return model.clone_context(c, a)
}
