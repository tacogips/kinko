package parity_sync_plan

import "core:mem/virtual"
import "core:testing"
import "../../../src/sync"
import "../../../src/sync/model"

@(test)
TestNormalizeSyncSelectorDeterministicAndRejectsMalformedInput :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	one, err := sync.make_selector({include_profiles = {"z", "a"}, include_keys = {"glob:API_*", "EXACT", "EXACT"}}, a)
	two, second_err := sync.make_selector({shared = "include", include_profiles = {"a", "z"}, include_keys = {"EXACT", "glob:API_*"}}, a)
	testing.expect_value(t, err.text, "")
	testing.expect_value(t, second_err.text, "")
	testing.expect(t, one.digest == two.digest && len(one.include_keys) == 2 && one.include_keys[0] == "EXACT")
	default, default_err := sync.make_selector({}, a)
	testing.expect_value(t, default_err.text, "")
	testing.expect_value(t, model.digest_text(&default.digest), "48f707e07124319aadde7d5a99a7acdf56e2dd25332060088e3aeb10aa6966b7")
	when ODIN_OS != .Windows {
		escaped, escape_err := sync.make_selector({
			include_profiles = {"a\x01b", "pé\u2028"}, include_keys = {"B", "glob:A<&>*"},
			exclude_paths = {"logical:work/a", "local:/w/x"},
		}, a)
		testing.expect_value(t, escape_err.text, "")
		testing.expect_value(t, model.digest_text(&escaped.digest), "4c5eb3e1b77538df1d4c7d3ff4dd6011424a315245abda493ece3ac346467803")
	}
	invalid := [?]sync.Selector_Options{
		{shared = "invalid"}, {include_keys = {"glob:["}}, {include_keys = {"invalid-key"}},
		{include_profiles = {"glob:a/b"}}, {include_paths = {"work/project"}},
		{include_paths = {"logical:work/../project"}}, {include_paths = {"local:relative"}},
	}
	for options in invalid {
		_, malformed := sync.make_selector(options, a)
		testing.expect(t, malformed.kind != .None)
	}
}

@(test)
TestSelectSyncIdentitiesUnionIntersectionExclusionAndReservedKey :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	ids := [?]model.Identity{
		{profile = "default", path = "logical:work/project", key = "API_TOKEN", scope = "path"},
		{profile = "default", path = "logical:work/project", key = "API_PRIVATE", scope = "path"},
		{profile = "other", path = "logical:work/project", key = "API_TOKEN", scope = "path"},
		{profile = "default", path = "logical:elsewhere/project", key = "API_TOKEN", scope = "path"},
		{key = "API_TOKEN", scope = "shared"}, {key = sync.RESERVED_KEY, scope = "shared"},
		{profile = "default", path = "logical:work/project", key = "API_TOKEN", scope = "path"},
	}
	s, err := sync.make_selector({
		include_profiles = {"default"}, include_paths = {"logical:work/project"},
		include_keys = {"glob:API_*"}, exclude_keys = {"API_PRIVATE"}, shared = "exclude",
	}, a)
	testing.expect_value(t, err.text, "")
	selected, invalid := sync.select(&s, ids[:], a)
	testing.expect_value(t, invalid.text, "")
	for present, i in selected do testing.expect_value(t, present, i == 0 || i == 6)
}

@(test)
TestSelectSyncIdentitiesSharedModesAndCaseSensitiveGlob :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	ids := [?]model.Identity{
		{key = "API_KEY", scope = "shared"}, {profile = "default", path = "logical:work/project", key = "API_KEY", scope = "path"},
	}
	options := [?]struct { input: sync.Selector_Options, shared, path: bool }{
		{{shared = "include"}, true, true}, {{shared = "exclude"}, false, true},
		{{shared = "only"}, true, false}, {{include_keys = {"glob:api_*"}}, false, false},
	}
	for tc in options {
		s, err := sync.make_selector(tc.input, a)
		testing.expect_value(t, err.text, "")
		testing.expect_value(t, sync.includes(&s, ids[0]), tc.shared)
		testing.expect_value(t, sync.includes(&s, ids[1]), tc.path)
	}
}

@(test)
TestSelectSyncIdentitiesValidatesBeforeReservedExclusion :: proc(t: ^testing.T) {
	arena: virtual.Arena
	a := arena_for(t, &arena)
	defer virtual.arena_destroy(&arena)
	s, _ := sync.make_selector({}, a)
	_, err := sync.select(&s, {{profile = "default", key = sync.RESERVED_KEY, scope = "shared"}}, a)
	testing.expect_value(t, err.text, "invalid sync identity: shared identity must not include profile or path")
}
