package provider

import "core:mem"
import "../app"
import "../fault"
import "../process"

Doctor_Options :: struct { provider: string, online, check_write, yes, json: bool }
Doctor_Host :: struct {
	data: rawptr,
	open: proc(data: rawptr) -> (^Doctor_Snapshot, fault.Error),
	close: proc(data: rawptr, s: ^Doctor_Snapshot),
	path_map_count: proc(s: ^Doctor_Snapshot) -> (int, fault.Error),
	runner: process.Runner,
	random: proc(data: rawptr, out: []byte) -> bool,
	random_data: rawptr,
	stdout, stderr: app.Output,
	env: app.Environment,
	backing: mem.Allocator,
}
Doctor_Snapshot :: struct { config, shared: map[string]string, state_format: i64 }
Check :: struct { name, status, detail, cleanup_id: string }
