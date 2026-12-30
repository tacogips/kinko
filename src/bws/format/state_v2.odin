package format

import "core:mem"
import "core:slice"
import "core:strings"
import "../../fault"
import "../../gostd"
import "../../sync/model"

ENTRY_SCHEMA :: "kinko.sync.state.entry.v2"
RAW_OBJECT_TYPE :: "map[string]jsontext.Value"

@(private)
Raw_Object :: map[string]gostd.Json_Value

open_state :: proc(text: string, a: mem.Allocator) -> (model.Stored, fault.Error) {
	if gostd.trim_space(text) == "" do return {}, fault.fixed(1, "BWS sync state is empty", .Sync_State_Invalid)
	doc, err := parse_json(text, Work{a, a}, levels = 2)
	if err.kind != .None do return {}, state_error(fault.wrap(err, "decode BWS sync state envelope", a))
	published := false
	defer if !published do gostd.json_destroy(&doc)
	if doc.root.kind == .Null do return {}, fault.fixed(1, "BWS sync state must be a JSON object", .Sync_State_Invalid)
	if doc.root.kind != .Object {
		cause := type_error(doc.root, "", RAW_OBJECT_TYPE, a)
		return {}, state_error(fault.wrap(cause, "decode BWS sync state envelope", a))
	}
	value := model.json_get(doc.root, "format")
	if value.raw == "" do return {}, fault.fixed(1, "BWS sync state format is required", .Sync_State_Invalid)
	tag, ok := json_int(value)
	if !ok {
		cause := type_error(value, "", "int", a)
		return {}, state_error(fault.wrap(cause, "decode BWS sync state format", a))
	}
	if tag != 1 && tag != 2 do return {}, state_error(model.message(a, "unsupported BWS sync state format %d", tag))
	published = true
	return {tag, text, doc}, {}
}

read_state :: proc(s: ^model.Stored, c: ^model.Context, a: mem.Allocator) -> (model.State, fault.Error) {
	return read_state_with_scope_hash(s, c, a, scope_hash, work_for(a).scratch)
}

// The alternate scope hasher exercises the legacy collision check with synthetic scopes.
read_state_with_scope_hash :: proc(s: ^model.Stored, c: ^model.Context, a: mem.Allocator, hasher: Scope_Hasher, scratch: mem.Allocator) -> (model.State, fault.Error) {
	if s == nil || s.format == 0 do return {}, {}
	if s.format == 1 {
		state, err := read_legacy(s, c, Work{scratch, a}, hasher)
		return state, state_error(err)
	}
	if s.format != 2 do return {}, state_error(model.message(a, "unsupported BWS sync state format %d", s.format))
	state, err := read_state_v2(s, Work{scratch, a})
	return state, state_error(err)
}

@(private)
state_error :: proc(err: fault.Error) -> fault.Error {
	out := err
	if out.kind != .None && out.kind != .Out_Of_Memory do out.kind = .Sync_State_Invalid
	return out
}

@(private)
read_state_v2 :: proc(s: ^model.Stored, w: Work) -> (model.State, fault.Error) {
	a := w.a
	root := s.doc.root
	state: model.State
	err: fault.Error
	if context_value := model.json_get(root, "context"); context_value.kind != .Null {
		state.ctx, err = decode_context(context_value, s.text, w)
		if err.kind != .None do return {}, fault.wrap(err, "decode BWS sync provider context", a)
		if invalid := check_context(&state.ctx, a); invalid.kind != .None do return {}, fault.wrap(invalid, "validate BWS sync provider context", a)
		state.known = true
	}
	state.baselines, err = read_baselines(model.json_get(root, "entries"), s.text, w)
	if err.kind != .None do return {}, err
	state.owners, err = read_owners(model.json_get(root, "ownership"), s.text, w)
	if err.kind != .None do return {}, fault.wrap(err, "decode BWS sync ownership", a)
	if node := model.json_get(root, "checkpoint"); node.kind != .Null {
		checkpoint, failure := read_checkpoint(node, s.text, w)
		if failure.kind != .None do return {}, fault.wrap(failure, "decode BWS sync checkpoint", a)
		state.checkpoint = checkpoint
	}
	if node := model.json_get(root, "metadata_upgrade"); node.kind != .Null {
		upgrade, failure := read_upgrade(node, s.text, w)
		if failure.kind != .None do return {}, failure
		state.upgrade = upgrade
	}
	return state, {}
}

@(private)
decode_context :: proc(v: gostd.Json_Value, source: string, w: Work) -> (model.Context, fault.Error) {
	a := w.a
	doc: gostd.Json_Document
	if err := open_node(&doc, v, w.scratch, levels = 1); err.kind != .None do return {}, err
	defer gostd.json_destroy(&doc)
	c: model.Context
	ep, org, path_digest: string
	fields := [?]Field{
		{name = "provider_identity", text = &c.boundary.identity}, {name = ENDPOINT, text = &ep},
		{name = ORGANIZATION, text = &org}, {name = PROJECT, text = &c.boundary.realm},
		{name = "machine_id", text = &c.machine}, {name = "path_map_digest", text = &path_digest},
	}
	if err := decode_fields(doc.root, fields[:], "", "kinko.syncPlanContext", false, a); err.kind != .None do return {}, err
	if err := keep(source, a, &c.boundary.identity, &ep, &org, &c.boundary.realm, &c.machine); err.kind != .None do return {}, err
	b, err := make_boundary(c.boundary.identity, ep, org, c.boundary.realm, a)
	if err.kind != .None do return {}, err
	c.boundary = b
	if path_digest != "" {
		digest, ok := model.digest_from_text(path_digest)
		if !ok {
			// Retain a nonempty invalid digest so context validation supplies the error.
			digest[0] = '!'
		}
		c.path_map_digest = digest
	}
	return c, {}
}

@(private)
raw_object :: proc(v: gostd.Json_Value, w: Work) -> (Raw_Object, fault.Error) {
	if v.kind != .Object && v.kind != .Null do return nil, type_error(v, "", RAW_OBJECT_TYPE, w.a)
	fields, alloc_err := make(Raw_Object, len(v.members), w.scratch)
	if alloc_err != nil do return nil, fault.out_of_memory()
	for member in v.members {
		if _, err := map_insert(&fields, member.name, member.value); err != nil {
			delete(fields)
			return nil, fault.out_of_memory()
		}
	}
	return fields, {}
}

@(private)
sorted_keys :: proc(fields: Raw_Object, a: mem.Allocator) -> ([]string, fault.Error) {
	keys, err := make([]string, len(fields), a)
	if err != nil do return nil, fault.out_of_memory()
	i := 0
	for key in fields {
		keys[i] = key
		i += 1
	}
	slice.sort(keys)
	return keys, {}
}

@(private)
read_baselines :: proc(v: gostd.Json_Value, source: string, w: Work) -> ([]model.Baseline, fault.Error) {
	a, scratch := w.a, w.scratch
	fields, err := raw_object(v, w)
	if err.kind != .None do return nil, fault.wrap(err, "decode BWS sync state entries", a)
	defer delete(fields)
	keys, keys_err := sorted_keys(fields, scratch)
	if keys_err.kind != .None do return nil, keys_err
	defer delete(keys, scratch)
	out, alloc_err := make([]model.Baseline, len(keys), a)
	if alloc_err != nil do return nil, fault.out_of_memory()
	boundary: model.Boundary
	for key, index in keys {
		doc: gostd.Json_Document
		if failure := open_node(&doc, fields[key], scratch, levels = 1); failure.kind != .None do return nil, failure
		defer gostd.json_destroy(&doc)
		b, entry_err := decode_baseline(doc.root, key, source, &boundary, a)
		if entry_err.kind != .None do return nil, model.quoted_wrap(entry_err, "decode BWS sync state entry %s", key, a)
		if model.digest_text(&b.id) != key do return nil, model.quoted_error("entry %s has an invalid entry identity", key, a)
		out[index] = b
	}
	return out, {}
}

@(private)
Entry_V2 :: struct {
	schema, provider, endpoint, org, project, machine: string,
	record, name, revision, profile, key, value_hash, scope, local_path, logical_path: string,
}

@(private)
decode_baseline :: proc(v: gostd.Json_Value, key, source: string, boundary: ^model.Boundary, a: mem.Allocator) -> (model.Baseline, fault.Error) {
	if v.kind != .Object && v.kind != .Null do return {}, type_error(v, "", RAW_OBJECT_TYPE, a)
	e: Entry_V2
	fields := [?]Field{
		{name = "schema", text = &e.schema}, {name = "provider_identity", text = &e.provider},
		{name = ENDPOINT, text = &e.endpoint}, {name = ORGANIZATION, text = &e.org}, {name = PROJECT, text = &e.project},
		{name = "machine_id", text = &e.machine}, {name = "secret_id", text = &e.record}, {name = "name", text = &e.name},
		{name = "revision", text = &e.revision}, {name = "profile", text = &e.profile}, {name = "key", text = &e.key},
		{name = "value_sha256", text = &e.value_hash}, {name = "scope", text = &e.scope},
		{name = "local_path", text = &e.local_path}, {name = "logical_path", text = &e.logical_path},
	}
	if err := decode_fields(v, fields[:], "syncStateEntryV2", "kinko.syncStateEntryV2", false, a); err.kind != .None do return {}, err
	if err := validate_entry(e, a); err.kind != .None do return {}, err
	if err := keep(source, a, &e.provider, &e.endpoint, &e.org, &e.project, &e.machine, &e.record,
	               &e.name, &e.revision, &e.profile, &e.key, &e.scope, &e.local_path); err.kind != .None do return {}, err
	b := model.Baseline{stored_key = key, record_id = e.record, name = e.name, revision = e.revision, local_path = e.local_path}
	if err := share_boundary(boundary, e.provider, e.endpoint, e.org, e.project, a); err.kind != .None do return {}, err
	b.boundary = boundary^
	b.value_sha256, _ = model.digest_from_text(e.value_hash)
	b.identity = {e.provider, e.project, e.machine, e.profile, e.scope, "", e.key}
	if e.scope == model.SCOPE_PATH {
		parts := [?]string{"local:", e.local_path}
		if e.logical_path != "" do parts = {"logical:", e.logical_path}
		path, alloc_err := strings.concatenate(parts[:], a)
		if alloc_err != nil do return {}, fault.out_of_memory()
		b.identity.path = path
	}
	b.id = model.entry_id(b.identity)
	return b, {}
}

@(private)
validate_entry :: proc(e: Entry_V2, a: mem.Allocator) -> fault.Error {
	if e.schema != ENTRY_SCHEMA do return model.quoted_error("unsupported schema %s", e.schema, a)
	required := [?]struct{name, value: string}{
		{ENDPOINT, e.endpoint}, {"name", e.name}, {PROJECT, e.project},
		{"provider_identity", e.provider}, {"revision", e.revision}, {"secret_id", e.record},
	}
	for field in required {
		if gostd.trim_space(field.value) == "" do return model.message(a, "%s is required", field.name)
	}
	if !model.is_lower_hex(e.machine, MACHINE_ID_LEN) do return fault.fixed(1, "machine_id is invalid")
	if err := model.check_key(e.key, a); err.kind != .None do return fault.wrap(err, "key is invalid", a)
	if e.key == RESERVED_KEY do return fault.fixed(1, "reserved BWS access-token key must not appear in sync state")
	if !model.is_lower_hex(e.value_hash, 64) do return fault.fixed(1, "value_sha256 must be 64 lowercase hex characters")
	switch e.scope {
	case model.SCOPE_SHARED:
		if e.profile != "" || e.local_path != "" || e.logical_path != "" do return fault.fixed(1, "shared scope must not include profile or paths")
	case model.SCOPE_PATH:
		if e.profile == "" do return fault.fixed(1, "path scope profile is required")
		if e.local_path == "" && e.logical_path == "" do return fault.fixed(1, "path scope requires a local or logical path")
		if e.local_path != "" {
			if err := model.check_local(e.local_path, a); err.kind != .None do return fault.wrap(err, "local_path is invalid", a)
		}
		if e.logical_path != "" {
			if err := model.check_logical(e.logical_path); err.kind != .None do return fault.wrap(err, "logical_path is invalid", a)
		}
	case:
		return model.quoted_error("unsupported scope kind %s", e.scope, a)
	}
	return {}
}

@(private)
read_owners :: proc(v: gostd.Json_Value, source: string, w: Work) -> ([]model.Owner, fault.Error) {
	a, scratch := w.a, w.scratch
	if v.kind != .Object && v.kind != .Null do return nil, type_error(v, "", "map[string]kinko.syncOwnershipRecord", a)
	fields, err := raw_object(v, w)
	if err.kind != .None do return nil, err
	defer delete(fields)
	keys, keys_err := sorted_keys(fields, scratch)
	if keys_err.kind != .None do return nil, keys_err
	defer delete(keys, scratch)
	out, alloc_err := make([]model.Owner, len(keys), a)
	if alloc_err != nil do return nil, fault.out_of_memory()
	for key, i in keys {
		owner := model.Owner{stored_key = key}
		identity: gostd.Json_Value
		owner_fields := [?]Field{
			{name = "secret_id", text = &owner.record_id}, {name = "provider_identity", text = &owner.provider_identity},
			{name = "revision", text = &owner.revision}, {name = "identity", node = &identity},
		}
		doc: gostd.Json_Document
		if failure := open_node(&doc, fields[key], scratch, levels = 2); failure.kind != .None do return nil, failure
		defer gostd.json_destroy(&doc)
		path, path_err := strings.concatenate({".", key}, scratch)
		if path_err != nil do return nil, fault.out_of_memory()
		defer delete(path, scratch)
		if invalid := decode_fields(doc.root, owner_fields[:], path, "kinko.syncOwnershipRecord", false, a); invalid.kind != .None do return nil, invalid
		identity_path, identity_err := strings.concatenate({path, ".identity"}, scratch)
		if identity_err != nil do return nil, fault.out_of_memory()
		defer delete(identity_path, scratch)
		owner.identity, err = read_identity(identity, identity_path, false, a)
		if err.kind != .None do return nil, err
		if failure := keep(source, a, &owner.record_id, &owner.provider_identity, &owner.revision); failure.kind != .None do return nil, failure
		if failure := keep_identity(source, &owner.identity, a); failure.kind != .None do return nil, failure
		owner.id = model.entry_id(owner.identity)
		out[i] = owner
	}
	return out, {}
}

@(private)
read_identity :: proc(v: gostd.Json_Value, path: string, strict: bool, a: mem.Allocator) -> (model.Identity, fault.Error) {
	id: model.Identity
	fields := [?]Field{
		{name = "provider", text = &id.provider}, {name = PROJECT, text = &id.realm},
		{name = "machine_id", text = &id.machine}, {name = "profile", text = &id.profile},
		{name = "path", text = &id.path}, {name = "key", text = &id.key}, {name = "scope", text = &id.scope},
	}
	err := decode_fields(v, fields[:], path, "kinko.syncIdentity", strict, a)
	if err.kind != .None do return {}, err
	return id, {}
}

@(private)
keep_identity :: proc(source: string, id: ^model.Identity, a: mem.Allocator) -> fault.Error {
	return keep(source, a, &id.provider, &id.realm, &id.machine, &id.profile, &id.scope, &id.path, &id.key)
}

@(private)
put_context :: proc(out: ^gostd.Json_Out, c: ^model.Context) {
	gostd.json_append_raw(out, "{\"provider_identity\":")
	model.put_json_string(out, c.boundary.identity)
	model.put_string(out, ENDPOINT, endpoint(c.boundary))
	model.put_string(out, ORGANIZATION, organization(c.boundary), true)
	model.put_string(out, PROJECT, c.boundary.realm)
	model.put_string(out, "machine_id", c.machine)
	model.put_string(out, "path_map_digest", model.digest_text(&c.path_map_digest), true)
	gostd.json_append_raw(out, "}")
}

@(private)
put_owner :: proc(out: ^gostd.Json_Out, owner: ^model.Owner) {
	gostd.json_append_raw(out, "{\"secret_id\":")
	model.put_json_string(out, owner.record_id)
	model.put_string(out, "provider_identity", owner.provider_identity)
	model.put_string(out, "revision", owner.revision)
	gostd.json_append_raw(out, ",\"identity\":")
	put_identity(out, &owner.identity)
	gostd.json_append_raw(out, "}")
}

@(private)
encode_raw :: proc(fields: Raw_Object, w: Work) -> (string, fault.Error) {
	keys, err := sorted_keys(fields, w.scratch)
	if err.kind != .None do return "", err
	defer delete(keys, w.scratch)
	return render(Raw_Render{fields, keys}, put_raw_object, w.a)
}

@(private)
Raw_Render :: struct { fields: Raw_Object, keys: []string }

@(private)
put_raw_object :: proc(out: ^gostd.Json_Out, data: Raw_Render) {
	gostd.json_append_raw(out, "{")
	for key, index in data.keys {
		if index > 0 do gostd.json_append_raw(out, ",")
		model.put_field(out, key)
		gostd.json_append_raw(out, data.fields[key].raw)
	}
	gostd.json_append_raw(out, "}")
}

@(private)
set_raw :: proc(fields: ^Raw_Object, key, value: string, kind: gostd.Json_Kind) -> fault.Error {
	if _, err := map_insert(fields, key, gostd.Json_Value{kind = kind, raw = value}); err != nil do return fault.out_of_memory()
	return {}
}

@(private)
put_scalar :: proc(out: ^gostd.Json_Out, text: string) { model.put_json_string(out, text) }

@(private)
encode_baseline :: proc(b: ^model.Baseline, old: gostd.Json_Value, w: Work) -> (string, fault.Error) {
	e := Entry_V2{
		schema = ENTRY_SCHEMA, provider = b.boundary.identity, endpoint = endpoint(b.boundary), org = organization(b.boundary),
		project = b.boundary.realm, machine = b.identity.machine, record = b.record_id, name = b.name, revision = b.revision,
		profile = b.identity.profile, key = b.identity.key, value_hash = model.digest_text(&b.value_sha256), scope = b.identity.scope,
	}
	if strings.has_prefix(b.identity.path, "local:") {
		e.local_path = b.identity.path[len("local:"):]
	} else if strings.has_prefix(b.identity.path, "logical:") {
		e.logical_path = b.identity.path[len("logical:"):]
		e.local_path = b.local_path
		if e.local_path == "" {
			old_logical, old_local: string
			for member in old.members {
				if member.value.kind != .String do continue
				if strings.equal_fold(member.name, "logical_path") do old_logical = member.value.text
				if strings.equal_fold(member.name, "local_path") do old_local = member.value.text
			}
			if old_logical == e.logical_path do e.local_path = old_local
		}
	}
	if err := validate_entry(e, w.a); err.kind != .None do return "", err
	old := old
	if old.kind != .Object do old = {}
	fields, err := raw_object(old, w)
	if err.kind != .None do return "", err
	defer delete(fields)
	members := [?]struct{name, value: string}{
		{ENDPOINT, e.endpoint}, {"key", e.key}, {"local_path", e.local_path}, {"logical_path", e.logical_path},
		{"machine_id", e.machine}, {"name", e.name}, {ORGANIZATION, e.org}, {"profile", e.profile},
		{PROJECT, e.project}, {"provider_identity", e.provider}, {"revision", e.revision}, {"schema", e.schema},
		{"scope", e.scope}, {"secret_id", e.record}, {"value_sha256", e.value_hash},
	}
	for member in old.members {
		for field in members {
			if strings.equal_fold(member.name, field.name) {
				delete_key(&fields, member.name)
				break
			}
		}
	}
	rendered: [len(members)]string
	defer for raw in rendered do delete(raw, w.scratch)
	for field, i in members {
		if field.value == "" do continue
		raw, encode_err := render(field.value, put_scalar, w.scratch)
		if encode_err.kind != .None do return "", encode_err
		rendered[i] = raw
		if failure := set_raw(&fields, field.name, raw, .String); failure.kind != .None do return "", failure
	}
	return encode_raw(fields, w)
}

write_state :: proc(s: ^model.Stored, e: ^model.Edit, a: mem.Allocator) -> (string, fault.Error) {
	return write_state_with(s, e, a, work_for(a).scratch)
}

write_state_with :: proc(s: ^model.Stored, e: ^model.Edit, a, scratch: mem.Allocator) -> (string, fault.Error) {
	w := Work{scratch, a}
	input: gostd.Json_Value
	if s != nil {
		if s.format < 0 || s.format > 2 do return "", model.message(a, "unsupported existing BWS sync state format %d", s.format)
		input = s.doc.root
	}
	root, err := raw_object(input, w)
	if err.kind != .None do return "", err
	defer delete(root)
	entries, entries_err := raw_object(root["entries"], w)
	if entries_err.kind != .None do return "", fault.wrap(entries_err, "decode existing BWS sync entries", a)
	defer delete(entries)
	if s != nil && s.format == 1 {
		if e.ctx == nil do return "", fault.fixed(1, "BWS sync state format 1 cannot be converted without a provider context")
		legacy, failure := read_state_with_scope_hash(s, e.ctx, a, scope_hash, scratch)
		if failure.kind != .None do return "", failure
		clear(&entries)
		for &base in legacy.baselines {
			key := model.digest_text(&base.id)
			if failure = set_baseline(&entries, key, &base, w); failure.kind != .None do return "", failure
		}
	}
	ownership, owner_err := raw_object(root["ownership"], w)
	if owner_err.kind != .None do return "", fault.wrap(owner_err, "decode existing BWS sync ownership", a)
	defer delete(ownership)
	for &change in e.changes {
		key := model.digest_text(&change.id)
		switch change.what {
		case .Keep:
		case .Drop:
			delete_key(&entries, key)
		case .Drop_Owned:
			delete_key(&entries, key)
			delete_key(&ownership, key)
		case .Record:
			assert(model.entry_id(change.baseline.identity) == change.id)
			if failure := set_baseline(&entries, key, &change.baseline, w); failure.kind != .None do return "", failure
			if owner, present := change.owner.?; present && owner.record_id != "" {
				assert(model.entry_id(owner.identity) == change.id)
				raw, encode_err := render(&owner, put_owner, a)
				if encode_err.kind != .None do return "", encode_err
				if failure := set_raw(&ownership, key, raw, .Object); failure.kind != .None do return "", failure
			}
		}
	}
	for id in e.disown {
		id := id
		delete_key(&ownership, model.digest_text(&id))
	}
	context_text, checkpoint_text, upgrade_text: string
	defer delete(context_text, scratch)
	defer delete(checkpoint_text, scratch)
	defer delete(upgrade_text, scratch)
	if e.ctx != nil {
		if invalid := check_context(e.ctx, a); invalid.kind != .None do return "", fault.wrap(invalid, "validate BWS sync provider context", a)
		if failure := set_rendered(&root, "context", e.ctx, put_context, &context_text, scratch); failure.kind != .None do return "", failure
	}
	if e.checkpoint != nil {
		if failure := set_rendered(&root, "checkpoint", e.checkpoint, put_state_checkpoint, &checkpoint_text, scratch); failure.kind != .None do return "", failure
	}
	if e.upgrade == nil {
		delete_key(&root, "metadata_upgrade")
	} else {
		if failure := set_rendered(&root, "metadata_upgrade", e.upgrade, put_state_upgrade, &upgrade_text, scratch); failure.kind != .None do return "", failure
	}
	entries_text, encode_err := encode_raw(entries, Work{scratch, scratch})
	if encode_err.kind != .None do return "", encode_err
	defer delete(entries_text, scratch)
	if failure := set_raw(&root, "entries", entries_text, .Object); failure.kind != .None do return "", failure
	owners_text, owner_encode_err := encode_raw(ownership, Work{scratch, scratch})
	if owner_encode_err.kind != .None do return "", owner_encode_err
	defer delete(owners_text, scratch)
	if failure := set_raw(&root, "ownership", owners_text, .Object); failure.kind != .None do return "", failure
	if failure := set_raw(&root, "format", "2", .Number); failure.kind != .None do return "", failure
	return encode_raw(root, w)
}

@(private)
set_baseline :: proc(fields: ^Raw_Object, key: string, base: ^model.Baseline, w: Work) -> fault.Error {
	doc: gostd.Json_Document
	if err := open_node(&doc, fields^[key], w.scratch, levels = 1); err.kind != .None do return err
	defer gostd.json_destroy(&doc)
	raw, err := encode_baseline(base, doc.root, w)
	if err.kind != .None do return model.quoted_wrap(err, "encode selected BWS sync entry %s", key, w.a)
	return set_raw(fields, key, raw, .Object)
}

@(private)
set_rendered :: proc(fields: ^Raw_Object, key: string, data: $T, put: proc(^gostd.Json_Out, T), text: ^string, scratch: mem.Allocator) -> fault.Error {
	raw, err := render(data, put, scratch)
	if err.kind != .None do return err
	text^ = raw
	return set_raw(fields, key, raw, .Object)
}

forget :: proc(s: ^model.Stored, entries: Maybe([]string), checkpoint: bool, a: mem.Allocator) -> (string, fault.Error) {
	return forget_with(s, entries, checkpoint, a, work_for(a).scratch)
}

forget_with :: proc(s: ^model.Stored, entries: Maybe([]string), checkpoint: bool, a, scratch: mem.Allocator) -> (string, fault.Error) {
	if s == nil || s.format == 0 do return "", {}
	w := Work{scratch, a}
	root, err := raw_object(s.doc.root, w)
	if err.kind != .None do return "", err
	defer delete(root)
	entries_text: string
	defer delete(entries_text, scratch)
	if selected, present := entries.?; present {
		fields, entries_err := raw_object(root["entries"], w)
		if entries_err.kind != .None do return "", fault.wrap(entries_err, "decode existing BWS sync entries", a)
		defer delete(fields)
		for key in selected do delete_key(&fields, key)
		raw, failure := encode_raw(fields, Work{scratch, scratch})
		if failure.kind != .None do return "", failure
		entries_text = raw
		if invalid := set_raw(&root, "entries", raw, .Object); invalid.kind != .None do return "", invalid
	}
	if checkpoint do delete_key(&root, "checkpoint")
	return encode_raw(root, w)
}
