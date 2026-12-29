#+build darwin, linux
package process

import "core:mem"
import "core:os"
import "core:strings"

import "../fault"
import "../gostd"

// Returns an absolute path owned by allocator within the executable's installation.
helper_path :: proc(name: string, allocator: mem.Allocator) -> (string, fault.Error) {
	missing := fault.fixed(1, "helper executable not found", .Not_Found)
	if name == "" || name == "." || name == ".." || strings.contains(name, "/") || has_nul(name) do return "", missing
	exe, exe_err := os.get_executable_path(allocator)
	if _, alloc_failed := exe_err.(mem.Allocator_Error); alloc_failed do return "", fault.out_of_memory()
	if exe_err != nil do return "", missing
	defer delete(exe, allocator)
	if !gostd.is_abs_path(exe) do return "", missing

	dir, dir_err := gostd.dir_path(exe, allocator)
	if dir_err != nil do return "", fault.out_of_memory()
	defer delete(dir, allocator)
	for suffix in ([2]string{"/", "/../libexec/"}) {
		raw, raw_err := strings.concatenate({dir, suffix, name}, allocator)
		if raw_err != nil do return "", fault.out_of_memory()
		defer delete(raw, allocator)
		candidate, candidate_err := gostd.clean_path(raw, allocator)
		if candidate_err != nil do return "", fault.out_of_memory()
		defer delete(candidate, allocator)
		path, err := find_program(candidate, nil, allocator)
		if err.kind == .None || err.kind == .Out_Of_Memory do return path, err
		fault.destroy(&err)
	}
	return "", missing
}
