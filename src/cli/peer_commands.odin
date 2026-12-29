package cli

import slap "../../slap"

Peer :: struct {
	_: slap.Cmd `cmd:"peer" usage:"Manage devices that may receive secrets from this vault"`,
}

Peer_Allow :: struct {
	_: slap.Cmd `cmd:"allow" usage:"Allow a device to receive sends"`,
	name: string `args:"pos=0"`,
	id: string `args:"pos=1"`,
}

Peer_Id :: struct {
	_: slap.Cmd `cmd:"id" usage:"Print the public id of this device"`,
}

Peer_List :: struct {
	_: slap.Cmd `cmd:"list" usage:"List allowed devices"`,
}

Peer_Revoke :: struct {
	_: slap.Cmd `cmd:"revoke" usage:"Stop allowing a device"`,
	name: string `args:"pos=0"`,
}
