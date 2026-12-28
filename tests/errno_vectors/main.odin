package main

import "core:fmt"
import "core:os"
import "../../src/fault"
import "../../src/gostd"
import "../../src/storage"

same :: proc(label, actual, expected: string) -> bool {
	if actual == expected do return true
	fmt.eprintf("%s: got %q, want %q\n", label, actual, expected)
	return false
}

compare_table :: proc(label: string, actual, expected: []string) -> bool {
	if len(actual) != len(expected) {
		fmt.eprintf("%s: got %d entries, want %d\n", label, len(actual), len(expected))
		return false
	}
	for want, code in expected {
		if !same(fmt.tprintf("%s errno %d", label, code), actual[code], want) do return false
	}
	return true
}

check_errno :: proc(code: i32, expected: string) -> bool {
	buffer: [gostd.ERRNO_TEXT_MIN]byte
	label: [32]byte
	return same(fmt.bprintf(label[:], "errno %d", code), gostd.errno_text(code, buffer[:]), expected)
}

check_vectors :: proc() -> bool {
	darwin := darwin_vectors
	linux := linux_vectors
	if !compare_table("Darwin", gostd.DARWIN_ERRORS[:], darwin[:]) ||
	   !compare_table("Linux", gostd.LINUX_ERRORS[:], linux[:]) {
		return false
	}
	when ODIN_OS == .Windows {
		return check_errno(2, "The system cannot find the file specified.") &&
		       check_errno(3, "The system cannot find the path specified.") &&
		       check_errno(183, "Cannot create a file when that file already exists.") &&
		       check_errno(267, "The directory name is invalid.") &&
		       check_errno(-1, "winapi error #-1")
	} else {
		vectors := darwin[:] when ODIN_OS == .Darwin else linux[:]
		when ODIN_ARCH != .arm64 do vectors = vectors[:len(vectors)-1]
		for code in -1..<len(vectors)+2 {
			if code >= 0 && code < len(vectors) && vectors[code] != "" {
				if !check_errno(i32(code), vectors[code]) do return false
			} else {
				fallback: [32]byte
				if !check_errno(i32(code), fmt.bprintf(fallback[:], "errno %d", code)) do return false
			}
		}
		return check_errno(min(i32), "errno -2147483648") && check_errno(max(i32), "errno 2147483647")
	}
}

check_error :: proc(error: fault.Error, kind: fault.Kind, op, path, reason: string) -> bool {
	owned := error // Consumes the caller's error.
	defer fault.destroy(&owned)
	if owned.kind != kind || owned.code != 1 {
		fmt.eprintf("%s: got kind %v and exit code %d, want %v and 1\n",
		            op, owned.kind, owned.code, kind)
		return false
	}
	return same(op, owned.text, fmt.tprintf("%s %s: %s", op, path, reason))
}

check_storage :: proc(dir: string) -> bool {
	a := context.temp_allocator
	sys := storage.system()
	missing, missing_err := storage.join_path(dir, "missing", a)
	if missing_err != nil do return false
	_, not_found := storage.stat(&sys, missing, a)
	missing_text := "The system cannot find the file specified." when ODIN_OS == .Windows else "no such file or directory"
	if !check_error(not_found, .Not_Exist, "stat", missing, missing_text) do return false

	already_exists := storage.make_dir(&sys, dir, a)
	exists_text := "Cannot create a file when that file already exists." when ODIN_OS == .Windows else "file exists"
	if !check_error(already_exists, .Exist, "mkdir", dir, exists_text) do return false

	when ODIN_OS != .Windows {
		file, file_err := storage.join_path(dir, "file", a)
		if file_err != nil do return false
		if err := os.write_entire_file(file, "fixture"); err != nil {
			fmt.eprintf("create fixture: %v\n", err)
			return false
		}
		child, child_err := storage.join_path(file, "child", a)
		if child_err != nil do return false
		_, not_dir := storage.stat(&sys, child, a)
		if !check_error(not_dir, .Path_Failed, "stat", child, "not a directory") do return false

		loop, loop_err := storage.join_path(dir, "loop", a)
		if loop_err != nil do return false
		if err := os.symlink("loop", loop); err != nil {
			fmt.eprintf("create symlink loop: %v\n", err)
			return false
		}
		_, links := storage.stat(&sys, loop, a)
		if !check_error(links, .Path_Failed, "stat", loop, "too many levels of symbolic links") do return false
	}
	return true
}

run :: proc() -> int {
	if len(os.args) == 2 && os.args[1] == "version" {
		fmt.println(#config(KINKO_VERSION, "dev"))
		return 0
	}
	if len(os.args) != 1 {
		fmt.eprintln("usage: errno_vectors [version]")
		return 2
	}
	if !check_vectors() do return 1
	dir, err := os.make_directory_temp("", "kinko-delivery-errno-*", context.allocator)
	if err != nil {
		fmt.eprintf("create probe directory: %v\n", err)
		return 1
	}
	defer delete(dir)
	matched := check_storage(dir)
	if cleanup := os.remove_all(dir); cleanup != nil {
		fmt.eprintf("remove probe directory: %v\n", cleanup)
		return 1
	}
	if !matched do return 1
	fmt.println("Go errno vectors and native storage errors matched")
	return 0
}

main :: proc() {
	os.exit(run())
}
