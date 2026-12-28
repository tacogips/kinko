#+build darwin, linux
package cli

@(require) import "core:c"
import "core:mem"
import "core:strings"
import "core:sys/posix"

import "../app"
import "../fault"

when ODIN_OS == .Darwin {
	foreign import libc "system:c"
	@(private)
	foreign libc {
		getattrlist :: proc "c" (path: cstring, attrs, buffer: rawptr, size: c.size_t, options: c.ulong) -> c.int ---
	}
}

// Both outputs are owned by allocator. cwd_err is populated for a system
// failure, allowing default_options to report it before consulting HOME.
getwd :: proc(env: ^app.Environment, allocator: mem.Allocator) -> (string, string, fault.Error) {
	pwd, _ := app.env_lookup(env, "PWD")
	if len(pwd) > 0 && pwd[0] == '/' && strings.index_byte(pwd, 0) < 0 {
		current, candidate: posix.stat_t
		if posix.stat(".", &current) != nil do return wd_error("stat .", i32(posix.errno()), allocator)
		c_pwd, err := strings.clone_to_cstring(pwd, allocator)
		if err != nil do return "", "", fault.out_of_memory()
		matches := posix.stat(c_pwd, &candidate) == nil &&
			current.st_dev == candidate.st_dev && current.st_ino == candidate.st_ino
		delete(c_pwd, allocator)
		if matches {
			copy, copy_err := strings.clone(pwd, allocator)
			if copy_err != nil do return "", "", fault.out_of_memory()
			return copy, "", {}
		}
	}

	when ODIN_OS == .Darwin {
		// attrlist.commonattr = ATTR_CMN_FULLPATH. The returned attrreference_t
		// has a signed byte offset from the start of that reference.
		Attr_List :: struct {
			bitmap_count, reserved: u16,
			common, volume, directory, file, fork: u32,
		}
		Attr_Buffer :: struct {
			used: u32,
			offset: i32,
			size: u32,
			storage: [4096]byte,
		}
		attrs := Attr_List{bitmap_count = 5, common = 0x08000000}
		result: Attr_Buffer
		if getattrlist(".", &attrs, &result, size_of(result), 0) == 0 {
			offset, count := i64(result.offset) + 4, i64(result.size)
			if offset >= 12 && count > 0 && offset + count <= i64(min(result.used, size_of(result))) {
				bytes := (cast([^]byte)&result)[offset:offset + count - 1]
				value, err := strings.clone_from_bytes(bytes, allocator)
				if err != nil do return "", "", fault.out_of_memory()
				if value != "" do return value, "", {}
			}
		}
	}

	for capacity := 1024; capacity > 0; capacity *= 2 {
		buffer, alloc_err := make([]byte, capacity, allocator)
		if alloc_err != nil do return "", "", fault.out_of_memory()
		path := posix.getcwd(raw_data(buffer), len(buffer))
		code := posix.errno()
		value: string
		if path != nil do value, alloc_err = strings.clone(string(path), allocator)
		delete(buffer, allocator)
		if alloc_err != nil do return "", "", fault.out_of_memory()
		if path != nil do return value, "", {}
		if code != .ERANGE do return wd_error("getwd", i32(code), allocator)
		if capacity > max(int) / 2 do break
	}
	return "", "", fault.out_of_memory()
}
