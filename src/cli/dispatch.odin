package cli

import "core:mem/virtual"
import "core:strings"

import "../admin"
import "../app"
import "../archive"
import "../fault"
import "../folder"
import "../input"
import "../peer"
import "../secrets"
import "../shell"
import "../storage"

// Runtime option and argv views are valid only during dispatch. The input and
// output objects remain with the caller, as does the returned diagnostic.
run :: proc(args: []string, services: ^Services, rt: ^app.Runtime) -> fault.Error {
	caller := context.allocator
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != nil do return fault.out_of_memory()
	defer virtual.arena_destroy(&arena)
	a := virtual.arena_allocator(&arena)
	context.allocator = a
	context.temp_allocator = a
	old_options, old_args := rt.opts, rt.raw_args
	defer {
		rt.opts = old_options
		rt.raw_args = old_args
	}
	rt.raw_args = args
	err := execute(args, services, rt)
	defer fault.destroy(&err)
	return fault.clone(err, caller)
}

@(private)
execute :: proc(args: []string, s: ^Services, rt: ^app.Runtime) -> fault.Error {
	a := context.allocator
	defaults, default_err := default_options(&rt.env, a)
	if default_err.kind != .None do return default_err
	names, ae := provider_names(s.providers, a)
	if ae != nil do return fault.out_of_memory()
	invocation := Invocation{args, defaults, names, &rt.env}
	p: Parsed
	next, parse_err := parse(&invocation, &p, &rt.stdout, &rt.stderr)
	if next == .Done || parse_err.kind != .None do return parse_err

	sys := s.env.sys
	preflight := Preflight.Full
	#partial switch cmd in p.command {
	case Version, Hook_Leave:
		preflight = .None
	case Backup:
		if len(p.operands) != 0 && flag_changed(&p, "dest-path") {
			return fault.fixed(1, "backup destination must be provided either as positional argument or --dest-path, not both")
		}
		preflight = .Finalize
	case Restore, Migration:
		preflight = .Finalize
	case Doctor:
		if (cmd.online || cmd.check_write || cmd.yes || cmd.json) && doctor_descriptor(s.providers, cmd.provider) == nil {
			return doctor_requires(s.providers, "Doctor provider flags require ")
		}
		preflight = .Finalize
	case Unlock:
		if cmd.permanent && flag_changed(&p, "timeout") {
			return fault.fixed(11, "--permanent and --timeout are mutually exclusive")
		}
	}
	if err := normalize_hook(&p.command); err.kind != .None do return err
	sync_options: Sync_Request
	if p.node.common == Sync_Common {
		request, err := prepare_sync(s.providers, &p)
		if err.kind != .None do return err
		sync_options = request
	}
	if preflight != .None {
		if err := finalize(rt, &p, defaults.data_dir_explicit, sys); err.kind != .None do return err
	}
	if preflight == .Full {
		if err := storage.validate_bootstrap(sys, rt.opts.config_path, a); err.kind != .None do return err
	}
	return dispatch(s, rt, &p, sync_options)
}

@(private)
Preflight :: enum { None, Finalize, Full }

@(private)
dispatch :: proc(s: ^Services, rt: ^app.Runtime, p: ^Parsed, sync_options: Sync_Request) -> fault.Error {
	admin_host := admin.Host{rt, s.env, {s, mount_check}, s.backing}
	secrets_host := secrets.Host{rt, s.env, flag_changed(p, "path"), explicit_long_flag(rt.raw_args, "profile"), s.backing}
	folder_host := folder.Host{rt, s.env, s.folders, s.backing}
	peer_host := peer.Host{rt, s.env, s.backing}
	archive_host := archive.Host{rt, s.env.sys, s.backing}

	switch cmd in p.command {
	case Version:
		text, err := strings.concatenate({version(), "\n"}, context.allocator)
		if err != nil do return fault.out_of_memory()
		write_err := app.write(&rt.stdout, transmute([]byte)text)
		fault.destroy(&write_err)
		return {}
	case Init: return admin.init(&admin_host)
	case Lock: return admin.lock(&admin_host)
	case Status: return admin.status(&admin_host)
	case Explosion: return admin.explosion(&admin_host)
	case Unlock:
		return admin.unlock(&admin_host, {cmd.timeout, flag_changed(p, "timeout"), cmd.permanent})
	case Config_Show: return admin.config_show(&admin_host)
	case Config_Set: return admin.config_set(&admin_host, p.operands[0], p.operands[1])
	case Migration: return admin.migration(&admin_host, {cmd.yes, cmd.json})
	case Doctor: return dispatch_doctor(s, &admin_host, cmd)
	case Password_Change:
		opts := input.Change_Options{cmd.current_stdin, cmd.new_stdin, cmd.force_tty, cmd.current_fd, cmd.new_fd}
		return admin.password_change(&admin_host, opts)
	case Backup:
		destination := cmd.directory if len(p.operands) != 0 else cmd.dest_path
		return archive.backup(&archive_host, {destination, {cmd.current_stdin, cmd.force_tty, cmd.current_fd}})
	case Restore:
		return archive.restore(&archive_host, {cmd.archive, cmd.include_bootstrap, {cmd.current_stdin, cmd.force_tty, cmd.current_fd}})
	case Set: return secrets.set(&secrets_host, {p.operands, cmd.shared})
	case Set_Key: return secrets.set_key(&secrets_host, {p.operands, cmd.value, flag_changed(p, "value"), cmd.shared})
	case Delete: return secrets.delete_secret(&secrets_host, {p.operands, cmd.shared, cmd.all, cmd.yes})
	case Get: return secrets.get(&secrets_host, {cmd.key, cmd.reveal})
	case Show: return secrets.show(&secrets_host, {cmd.reveal, cmd.all_scopes})
	case Copy_Local_To_Local: return secrets.copy(&secrets_host, {.Local_To_Local, cmd.key, cmd.from_path, cmd.overwrite})
	case Copy_Local_To_Shared: return secrets.copy(&secrets_host, {.Local_To_Shared, cmd.key, "", cmd.overwrite})
	case Copy_Shared_To_Local: return secrets.copy(&secrets_host, {.Shared_To_Local, cmd.key, "", cmd.overwrite})
	case Move_Local_To_Shared: return secrets.move(&secrets_host, {.Local_To_Shared, cmd.key, cmd.overwrite, cmd.yes})
	case Move_Shared_To_Local: return secrets.move(&secrets_host, {.Shared_To_Local, cmd.key, cmd.overwrite, cmd.yes})
	case Peer_Allow: return peer.allow(&peer_host, cmd.name, cmd.id)
	case Peer_Id: return peer.show_id(&peer_host)
	case Peer_List: return peer.list(&peer_host)
	case Peer_Revoke: return peer.revoke(&peer_host, cmd.name)
	case Profile_List: return secrets.profile_list(&secrets_host)
	case Path_Prune_Missing: return secrets.prune_missing(&secrets_host, {cmd.all_profiles, cmd.yes, cmd.json})
	case Export: return shell.export_scopes(&secrets_host, {cmd.shell, cmd.with_scope_comments, cmd.shared_only, transmute([]string)cmd.exclude[:]})
	case Direnv_Export: return shell.direnv_export(&secrets_host, {cmd.shell, cmd.with_scope_comments, cmd.shared_only, transmute([]string)cmd.exclude[:]})
	case Import: return shell.import_scopes(&secrets_host, {cmd.shell, cmd.file, cmd.yes, cmd.confirm_with_values, cmd.allow_shared})
	case Hook_Enter: return shell.hook_enter(&secrets_host, {cmd.shell})
	case Hook_Leave: return shell.hook_leave(&secrets_host, {cmd.shell})
	case Exec: return shell.exec(&secrets_host, {cmd.all, cmd.env, p.operands})
	case Folder_Add: return folder.add(&folder_host, cmd.name)
	case Folder_Lock: return folder.lock(&folder_host, cmd.name)
	case Folder_Path: return folder.path(&folder_host, cmd.name)
	case Folder_Remove: return folder.remove(&folder_host, {cmd.name, cmd.keep_storage, cmd.yes})
	case Folder_Status: return folder.status(&folder_host, cmd.name)
	case Folder_Unlock: return folder.unlock(&folder_host, cmd.name)
	case Sync_Bootstrap, Sync_Prune, Sync_Pull, Sync_Push, Sync_Reconcile, Sync_Reset, Sync_Status:
		return dispatch_sync(s, rt, sync_options)
	}
	unreachable()
}
