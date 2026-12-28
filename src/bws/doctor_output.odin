package bws

import "core:mem"
import "../app"
import "../fault"
import "../gostd"
import "../provider"

print_doctor :: proc(out: ^app.Output, checks: []provider.Check, json: bool, a: mem.Allocator) -> fault.Error {
	count: gostd.Json_Out
	write_checks(&count, checks, json)
	if count.used == 0 do return {}
	buffer, ae := make([]byte, count.used, a)
	if ae != nil do return fault.out_of_memory(13)
	defer delete(buffer, a)
	target := gostd.Json_Out{buffer = buffer}
	write_checks(&target, checks, json)
	e := app.write(out, buffer)
	if e.kind != .None {
		fault.destroy(&e)
		return fault.fixed(13, "Could not write BWS doctor output.")
	}
	return {}
}

write_checks :: proc(out: ^gostd.Json_Out, checks: []provider.Check, json: bool) {
	if json do gostd.json_append_raw(out, "{\"checks\":[")
	for check, i in checks {
		if json {
			if i > 0 do gostd.json_append_raw(out, ",")
			gostd.json_append_raw(out, "{\"name\":")
			gostd.json_append_string(out, check.name)
			gostd.json_append_raw(out, ",\"status\":")
			gostd.json_append_string(out, check.status)
			if check.detail != "" {
				gostd.json_append_raw(out, ",\"detail\":")
				gostd.json_append_string(out, check.detail)
			}
			if check.cleanup_id != "" {
				gostd.json_append_raw(out, ",\"cleanup_id\":")
				gostd.json_append_string(out, check.cleanup_id)
			}
			gostd.json_append_raw(out, "}")
		} else {
			for text in ([?]string{check.status, " ", check.name, ": ", check.detail}) do gostd.json_append_raw(out, text)
			if check.cleanup_id != "" {
				gostd.json_append_raw(out, " cleanup-id=")
				gostd.json_append_raw(out, check.cleanup_id)
			}
			gostd.json_append_raw(out, "\n")
		}
	}
	if json do gostd.json_append_raw(out, "]}\n")
}
