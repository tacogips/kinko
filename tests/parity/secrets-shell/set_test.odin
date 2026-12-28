#+test
package parity_secrets_shell

import "core:testing"

import "../../../src/secrets"
import "../../../src/storage"

@(test)
TestRunSet_AssignmentArg :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	check(t, secrets.set(&r.host, {{" A = " + VALUE + "=two\r\r"}, false}))
	expect_secret(t, &r, "A", " " + VALUE + "=two")
	testing.expect_value(t, out(&r), "A set\n")
	audit_output(t, &r)
}

@(test)
TestRunSet_MultiAssignmentsArg :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	check(t, secrets.set(&r.host, {{"Z=" + VALUE, "A=" + VALUE, "Z=" + OTHER}, false}))
	expect_secret(t, &r, "Z", OTHER)
	expect_secret(t, &r, "A", VALUE)
	testing.expect_value(t, out(&r), "Z,A set\n")
	audit_output(t, &r)
}

@(test)
TestRunSet_AssignmentsFromStdin :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	feed(&r, "\r\n Z=" + VALUE + " \r\n    \nA=" + OTHER)
	r.script.chunk = 2
	check(t, secrets.set(&r.host, {}))
	expect_secret(t, &r, "Z", VALUE)
	expect_secret(t, &r, "A", OTHER)
	testing.expect_value(t, out(&r), "Z,A set\n")
	audit_output(t, &r)
}

@(test)
TestRunSetKey_ValueFlagWorks :: proc(t: ^testing.T) {
	set_key_case(t, VALUE, true, false, VALUE)
}

@(test)
TestRunSetKey_ExplicitEmptyValueFlagWorks :: proc(t: ^testing.T) {
	set_key_case(t, "", true, false, "")
}

@(test)
TestRunSetKey_ValueFlagPreservesWhitespace :: proc(t: ^testing.T) {
	set_key_case(t, "  " + VALUE + "  \r", true, false, "  " + VALUE + "  ")
}

@(test)
TestRunSetKey_StdinValueTrimsWhitespace :: proc(t: ^testing.T) {
	set_key_case(t, "   " + VALUE + " \r\n", false, false, VALUE)
}

@(test)
TestRunSetKey_ValueFlagWorksShared :: proc(t: ^testing.T) {
	set_key_case(t, VALUE, true, true, VALUE)
}

set_key_case :: proc(t: ^testing.T, text: string, provided, shared: bool, expected: string) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	feed(&r, "stdin-unused\n" if provided else text)
	check(t, secrets.set_key(&r.host, {{"A"}, text, provided, shared}))
	testing.expect_value(t, r.script.fired, !provided)
	expect_secret(t, &r, "A", expected, shared = shared)
	testing.expect_value(t, out(&r), "A set\n")
	audit_output(t, &r)
}

@(test)
TestRunSet_AssignmentArgShared :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	check(t, secrets.set(&r.host, {{"A=" + VALUE}, true}))
	expect_secret(t, &r, "A", VALUE, shared = true)
	expect_secret(t, &r, "A", "", exists = false)
	testing.expect_value(t, out(&r), "A set\n")
	audit_output(t, &r)
}

@(test)
TestRunSet_SharedDoesNotCreateRepoScope :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	check(t, secrets.set(&r.host, {{"A=" + VALUE}, true}))
	expect_local_scope(t, &r, false, profile_present = false)
	audit_output(t, &r)
}

@(test)
TestRunSet_MutationLockConflictExitCode :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	lock: storage.Lock
	lock_mutation(t, &r, &lock)
	defer storage.release_lock(&lock)
	check(t, secrets.set(&r.host, {{"A=" + VALUE}, false}), 12, "Vault mutation in progress.")
	expect_local_scope(t, &r, false, profile_present = false)
	testing.expect_value(t, out(&r), "")
}

@(test)
TestParseSetAssignmentsFromReader_LargeValueSucceeds :: proc(t: ^testing.T) {
	large_set(t, 262144, false, false)
}

@(test)
TestRunSet_LargeValueFromStdinRoundTrips :: proc(t: ^testing.T) {
	large_set(t, 4194303, false, false)
	large_set(t, 4194303, true, false)
}

@(test)
TestParseSetAssignmentsFromReader_OverLimitValueFailsWithClearError :: proc(t: ^testing.T) {
	large_set(t, 4194304, false, true)
	large_set(t, 4194304, true, true)
}

large_set :: proc(t: ^testing.T, line_size: int, crlf, fails: bool) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	bytes, ae := make([]byte, line_size + 1, context.allocator)
	if !testing.expect(t, ae == nil) do return
	defer delete(bytes)
	copy(bytes, "A=")
	for &byte_ in bytes[2:line_size] do byte_ = 'v'
	bytes[line_size] = '\n'
	end := line_size
	if crlf {
		bytes[line_size - 1] = '\r'
		end -= 1
	}
	feed(&r, string(bytes))
	if fails {
		check(t, secrets.set(&r.host, {}), 1, "maximum size of 4194304 bytes (line 1): bufio.Scanner: token too long")
		expect_local_scope(t, &r, false, profile_present = false)
	} else {
		check(t, secrets.set(&r.host, {}))
		expect_secret(t, &r, "A", string(bytes[2:end]))
		testing.expect_value(t, out(&r), "A set\n")
	}
	audit_output(t, &r)
}

@(test)
TestSetMalformedInputDoesNotDisclosePlaintext :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	check(t, secrets.set(&r.host, {{"GOOD=" + VALUE, MARKER}, false}), 1, "invalid assignment (expected KEY=VALUE)")
	check(t, secrets.set(&r.host, {{"1" + MARKER + "=" + VALUE}, false}), 1, "invalid environment key in assignment")
	payload := "\n" + MARKER + "\nA=" + OTHER + "\n"
	feed(&r, payload)
	r.script.chunk = len("\n" + MARKER + "\n")
	check(t, secrets.set(&r.host, {}), 1, "invalid assignment at line 2")
	testing.expect(t, r.script.used < len(payload), "read continued after malformed input")
	expect_local_scope(t, &r, false, profile_present = false)
	audit_output(t, &r)
	testing.expect_value(t, out(&r), "")
}
