package parity_vault

import "core:mem"
import "core:testing"
import "../../../src/fault"
import "../../../src/storage"

bootstrap_test :: proc(t: ^testing.T, text: string, expected: fault.Kind) {
	root := temp_root(t)
	defer drop_root(root)
	p := join(t, root, "bootstrap.toml")
	defer delete(p, A())
	sys := storage.system()
	write(t, &sys, p, text)
	expect_kind(t, storage.validate_bootstrap(&sys, p, A()), expected)
}

@(test)
TestValidateBootstrapConfigFile_OK :: proc(t: ^testing.T) {
	bootstrap_test(t, "# non-secret bootstrap\nkinko_dir=\"example\"\n", .None)
}

@(test)
TestValidateBootstrapConfigFile_RejectSensitiveKey :: proc(t: ^testing.T) {
	bootstrap_test(t, "api_key=\"abc\"\n", .Syntax)
}

@(test)
TestValidateBootstrapConfigFile_RejectUnsupportedKey :: proc(t: ^testing.T) {
	bootstrap_test(t, "workspace=\"example\"\n", .Syntax)
}

@(test)
TestLoadBootstrapDataDir :: proc(t: ^testing.T) {
	root := temp_root(t)
	defer drop_root(root)
	p := join(t, root, "bootstrap.toml")
	defer delete(p, A())
	sys := storage.system()
	write(t, &sys, p, "# non-secret bootstrap\r\nkinko_dir=\"kinko-data\"\r\n")
	got, found, err := storage.load_bootstrap_data_dir(&sys, p, A())
	defer delete(got, A())
	if expect_ok(t, err) do testing.expect(t, found && got == "kinko-data")
	notice, init_err := storage.write_bootstrap_after_init(&sys, p, "other-dir", true, A())
	defer delete(notice, A())
	if expect_ok(t, init_err) do testing.expect(t, len(notice) != 0)
	same, still_found, same_err := storage.load_bootstrap_data_dir(&sys, p, A())
	defer delete(same, A())
	if expect_ok(t, same_err) do testing.expect(t, still_found && same == got)
}

@(test)
TestBootstrapScannerBoundary :: proc(t: ^testing.T) {
	root := temp_root(t)
	defer drop_root(root)
	p := join(t, root, "bootstrap.toml")
	defer delete(p, A())
	sys := storage.system()
	b, ae := make([]byte, 65537, A())
	if !testing.expect(t, ae == nil) do return
	defer delete(b, A())
	mem.set(raw_data(b), 'x', len(b))
	b[0], b[65535] = '#', '\n'
	expect_kind(t, storage.write_private(&sys, p, b[:65536], A()), .None)
	expect_kind(t, storage.validate_bootstrap(&sys, p, A()), .None)
	b[65535], b[65536] = 'x', '\n'
	expect_kind(t, storage.write_private(&sys, p, b, A()), .None)
	e := storage.validate_bootstrap(&sys, p, A())
	defer fault.destroy(&e)
	testing.expect_value(t, e.text, "read bootstrap config: bufio.Scanner: token too long")
}
