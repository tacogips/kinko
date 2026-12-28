// Pure transport choice of the BWS provider. Raven extracts this package to Lean.
package transport

AUTO :: u8(0)
CLI_LEGACY :: u8(1)

ACK_MISSING :: u8(0)
UNAVAILABLE :: u8(1)
READ_ONLY :: u8(2)
VALUE_SAFE :: u8(3)
ARGV :: u8(4)
UNSUPPORTED :: u8(5)

// choose picks the transport. safe means a transport that keeps values out of argv.
choose :: proc(mode: u8, acknowledged, safe, cli: bool) -> u8 {
	if mode == CLI_LEGACY {
		if !acknowledged {
			return ACK_MISSING
		}
		if !cli {
			return UNAVAILABLE
		}
		return ARGV
	}
	if mode != AUTO {
		return UNSUPPORTED
	}
	if safe {
		return VALUE_SAFE
	}
	if cli {
		return READ_ONLY
	}
	return UNAVAILABLE
}

// may_expose is the only gate in front of a call with a secret value in argv.
may_expose :: proc(transport: u8, version_exact: bool) -> bool {
	return transport == ARGV && version_exact
}
