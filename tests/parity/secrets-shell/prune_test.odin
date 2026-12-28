#+test
package parity_secrets_shell

import "core:os"
import "core:strings"
import "core:testing"

import "../../../src/gostd"
import "../../../src/secrets"
import "../../../src/storage"

@(test)
TestRunPathPruneMissingPreviewRequiresPasswordBeforeOutput :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	missing := path_at(&r, "missing")
	defer delete(missing)
	seed(t, &r, "A", VALUE, path = missing)
	feed(&r, "wrong\n")
	check(t, secrets.prune_missing(&r.host, {}), 1, "password verification failed")
	testing.expect_value(t, err_out(&r), "Re-enter password: ")
	testing.expect_value(t, out(&r), "")
	expect_secret(t, &r, "A", VALUE, path = missing)
	audit_output(t, &r)
}

@(test)
TestRunPathPruneMissingPreviewReportsOnlyMissingPathScopes :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	missing := path_at(&r, "missing")
	defer delete(missing)
	file := filename(t, &r, "file", "fixture\n")
	defer delete(file)
	seed(t, &r, "KEPT", VALUE)
	seed(t, &r, "STALE", VALUE, path = missing)
	seed(t, &r, "STALE2", OTHER, path = missing)
	seed(t, &r, "FILE", VALUE, path = file)
	seed(t, &r, "SHARED", OTHER, shared = true)
	feed(&r, PASSWORD + "\n")
	check(t, secrets.prune_missing(&r.host, {}))
	testing.expect(t, strings.has_prefix(out(&r), "path prune-missing preview\n"))
	testing.expect(t, strings.contains(out(&r), "candidate profile=default path="))
	testing.expect(t, strings.contains(out(&r), missing) && strings.contains(out(&r), "keys=2\n"))
	testing.expect(t, strings.contains(out(&r), "reason=path exists but is not a directory"))
	testing.expect(t, !strings.contains(out(&r), r.host.rt.opts.path) && !strings.contains(out(&r), "SHARED"))
	testing.expect(t, strings.has_suffix(out(&r), "total scopes=1 keys=2\n"))
	expect_secret(t, &r, "STALE", VALUE, path = missing)
	audit_output(t, &r)
}

@(test)
TestRunPathPruneMissingYesDeletesOnlyStalePathScopes :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	missing := path_at(&r, "missing")
	defer delete(missing)
	seed(t, &r, "KEPT", VALUE)
	seed(t, &r, "STALE", OTHER, path = missing)
	feed(&r, PASSWORD + "\n")
	check(t, secrets.prune_missing(&r.host, {yes = true}))
	testing.expect(t, strings.has_prefix(out(&r), "path prune-missing pruned\npruned profile=default"))
	expect_secret(t, &r, "KEPT", VALUE)
	r.host.rt.opts.path = missing
	expect_local_scope(t, &r, false)
	audit_output(t, &r)
}

@(test)
TestRunPathPruneMissingDoesNotDeleteSharedScope :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	missing := path_at(&r, "missing")
	defer delete(missing)
	seed(t, &r, "STALE", VALUE, path = missing)
	seed(t, &r, "SHARED_ONLY", OTHER, shared = true)
	feed(&r, PASSWORD + "\n")
	check(t, secrets.prune_missing(&r.host, {yes = true}))
	expect_secret(t, &r, "STALE", "", exists = false, path = missing)
	expect_secret(t, &r, "SHARED_ONLY", OTHER, shared = true)
	audit_output(t, &r)
}

@(test)
TestRunPathPruneMissingAllProfiles :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	first := path_at(&r, "default-missing")
	defer delete(first)
	second := path_at(&r, "dev-missing")
	defer delete(second)
	seed(t, &r, "A", VALUE, path = first)
	seed(t, &r, "B", OTHER, path = second, profile = "dev")
	feed(&r, PASSWORD + "\n")
	check(t, secrets.prune_missing(&r.host, {}))
	testing.expect(t, strings.contains(out(&r), first) && !strings.contains(out(&r), second))
	audit_output(t, &r)
	reset_output(&r)
	r.host.rt.opts.profile = "selected"
	feed(&r, PASSWORD + "\n")
	check(t, secrets.prune_missing(&r.host, {all_profiles = true}))
	testing.expect(t, strings.contains(out(&r), first) && strings.contains(out(&r), second))
	testing.expect(t, strings.index(out(&r), first) < strings.index(out(&r), second))
	audit_output(t, &r)
}

@(test)
prune_rejects_explicit_profile_before_prompt :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	r.host.profile_explicit = true
	feed(&r, PASSWORD + "\n")
	check(t, secrets.prune_missing(&r.host, {all_profiles = true}), 1,
		"path prune-missing cannot combine --all-profiles with explicit --profile")
	testing.expect(t, !r.script.fired)
	testing.expect_value(t, r.script.used, 0)
	testing.expect_value(t, out(&r), "")
	testing.expect_value(t, err_out(&r), "")
	audit_output(t, &r)
}

@(test)
TestRunPathPruneMissingSkipsAmbiguousPaths :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	base := path_at(&r, "collision")
	defer delete(base)
	alias, err := strings.concatenate({base, storage.PATH_SEPARATOR, "."}, context.allocator)
	assert(err == nil)
	defer delete(alias)
	seed(t, &r, "A", VALUE, path = base)
	seed(t, &r, "B", OTHER, path = alias)
	seed(t, &r, "C", VALUE, path = "relative/path")
	seed(t, &r, "D", OTHER, path = "  ")
	feed(&r, PASSWORD + "\n")
	check(t, secrets.prune_missing(&r.host, {yes = true}))
	testing.expect_value(t, strings.count(out(&r), "normalized path collision"), 2)
	testing.expect(t, strings.contains(out(&r), "stored path is relative"))
	testing.expect(t, strings.contains(out(&r), "stored path \"  \" is invalid"))
	testing.expect(t, strings.has_suffix(out(&r), "total scopes=0 keys=0\n"))
	expect_secret(t, &r, "A", VALUE, path = base)
	expect_secret(t, &r, "B", OTHER, path = alias)
	audit_output(t, &r)
}

@(test)
TestRunPathPruneMissingJSONOutput :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	missing := path_at(&r, "missing")
	defer delete(missing)
	seed(t, &r, "A", VALUE, path = missing, profile = "a<&>")
	r.host.rt.opts.profile = "a<&>"
	feed(&r, PASSWORD + "\n")
	check(t, secrets.prune_missing(&r.host, {json = true}))
	testing.expect(t, strings.has_prefix(out(&r), "{\"mode\":\"preview\",\"candidates\":[{\"profile\":\"a\\u003c\\u0026\\u003e\",\"path\":"))
	testing.expect(t, strings.has_suffix(out(&r), ",\"keyCount\":1}],\"totalScopes\":1,\"totalKeys\":1}\n"))
	audit_output(t, &r)
}

@(test)
prune_stat_and_lstat_table :: proc(t: ^testing.T) {
	Case :: struct { stat, lstat: secrets.Stat_Result, state: secrets.Path_State, reason: string }
	cases := [?]Case{
		{.Directory, .Failed, .Kept, ""},
		{.Other, .Failed, .Skipped, "path exists but is not a directory"},
		{.Denied, .Failed, .Skipped, "permission denied"},
		{.Failed, .Absent, .Skipped, ""},
		{.Absent, .Symlink, .Skipped, "broken symlink"},
		{.Absent, .Absent, .Candidate, ""},
		{.Absent, .Directory, .Kept, ""},
		{.Absent, .Other, .Kept, ""},
		{.Absent, .Denied, .Skipped, "permission denied"},
		{.Absent, .Failed, .Skipped, ""},
	}
	for item in cases {
		state, reason := secrets.classify_stat(item.stat, item.lstat)
		testing.expect_value(t, state, item.state)
		testing.expect_value(t, reason, item.reason)
	}
}

@(test)
normalizes_go_absolute_paths_for_both_rule_sets :: proc(t: ^testing.T) {
	Case :: struct { raw, want: string, rules: secrets.Path_Rules, outcome: secrets.Stored_Path }
	cases := [?]Case{
		{" -/a/../b ", "/b", .Posix, .Absolute},
		{"../../p", "", .Posix, .Relative},
		{"", "", .Posix, .Empty},
		{"C:relative", "", .Windows, .Relative},
		{"NUL", "", .Windows, .Relative},
		{"\\foo", "", .Windows, .Relative},
		{"\\\\i\\..\\c$", "", .Windows, .Relative},
		{"C:/a/../b", "C:\\b", .Windows, .Absolute},
		{"//host/share", "\\\\host\\share", .Windows, .Absolute},
		{"\\\\?\\UNC\\h\\s", "\\\\?\\UNC\\h\\s", .Windows, .Absolute},
	}
	for item in cases {
		path, outcome := secrets.normalize_stored_path(item.raw, item.rules, context.allocator)
		testing.expect_value(t, path, item.want)
		testing.expect_value(t, outcome, item.outcome)
		delete(path)
	}
}

@(test)
prune_rejects_nul_and_filesystem_errors :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	nul := path_at(&r, "missing")
	defer delete(nul)
	raw, ne := strings.concatenate({nul, "\x00suffix"}, context.allocator)
	assert(ne == nil)
	defer delete(raw)
	inaccessible := path_at(&r, "inaccessible")
	defer delete(inaccessible)
	file := filename(t, &r, "regular", "fixture")
	defer delete(file)
	below, be := storage.join_path(file, "child", context.allocator)
	assert(be == nil)
	defer delete(below)
	seed(t, &r, "NUL_PATH", VALUE, path = raw)
	seed(t, &r, "DENIED", VALUE, path = inaccessible)
	seed(t, &r, "BELOW", OTHER, path = below)
	r.fake.fault = proc(_: rawptr, step: storage.Step, path: string) -> storage.Os_Code {
		if step == .Stat && strings.has_suffix(path, "inaccessible") {
			return 5 when ODIN_OS == .Windows else 13
		}
		return 0
	}
	feed(&r, PASSWORD + "\n")
	check(t, secrets.prune_missing(&r.host, {yes = true, json = true}))
	testing.expect(t, strings.contains(out(&r), "invalid argument") && strings.contains(out(&r), "permission denied"))
	testing.expect(t, strings.contains(out(&r), "ambiguous filesystem error"))
	when ODIN_OS != .Windows do expect_secret(t, &r, "BELOW", OTHER, path = below)
	expect_secret(t, &r, "NUL_PATH", VALUE, path = raw)
	expect_secret(t, &r, "DENIED", VALUE, path = inaccessible)
	audit_output(t, &r)
}

@(test)
prune_keeps_broken_and_looping_links :: proc(t: ^testing.T) {
	when ODIN_OS == .Windows do return
	r: Rig
	start(t, &r)
	defer finish(&r)
	broken := path_at(&r, "broken")
	defer delete(broken)
	target := path_at(&r, "missing-target")
	defer delete(target)
	loop := path_at(&r, "loop")
	defer delete(loop)
	if !testing.expect(t, os.symlink(target, broken) == nil && os.symlink(loop, loop) == nil) do return
	seed(t, &r, "A", VALUE, path = broken)
	seed(t, &r, "B", OTHER, path = loop)
	feed(&r, PASSWORD + "\n")
	check(t, secrets.prune_missing(&r.host, {yes = true}))
	buffer: [gostd.ERRNO_TEXT_MIN]byte
	loop_error := gostd.errno_text(62 when ODIN_OS == .Darwin else 40, buffer[:])
	testing.expect(t, strings.contains(out(&r), "broken symlink") && strings.contains(out(&r), loop_error))
	expect_secret(t, &r, "A", VALUE, path = broken)
	expect_secret(t, &r, "B", OTHER, path = loop)
	audit_output(t, &r)
}
