#+test
package parity_secrets_shell

import "core:strings"
import "core:testing"

import "../../../src/secrets"
import "../../../src/storage"

@(test)
TestCopyLocalToLocalKeySuccess :: proc(t: ^testing.T) {
	copy_local(t, "A", false)
}

@(test)
TestCopyLocalToLocalAllSuccess :: proc(t: ^testing.T) {
	copy_local(t, "*", true)
}

copy_local :: proc(t: ^testing.T, key: string, all: bool) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	source := path_at(&r, "from")
	defer delete(source)
	seed(t, &r, "B", OTHER, path = source)
	seed(t, &r, "A", VALUE, path = source)
	check(t, secrets.copy(&r.host, {.Local_To_Local, key, source, false}))
	expect_secret(t, &r, "A", VALUE)
	expect_secret(t, &r, "B", OTHER if all else "", exists = all)
	expect_secret(t, &r, "A", VALUE, path = source)
	text := out(&r)
	testing.expect(t, strings.has_prefix(text, "A,B copied from " if all else "A copied from "))
	testing.expect(t, strings.contains(text, source) && strings.contains(text, r.host.rt.opts.path))
	audit_output(t, &r)
}

@(test)
TestCopyRequiresOverwriteForDestinationConflict :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	for key in ([3]string{"B", "A", "NEW"}) do seed(t, &r, key, VALUE)
	for key in ([2]string{"A", "B"}) do seed(t, &r, key, OTHER, shared = true)
	check(t, secrets.copy(&r.host, {.Local_To_Shared, "A", "", false}), 1, "destination secret already exists")
	check(t, secrets.copy(&r.host, {.Local_To_Shared, "*", "", false}), 1, "destination secrets already exist: A,B")
	expect_secret(t, &r, "NEW", "", exists = false, shared = true)
	expect_secret(t, &r, "A", OTHER, shared = true)
	testing.expect_value(t, out(&r), "")
}

@(test)
TestCopyOverwriteReplacesDestination :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	from := path_at(&r, "from")
	defer delete(from)
	seed(t, &r, "A", VALUE, path = from)
	seed(t, &r, "A", OTHER)
	check(t, secrets.copy(&r.host, {.Local_To_Local, "A", from, true}))
	expect_secret(t, &r, "A", VALUE)
	expect_secret(t, &r, "A", VALUE, path = from)
	audit_output(t, &r)
}

@(test)
TestCopyLocalSharedDirections :: proc(t: ^testing.T) {
	copy_local_shared(t, "A", false)
}

@(test)
TestCopyLocalSharedAllDirections :: proc(t: ^testing.T) {
	copy_local_shared(t, "*", true)
}

copy_local_shared :: proc(t: ^testing.T, key: string, all: bool) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	original := r.host.rt.opts.path
	target := path_at(&r, "to")
	defer delete(target)
	seed(t, &r, "A", VALUE)
	seed(t, &r, "B", OTHER)
	check(t, secrets.copy(&r.host, {.Local_To_Shared, key, "", false}))
	expect_secret(t, &r, "A", VALUE, shared = true)
	expect_secret(t, &r, "B", OTHER if all else "", exists = all, shared = true)
	r.host.rt.opts.path = target
	check(t, secrets.copy(&r.host, {.Shared_To_Local, key, "", false}))
	expect_secret(t, &r, "A", VALUE)
	expect_secret(t, &r, "A", VALUE, shared = true)
	expect_secret(t, &r, "A", VALUE, path = original)
	expect_secret(t, &r, "B", OTHER if all else "", exists = all)
	testing.expect(t, strings.contains(out(&r), "to shared scope\n"))
	testing.expect(t, strings.contains(out(&r), "from shared scope to profile="))
	audit_output(t, &r)
}

@(test)
TestCopyDoesNotPrintSecretValues :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "A", VALUE)
	check(t, secrets.copy(&r.host, {.Local_To_Shared, "A", "", false}))
	testing.expect(t, strings.contains(out(&r), "A copied"))
	audit_output(t, &r)
}

@(test)
TestRunCopy_MutationLockConflictExitCode :: proc(t: ^testing.T) {
	r: Rig
	start(t, &r)
	defer finish(&r)
	seed(t, &r, "A", VALUE)
	lock: storage.Lock
	lock_mutation(t, &r, &lock)
	defer storage.release_lock(&lock)
	check(t, secrets.copy(&r.host, {.Local_To_Shared, "A", "", false}), 12, "Vault mutation in progress.")
	expect_secret(t, &r, "A", "", exists = false, shared = true)
	testing.expect_value(t, out(&r), "")
}
