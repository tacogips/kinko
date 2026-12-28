package kinko_archive

import "core:crypto"
import "core:hash"
import "core:mem"
import "core:strconv"
import "core:strings"
import "core:time"

import "../fault"
import "../gostd"
import "../storage"

Entry :: struct { name: string, data: []byte, unix_seconds: i64 }

zip_dos_time :: proc(seconds: i64) -> (dos_time, dos_date: u16) {
	// Obtain the calendar fields in a 400-year Gregorian cycle that fits
	// Odin's nanosecond clock, then clamp the original year as ZIP requires.
	cycle :: 146097 * 86400
	base :: -5364662400 // 1800-01-01T00:00:00Z
	day_time := time.unix(base + ((seconds % cycle - base % cycle) %% cycle), 0)
	year, month, day := time.date(day_time)
	hour, minute, second := time.clock(day_time)
	switch {
	case seconds < 315532800: year = 1980 // 1980-01-01T00:00:00Z
	case seconds >= 4354819200: year = 2107 // 2108-01-01T00:00:00Z
	}
	return u16(hour << 11 | minute << 5 | second / 2), u16((year - 1980) << 9 | int(month) << 5 | day)
}

// The password and all source entries are borrowed.
write_archive :: proc(sys: ^storage.System, path, password: string, entries: []Entry, allocator: mem.Allocator) -> fault.Error {
	for entry in entries {
		if len(entry.data) > MAX_ENTRY_SIZE do return entry_size_error(entry.name, allocator)
	}
	file: storage.File
	if err := storage.create_new(sys, path, &file, allocator); err.kind != .None {
		return fault.recode(fault.wrap(err, "create backup archive", allocator), fault.EXIT_IO)
	}
	err := write_zip(sys, &file, password, entries, allocator)
	if err.kind == .None {
		err = fault.wrap(storage.file_sync(sys, &file, allocator), "sync backup archive", allocator)
	}
	close_err := storage.file_close(sys, &file, allocator)
	if err.kind == .None {
		err = fault.wrap(close_err, "close backup archive", allocator)
	} else {
		fault.destroy(&close_err)
	}
	if err.kind != .None {
		remove_quiet(sys, path, allocator)
		return fault.recode(err, fault.EXIT_IO)
	}
	sync_parent_quiet(sys, path, allocator)
	return {}
}

@(private)
entry_size_error :: proc(name: string, a: mem.Allocator) -> fault.Error {
	number: [12]byte
	limit, _ := strconv.write_uint(number[:], MAX_ENTRY_SIZE, 10)
	return message(a, fault.EXIT_IO, {"backup entry ", name, " exceeds maximum allowed size of ", limit, " bytes"})
}

@(private)
write_zip :: proc(sys: ^storage.System, file: ^storage.File, password: string, entries: []Entry, a: mem.Allocator) -> fault.Error {
	if len(entries) > int(max(u16)) {
		number: [24]byte
		n, _ := strconv.write_int(number[:], i64(len(entries)), 10)
		return message(a, fault.EXIT_IO, {"backup archive entry count ", n, " exceeds zip limit"})
	}
	central_size: u64
	for entry in entries {
		clean, ae := gostd.clean_path(entry.name, a)
		if ae != nil do return fault.out_of_memory()
		invalid := strings.has_prefix(clean, "..") || gostd.is_abs_path(clean)
		delete(clean, a)
		if invalid {
			q, qe := gostd.quote(entry.name, a)
			if qe != nil do return fault.out_of_memory()
			defer delete(q, a)
			return message(a, fault.EXIT_IO, {"invalid backup archive path ", q})
		}
		if len(entry.name) > int(max(u16)) do return message(a, fault.EXIT_IO, {"backup entry ", entry.name, " exceeds zip name limit"})
		if u64(len(entry.data)) + CRYPTO_SIZE > u64(max(u32)) {
			return message(a, fault.EXIT_IO, {"backup entry ", entry.name, " exceeds zip size limit"})
		}
		central_size += CENTRAL_SIZE + u64(len(entry.name))
	}
	if central_size > u64(max(u32)) do return fault.fixed(fault.EXIT_IO, "backup archive exceeds zip size limit")
	central, ae := make([]byte, int(central_size), a)
	if ae != nil do return fault.out_of_memory()
	defer delete(central, a)
	cursor: int
	position: u64
	buf: [64 * 1024]byte
	defer wipe(buf[:])
	for entry in entries {
		if position > u64(max(u32)) do return fault.fixed(fault.EXIT_IO, "backup archive exceeds zip offset limit")
		cd := central[cursor:cursor + CENTRAL_SIZE]
		name := central[cursor + CENTRAL_SIZE:cursor + CENTRAL_SIZE + len(entry.name)]
		copy(name, entry.name)
		when ODIN_OS == .Windows {
			for &b in name {
				if b == '\\' do b = '/'
			}
		}
		err := write_zip_entry(sys, file, password, entry, cd, name, u32(position), buf[:], a)
		if err.kind != .None do return err
		cursor += CENTRAL_SIZE + len(name)
		position += LOCAL_SIZE + u64(len(name)) + CRYPTO_SIZE + u64(len(entry.data))
	}
	if position > u64(max(u32)) do return fault.fixed(fault.EXIT_IO, "backup archive exceeds zip offset limit")
	if position + central_size > u64(max(u32)) do return fault.fixed(fault.EXIT_IO, "backup archive exceeds zip size limit")
	err := storage.file_write(sys, file, central, a)
	if err.kind != .None do return fault.wrap(err, "write central directory", a)
	end: [END_SIZE]byte
	put32(end[:], END_SIGNATURE)
	put16(end[8:], u16(len(entries)))
	put16(end[10:], u16(len(entries)))
	put32(end[12:], u32(central_size))
	put32(end[16:], u32(position))
	err = storage.file_write(sys, file, end[:], a)
	if err.kind != .None do return fault.wrap(err, "write end of central directory", a)
	return fault.wrap(storage.file_truncate(sys, file, i64(position + central_size + END_SIZE), a), "finalize backup archive", a)
}

@(private)
write_zip_entry :: proc(
	sys: ^storage.System, file: ^storage.File, password: string, entry: Entry, central, name: []byte,
	offset: u32, buffer: []byte, a: mem.Allocator,
) -> fault.Error {
	crc := hash.crc32(entry.data)
	stamp, date := zip_dos_time(entry.unix_seconds)
	enc_size := u32(len(entry.data)) + CRYPTO_SIZE
	plain_size := u32(len(entry.data))
	local: [LOCAL_SIZE]byte
	put32(local[:], LOCAL_SIGNATURE)
	put16(local[4:], 20)
	put16(local[6:], 1)
	put16(local[10:], stamp)
	put16(local[12:], date)
	put32(local[14:], crc)
	put32(local[18:], enc_size)
	put32(local[22:], plain_size)
	put16(local[26:], u16(len(name)))
	put32(central, CENTRAL_SIGNATURE)
	put16(central[4:], 20)
	copy(central[6:30], local[4:28])
	put32(central[42:], offset)

	header: [CRYPTO_SIZE]byte
	defer wipe(header[:])
	if !sys.random(sys.data, header[:CRYPTO_SIZE - 1]) {
		return message(a, fault.EXIT_IO, {"build encrypted zip header for ", entry.name, ": read random bytes"})
	}
	header[CRYPTO_SIZE - 1] = byte(crc >> 24)
	keys: Zip_Keys
	defer crypto.zero_explicit(&keys, size_of(keys))
	zip_keys_init(&keys, password)
	zip_transform_part(&keys, header[:], header[:], false)
	err := storage.file_write(sys, file, local[:], a)
	if err.kind != .None do return wrap_path(a, err, fault.EXIT_IO, "write local header for ", entry.name)
	err = storage.file_write(sys, file, name, a)
	if err.kind != .None do return wrap_path(a, err, fault.EXIT_IO, "write local header name for ", entry.name)
	err = storage.file_write(sys, file, header[:], a)
	if err.kind != .None do return wrap_path(a, err, fault.EXIT_IO, "write encrypted header for ", entry.name)
	for at := 0; at < len(entry.data); {
		part := entry.data[at:at + min(len(buffer), len(entry.data) - at)]
		zip_transform_part(&keys, part, buffer[:len(part)], false)
		err = storage.file_write(sys, file, buffer[:len(part)], a)
		wipe(buffer[:len(part)])
		if err.kind != .None do return wrap_path(a, err, fault.EXIT_IO, "write encrypted payload for ", entry.name)
		at += len(part)
	}
	return {}
}
