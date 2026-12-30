package format

import "core:fmt"
import "core:mem"
import "core:strings"
import "../../fault"
import "../../gostd"
import "../../sync/model"

@(private)
read_legacy :: proc(s: ^model.Stored, c: ^model.Context, w: Work, hasher: Scope_Hasher) -> (model.State, fault.Error) {
	a, scratch := w.a, w.scratch
	machine, project: string
	raw: gostd.Json_Value
	fields := [?]Field{
		{name = "machine_id", text = &machine}, {name = PROJECT, text = &project}, {name = "entries", node = &raw},
	}
	decode_prefix :: "decode legacy BWS sync state"
	validate_prefix :: "validate legacy BWS sync state"
	if err := decode_fields(s.doc.root, fields[:], "", "kinko.bwsSyncState", false, a); err.kind != .None {
		return {}, fault.wrap(err, decode_prefix, a)
	}
	entries, raw_err := raw_object(raw, w)
	if raw_err.kind != .None do return {}, fault.wrap(raw_err, decode_prefix, a)
	defer delete(entries)
	if len(entries) == 0 do return legacy_notice(machine, project, c, a)
	keys, keys_err := sorted_keys(entries, scratch)
	if keys_err.kind != .None do return {}, keys_err
	defer delete(keys, scratch)
	baselines, alloc_err := make([]model.Baseline, len(keys), a)
	if alloc_err != nil do return {}, fault.out_of_memory()
	scopes, scopes_err := make([]model.Scope, len(keys), scratch)
	if scopes_err != nil do return {}, fault.out_of_memory()
	defer delete(scopes, scratch)
	for key, i in keys {
		entry := &baselines[i]
		entry.stored_key = key
		path := &scopes[i].path
		hash: string
		entry_fields := [?]Field{
			{name = "secret_id", text = &entry.record_id}, {name = "name", text = &entry.name},
			{name = "profile", text = &entry.identity.profile}, {name = "scope", text = &entry.identity.scope},
			{name = "path", text = path}, {name = "key", text = &entry.identity.key},
			{name = "revision_date", text = &entry.revision}, {name = "value_sha256", text = &hash},
		}
		doc: gostd.Json_Document
		if err := open_node(&doc, entries[key], scratch, levels = 1); err.kind != .None do return {}, err
		defer gostd.json_destroy(&doc)
		field_path, path_err := strings.concatenate({".entries.", key}, scratch)
		if path_err != nil do return {}, fault.out_of_memory()
		defer delete(field_path, scratch)
		if err := decode_fields(doc.root, entry_fields[:], field_path, "kinko.syncStateEntry", false, a); err.kind != .None {
			return {}, fault.wrap(err, decode_prefix, a)
		}
		if err := keep(s.text, a, &entry.record_id, &entry.name, &entry.identity.profile, &entry.identity.scope,
		               path, &entry.identity.key, &entry.revision); err.kind != .None do return {}, err
		entry.value_sha256, _ = model.digest_from_text(hash)
		scopes[i].profile = entry.identity.profile
		scopes[i].shared = entry.identity.scope == model.SCOPE_SHARED
	}
	if !model.is_lower_hex(machine, MACHINE_ID_LEN) do return {}, fault.fixed(1, "validate legacy BWS sync state: machine_id is required when entries are present")
	if gostd.trim_space(project) == "" do return {}, fault.fixed(1, "validate legacy BWS sync state: project_id is required when entries are present")
	boundary := model.Boundary{realm = project}
	if c != nil && machine == c.machine && project == c.boundary.realm do boundary = c.boundary
	seen_ids, seen_err := make(map[string]string, len(keys), scratch)
	if seen_err != nil do return {}, fault.out_of_memory()
	defer delete(seen_ids)
	for &baseline, i in baselines {
		scope := scopes[i]
		baseline.boundary = boundary
		baseline.identity.machine, baseline.identity.realm, baseline.identity.provider = machine, project, boundary.identity
		if err := validate_legacy_entry(&baseline, scope, w); err.kind != .None {
			return {}, fault.wrap(model.quoted_wrap(err, "entry %s", baseline.stored_key, a), validate_prefix, a)
		}
		if prior, exists := seen_ids[baseline.record_id]; exists {
			return {}, model.message(a, "validate legacy BWS sync state: entries %q and %q use the same secret_id", prior, baseline.stored_key)
		}
		if _, err := map_insert(&seen_ids, baseline.record_id, baseline.stored_key); err != nil do return {}, fault.out_of_memory()
		baseline.id = model.entry_id(baseline.identity)
	}
	if err := check_scopes_with_hash(scopes, a, hasher, scratch); err.kind != .None {
		return {}, fault.wrap(fault.wrap(err, "state scope collision", a), validate_prefix, a)
	}
	state, err := legacy_notice(machine, project, c, a)
	if err.kind != .None do return {}, err
	if state.notice == "" do state.baselines = baselines
	return state, {}
}

@(private)
legacy_notice :: proc(machine, project: string, c: ^model.Context, a: mem.Allocator) -> (model.State, fault.Error) {
	if c != nil && machine != "" && machine != c.machine {
		return {notice = "WARNING: encrypted BWS sync state belongs to another machine id; treating this vault as never synced."}, {}
	}
	if c != nil && project != "" && project != c.boundary.realm {
		notice, err := strings.clone(fmt.tprintf("WARNING: BWS project changed from %s to %s; treating this project as never synced.", project, c.boundary.realm), a)
		if err != nil do return {}, fault.out_of_memory()
		return {notice = notice}, {}
	}
	return {}, {}
}

@(private)
validate_legacy_entry :: proc(b: ^model.Baseline, scope: model.Scope, w: Work) -> fault.Error {
	a := w.a
	if b.stored_key == "" || b.name != b.stored_key do return fault.fixed(1, "map key and name must be identical and non-empty")
	if gostd.trim_space(b.record_id) == "" do return fault.fixed(1, "secret_id is required")
	if gostd.trim_space(b.revision) == "" do return fault.fixed(1, "revision_date is required")
	if b.value_sha256 == {} do return fault.fixed(1, "value_sha256 must be 64 lowercase hex characters")
	if err := model.check_key(b.identity.key, a); err.kind != .None do return fault.wrap(err, "key is invalid", a)
	if b.identity.key == RESERVED_KEY do return fault.fixed(1, "reserved BWS access-token key must not appear in sync state")
	if b.identity.scope != model.SCOPE_SHARED && b.identity.scope != model.SCOPE_PATH {
		err := model.quoted_error("unsupported scope kind %s", b.identity.scope, a)
		return fault.wrap(err, "scope is invalid", a)
	}
	clean, err := normalize_scope(scope, w.scratch)
	if err.kind != .None do return fault.wrap(err, "scope is invalid", a)
	defer delete(clean.path, w.scratch)
	if scope != clean do return fault.fixed(1, "scope fields are not normalized")
	if !scope.shared {
		joined, alloc_err := strings.concatenate({"local:", scope.path}, a)
		if alloc_err != nil do return fault.out_of_memory()
		b.identity.path = joined
		b.local_path = scope.path
	}
	want := build_name(1, b.identity, w.scratch)
	if want == "" do return fault.out_of_memory()
	defer delete(want, w.scratch)
	if want != b.name do return fault.fixed(1, "name does not match machine_id, scope, and key")
	return {}
}
