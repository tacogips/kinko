package bws

import "../fault"

KINKO_BWS_SDK :: #config(KINKO_BWS_SDK, false)

sdk_gate :: proc() -> fault.Error {
	when KINKO_BWS_SDK {
		return fault.fixed(1, "BWS SDK transport gate is not accepted for this build", .Secure_Mutation_Unavailable)
	} else {
		return fault.fixed(1, "BWS SDK transport is not compiled; license acceptance and target validation are required", .Secure_Mutation_Unavailable)
	}
}
