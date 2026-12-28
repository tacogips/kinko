#+test
package parity_secrets_shell

import "core:strings"
import "core:testing"

import "../../../src/app"
import "../../../src/secrets"
import "../../../src/session"
import "../../../src/shell"

@(test)
TestResolveDirenvScope :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	fallback := path_at(&r, "fallback")
	defer delete(fallback)
	file := filename(t, &r, "work/.envrc", "")
	defer delete(file)
	missing := path_at(&r, "missing")
	defer delete(missing)
	check_direnv(t, &r, "", fallback, fallback)
	check_direnv(t, &r, r.host.rt.opts.path, fallback, r.host.rt.opts.path)
	check_direnv(t, &r, file, fallback, r.host.rt.opts.path)
	check_direnv(t, &r, missing, fallback, fallback)
}

@(test)
TestResolveDirenvScope_ExplicitPathWins :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	fallback := path_at(&r, "explicit")
	defer delete(fallback)
	r.host.path_explicit = true
	check_direnv(t, &r, r.host.rt.opts.path, fallback, fallback)
	check_direnv(t, &r, "", fallback, fallback)
}

@(test)
TestResolveDirenvScope_ImplicitPathPreservesDirenvDirPrecedence :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	fallback := path_at(&r, "fallback")
	defer delete(fallback)
	check_direnv(t, &r, r.host.rt.opts.path, fallback, r.host.rt.opts.path)
}

check_direnv :: proc(t: ^testing.T, r: ^Rig, dir, fallback, want: string) {
	raw, ae := strings.concatenate({" - ", dir, "  "}, context.allocator)
	assert(ae == nil)
	defer delete(raw)
	path, err := shell.resolve_direnv_scope(&r.sys, r.host.rt.env.cwd, fallback, raw, r.host.path_explicit, context.allocator)
	defer delete(path)
	testing.expect(t, err == nil)
	testing.expect_value(t, path, want)
}

@(test)
TestRunDirenvExport_UsesDirenvScopeAndBypassesRedirectGuard :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	file := filename(t, &r, "work/.envrc", "")
	defer delete(file)
	env, ae := strings.concatenate({"DIRENV_DIR=-", file}, context.allocator)
	assert(ae == nil)
	defer delete(env)
	vars := [1]string{env}
	r.host.rt.env.vars = vars[:]
	seed(t, &r, "DIRENV_KEY", VALUE)
	fallback := path_at(&r, "fallback")
	defer delete(fallback)
	seed(t, &r, "FALLBACK_KEY", OTHER, path = fallback)
	r.host.rt.opts.path = fallback
	r.host.rt.opts.confirm = true
	check(t, shell.direnv_export(&r.host, {shell = "bash"}))
	testing.expect(t, out(&r) == "export DIRENV_KEY='" + VALUE + "'\n")
	testing.expect_value(t, err_out(&r), "")
	testing.expect(t, !r.script.fired && !r.host.rt.opts.force && r.host.rt.opts.confirm)
	testing.expect_value(t, r.host.rt.opts.path, fallback)
	audit_output(t, &r, reveal = true)
	reset_output(&r)
	r.host.path_explicit = true
	check(t, shell.direnv_export(&r.host, {shell = "bash"}))
	testing.expect(t, out(&r) == "export FALLBACK_KEY='" + OTHER + "'\n")
	audit_output(t, &r, reveal = true)
}

@(test)
direnv_empty_and_unsupported_shell_precede_exclusions :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	for name in ([3]string{"", "   ", "\u3000"}) {
		check(t, shell.direnv_export(&r.host, {shell = name, exclude = {"invalid-key"}}), 1, "shell name must not be empty")
	}
	check(t, shell.direnv_export(&r.host, {shell = "tcsh", exclude = {"invalid-key"}}), 11, "unsupported shell \"tcsh\"")
	testing.expect_value(t, out(&r), "")
	audit_output(t, &r)
}

@(test)
TestRunHookEnterWithOptions_RendersTrackingBeforeEscapedExports :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "SHARED_KEY", VALUE, shared = true)
	seed(t, &r, shell.HOOK_KEYS, MARKER, shared = true)
	seed(t, &r, "LOCAL_KEY", "can't stop")
	r.host.rt.opts.confirm = true
	check(t, shell.hook_enter(&r.host, {"bash"}))
	want := "export KINKO_HOOK_KEYS='LOCAL_KEY SHARED_KEY'\nexport SHARED_KEY='" + VALUE + "'\nexport LOCAL_KEY='can'\"'\"'t stop'\n"
	testing.expect(t, out(&r) == want)
	testing.expect(t, !strings.contains(out(&r), MARKER))
	testing.expect(t, !r.script.fired && r.host.rt.opts.confirm && !r.host.rt.opts.force)
	audit_output(t, &r, reveal = true)
}

@(test)
TestRunHookEnterWithOptions_TracksOverlappingScopeKeyOnce :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "SAME", VALUE, shared = true)
	seed(t, &r, "SAME", OTHER)
	check(t, shell.hook_enter(&r.host, {""}))
	testing.expect(t, out(&r) == "export KINKO_HOOK_KEYS='SAME'\nexport SAME='" + VALUE + "'\nexport SAME='" + OTHER + "'\n")
	audit_output(t, &r, reveal = true)
}

@(test)
TestRunHookLeaveWithOptions_RendersValidatedCleanup :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r, "KINKO_HOOK_KEYS=SECOND\u2003FIRST SECOND")
	defer finish(&r)
	check(t, shell.hook_leave(&r.host, {" BaSH "}))
	testing.expect_value(t, out(&r), "unset FIRST\nunset SECOND\nunset KINKO_HOOK_KEYS\n")
	audit_output(t, &r)
}

@(test)
TestRunHookLeaveWithOptions_MissingStateOnlyUnsetsTracker :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	check(t, shell.hook_leave(&r.host, {""}))
	testing.expect_value(t, out(&r), "unset KINKO_HOOK_KEYS\n")
	audit_output(t, &r)
}

@(test)
TestRunHookLeaveWithOptions_RejectsManipulatedTrackingBeforeOutput :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	vars := [1]string{"KINKO_HOOK_KEYS=SAFE BAD;COMMAND"}
	r.host.rt.env.vars = vars[:]
	check(t, shell.hook_leave(&r.host, {"bash"}), 11, "invalid KINKO_HOOK_KEYS entry \"BAD;COMMAND\"")
	vars[0] = "KINKO_HOOK_KEYS=SAFE KINKO_HOOK_KEYS"
	check(t, shell.hook_leave(&r.host, {"bash"}), 11, "reserved tracking key")
	testing.expect_value(t, out(&r), "")
	audit_output(t, &r)
}

@(test)
TestHookCommands_RejectUnsupportedShells :: proc(t: ^testing.T) {
	rt: app.Runtime
	h := secrets.Host{rt = &rt, backing = context.allocator}
	check(t, shell.hook_enter(&h, {"fish"}), 11, "unsupported hook shell \"fish\"; supported shell: bash")
	check(t, shell.hook_leave(&h, {" zsh "}), 11, "unsupported hook shell \" zsh \"; supported shell: bash")
}

@(test)
TestRunHookEnterWithOptions_LockedSessionFailsButLeaveNeedsNoVault :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r, "KINKO_HOOK_KEYS=LOCKED_KEY")
	defer finish(&r)
	check(t, session.lock(&r.session_env, r.host.rt.opts.data_dir, &r.host.rt.stderr))
	check(t, shell.hook_enter(&r.host, {"bash"}), 13, "locked")
	testing.expect_value(t, out(&r), "")
	r.host.env = nil
	check(t, shell.hook_leave(&r.host, {"bash"}))
	testing.expect_value(t, out(&r), "unset LOCKED_KEY\nunset KINKO_HOOK_KEYS\n")
	audit_output(t, &r)
}
