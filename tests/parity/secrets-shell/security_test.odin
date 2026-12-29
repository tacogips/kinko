#+test
package parity_secrets_shell

import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

import "../../../src/fault"
import "../../../src/process"
import "../../../src/secret"
import "../../../src/secrets"
import "../../../src/shell"
import "../../fixture"

@(test)
failed_output_write_is_an_error :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "SAFE", VALUE)
	path := filename(t, &r, "read-only-output", "", context.temp_allocator)
	file, open_err := os.open(path, {.Read}, {})
	if !testing.expect(t, open_err == nil) do return
	defer testing.expect(t, os.close(file) == nil)
	r.host.rt.stdout = {file = file, name = "/dev/stdout"}
	r.host.rt.opts.force = true
	message :: "write output: write /dev/stdout: bad file descriptor"
	show := secrets.show(&r.host, {})
	get := secrets.get(&r.host, {key = "SAFE"})
	export := shell.export_scopes(&r.host, {shell = "posix"})
	enter := shell.hook_enter(&r.host, {shell = "bash"})
	leave := shell.hook_leave(&r.host, {shell = "bash"})
	for case_ in ([5]struct { err: fault.Error, code: int, text: string }{
		{show, 1, message}, {get, 1, message}, {export, 13, message},
		{enter, 13, "failed to write hook tracking state"}, {leave, 13, "failed to write hook cleanup"},
	}) {
		testing.expect_value(t, case_.err.text, case_.text)
		check(t, case_.err, case_.code)
	}
}

@(test)
TestExportCommentMetadataCannotExecuteShellCommands :: proc(t: ^testing.T) {
	for profile in ([2]bool{false, true}) {
		r: Rig
		start(t, &r)
		defer finish(&r)
		payload :: "untrusted\nprintf UNEXPECTED #"
		if profile {
			r.host.rt.opts.profile = payload
		} else {
			r.host.rt.opts.path = payload
		}
		seed(t, &r, "SAFE", VALUE)
		r.host.rt.opts.force = true
		check(t, shell.export_scopes(&r.host, {shell = "posix", scope_comments = true}))
		audit_output(t, &r, reveal = true)
		a: secret.Arena
		secret.arena_init(&a)
		defer secret.arena_destroy(&a)
		private_a := secret.arena_allocator(&a)
		text, ae := strings.concatenate({out(&r), "printf '%s' \"$SAFE\"\n"}, private_a)
		assert(ae == nil)
		result := process.run_captured(nil, {
			path = "/bin/sh", argv = {"/bin/sh", "-s"}, stdin = transmute([]byte)text,
			timeout_ns = i64(5 * time.Second), stdout_limit = 256,
		}, private_a, context.temp_allocator)
		testing.expect_value(t, result.failure, process.Failure.None)
		testing.expect_value(t, result.code, 0)
		testing.expect(t, string(result.stdout) == VALUE)
		testing.expect_value(t, len(result.stderr), 0)
	}
}

@(test)
TestExportCommentMetadataEscapesControlCharacters :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	r.host.rt.opts.profile = "a\r\n\t\x1b"
	seed(t, &r, "SAFE", VALUE)
	r.host.rt.opts.force = true
	for name in ([3]string{"posix", "fish", "nu"}) {
		reset_output(&r)
		check(t, shell.export_scopes(&r.host, {shell = name, scope_comments = true}))
		testing.expect_value(t, strings.count(out(&r), "\n"), 3)
		testing.expect(t, strings.contains(out(&r), "# repository-specific keys (profile=a\\r\\n\\t\\x1b path="))
		testing.expect(t, strings.index_byte(out(&r), '\r') < 0 && strings.index_byte(out(&r), '\t') < 0 && strings.index_byte(out(&r), 0x1b) < 0)
		audit_output(t, &r, reveal = true)
	}
}

@(test)
secret_backing_wipes_rendered_and_imported_values :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	markers := [][]byte{transmute([]byte)string(VALUE), transmute([]byte)string(OTHER), transmute([]byte)string(PASSWORD)}
	wiping: fixture.Wiping
	r.host.backing = fixture.wiping_allocator(&wiping, markers)
	feed(&r, "FOO=" + VALUE + "\nBAR=" + OTHER + "\n")
	check(t, shell.import_scopes(&r.host, {shell = "posix", yes = true}))
	audit_output(t, &r)
	reset_output(&r)
	r.host.rt.opts.force = true
	check(t, shell.export_scopes(&r.host, {shell = "posix"}))
	testing.expect(t, strings.contains(out(&r), VALUE) && strings.contains(out(&r), OTHER))
	audit_output(t, &r, reveal = true)
	testing.expect(t, !wiping.failed && wiping.blocks == nil && wiping.freed > 0)
}
