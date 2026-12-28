package parity_sync_plan

import "core:mem/virtual"
import "core:strings"
import "core:testing"
import "../../../src/sync"
import "../../../src/sync/model"

@(test)
TestParseAndValidateSyncPathMaps :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	invalid := [?]string{"work", "=x", "work=", "Work=/work", "work=relative", "work=C:/work", "work=\\\\srv\\share\\x", "work=\x00"}
	for input in invalid {
		_, err := sync.parse_path_map(input, a)
		testing.expectf(t, err.kind != .None && strings.has_prefix(err.text, "path map "), "invalid path map %q: %s", input, err.text)
	}
	when ODIN_OS == .Windows {
		_, err := sync.parse_path_map("work=/work", a)
		testing.expect_value(t, err.text, "path map root is invalid: path must be absolute")
		device, device_err := sync.parse_path_map("work=\\??\\c:\\work", a)
		testing.expect(t, device == model.Path_Map{"work", `\??\c:\work`})
		testing.expect_value(t, device_err.text, "")
	} else {
		m, err := sync.parse_path_map("work=/work", a)
		testing.expect_value(t, err.text, "")
		testing.expect_value(t, m.root, "/work")
		_, malformed := sync.parse_path_map("work=/work/.", a)
		testing.expect_value(t, malformed.text, "path map root is invalid: path must already be cleaned")
	}
}

@(test)
TestValidateSyncPathMapsAliasesAndLongestPrefix :: proc(t: ^testing.T) {
	when ODIN_OS != .Windows {
		arena: virtual.Arena
		a := arena_for(t, &arena)
		defer virtual.arena_destroy(&arena)
		testing.expect(t, strings.contains(sync.check_path_maps({{"work", "/w"}, {"work", "/x"}}, a).text, "anchors"))
		testing.expect(t, strings.contains(sync.check_path_maps({{"work", "/w"}, {"also", "/w"}}, a).text, "roots"))
		testing.expect(t, strings.contains(sync.check_path_maps({{"work", "/w"}, {"WORK", "/x"}}, a).text, "lowercase"))
		maps := [?]model.Path_Map{{"base", "/"}, {"work", "/work"}, {"deep", "/work/deep"}}
		result, err := sync.to_logical("/work/deep/x", maps[:], a)
		testing.expect_value(t, err.text, "")
		testing.expect_value(t, result, "deep/x")
		result, err = sync.to_logical("/workplace/deep/x", maps[:], a)
		testing.expect_value(t, err.text, "")
		testing.expect_value(t, result, "base/workplace/deep/x")
	}
}

@(test)
TestSyncPathMapRoundTripContainmentAndNoFilesystemCreation :: proc(t: ^testing.T) {
	when ODIN_OS != .Windows {
		arena: virtual.Arena
		a := arena_for(t, &arena)
		defer virtual.arena_destroy(&arena)
		maps := [?]model.Path_Map{{"work", "/fixture/work"}}
		logical, err := sync.to_logical("/fixture/work/project", maps[:], a)
		testing.expect_value(t, logical, "work/project")
		testing.expect_value(t, err.text, "")
		local, local_err := sync.to_local(logical, maps[:], a)
		testing.expect_value(t, local, "/fixture/work/project")
		testing.expect_value(t, local_err.text, "")
		invalid := [?]string{"work/../other", "work//a", "work/c:x", "work/a\\b", "unmapped/x"}
		for path in invalid {
			_, err = sync.to_local(path, maps[:], a)
			testing.expect(t, err.kind != .None)
		}
	}
}

@(test)
local_scope_of_materializes_path_identities :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	root, materialized, local := "/fixture/work", "/fixture/work/app", "local:/fixture/work/app"
	when ODIN_OS == .Windows {
		root, materialized, local = `\??\c:\fixture\work`, `\??\c:\fixture\work\app`, `local:\??\c:\fixture\work\app`
	}
	maps := [?]model.Path_Map{{"work", root}}
	cases := [?]struct {
		id: model.Identity,
		maps: []model.Path_Map,
		want: model.Scope,
		message: string,
	}{
		{{scope = model.SCOPE_SHARED, key = "KEY"}, nil, {shared = true}, ""},
		{{scope = model.SCOPE_PATH, key = "KEY", profile = "p", path = local}, nil, {profile = "p", path = materialized}, ""},
		{{scope = model.SCOPE_PATH, key = "KEY", profile = "p", path = "logical:work/app"}, maps[:], {profile = "p", path = materialized}, ""},
		{{scope = model.SCOPE_PATH, key = "KEY", profile = "p", path = "logical:other/app"}, maps[:], {}, `logical path anchor "other" is not mapped`},
		{{scope = model.SCOPE_PATH, key = "KEY", profile = "p", path = "logical:work/app"}, nil, {}, "logical sync path has no materialization mapping"},
	}
	for tc in cases {
		scope, err := sync.local_scope_of(tc.id, tc.maps, a)
		testing.expect_value(t, scope, tc.want)
		testing.expect_value(t, err.code, 0 if tc.message == "" else 1)
		testing.expect_value(t, err.text, tc.message)
	}
}

@(test)
TestEncryptedSyncPathMapsAndInvocationOverride :: proc(t: ^testing.T) {
	when ODIN_OS != .Windows {
		arena: virtual.Arena
		a := arena_for(t, &arena)
		defer virtual.arena_destroy(&arena)
		cfg := make(map[string]string, a)
		cfg[sync.PATH_MAP_KEY] = `[{"anchor":"b","root":"/b"},{"anchor":"a","root":"/a\u003cb"}]`
		maps, err := sync.resolve_path_maps(cfg, nil, a)
		testing.expect_value(t, err.text, "")
		testing.expect_value(t, len(maps), 2)
		d, e := sync.path_map_digest(maps, a)
		testing.expect_value(t, e.text, "")
		testing.expect_value(t, model.digest_text(&d), "51b8cf87749e5f454f8bff6e17a9e9df7b4a4232ba85a6bcdd92a16611ba704f")
		cfg[sync.PATH_MAP_KEY] = "bad stored config"
		overridden, invalid := sync.resolve_path_maps(cfg, {{"new", "/new"}}, a)
		testing.expect_value(t, invalid.text, "")
		if testing.expect_value(t, len(overridden), 1) do testing.expect_value(t, overridden[0].anchor, "new")
		cfg[sync.PATH_MAP_KEY] = "[3]"
		_, invalid = sync.resolve_path_maps(cfg, nil, a)
		testing.expect_value(t, invalid.text, "decode encrypted sync path maps: json: cannot unmarshal number into .0 of type kinko.syncPathMap")
	}
}
