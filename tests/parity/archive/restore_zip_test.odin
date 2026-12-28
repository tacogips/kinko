#+test
package parity_archive

import "core:encoding/endian"
import "core:mem"
import "core:testing"

import archive "../../../src/archive"
import "../../../src/fault"
import "../../fixture/vaults"

sample_entries :: proc() -> [3]archive.Entry {
	return {
	{"kinko-backup/manifest.json", transmute([]byte)string("manifest"), 1798352047},
	{"kinko-backup/vault/meta.v1.json", transmute([]byte)string("metadata"), 1798352047},
	{"kinko-backup/empty", nil, 1798352047},
	}
}

central_offset :: proc(raw: []byte) -> int {
	return int(endian.unchecked_get_u32le(raw[len(raw) - 6:]))
}

zip_fixture :: proc(t: ^testing.T, entries: []archive.Entry) -> []byte {
	root := temp(t)
	defer drop(root)
	path := join(t, root, "fixture.zip")
	defer delete(path, A())
	random: [11]byte = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11}
	fake := vaults.Fake_System{random = random[:]}
	sys := vaults.fake_system(&fake)
	if !expect_code(t, archive.write_archive(&sys, path, PASSWORD, entries, A()), 0) do return nil
	return read(t, path)
}

zip_error :: proc(t: ^testing.T, raw: []byte, code: int, text: string, password := PASSWORD) {
	z, err := archive.read_zip(raw, password, A())
	defer archive.destroy_zip(&z)
	_ = expect_code(t, err, code, text)
}

sample_zip :: proc(t: ^testing.T) -> []byte {
	rows := sample_entries()
	return zip_fixture(t, rows[:])
}

@(test)
TestReadPasswordLockedZip_ValidArchiveRoundTrip :: proc(t: ^testing.T) {
	raw := sample_zip(t)
	defer delete(raw, A())
	z, err := archive.read_zip(raw, PASSWORD, A())
	defer archive.destroy_zip(&z)
	if !expect_code(t, err, 0) || !testing.expect_value(t, len(z.entries), 3) do return
	for entry, i in sample_entries() {
		testing.expect_value(t, z.entries[i].name, entry.name)
		expect_entry(t, &z, entry.name, string(entry.data))
	}
}

@(test)
TestRestoreZipArchive_EntryMissingReturnsPolicyError :: proc(t: ^testing.T) {
	raw := sample_zip(t)
	defer delete(raw, A())
	z, err := archive.read_zip(raw, PASSWORD, A())
	defer archive.destroy_zip(&z)
	if !expect_code(t, err, 0) do return
	_, missing := archive.zip_entry(&z, "missing")
	_ = expect_code(t, missing, 11, "archive entry missing: missing")
}

@(test)
TestReadPasswordLockedZip_WrongPasswordIsAuthError :: proc(t: ^testing.T) {
	raw := sample_zip(t)
	defer delete(raw, A())
	zip_error(t, raw, 10, "failed to decrypt archive: incorrect password", "wrong")
}

@(test)
TestReadPasswordLockedZip_TruncatedEOCDIsPolicyError :: proc(t: ^testing.T) {
	raw := sample_zip(t)
	defer delete(raw, A())
	zip_error(t, raw[:len(raw) - 1], 11, "end of central directory signature not found at expected offset (archive comment or trailing data not supported)")
}

@(test)
TestReadPasswordLockedZip_GarbageEOCDIsPolicyError :: proc(t: ^testing.T) {
	raw := sample_zip(t)
	defer delete(raw, A())
	raw[len(raw) - 22] = 0
	zip_error(t, raw, 11, "end of central directory signature not found at expected offset (archive comment or trailing data not supported)")
}

@(test)
TestReadPasswordLockedZip_WrongCompressionMethodIsPolicyError :: proc(t: ^testing.T) {
	raw := sample_zip(t)
	defer delete(raw, A())
	raw[central_offset(raw) + 10] = 8
	raw[8] = 8
	zip_error(t, raw, 11, "unsupported compression method in central directory entry")
}

@(test)
TestReadPasswordLockedZip_ZIP64FieldsRejected :: proc(t: ^testing.T) {
	raw := sample_zip(t)
	defer delete(raw, A())
	for &value in raw[len(raw) - 14:len(raw) - 10] do value = 255
	zip_error(t, raw, 11, "ZIP64 archives are not supported")
}

@(test)
TestReadPasswordLockedZip_ZIP64CentralDirSizeSentinelRejected :: proc(t: ^testing.T) {
	raw := sample_zip(t)
	defer delete(raw, A())
	endian.unchecked_put_u32le(raw[len(raw) - 10:], max(u32))
	zip_error(t, raw, 11, "ZIP64 archives are not supported")
}

@(test)
TestReadPasswordLockedZip_DuplicateEntryNamesRejected :: proc(t: ^testing.T) {
	rows := [2]archive.Entry{{"folder/./note", b("one"), 0}, {"folder/note", b("two"), 0}}
	raw := zip_fixture(t, rows[:])
	defer delete(raw, A())
	zip_error(t, raw, 11, "duplicate archive entry name: folder/note")
}

@(test)
TestReadPasswordLockedZip_TamperedCiphertextByteIsPolicyNotAuth :: proc(t: ^testing.T) {
	raw := sample_zip(t)
	defer delete(raw, A())
	at := 30 + len(NAMES[0]) + 12
	raw[at] ~= 0xff
	zip_error(t, raw, 11, "archive integrity check failed for entry: kinko-backup/manifest.json")
}

@(test)
TestMaxRestoreZipEntrySize_ConstantValue :: proc(t: ^testing.T) {
	testing.expect_value(t, archive.MAX_ENTRY_SIZE, 64 * 1024 * 1024)
}

@(test)
TestReadPasswordLockedZip_OversizedDeclaredUncompressedSizeRejected :: proc(t: ^testing.T) {
	raw := sample_zip(t)
	defer delete(raw, A())
	endian.unchecked_put_u32le(raw[22:], archive.MAX_ENTRY_SIZE + 1)
	endian.unchecked_put_u32le(raw[central_offset(raw) + 24:], archive.MAX_ENTRY_SIZE + 1)
	zip_error(t, raw, 11, "archive entry exceeds maximum allowed size: 67108865 bytes")
}

@(test)
overlap_is_refused_before_decryption :: proc(t: ^testing.T) {
	rows := [2]archive.Entry{{"a", b("one"), 0}, {"b", b("two"), 0}}
	for which in 0..<3 {
		raw := zip_fixture(t, rows[:])
		defer delete(raw, A())
		cd := central_offset(raw)
		second := 30 + 1 + 12 + 3
		switch which {
		case 0: // The first declared range consumes the start of the second.
			endian.unchecked_put_u32le(raw[18:], 16)
			endian.unchecked_put_u32le(raw[22:], 4)
			endian.unchecked_put_u32le(raw[cd + 20:], 16)
			endian.unchecked_put_u32le(raw[cd + 24:], 4)
			zip_error(t, raw, 11, "archive entries overlap")
		case 1: // The second declared range ends in the directory.
			endian.unchecked_put_u32le(raw[second + 18:], 16)
			endian.unchecked_put_u32le(raw[second + 22:], 4)
			endian.unchecked_put_u32le(raw[cd + 47 + 20:], 16)
			endian.unchecked_put_u32le(raw[cd + 47 + 24:], 4)
			zip_error(t, raw, 11, "archive entries overlap")
		case 2: // Two central records are pointed at the same local header.
			endian.unchecked_put_u32le(raw[cd + 47 + 42:], 0)
			copy(raw[cd + 47 + 16:cd + 47 + 20], raw[cd + 16:cd + 20])
			zip_error(t, raw, 11, "local header name mismatch for b")
		}
	}
}

@(test)
every_archive_truncation :: proc(t: ^testing.T) {
	raw := sample_zip(t)
	defer delete(raw, A())
	for n in 0..<len(raw) do zip_error(t, raw[:n], 11, "")
}

Allocation_Failure :: struct { backing: mem.Allocator, calls, at: int }

fail_alloc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	state := (^Allocation_Failure)(data)
	if mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed {
		state.calls += 1
		if state.calls == state.at do return nil, .Out_Of_Memory
	}
	return state.backing.procedure(state.backing.data, mode, size, alignment, old, old_size, loc)
}

@(test)
read_zip_allocation_sweep :: proc(t: ^testing.T) {
	raw := sample_zip(t)
	defer delete(raw, A())
	script := Allocation_Failure{backing = A()}
	allocator := mem.Allocator{fail_alloc, &script}
	z, err := archive.read_zip(raw, PASSWORD, allocator)
	if !expect_code(t, err, 0) do return
	archive.destroy_zip(&z)
	total := script.calls
	for i in 1..=total {
		script.calls, script.at = 0, i
		fail_zip, fe := archive.read_zip(raw, PASSWORD, allocator)
		defer archive.destroy_zip(&fail_zip)
		defer fault.destroy(&fe)
		testing.expect_value(t, fe.kind, fault.Kind.Out_Of_Memory)
		testing.expect(t, fail_zip.entries == nil && fail_zip.plain == nil)
	}
}

@(test)
dos_time_vectors :: proc(t: ^testing.T) {
	rows := [?]struct { seconds: i64, stamp, date: u16 }{
		{0, 0x0000, 0x0021},
		{97445, 0x1882, 0x0022},
		{1798352047, 0x31c3, 0x5d9b},
		{4354819199, 0xbf7d, 0xff9f},
		{5683147506, 0x20a3, 0xfe43},
		{-1, 0xbf7d, 0x019f},
	}
	for row in rows {
		stamp, date := archive.zip_dos_time(row.seconds)
		testing.expect_value(t, stamp, row.stamp)
		testing.expect_value(t, date, row.date)
	}
}
