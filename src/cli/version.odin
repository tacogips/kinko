package cli

import "../gostd"

version :: proc() -> string {
	value := gostd.trim_space(#config(KINKO_VERSION, "dev"))
	return "dev" if value == "" else value
}
