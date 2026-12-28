#+test
package parity_sync_run

import "core:strings"
import "core:testing"
import "../../../src/fault"
import "../../../src/storage"
import "../../../src/sync/run"
import "../../../src/sync"
import "../../../src/vault"
import fake "../../fixture/fake_bws"
import "../../../src/app"

@(test)
TestRunSyncMissingMachineIDFailsBeforePasswordOrProvider :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	context.allocator = s.a
	data := s.bench.rt.opts.data_dir
	meta, load_err := vault.load_meta(&s.sys, data, s.a)
	if !no_error(t, load_err) do return
	defer vault.destroy_meta(&meta)
	delete(meta.machine_id, s.a)
	meta.machine_id = ""
	_, err := vault.save_meta(&s.sys, data, &meta, s.a)
	if !no_error(t, err) do return
	authenticate(&s)
	got := run.sync_direction(&s.host, {
		common = {provider = "bws", args = LEGACY_ARGS[:], selector = s.selector},
		operation = .Push, progress = .None,
	})
	defer fault.destroy(&got)
	testing.expect_value(t, got.code, 11)
	testing.expect(t, strings.contains(got.text, "migration"))
	testing.expect(t, !s.input.fired)
}

@(test)
TestProviderCLIErrorSurfacesRedactedDiagnostic :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	paths, err := fake.fake_bws_paths(s.bench.root, s.a)
	defer fake.destroy_paths(&paths, s.a)
	if !no_error(t, err) || !bind_fake(t, &s, paths.nonzero) do return
	context.allocator = s.a
	authenticate(&s)
	got := run.sync_direction(&s.host, {
		common = {provider = "bws", args = READ_ARGS[:], selector = s.selector},
		operation = .Pull, dry_run = true, progress = .None,
	})
	defer fault.destroy(&got)
	testing.expect_value(t, got.code, 16)
	testing.expect(t, strings.contains(got.text, "Could not list BWS secrets."))
	testing.expect(t, strings.contains(got.text, "rate limit"))
	testing.expect(t, !strings.contains(got.text, fake.TOKEN))
	testing.expect(t, !strings.contains(got.cause, fake.TOKEN))
}

@(test)
TestPrintSyncSummaryJSONContainsNoValueFields :: proc(t: ^testing.T) {
	a := context.allocator
	items, ae := make([dynamic]sync.Item, 1, a)
	if !testing.expect(t, ae == nil) do return
	defer delete(items)
	items[0] = {"create", "", "shared", "", "EXAMPLE", "<literal>"}
	result := run.Result{created = 1, actions = items}
	out := strings.builder_make()
	defer strings.builder_destroy(&out)
	dest := app.Output{stream = strings.to_stream(&out)}
	if !no_error(t, run.print_summary(&dest, &result, true, a)) do return
	testing.expect_value(t, strings.to_string(out),
		`{"created":1,"updated":0,"deleted":0,"unchanged":0,"adopted":0,"conflicts":[],"actions":[{"action":"create","scope":"shared","key":"EXAMPLE","reason":"<literal>"}],"partial":false}` + "\n")
}

@(test)
TestPrintSyncSummaryHumanIsStableAndContainsNoValues :: proc(t: ^testing.T) {
	a := context.allocator
	items, ae := make([dynamic]sync.Item, 1, a)
	if !testing.expect(t, ae == nil) do return
	defer delete(items)
	items[0] = {"create", "", "shared", "", "EXAMPLE", "<literal>"}
	result := run.Result{created = 1, actions = items}
	out := strings.builder_make()
	defer strings.builder_destroy(&out)
	dest := app.Output{stream = strings.to_stream(&out)}
	if !no_error(t, run.print_summary(&dest, &result, false, a)) do return
	testing.expect_value(t, strings.to_string(out),
		"create shared / EXAMPLE: <literal>\ncreated=1 updated=0 deleted=0 adopted=0 unchanged=0 conflicts=0 partial=false\n")
}

@(test)
TestRunSyncClassifiesEncryptedFileReadAndMetadataFailures :: proc(t: ^testing.T) {
	for literal in ([?]string{storage.VAULT_FILE, storage.CONFIG_FILE}) {
		for io_error in ([?]bool{false, true}) {
			s: Test_Run
			defer teardown(&s)
			if !setup(t, &s) do return
			name, name_err := strings.concatenate({"vault/", literal}, s.a)
			if !testing.expect(t, name_err == nil) do return
			path, ae := storage.join_path(s.bench.rt.opts.data_dir, name, s.a)
			if !testing.expect(t, ae == nil) do return
			if !no_error(t, storage.remove_file(&s.sys, path, s.a)) do return
			if io_error {
				if !no_error(t, storage.make_dir(&s.sys, path, s.a)) do return
			} else {
				if !no_error(t, storage.write_private(&s.sys, path, transmute([]byte)string("fixture malformed encrypted file"), s.a)) do return
			}
			context.allocator = s.a
			authenticate(&s)
			err := run.sync_direction(&s.host, {
				common = {provider = "bws", args = READ_ARGS[:], selector = s.selector},
				operation = .Push, dry_run = true, progress = .None,
			})
			defer fault.destroy(&err)
			testing.expect_value(t, err.code, 13 if io_error else 14)
			testing.expect_value(t, err.text, "Vault data could not be loaded for sync maintenance." if literal == storage.VAULT_FILE else "Encrypted config could not be loaded for sync maintenance.")
		}
	}
}

@(test)
TestLoadSyncMetadataClassifiesReadAndContentFailures :: proc(t: ^testing.T) {
	for io_error in ([?]bool{false, true}) {
		s: Test_Run
		defer teardown(&s)
		if !setup(t, &s) do return
		path, ae := storage.join_path(s.bench.rt.opts.data_dir, "vault/meta.v1.json", s.a)
		if !testing.expect(t, ae == nil) do return
		if !no_error(t, storage.remove_file(&s.sys, path, s.a)) do return
		if !io_error {
			if !no_error(t, storage.write_private(&s.sys, path, transmute([]byte)string("fixture malformed metadata"), s.a)) do return
		}
		context.allocator = s.a
		authenticate(&s)
		err := run.sync_direction(&s.host, {
			common = {provider = "bws", args = READ_ARGS[:], selector = s.selector},
			operation = .Push, dry_run = true, progress = .None,
		})
		defer fault.destroy(&err)
		testing.expect_value(t, err.code, 13 if io_error else 14)
		testing.expect_value(t, err.text, "Vault metadata could not be loaded for sync.")
		testing.expect(t, !s.input.fired)
	}
}

@(test)
TestSyncPasswordClassificationPreservesMetadataErrors :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	meta, load_err := vault.load_meta(&s.sys, s.bench.rt.opts.data_dir, s.a)
	if !no_error(t, load_err) do return
	defer vault.destroy_meta(&meta)
	malformed, ae := strings.clone("invalid-fixture-wrapped-key", s.a)
	if !testing.expect(t, ae == nil) do return
	delete(meta.wrapped_dek_pass_b64, s.a)
	meta.wrapped_dek_pass_b64 = malformed
	_, save_err := vault.save_meta(&s.sys, s.bench.rt.opts.data_dir, &meta, s.a)
	if !no_error(t, save_err) do return
	context.allocator = s.a
	authenticate(&s)
	got := run.sync_status(&s.host, {common = {provider = "bws", selector = s.selector}})
	defer fault.destroy(&got)
	testing.expect_value(t, got.code, 14)
	testing.expect_value(t, got.text, "vault password metadata is invalid")
}

@(test)
TestSyncLocalDataErrorClassification :: proc(t: ^testing.T) {
	s: Test_Run
	defer teardown(&s)
	if !setup(t, &s) do return
	disk: run.Snapshot
	defer run.close_snapshot(&disk)
	if !no_error(t, load_disk(&s, &disk)) do return
	if !no_error(t, run.save_entry(&s.host, &disk, s.desc.state_key, " \n", s.a)) do return
	context.allocator = s.a
	authenticate(&s)
	err := run.sync_status(&s.host, {common = {provider = "bws", selector = s.selector}})
	defer fault.destroy(&err)
	testing.expect_value(t, err.code, 14)
	testing.expect_value(t, err.text, "Encrypted BWS sync state is invalid.")
}
