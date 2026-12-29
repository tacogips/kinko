package cli

import "core:time"

import "../../slap"
import "../app"
import "../fault"

Csv_Item :: distinct string

Global_Flags :: struct {
	profile: string `usage:"profile"`,
	path: string `usage:"path"`,
	kinko_dir: string `usage:"kinko data dir"`,
	config: string `usage:"bootstrap config path"`,
	keychain_preflight: string `usage:"keychain preflight mode: required|best-effort|off"`,
	force: bool `usage:"override non-tty/redirection guardrails; for sync, make the command direction authoritative on conflicts"`,
	confirm: bool `default:"true" usage:"confirm sensitive tty output"`,
}

Root :: struct {
	_: slap.Cmd `cmd:"kinko" usage:"Encrypted local secret vault with scope-aware environment workflows"`,
}

Backup :: struct {
	_: slap.Cmd `cmd:"backup" usage:"Create a password-locked ZIP backup"`,
	current_stdin: bool `usage:"read current password from stdin"`,
	current_fd: int `default:"-1" usage:"read current password from file descriptor"`,
	force_tty: bool `usage:"allow interactive prompts with redirected stdin"`,
	dest_path: string `default:"." usage:"destination directory for backup archive"`,
	directory: string `args:"pos=0"`,
}

Config :: struct {
	_: slap.Cmd `cmd:"config" usage:"Manage config"`,
}

Config_Set :: struct {
	_: slap.Cmd `cmd:"set" usage:"Set config key"`,
	overflow: [dynamic]string,
}

Config_Show :: struct {
	_: slap.Cmd `cmd:"show" usage:"Show config"`,
	overflow: [dynamic]string,
}

Copy :: struct {
	_: slap.Cmd `cmd:"copy" usage:"Copy secrets between local and shared scopes"`,
}

Copy_Local_To_Local :: struct {
	_: slap.Cmd `cmd:"local-to-local" usage:"Copy secrets from another local path into the current local path"`,
	from_path: string `usage:"source local path scope"`,
	overwrite: bool `usage:"replace existing destination keys"`,
	key: string `args:"pos=0"`,
}

Copy_Local_To_Shared :: struct {
	_: slap.Cmd `cmd:"local-to-shared" usage:"Copy local profile/path secrets into shared scope"`,
	overwrite: bool `usage:"replace existing destination keys"`,
	key: string `args:"pos=0"`,
}

Copy_Shared_To_Local :: struct {
	_: slap.Cmd `cmd:"shared-to-local" usage:"Copy shared secrets into the current local profile/path scope"`,
	overwrite: bool `usage:"replace existing destination keys"`,
	key: string `args:"pos=0"`,
}

Delete :: struct {
	_: slap.Cmd `cmd:"delete" usage:"Delete secrets"`,
	all: bool `usage:"delete all keys in selected scope"`,
	shared: bool `usage:"delete from shared scope"`,
	yes: bool `usage:"auto confirm deletion"`,
	overflow: [dynamic]string,
}

Direnv :: struct {
	_: slap.Cmd `cmd:"direnv" usage:"direnv-focused helpers"`,
}

Direnv_Export :: struct {
	_: slap.Cmd `cmd:"export" usage:"Export secrets for direnv eval with automatic scope detection"`,
	exclude: [dynamic]Csv_Item `args:"indistinct" usage:"comma-separated key denylist"`,
	shared_only: bool `usage:"export only shared scope keys"`,
	with_scope_comments: bool `default:"true" usage:"include scope comments"`,
	shell: string `args:"pos=0" default:"bash"`,
}

Doctor :: struct {
	_: slap.Cmd `cmd:"doctor" usage:"Run local diagnostics"`,
	check_write: bool `usage:"test value-safe provider write capability"`,
	json: bool `usage:"emit JSON output"`,
	online: bool `usage:"check provider authentication and read access"`,
	provider: string `usage:"provider diagnostics ({providers})"`,
	yes: bool `usage:"confirm the write canary"`,
}

Exec :: struct {
	_: slap.Cmd `cmd:"exec" usage:"Execute with injected secrets"`,
	all: bool `usage:"inject all resolved secrets"`,
	env: string `usage:"comma-separated allowlist"`,
}

Explosion :: struct {
	_: slap.Cmd `cmd:"explosion" usage:"Irreversibly destroy vault data"`,
	overflow: [dynamic]string,
}

Export :: struct {
	_: slap.Cmd `cmd:"export" usage:"Export secrets"`,
	exclude: [dynamic]Csv_Item `args:"indistinct" usage:"comma-separated key denylist"`,
	shared_only: bool `usage:"export only shared scope keys"`,
	with_scope_comments: bool `default:"true" usage:"include scope comments"`,
	shell: string `args:"pos=0" default:"posix"`,
}

Folder :: struct {
	_: slap.Cmd `cmd:"folder" usage:"Manage encrypted folder vaults"`,
}

Folder_Add :: struct {
	_: slap.Cmd `cmd:"add" usage:"Register an encrypted folder vault"`,
	name: string `args:"pos=0"`,
}

Folder_Lock :: struct {
	_: slap.Cmd `cmd:"lock" usage:"Lock and unmount an encrypted folder vault"`,
	name: string `args:"pos=0"`,
}

Folder_Path :: struct {
	_: slap.Cmd `cmd:"path" usage:"Print a mounted folder vault path"`,
	name: string `args:"pos=0"`,
}

Folder_Remove :: struct {
	_: slap.Cmd `cmd:"remove" usage:"Remove an encrypted folder vault registration"`,
	keep_storage: bool `usage:"remove registration without deleting encrypted folder storage"`,
	yes: bool `usage:"delete encrypted folder storage without prompting"`,
	name: string `args:"pos=0"`,
}

Folder_Status :: struct {
	_: slap.Cmd `cmd:"status" usage:"Show encrypted folder vault status"`,
	name: string `args:"pos=0"`,
}

Folder_Unlock :: struct {
	_: slap.Cmd `cmd:"unlock" usage:"Unlock and mount an encrypted folder vault"`,
	hold: bool `args:"hidden" usage:"accepted for compatibility; unlock already holds the mount in the foreground"`,
	name: string `args:"pos=0"`,
}

Get :: struct {
	_: slap.Cmd `cmd:"get" usage:"Get one secret"`,
	reveal: bool `usage:"show plaintext"`,
	key: string `args:"pos=0"`,
}

Help :: struct {
	_: slap.Cmd `cmd:"help" usage:"Help about any command"`,
}

Import :: struct {
	_: slap.Cmd `cmd:"import" usage:"Import secrets"`,
	allow_shared: bool `default:"true" usage:"allow shared scope markers"`,
	confirm_with_values: bool `usage:"show plaintext values in confirmation output"`,
	file: string `usage:"import source file path"`,
	yes: bool `usage:"skip import confirmation flow"`,
	shell: string `args:"pos=0" default:"posix"`,
}

Init :: struct {
	_: slap.Cmd `cmd:"init" usage:"Initialize encrypted vault metadata and local storage"`,
	overflow: [dynamic]string,
}

Lock :: struct {
	_: slap.Cmd `cmd:"lock" usage:"Lock session"`,
	overflow: [dynamic]string,
}

Migration :: struct {
	_: slap.Cmd `cmd:"migration" usage:"Preview or apply vault metadata migrations"`,
	yes: bool `usage:"apply pending migrations"`,
	json: bool `usage:"emit JSON output"`,
	overflow: [dynamic]string,
}

Move :: struct {
	_: slap.Cmd `cmd:"move" usage:"Move one secret between local and shared scopes"`,
}

Move_Local_To_Shared :: struct {
	_: slap.Cmd `cmd:"local-to-shared" usage:"Move one local profile/path secret into shared scope"`,
	overwrite: bool `usage:"replace existing destination key"`,
	yes: bool `usage:"skip move confirmation"`,
	key: string `args:"pos=0"`,
}

Move_Shared_To_Local :: struct {
	_: slap.Cmd `cmd:"shared-to-local" usage:"Move one shared secret into the current local profile/path scope"`,
	overwrite: bool `usage:"replace existing destination key"`,
	yes: bool `usage:"skip move confirmation"`,
	key: string `args:"pos=0"`,
}

Password :: struct {
	_: slap.Cmd `cmd:"password" usage:"Password management operations"`,
}

Password_Change :: struct {
	_: slap.Cmd `cmd:"change" usage:"Rotate vault password"`,
	current_stdin: bool `usage:"read current password from stdin"`,
	new_stdin: bool `usage:"read new password from stdin"`,
	force_tty: bool `usage:"allow interactive prompts with redirected stdin"`,
	current_fd: int `default:"-1" usage:"read current password from file descriptor"`,
	new_fd: int `default:"-1" usage:"read new password from file descriptor"`,
	overflow: [dynamic]string,
}

Path :: struct {
	_: slap.Cmd `cmd:"path" usage:"Manage stored path scopes"`,
}

Path_Prune_Missing :: struct {
	_: slap.Cmd `cmd:"prune-missing" usage:"Preview or prune path scopes whose directories are missing"`,
	all_profiles: bool `usage:"scan every stored profile"`,
	json: bool `usage:"emit JSON output"`,
	yes: bool `usage:"prune missing path scopes"`,
}

Profile :: struct {
	_: slap.Cmd `cmd:"profile" usage:"Manage stored profiles"`,
}

Profile_List :: struct {
	_: slap.Cmd `cmd:"list" usage:"List stored profiles"`,
}

Restore :: struct {
	_: slap.Cmd `cmd:"restore" usage:"Restore a vault from a password-locked ZIP backup"`,
	current_stdin: bool `usage:"read backup password from stdin"`,
	current_fd: int `default:"-1" usage:"read backup password from file descriptor"`,
	force_tty: bool `usage:"allow interactive prompts with redirected stdin"`,
	include_bootstrap: bool `usage:"also restore the archived bootstrap config to the --config path"`,
	archive: string `args:"pos=0"`,
}

Set :: struct {
	_: slap.Cmd `cmd:"set" usage:"Set one or more secrets"`,
	shared: bool `usage:"set keys in shared scope"`,
	overflow: [dynamic]string,
}

Set_Key :: struct {
	_: slap.Cmd `cmd:"set-key" usage:"Set one secret key"`,
	shared: bool `usage:"set key in shared scope"`,
	value: string `usage:"set key value directly"`,
	overflow: [dynamic]string,
}

Show :: struct {
	_: slap.Cmd `cmd:"show" usage:"Show secrets"`,
	all_scopes: bool `usage:"show all profile path scopes"`,
	reveal: bool `usage:"show plaintext values"`,
	overflow: [dynamic]string,
}

Status :: struct {
	_: slap.Cmd `cmd:"status" usage:"Print lock status"`,
	overflow: [dynamic]string,
}

Sync :: struct {
	_: slap.Cmd `cmd:"sync" usage:"Synchronize vault secrets with a remote provider"`,
}

Unlock :: struct {
	_: slap.Cmd `cmd:"unlock" usage:"Unlock vault session"`,
	timeout: time.Duration `args:"indistinct" default:"32400000000000" usage:"unlock timeout"`,
	permanent: bool `usage:"unlock without automatic expiry"`,
	overflow: [dynamic]string,
}

Version :: struct {
	_: slap.Cmd `cmd:"version" usage:"Print version"`,
	overflow: [dynamic]string,
}

Command :: union {
	Backup,
	Config_Set,
	Config_Show,
	Copy_Local_To_Local,
	Copy_Local_To_Shared,
	Copy_Shared_To_Local,
	Delete,
	Direnv_Export,
	Doctor,
	Exec,
	Explosion,
	Export,
	Folder_Add,
	Folder_Lock,
	Folder_Path,
	Folder_Remove,
	Folder_Status,
	Folder_Unlock,
	Get,
	Hook_Enter,
	Hook_Leave,
	Import,
	Init,
	Lock,
	Migration,
	Move_Local_To_Shared,
	Move_Shared_To_Local,
	Password_Change,
	Path_Prune_Missing,
	Peer_Allow,
	Peer_Id,
	Peer_List,
	Peer_Revoke,
	Profile_List,
	Restore,
	Set,
	Set_Key,
	Show,
	Status,
	Sync_Bootstrap,
	Sync_Prune,
	Sync_Pull,
	Sync_Push,
	Sync_Reconcile,
	Sync_Reset,
	Sync_Status,
	Unlock,
	Version,
}

Usage_Names :: struct {
	push, pull, bootstrap, status, reset, reconcile, prune, doctor: string,
}

Invocation :: struct {
	args: []string,
	defaults: app.Global_Options,
	names: Usage_Names,
	env: ^app.Environment,
}

Next :: enum u8 { Run, Done }

Arity :: struct {
	style: enum { Any, None, Exact, Max, Custom },
	count: int,
	message: string,
}

Node :: struct {
	type, common: typeid,
	operands: string,
	arity: Arity,
	stop_at_operand, hidden: bool,
	parse: proc(args: []string, written: Written) -> (Command, slap.Error),
	flag_error: proc(text: string) -> fault.Error,
	kids: []Node,
}

Parsed :: struct {
	node: ^Node,
	path: []^Node,
	command: Command,
	globals: Global_Flags,
	sync: Sync_Common,
	changed: map[string]bool,
	help: bool,
	// Operands borrow argv except for the assembled slice. Exec borrows the
	// entire verbatim tail of argv.
	operands: []string,
}

@(private)
parse_leaf :: proc "contextless"($T: typeid) -> proc(args: []string, written: Written) -> (Command, slap.Error) {
	return proc(args: []string, written: Written) -> (Command, slap.Error) {
		value, err := slap.parse(T, args)
		if err != nil do return nil, err
		restore_text(&value, written)
		return value, nil
	}
}

ROOT_NODE := Node{type = Root, arity = {.None, 0, ""}, kids = {
	{type = Backup, operands = " [directory]", arity = {.Max, 1, ""}, parse = parse_leaf(Backup)},
	{type = Config, arity = {.None, 0, ""}, kids = {
		{type = Config_Set, operands = " KEY VALUE", arity = {.Exact, 2, ""}, parse = parse_leaf(Config_Set)},
		{type = Config_Show, parse = parse_leaf(Config_Show)},
	}},
	{type = Copy, arity = {.None, 0, ""}, kids = {
		{type = Copy_Local_To_Local, operands = " --from-path DIR KEY|*", arity = {.Exact, 1, ""}, parse = parse_leaf(Copy_Local_To_Local)},
		{type = Copy_Local_To_Shared, operands = " KEY|*", arity = {.Exact, 1, ""}, parse = parse_leaf(Copy_Local_To_Shared)},
		{type = Copy_Shared_To_Local, operands = " KEY|*", arity = {.Exact, 1, ""}, parse = parse_leaf(Copy_Shared_To_Local)},
	}},
	{type = Delete, parse = parse_leaf(Delete)},
	{type = Direnv, arity = {.None, 0, ""}, kids = {
		{type = Direnv_Export, operands = " [shell]", arity = {.Max, 1, ""}, parse = parse_leaf(Direnv_Export)},
	}},
	{type = Doctor, arity = {.None, 0, ""}, parse = parse_leaf(Doctor)},
	{type = Exec, operands = " (--all|--env KEY[,KEY...]) -- command [args...]", stop_at_operand = true, parse = parse_leaf(Exec)},
	{type = Explosion, parse = parse_leaf(Explosion)},
	{type = Export, operands = " [shell]", arity = {.Max, 1, ""}, parse = parse_leaf(Export)},
	{type = Folder, arity = {.None, 0, ""}, kids = {
		{type = Folder_Add, operands = " NAME", arity = {.Exact, 1, ""}, parse = parse_leaf(Folder_Add)},
		{type = Folder_Lock, operands = " NAME", arity = {.Exact, 1, ""}, parse = parse_leaf(Folder_Lock)},
		{type = Folder_Path, operands = " NAME", arity = {.Exact, 1, ""}, parse = parse_leaf(Folder_Path)},
		{type = Folder_Remove, operands = " NAME", arity = {.Exact, 1, ""}, parse = parse_leaf(Folder_Remove)},
		{type = Folder_Status, operands = " [NAME]", arity = {.Max, 1, ""}, parse = parse_leaf(Folder_Status)},
		{type = Folder_Unlock, operands = " NAME", arity = {.Exact, 1, ""}, parse = parse_leaf(Folder_Unlock)},
	}},
	{type = Get, operands = " KEY", arity = {.Exact, 1, ""}, parse = parse_leaf(Get)},
	{type = Help, operands = " [command]"},
	{type = Hook, arity = {.None, 0, ""}, kids = {
		{type = Hook_Enter, operands = " [shell]", arity = {.Max, 1, ""}, parse = parse_leaf(Hook_Enter)},
		{type = Hook_Leave, operands = " [shell]", arity = {.Max, 1, ""}, parse = parse_leaf(Hook_Leave)},
	}},
	{type = Import, operands = " [shell]", arity = {.Max, 1, ""}, parse = parse_leaf(Import)},
	{type = Init, parse = parse_leaf(Init)},
	{type = Lock, parse = parse_leaf(Lock)},
	{type = Migration, arity = {.Custom, 0, "migration does not accept positional arguments"}, flag_error = migration_flag_error, parse = parse_leaf(Migration)},
	{type = Move, arity = {.None, 0, ""}, kids = {
		{type = Move_Local_To_Shared, operands = " KEY", arity = {.Exact, 1, ""}, parse = parse_leaf(Move_Local_To_Shared)},
		{type = Move_Shared_To_Local, operands = " KEY", arity = {.Exact, 1, ""}, parse = parse_leaf(Move_Shared_To_Local)},
	}},
	{type = Password, arity = {.None, 0, ""}, kids = {
		{type = Password_Change, parse = parse_leaf(Password_Change)},
	}},
	{type = Path, arity = {.None, 0, ""}, kids = {
		{type = Path_Prune_Missing, arity = {.None, 0, ""}, parse = parse_leaf(Path_Prune_Missing)},
	}},
	{type = Peer, arity = {.None, 0, ""}, kids = {
		{type = Peer_Allow, operands = " NAME ID", arity = {.Exact, 2, ""}, parse = parse_leaf(Peer_Allow)},
		{type = Peer_Id, arity = {.None, 0, ""}, parse = parse_leaf(Peer_Id)},
		{type = Peer_List, arity = {.None, 0, ""}, parse = parse_leaf(Peer_List)},
		{type = Peer_Revoke, operands = " NAME", arity = {.Exact, 1, ""}, parse = parse_leaf(Peer_Revoke)},
	}},
	{type = Profile, arity = {.None, 0, ""}, kids = {
		{type = Profile_List, arity = {.None, 0, ""}, parse = parse_leaf(Profile_List)},
	}},
	{type = Restore, operands = " <archive>", arity = {.Exact, 1, ""}, parse = parse_leaf(Restore)},
	{type = Set, parse = parse_leaf(Set)},
	{type = Set_Key, operands = " KEY", parse = parse_leaf(Set_Key)},
	{type = Show, parse = parse_leaf(Show)},
	{type = Status, parse = parse_leaf(Status)},
	{type = Sync, arity = {.None, 0, ""}, kids = {
		{type = Sync_Bootstrap, arity = {.None, 0, ""}, common = Sync_Common, parse = parse_leaf(Sync_Bootstrap)},
		{type = Sync_Prune, arity = {.None, 0, ""}, common = Sync_Common, parse = parse_leaf(Sync_Prune)},
		{type = Sync_Pull, arity = {.Custom, 0, "sync pull does not accept positional arguments."}, common = Sync_Common, flag_error = sync_pull_flag_error, parse = parse_leaf(Sync_Pull)},
		{type = Sync_Push, arity = {.Custom, 0, "sync push does not accept positional arguments."}, common = Sync_Common, flag_error = sync_push_flag_error, parse = parse_leaf(Sync_Push)},
		{type = Sync_Reconcile, arity = {.None, 0, ""}, common = Sync_Common, parse = parse_leaf(Sync_Reconcile)},
		{type = Sync_Reset, arity = {.None, 0, ""}, common = Sync_Common, parse = parse_leaf(Sync_Reset)},
		{type = Sync_Status, arity = {.None, 0, ""}, common = Sync_Common, parse = parse_leaf(Sync_Status)},
	}},
	{type = Unlock, parse = parse_leaf(Unlock)},
	{type = Version, parse = parse_leaf(Version)},
}}
