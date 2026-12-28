package parity_vault

import "core:testing"
import "../../../src/storage"
import "../../../src/vault"
import "../../fixture/vaults"

@(test)
TestNewMachineIDIsValid :: proc(t: ^testing.T) {
	sys := storage.system()
	first, first_ok := vault.new_machine_id(&sys)
	second, second_ok := vault.new_machine_id(&sys)
	testing.expect(t, first_ok && vault.is_valid_machine_id(string(first[:])))
	testing.expect(t, second_ok && vault.is_valid_machine_id(string(second[:])))
	testing.expect(t, first != second)
}

@(test)
TestMachineIDValidation :: proc(t: ^testing.T) {
	for value, i in ([4]string{"0123456789abcdef", "0123456789abcde", "0123456789abcdeF", "0123456789abcdeg"}) {
		testing.expect_value(t, vault.is_valid_machine_id(value), i == 0)
	}
}

@(test)
TestInitVaultPopulatesMachineIDAndLegacyMetaLoads :: proc(t: ^testing.T) {
	root := temp_root(t)
	defer drop_root(root)
	sys := storage.system()
	vaults.make_vault(t, &sys, root, "pw")
	meta, err := vault.load_meta(&sys, root, A())
	if !expect_ok(t, err) do return
	defer vault.destroy_meta(&meta)
	testing.expect(t, vault.is_valid_machine_id(meta.machine_id))
	if !testing.expect(t, vault.set_meta_text(&meta, &meta.machine_id, "") == nil) do return
	_, save_err := vault.save_meta(&sys, root, &meta, A())
	if !expect_ok(t, save_err) do return
	legacy, legacy_err := vault.load_meta(&sys, root, A())
	if !expect_ok(t, legacy_err) do return
	defer vault.destroy_meta(&legacy)
	testing.expect_value(t, legacy.machine_id, "")
}
