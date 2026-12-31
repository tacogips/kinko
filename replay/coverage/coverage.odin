package replay_coverage

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"

Condition :: struct {
	name: string,
	hit: bool,
}

Kind :: enum { Generated, Regression }

// Names are fixed by each adapter. Every shard reports the same conditions.
// `regression` names the conditions that are too rare for the generated traces, so
// that a checked-in trace covers them.
// KINKO_REPLAY_COVERAGE is "report" for shards, "1" to require all and "0" for none.
check :: proc(conditions: []Condition, diagnostic := "replay coverage incomplete", regression: []string = nil) -> bool {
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
		return complete(conditions, diagnostic, regression, {.Generated, .Regression})
	case "":
		// raven verify gives all generated traces of a model to one process and
		// the checked-in traces to another. Each covers its own conditions.
		return complete(conditions, diagnostic, regression, {.Regression if checked_in(os.args[1:]) else .Generated})
	}
	return true
}

@(private)
complete :: proc(conditions: []Condition, diagnostic: string, regression: []string, kinds: bit_set[Kind]) -> bool {
	complete := true
	for condition in conditions {
		kind: Kind = .Regression if slice.contains(regression, condition.name) else .Generated
		if !condition.hit && kind in kinds {
			fmt.eprintf("%s: %s\n", diagnostic, condition.name)
			complete = false
		}
	}
	return complete
}

@(private)
checked_in :: proc(traces: []string) -> bool {
	root, err := os.get_working_directory(context.temp_allocator)
	if err != nil do return false
	for trace in traces {
		path := trace
		if strings.has_prefix(path, root) do path = strings.trim_prefix(path[len(root):], "/")
		if !strings.has_prefix(path, "tests/") do return false
	}
	return len(traces) > 0
}
