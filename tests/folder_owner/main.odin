package main

import "core:os"

main :: proc() {
	when ODIN_OS == .Darwin || ODIN_OS == .Linux {
		if len(os.args) < 4 || !run_owner(os.args[1:]) do os.exit(1)
	} else {
		os.exit(2)
	}
}
