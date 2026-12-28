package cli

import "core:mem"

import "../app"
import "../fault"
import "../folder"
import "../process"
import "../session"
import "../storage"
import "../vault"
import "../provider"
import sync_run "../sync/run"

Services :: struct {
	env: ^session.Env,
	folders: folder.Deps,
	providers: []provider.Descriptor,
	runner: process.Runner,
	backing: mem.Allocator,
	sync_direction: proc(h: ^sync_run.Host, o: sync_run.Direction_Options) -> fault.Error,
}

@(private)
mount_check :: proc(data: rawptr, sys: ^storage.System, data_dir: string, config: ^vault.Config, a: mem.Allocator) -> fault.Error {
	services := (^Services)(data)
	records, err := folder.load_records(config, a)
	if err.kind != .None do return err
	defer folder.destroy_records(&records)
	return folder.ensure_none_mounted(&services.folders, sys, data_dir, &records, services.backing, a)
}

@(private)
sync_host :: proc(s: ^Services, rt: ^app.Runtime) -> sync_run.Host {
	return {rt = rt, env = s.env, providers = s.providers, runner = s.runner, backing = s.backing}
}
