package cli

import "core:time"

import "../../slap"

Sync_Common :: struct {
	allow_secret_argv: bool `usage:"allow legacy BWS mutations to expose values in argv"`,
	bws_config_file: string `usage:"BWS config file"`,
	bws_profile: string `usage:"BWS config profile"`,
	bws_server_url: string `usage:"BWS server base URL"`,
	bws_transport: string `default:"auto" usage:"BWS transport: auto|cli-legacy"`,
	delete: string `default:"auto" usage:"deletion policy: auto|keep|confirm"`,
	exclude_key: [dynamic]string `usage:"exclude a key (repeatable)"`,
	exclude_path: [dynamic]string `usage:"exclude a logical or local path (repeatable)"`,
	exclude_profile: [dynamic]string `usage:"exclude a profile (repeatable)"`,
	map_path: [dynamic]string `usage:"map logical anchor to an absolute root (repeatable)"`,
	max_retries: int `default:"5" usage:"maximum transient read retries"`,
	on_conflict: string `usage:"conflict policy: fail|local|remote|skip"`,
	progress: string `default:"auto" usage:"progress mode: auto|plain|none|jsonl"`,
	resolve: [dynamic]string `usage:"resolve entry-id=policy (repeatable)"`,
	resume: string `default:"auto" usage:"checkpoint policy: auto|require|never"`,
	retry_max_delay: time.Duration `args:"indistinct" default:"30000000000" usage:"maximum retry delay"`,
	select_key: [dynamic]string `usage:"select an exact key or glob:<pattern> (repeatable)"`,
	select_path: [dynamic]string `usage:"select logical:<path> or local:<absolute-path> (repeatable)"`,
	select_profile: [dynamic]string `usage:"select an exact profile (repeatable)"`,
	shared: string `default:"include" usage:"shared selection: include|exclude|only"`,
}

Sync_Bootstrap :: struct {
	_: slap.Cmd `cmd:"bootstrap" usage:"Preview or bootstrap from another machine namespace"`,
	from_machine_id: string `usage:"source machine id"`,
	json: bool `usage:"emit JSON output"`,
	merge: bool `usage:"merge into a non-empty target"`,
	project_id: string `usage:"BWS project id"`,
	provider: string `usage:"sync provider ({providers}; default: sync.provider or the only configured one)"`,
	yes: bool `usage:"apply the pinned bootstrap plan"`,
}

Sync_Prune :: struct {
	_: slap.Cmd `cmd:"prune" usage:"Preview or prune proven remote orphans"`,
	ack_malformed: bool `usage:"acknowledge malformed or duplicate metadata"`,
	ack_retired_machine: string `usage:"acknowledge exact retired machine id"`,
	json: bool `usage:"emit JSON output"`,
	machine_id: string `usage:"machine namespace to prune"`,
	project_id: string `usage:"BWS project id"`,
	provider: string `usage:"sync provider ({providers}; default: sync.provider or the only configured one)"`,
	prune_empty_scopes: bool `usage:"remove selected empty sync-created vault scopes"`,
	secret_id: [dynamic]string `usage:"exact immutable BWS secret id (repeatable)"`,
	yes: bool `usage:"apply the prune plan"`,
}

Sync_Pull :: struct {
	_: slap.Cmd `cmd:"pull" usage:"Pull vault secrets using a remote provider"`,
	dry_run: bool `usage:"print the sync plan without mutations"`,
	from: string `usage:"ticket printed by the sending device (iroh)"`,
	json: bool `usage:"emit JSON output"`,
	project_id: string `usage:"BWS project id"`,
	provider: string `usage:"sync provider ({providers}; default: sync.provider or the only configured one)"`,
	timeout: time.Duration `args:"indistinct" default:"60000000000" usage:"how long to try to reach the sender (iroh)"`,
	yes: bool `usage:"confirm a plan containing deletion when --delete=confirm"`,
}

Sync_Push :: struct {
	_: slap.Cmd `cmd:"push" usage:"Push vault secrets using a remote provider"`,
	dry_run: bool `usage:"print the sync plan without mutations"`,
	json: bool `usage:"emit JSON output"`,
	project_id: string `usage:"BWS project id"`,
	provider: string `usage:"sync provider ({providers}; default: sync.provider or the only configured one)"`,
	timeout: time.Duration `args:"indistinct" default:"600000000000" usage:"how long to wait for the device (iroh)"`,
	to: string `usage:"allowed device that receives the send (iroh)"`,
	yes: bool `usage:"confirm a plan containing deletion when --delete=confirm"`,
}

Sync_Reconcile :: struct {
	_: slap.Cmd `cmd:"reconcile" usage:"Preview or reconcile exact local/remote matches"`,
	json: bool `usage:"emit JSON output"`,
	project_id: string `usage:"BWS project id"`,
	provider: string `usage:"sync provider ({providers}; default: sync.provider or the only configured one)"`,
	upgrade_metadata: bool `usage:"replace v1 remote metadata with v2 metadata"`,
	yes: bool `usage:"apply the reconcile plan"`,
}

Sync_Reset :: struct {
	_: slap.Cmd `cmd:"reset" usage:"Preview or reset encrypted sync history"`,
	baseline: bool `usage:"reset selected baseline"`,
	checkpoint: bool `usage:"reset checkpoint"`,
	json: bool `usage:"emit JSON output"`,
	provider: string `usage:"sync provider ({providers})"`,
	yes: bool `usage:"apply the reset"`,
}

Sync_Status :: struct {
	_: slap.Cmd `cmd:"status" usage:"Show sync state and optional provider drift"`,
	json: bool `usage:"emit JSON output"`,
	online: bool `usage:"include provider drift"`,
	provider: string `usage:"sync provider ({providers})"`,
}
