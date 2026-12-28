package kinko_archive

import "core:crypto"
import "core:encoding/endian"
import "core:hash"
import "core:mem"
import "core:slice"
import "core:strconv"

import "../fault"
import "../gostd"
import archive_kernel "kernel"

MAX_ENTRY_SIZE :: 64 * 1024 * 1024
Zip_Entry :: struct { name: string, data: []byte }
Zip :: struct { entries: []Zip_Entry, plain: []byte, allocator: mem.Allocator }

@(private)
LOCAL_SIGNATURE :: 0x04034b50
@(private)
CENTRAL_SIGNATURE :: 0x02014b50
@(private)
END_SIGNATURE :: 0x06054b50
@(private)
LOCATOR_SIGNATURE :: 0x07064b50
@(private)
LOCAL_SIZE :: 30
@(private)
CENTRAL_SIZE :: 46
@(private)
END_SIZE :: 22
@(private)
CRYPTO_SIZE :: 12

get16 :: endian.unchecked_get_u16le
get32 :: endian.unchecked_get_u32le
put16 :: endian.unchecked_put_u16le
put32 :: endian.unchecked_put_u32le

@(private)
policy :: proc($text: string) -> fault.Error {
	return fault.fixed(fault.EXIT_POLICY, text, .Invalid)
}

@(private)
entry_error :: proc(a: mem.Allocator, prefix, name: string) -> fault.Error {
	return message(a, fault.EXIT_POLICY, {prefix, name})
}

@(private)
Zip_End :: struct { count, start, end: int }

@(private)
find_end :: proc(bytes: []byte) -> (Zip_End, fault.Error) {
	if len(bytes) < END_SIZE do return {}, policy("archive too small to contain end of central directory record")
	end := len(bytes) - END_SIZE
	record := bytes[end:]
	if get32(record) != END_SIGNATURE {
		return {}, policy("end of central directory signature not found at expected offset (archive comment or trailing data not supported)")
	}
	if get16(record[4:]) != 0 || get16(record[6:]) != 0 do return {}, policy("multi-disk archives are not supported")
	if get16(record[20:]) != 0 do return {}, policy("archive comment is not supported")
	count := get16(record[10:])
	if get16(record[8:]) != count do return {}, policy("end of central directory entry counts disagree")
	size, start := get32(record[12:]), get32(record[16:])
	if count == max(u16) || size == max(u32) || start == max(u32) do return {}, policy("ZIP64 archives are not supported")
	if end >= 20 && get32(bytes[end - 20:]) == LOCATOR_SIGNATURE {
		return {}, policy("ZIP64 end of central directory locator present")
	}
	if i64(start) + i64(size) != i64(end) {
		return {}, policy("central directory does not immediately precede end of central directory record")
	}
	return {int(count), int(start), end}, {}
}

@(private)
Zip_Record :: struct {
	flags: u16,
	crc, encrypted, size: u32,
	start, payload: i64,
}

@(private)
read_central :: proc(bytes: []byte, at, end: int, a: mem.Allocator) -> (Zip_Record, string, int, fault.Error) {
	if !archive_kernel.fits(i64(end), i64(at), CENTRAL_SIZE) {
		return {}, "", 0, policy("truncated central directory header")
	}
	h := bytes[at:at + CENTRAL_SIZE]
	if get32(h) != CENTRAL_SIGNATURE do return {}, "", 0, policy("central directory header signature mismatch")
	flags, method := get16(h[8:]), get16(h[10:])
	crc, encrypted, size := get32(h[16:]), get32(h[20:]), get32(h[24:])
	name_len, extra := get16(h[28:]), get16(h[30:])
	start := get32(h[42:])
	if name_len == max(u16) || extra == max(u16) || encrypted == max(u32) || size == max(u32) || start == max(u32) {
		return {}, "", 0, policy("ZIP64 fields present in central directory entry")
	}
	if method != 0 do return {}, "", 0, policy("unsupported compression method in central directory entry")
	if flags & 1 == 0 do return {}, "", 0, policy("central directory entry missing required encryption flag")
	if flags & 8 != 0 do return {}, "", 0, policy("central directory entry uses unsupported data descriptor flag")
	if extra != 0 do return {}, "", 0, policy("central directory entry has unsupported extra field")
	if get16(h[32:]) != 0 do return {}, "", 0, policy("central directory entry has unsupported comment")
	if get16(h[34:]) != 0 do return {}, "", 0, policy("central directory entry references unsupported disk number")
	if size > MAX_ENTRY_SIZE {
		number: [12]byte
		n, _ := strconv.write_uint(number[:], u64(size), 10)
		return {}, "", 0, message(a, fault.EXIT_POLICY, {"archive entry exceeds maximum allowed size: ", n, " bytes"})
	}
	name_at := at + CENTRAL_SIZE
	if !archive_kernel.fits(i64(end), i64(name_at), i64(name_len)) {
		return {}, "", 0, policy("truncated central directory entry name")
	}
	next := name_at + int(name_len)
	name, ae := gostd.clean_slash_path(string(bytes[name_at:next]), a)
	if ae != nil do return {}, "", 0, fault.out_of_memory(fault.EXIT_IO)
	return {flags, crc, encrypted, size, i64(start), 0}, name, next, {}
}

@(private)
read_local :: proc(bytes: []byte, name: string, row: ^Zip_Record, a: mem.Allocator) -> fault.Error {
	limit := i64(len(bytes))
	if !archive_kernel.fits(limit, row.start, LOCAL_SIZE) do return entry_error(a, "local header offset out of range for ", name)
	name_at := row.start + LOCAL_SIZE
	h := bytes[row.start:name_at]
	if get32(h) != LOCAL_SIGNATURE do return entry_error(a, "local header signature mismatch for ", name)
	if get16(h[6:]) != row.flags do return entry_error(a, "local header flags mismatch for ", name)
	if get16(h[8:]) != 0 do return entry_error(a, "local header compression mismatch for ", name)
	if get32(h[14:]) != row.crc do return entry_error(a, "local header crc32 mismatch for ", name)
	if get32(h[18:]) != row.encrypted do return entry_error(a, "local header compressed size mismatch for ", name)
	if get32(h[22:]) != row.size do return entry_error(a, "local header uncompressed size mismatch for ", name)
	if get16(h[28:]) != 0 do return entry_error(a, "local header has unsupported extra field for ", name)
	name_len := i64(get16(h[26:]))
	if !archive_kernel.fits(limit, name_at, name_len) do return entry_error(a, "truncated local header name for ", name)
	row.payload = name_at + name_len
	local_name, ae := gostd.clean_slash_path(string(bytes[name_at:row.payload]), a)
	if ae != nil do return fault.out_of_memory(fault.EXIT_IO)
	defer delete(local_name, a)
	if local_name != name do return entry_error(a, "local header name mismatch for ", name)
	if !archive_kernel.fits(limit, row.payload, i64(row.encrypted)) {
		return entry_error(a, "truncated local header payload for ", name)
	}
	return {}
}

@(private)
Zip_Range :: struct { start, end: i64 }

@(private)
size_plain :: proc(rows: []Zip_Record, z: ^Zip, central_start: i64) -> (int, fault.Error) {
	for row, i in rows {
		if row.encrypted < CRYPTO_SIZE {
			return 0, entry_error(z.allocator, "encrypted payload too small for ", z.entries[i].name)
		}
		if row.encrypted - CRYPTO_SIZE != row.size {
			return 0, entry_error(z.allocator, "decrypted size mismatch for ", z.entries[i].name)
		}
	}
	ranges, ae := make([]Zip_Range, len(rows), z.allocator)
	if ae != nil do return 0, fault.out_of_memory(fault.EXIT_IO)
	defer delete(ranges, z.allocator)
	total: i64
	for row, i in rows {
		length := row.payload - row.start + i64(row.encrypted)
		if !archive_kernel.fits(central_start, row.start, length) do return 0, policy("archive entries overlap")
		ranges[i] = {row.start, row.start + length}
	}
	slice.sort_by(ranges, proc(l, r: Zip_Range) -> bool { return l.start < r.start })
	end: i64
	for span, i in ranges {
		if span.start < end do return 0, policy("archive entries overlap")
		end = span.end
		total += i64(rows[i].size)
	}
	// The disjoint ranges all fit before central_start; the sum therefore fits in int.
	return int(total), {}
}

@(private)
open_entry :: proc(password: string, payload, output: []byte, crc: u32) -> (bool, bool) {
	keys: Zip_Keys
	defer crypto.zero_explicit(&keys, size_of(keys))
	header: [CRYPTO_SIZE]byte
	defer wipe(header[:])
	zip_keys_init(&keys, password)
	zip_transform_part(&keys, payload[:CRYPTO_SIZE], header[:], true)
	if header[CRYPTO_SIZE - 1] != byte(crc >> 24) do return false, false
	zip_transform_part(&keys, payload[CRYPTO_SIZE:], output, true)
	return true, hash.crc32(output) == crc
}

read_zip :: proc(bytes: []byte, password: string, allocator: mem.Allocator) -> (Zip, fault.Error) {
	info, end_err := find_end(bytes)
	if end_err.kind != .None do return {}, end_err
	z := Zip{allocator = allocator}
	published := false
	defer if !published do destroy_zip(&z)
	entries, ae := make([]Zip_Entry, info.count, allocator)
	if ae != nil do return {}, fault.out_of_memory(fault.EXIT_IO)
	z.entries = entries
	rows, re := make([]Zip_Record, info.count, allocator)
	if re != nil do return {}, fault.out_of_memory(fault.EXIT_IO)
	defer delete(rows, allocator)
	seen, se := make(map[string]bool, info.count, allocator)
	if se != nil do return {}, fault.out_of_memory(fault.EXIT_IO)
	defer delete(seen)
	at := info.start
	for i in 0..<info.count {
		row, name, next, err := read_central(bytes, at, info.end, allocator)
		if err.kind != .None do return {}, err
		z.entries[i].name = name
		if name in seen do return {}, entry_error(allocator, "duplicate archive entry name: ", name)
		if _, insert_err := map_insert(&seen, name, true); insert_err != nil {
			return {}, fault.out_of_memory(fault.EXIT_IO)
		}
		if local_err := read_local(bytes, name, &row, allocator); local_err.kind != .None do return {}, local_err
		rows[i], at = row, next
	}
	if at != info.end do return {}, policy("central directory length does not match declared entries")
	total, size_err := size_plain(rows, &z, i64(info.start))
	if size_err.kind != .None do return {}, size_err
	plain, pe := make([]byte, total, allocator)
	if pe != nil do return {}, fault.out_of_memory(fault.EXIT_IO)
	z.plain = plain
	at = 0
	checked, intact: u32
	first_bad := -1
	for row, i in rows {
		body := plain[at:at + int(row.size)]
		z.entries[i].data = body
		at += len(body)
		check_ok, crc_ok := open_entry(password, bytes[row.payload:row.payload + i64(row.encrypted)], body, row.crc)
		checked += u32(check_ok)
		intact += u32(crc_ok)
		if !crc_ok && first_bad < 0 do first_bad = i
	}
	switch archive_kernel.verdict(u32(info.count), checked, intact) {
	case .Wrong_Password:
		return {}, fault.fixed(fault.EXIT_AUTH, "failed to decrypt archive: incorrect password", .Credential)
	case .Damaged:
		return {}, entry_error(allocator, "archive integrity check failed for entry: ", z.entries[first_bad].name)
	case .Intact:
	}
	published = true
	return z, {}
}

// Borrows the bytes until destroy_zip.
zip_entry :: proc(z: ^Zip, name: string) -> ([]byte, fault.Error) {
	for entry in z.entries {
		if entry.name == name do return entry.data, {}
	}
	return nil, entry_error(z.allocator, "archive entry missing: ", name)
}

destroy_zip :: proc(z: ^Zip) {
	for entry in z.entries do delete(entry.name, z.allocator)
	delete(z.entries, z.allocator)
	wipe(z.plain)
	delete(z.plain, z.allocator)
	z^ = {}
}
