package replay_coverage

import "core:fmt"
import "core:os"

Condition :: struct {
	name: string,
	hit: bool,
}

// Names are fixed by each adapter. Every shard reports the same conditions.
check :: proc(conditions: []Condition, diagnostic := "replay coverage incomplete") -> bool {
	key :: "KINKO_REPLAY_COVERAGE"
	buf: [len(key) + 1]byte
	switch os.get_env(buf[:], key) {
	case "report":
		fmt.print("[replay coverage] {")
		for condition, i in conditions {
			if i != 0 do fmt.print(",")
			fmt.printf("%q:%v", condition.name, condition.hit)
		}
		fmt.println("}")
	case "1":
		complete := true
		for condition in conditions {
			if !condition.hit {
				fmt.eprintf("%s: %s\n", diagnostic, condition.name)
				complete = false
			}
		}
		return complete
	}
	return true
}
