package main

import "core:os"

main :: proc() {
	when ODIN_OS == .Darwin {
		switch len(os.args) {
		case 2: if !check_image(os.args[1]) do os.exit(1)
		case 3:
			mode := os.args[2]
			if mode != "consume" && mode != "publish" do os.exit(2)
			if !check_oracle_image(os.args[1], mode) do os.exit(1)
		case: os.exit(2)
		}
	} else {
		os.exit(2)
	}
}
