#+test
package parity_archive

import "core:testing"

import archive "../../../src/archive"

REQUIRED_LIST :: `"kinko-backup/vault/meta.v1.json","kinko-backup/vault/vault.v1.bin","kinko-backup/vault/config.v1.bin","kinko-backup/vault/.kinko-vault-marker"`
WITH_BOOTSTRAP :: `{"version":1,"bootstrap_present":true,"files":[` + REQUIRED_LIST + `,"kinko-backup/config/bootstrap.toml"]}`
WITHOUT_BOOTSTRAP :: `{"version":1,"bootstrap_present":false,"files":[` + REQUIRED_LIST + `]}`

manifest_zip :: proc(raw: string, entries: ^[7]archive.Zip_Entry, count: int) -> archive.Zip {
	entries^ = {
		{NAMES[0], b(raw)}, {NAMES[1], b("meta")}, {NAMES[2], b("vault")}, {NAMES[3], b("config")},
		{NAMES[4], b("marker")}, {BOOTSTRAP, b("bootstrap")}, {"kinko-backup/config/other", b("extra")},
	}
	return {entries = entries[:count], allocator = A()}
}

manifest_case :: proc(t: ^testing.T, raw: string, count: int, expected := "") {
	entries: [7]archive.Zip_Entry
	z := manifest_zip(raw, &entries, count)
	result, err := archive.check_manifest(&z, A())
	if expected != "" {
		_ = expect_code(t, err, 11, expected)
		return
	}
	if expect_code(t, err, 0) {
		testing.expect_value(t, string(result.meta), "meta")
		testing.expect_value(t, string(result.vault), "vault")
		testing.expect_value(t, string(result.config), "config")
		testing.expect_value(t, string(result.marker), "marker")
		testing.expect_value(t, result.has_bootstrap, count == 6)
		if count == 6 do testing.expect_value(t, string(result.bootstrap), "bootstrap")
	}
}

@(test)
TestValidateRestoreArchiveEntries_ValidArchiveWithoutBootstrap :: proc(t: ^testing.T) {
	manifest_case(t, WITHOUT_BOOTSTRAP, 5)
}

@(test)
TestValidateRestoreArchiveEntries_ValidArchiveWithBootstrap :: proc(t: ^testing.T) {
	manifest_case(t, WITH_BOOTSTRAP, 6)
}

@(test)
TestValidateRestoreArchiveEntries_MissingRequiredEntry :: proc(t: ^testing.T) {
	manifest_case(t, WITHOUT_BOOTSTRAP, 4, "required archive entry missing: kinko-backup/vault/.kinko-vault-marker")
}

@(test)
TestValidateRestoreArchiveEntries_ExtraUnexpectedEntry :: proc(t: ^testing.T) {
	entries: [7]archive.Zip_Entry
	z := manifest_zip(WITHOUT_BOOTSTRAP, &entries, 6)
	entries[5].name = "kinko-backup/extra.txt"
	_, err := archive.check_manifest(&z, A())
	_ = expect_code(t, err, 11, "unexpected archive entry name: kinko-backup/extra.txt")
}

@(test)
TestValidateRestoreArchiveEntries_DuplicateBootstrapEntries :: proc(t: ^testing.T) {
	manifest_case(t, WITH_BOOTSTRAP, 7, "archive contains more than one bootstrap config entry")
}

@(test)
TestValidateRestoreArchiveEntries_ManifestVersionMismatch :: proc(t: ^testing.T) {
	manifest_case(t, `{"version":2,"files":[` + REQUIRED_LIST + `]}`, 5, "unsupported manifest version: 2")
}

@(test)
TestValidateRestoreArchiveEntries_ManifestFilesListMismatch :: proc(t: ^testing.T) {
	manifest_case(t, `{"version":1,"files":[]}`, 5, "manifest file list does not match archive contents")
	manifest_case(t, `{"version":1,"files":["kinko-backup/vault/meta.v1.json","kinko-backup/vault/meta.v1.json","kinko-backup/vault/config.v1.bin","kinko-backup/vault/.kinko-vault-marker"]}`,
		5, "manifest file list does not match archive contents")
}

@(test)
TestValidateRestoreArchiveEntries_BootstrapPresentTrueButAbsent :: proc(t: ^testing.T) {
	manifest_case(t, `{"version":1,"bootstrap_present":true,"files":[` + REQUIRED_LIST + `]}`,
		5, "manifest bootstrap_present does not match archive contents")
}

@(test)
TestValidateRestoreArchiveEntries_BootstrapPresentFalseButPresent :: proc(t: ^testing.T) {
	manifest_case(t, `{"version":1,"bootstrap_present":false,"files":[` + REQUIRED_LIST + `,"kinko-backup/config/bootstrap.toml"]}`,
		6, "manifest bootstrap_present does not match archive contents")
}

@(test)
manifest_windows_backslashes_and_type_errors :: proc(t: ^testing.T) {
	manifest_case(t, `{"VERsION":1,"version":null,"files":["kinko-backup\\vault\\vault.v1.bin","kinko-backup\\vault\\.kinko-vault-marker","kinko-backup\\vault\\config.v1.bin","kinko-backup\\vault\\meta.v1.json"]}`, 5)
	manifest_case(t, `{"version":1,"files":["kinko-backup/vault/vault.v1.bin","kinko-backup\\vault\\.kinko-vault-marker","kinko-backup\\vault\\config.v1.bin","kinko-backup\\vault\\meta.v1.json"]}`,
		5, "manifest file list does not match archive contents")
	manifest_case(t, "[]", 5, "parse archive manifest: json: cannot unmarshal array into Go value of type kinko.restoreManifest")
	manifest_case(t, `{"version":1.0}`, 5, "parse archive manifest: json: cannot unmarshal number 1.0 into Go struct field restoreManifest.version of type int")
	manifest_case(t, `{"created_at_utc":true}`, 5, "parse archive manifest: json: cannot unmarshal bool into Go struct field restoreManifest.created_at_utc of type string")
	manifest_case(t, `{"bootstrap_present":1}`, 5, "parse archive manifest: json: cannot unmarshal number into Go struct field restoreManifest.bootstrap_present of type bool")
	manifest_case(t, `{"files":"x"}`, 5, "parse archive manifest: json: cannot unmarshal string into Go struct field restoreManifest.files of type []string")
	manifest_case(t, `{"files":[1]}`, 5, "parse archive manifest: json: cannot unmarshal number into restoreManifest.files.0 of type string")
	manifest_case(t, `{"VeRSion":true}`, 5, "parse archive manifest: json: cannot unmarshal bool into Go struct field restoreManifest.VeRSion of type int")
	manifest_case(t, `{"CREATED_AT_UTC":{}}`, 5, "parse archive manifest: json: cannot unmarshal object into Go struct field restoreManifest.CREATED_AT_UTC of type string")
	manifest_case(t, `{"Bootstrap_Present":3}`, 5, "parse archive manifest: json: cannot unmarshal number into Go struct field restoreManifest.Bootstrap_Present of type bool")
	manifest_case(t, `{"FiLeS":true}`, 5, "parse archive manifest: json: cannot unmarshal bool into Go struct field restoreManifest.FiLeS of type []string")
	manifest_case(t, `{"Files":["ok",null,{}]}`, 5, "parse archive manifest: json: cannot unmarshal object into restoreManifest.Files.2 of type string")
}
