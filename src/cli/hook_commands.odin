package cli

import "../../slap"

Hook :: struct {
	_: slap.Cmd `cmd:"hook" usage:"Emit shell code for directory environment lifecycle hooks"`,
}

Hook_Enter :: struct {
	_: slap.Cmd `cmd:"enter" usage:"Export resolved secrets and their cleanup tracking state"`,
	shell: string `args:"pos=0" default:"bash"`,
}

Hook_Leave :: struct {
	_: slap.Cmd `cmd:"leave" usage:"Unset secrets tracked by the active directory hook"`,
	shell: string `args:"pos=0" default:"bash"`,
}
